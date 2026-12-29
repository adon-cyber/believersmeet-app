-- BelieversMeet M2.4-E3: preserve independently granted branch access on primary-branch changes.
-- A profiles.church_id pointer move retires only a legacy branch link that
-- has no independent branch-role or active Finance assignment depending on it.
-- Explicit branch removal remains a separate branch-local lifecycle event.

BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='60s';

DO $preflight$
BEGIN
 IF to_regclass('public.branch_memberships') IS NULL
    OR to_regclass('public.branch_role_assignments') IS NULL
    OR to_regclass('public.church_financial_user_roles') IS NULL
    OR to_regclass('public.organization_memberships') IS NULL
    OR to_regclass('public.church_organization_branches') IS NULL THEN
  RAISE EXCEPTION 'M2.4-E3 requires the organization, branch, Finance and membership foundations.';
 END IF;
 IF to_regprocedure('private.m2_sync_profile_membership_lifecycle()') IS NULL THEN
  RAISE EXCEPTION 'M2.4-E3 requires the M2.4-B profile membership lifecycle trigger function.';
 END IF;
END;
$preflight$;

CREATE OR REPLACE FUNCTION private.m2_sync_profile_membership_lifecycle()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_target_organization_id uuid;
    v_old_organization_id uuid;
    v_pointer_changed boolean := false;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        v_pointer_changed := OLD.church_id IS DISTINCT FROM NEW.church_id;
    END IF;

    -- Resolve the previous organization before retiring a legacy branch link.
    IF v_pointer_changed AND OLD.church_id IS NOT NULL THEN
        SELECT b.organization_id
          INTO v_old_organization_id
          FROM public.church_organization_branches AS b
         WHERE b.church_id = OLD.church_id;

        UPDATE public.branch_memberships AS bm
           SET membership_status = 'left',
               updated_at = pg_catalog.statement_timestamp()
         WHERE bm.user_id = NEW.id
           AND bm.church_id = OLD.church_id
           AND bm.membership_source = 'legacy_profile_link'
           AND bm.membership_status NOT IN ('left', 'revoked', 'removed')
           -- A legacy primary-link row can also be the membership anchor for
           -- an independently granted branch role or Finance assignment.
           -- Preserve that branch membership when those grants still exist;
           -- M2.4-C retires only the legacy profile-role mirror below.
           AND NOT EXISTS (
               SELECT 1
                 FROM public.branch_role_assignments AS bra
                WHERE bra.organization_id = bm.organization_id
                  AND bra.church_id = bm.church_id
                  AND bra.user_id = bm.user_id
                  AND bra.assignment_source IN (
                      'branch_invitation',
                      'administrator_assignment',
                      'migration_backfill'
                  )
                  AND bra.assignment_status IN ('active', 'suspended')
                  AND bra.revoked_at IS NULL
           )
           AND NOT EXISTS (
               SELECT 1
                 FROM public.church_financial_user_roles AS finance_assignment
                WHERE finance_assignment.church_id = bm.church_id
                  AND finance_assignment.user_id = bm.user_id
                  AND finance_assignment.revoked_at IS NULL
           );
    END IF;

    -- Update account-level eligibility snapshots for every existing
    -- organization/branch membership. Do not overwrite membership_status or
    -- is_approved for explicit branch invitations.
    UPDATE public.organization_memberships AS om
       SET profile_status_snapshot = COALESCE(NEW.status, 'pending'),
           profile_is_blocked_snapshot = COALESCE(NEW.is_blocked, false),
           updated_at = pg_catalog.statement_timestamp()
     WHERE om.user_id = NEW.id;

    UPDATE public.branch_memberships AS bm
       SET profile_status_snapshot = COALESCE(NEW.status, 'pending'),
           profile_is_blocked_snapshot = COALESCE(NEW.is_blocked, false),
           is_billable_member = (NEW.role = 'member'),
           updated_at = pg_catalog.statement_timestamp()
     WHERE bm.user_id = NEW.id;

    -- Ensure the legacy primary branch membership. A missing branch map is a
    -- hard error: silently skipping membership would leave an untracked user.
    IF NEW.church_id IS NOT NULL THEN
        SELECT b.organization_id
          INTO v_target_organization_id
          FROM public.church_organization_branches AS b
         WHERE b.church_id = NEW.church_id;

        IF v_target_organization_id IS NULL THEN
            RAISE EXCEPTION 'Profile % references church % without an organization branch mapping.',
                NEW.id, NEW.church_id
                USING ERRCODE = '23503';
        END IF;

        INSERT INTO public.organization_memberships (
            organization_id,
            user_id,
            membership_status,
            membership_source,
            joined_at,
            created_at,
            updated_at,
            profile_status_snapshot,
            profile_is_blocked_snapshot
        )
        VALUES (
            v_target_organization_id,
            NEW.id,
            COALESCE(NEW.status, 'pending'),
            'legacy_profile_link',
            CASE
                WHEN COALESCE(NEW.is_approved, false)
                    THEN pg_catalog.statement_timestamp()
                ELSE NULL
            END,
            COALESCE(NEW.created_at, pg_catalog.statement_timestamp()),
            pg_catalog.statement_timestamp(),
            COALESCE(NEW.status, 'pending'),
            COALESCE(NEW.is_blocked, false)
        )
        ON CONFLICT (organization_id, user_id) DO NOTHING;

        INSERT INTO public.branch_memberships (
            organization_id,
            church_id,
            user_id,
            membership_status,
            membership_source,
            is_approved,
            is_billable_member,
            joined_at,
            created_at,
            updated_at,
            profile_status_snapshot,
            profile_is_blocked_snapshot
        )
        VALUES (
            v_target_organization_id,
            NEW.church_id,
            NEW.id,
            COALESCE(NEW.status, 'pending'),
            'legacy_profile_link',
            COALESCE(NEW.is_approved, false),
            (NEW.role = 'member'),
            CASE
                WHEN COALESCE(NEW.is_approved, false)
                    THEN pg_catalog.statement_timestamp()
                ELSE NULL
            END,
            COALESCE(NEW.created_at, pg_catalog.statement_timestamp()),
            pg_catalog.statement_timestamp(),
            COALESCE(NEW.status, 'pending'),
            COALESCE(NEW.is_blocked, false)
        )
        ON CONFLICT (church_id, user_id) DO NOTHING;

        -- Refresh only a legacy mirror. A separately invited/admin-assigned
        -- membership keeps its own branch membership status and approval.
        UPDATE public.organization_memberships AS om
           SET membership_status = CASE
                   WHEN om.membership_status = 'left'
                       AND v_pointer_changed
                       THEN COALESCE(NEW.status, 'pending')
                   WHEN om.membership_status IN ('left', 'revoked', 'removed')
                       THEN om.membership_status
                   ELSE COALESCE(NEW.status, 'pending')
               END,
               joined_at = CASE
                   WHEN COALESCE(NEW.is_approved, false)
                       THEN COALESCE(om.joined_at, pg_catalog.statement_timestamp())
                   ELSE om.joined_at
               END,
               updated_at = pg_catalog.statement_timestamp()
         WHERE om.organization_id = v_target_organization_id
           AND om.user_id = NEW.id
           AND om.membership_source = 'legacy_profile_link';

        UPDATE public.branch_memberships AS bm
           SET membership_status = COALESCE(NEW.status, 'pending'),
               is_approved = COALESCE(NEW.is_approved, false),
               is_billable_member = (NEW.role = 'member'),
               joined_at = CASE
                   WHEN COALESCE(NEW.is_approved, false)
                       THEN COALESCE(bm.joined_at, pg_catalog.statement_timestamp())
                   ELSE bm.joined_at
               END,
               profile_status_snapshot = COALESCE(NEW.status, 'pending'),
               profile_is_blocked_snapshot = COALESCE(NEW.is_blocked, false),
               updated_at = pg_catalog.statement_timestamp()
         WHERE bm.organization_id = v_target_organization_id
           AND bm.church_id = NEW.church_id
           AND bm.user_id = NEW.id
           AND bm.membership_source = 'legacy_profile_link'
           AND (
               bm.membership_status NOT IN ('left', 'revoked', 'removed')
               OR (bm.membership_status = 'left' AND v_pointer_changed)
           );

        -- If the user left their previous organization, retire only the
        -- branch-derived organization membership when there are no remaining
        -- branch memberships and no active organization role assignments.
        IF v_pointer_changed
           AND v_old_organization_id IS NOT NULL
           AND v_old_organization_id IS DISTINCT FROM v_target_organization_id THEN
            UPDATE public.organization_memberships AS om
               SET membership_status = 'left',
                   updated_at = pg_catalog.statement_timestamp()
             WHERE om.organization_id = v_old_organization_id
               AND om.user_id = NEW.id
               AND om.membership_source = 'legacy_profile_link'
               AND NOT EXISTS (
                   SELECT 1
                   FROM public.branch_memberships AS bm
                   WHERE bm.organization_id = om.organization_id
                     AND bm.user_id = om.user_id
                     AND bm.membership_status NOT IN ('left', 'revoked', 'removed')
               )
               AND NOT EXISTS (
                   SELECT 1
                   FROM public.organization_role_assignments AS ora
                   WHERE ora.organization_id = om.organization_id
                     AND ora.user_id = om.user_id
                     AND ora.assignment_status = 'active'
                     AND ora.revoked_at IS NULL
               );
        END IF;
    ELSIF v_pointer_changed AND v_old_organization_id IS NOT NULL THEN
        -- The profile was unlinked from its old primary branch. Keep an
        -- organization-level owner/admin membership while its role remains
        -- active; otherwise retire only the branch-derived membership.
        UPDATE public.organization_memberships AS om
           SET membership_status = 'left',
               updated_at = pg_catalog.statement_timestamp()
         WHERE om.organization_id = v_old_organization_id
           AND om.user_id = NEW.id
           AND om.membership_source = 'legacy_profile_link'
           AND NOT EXISTS (
               SELECT 1
               FROM public.branch_memberships AS bm
               WHERE bm.organization_id = om.organization_id
                 AND bm.user_id = om.user_id
                 AND bm.membership_status NOT IN ('left', 'revoked', 'removed')
           )
           AND NOT EXISTS (
               SELECT 1
               FROM public.organization_role_assignments AS ora
               WHERE ora.organization_id = om.organization_id
                 AND ora.user_id = om.user_id
                 AND ora.assignment_status = 'active'
                 AND ora.revoked_at IS NULL
           );
    END IF;

    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.m2_revoke_branch_roles_on_membership_departure()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF TG_OP = 'DELETE' THEN
        UPDATE public.branch_role_assignments AS assignment
           SET assignment_status = 'revoked',
               revoked_at = pg_catalog.statement_timestamp(),
               revoked_by = auth.uid(),
               revocation_reason = 'Branch membership removed; branch roles revoked by M2.4-E3.'
         WHERE assignment.organization_id = OLD.organization_id
           AND assignment.church_id = OLD.church_id
           AND assignment.user_id = OLD.user_id
           AND assignment.assignment_status IN ('active', 'suspended')
           AND assignment.revoked_at IS NULL;
        RETURN OLD;
    END IF;

    IF NEW.membership_status IS DISTINCT FROM 'active'
       AND OLD.membership_status IS DISTINCT FROM NEW.membership_status THEN
        UPDATE public.branch_role_assignments AS assignment
           SET assignment_status = 'revoked',
               revoked_at = pg_catalog.statement_timestamp(),
               revoked_by = auth.uid(),
               revocation_reason = 'Branch membership ended; branch roles revoked by M2.4-E3.'
         WHERE assignment.organization_id = NEW.organization_id
           AND assignment.church_id = NEW.church_id
           AND assignment.user_id = NEW.user_id
           AND assignment.assignment_status IN ('active', 'suspended')
           AND assignment.revoked_at IS NULL;
    END IF;

    RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS m2_branch_membership_revoke_roles_update
    ON public.branch_memberships;
CREATE TRIGGER m2_branch_membership_revoke_roles_update
AFTER UPDATE OF membership_status ON public.branch_memberships
FOR EACH ROW
EXECUTE FUNCTION private.m2_revoke_branch_roles_on_membership_departure();

DROP TRIGGER IF EXISTS m2_branch_membership_revoke_roles_delete
    ON public.branch_memberships;
CREATE TRIGGER m2_branch_membership_revoke_roles_delete
AFTER DELETE ON public.branch_memberships
FOR EACH ROW
EXECUTE FUNCTION private.m2_revoke_branch_roles_on_membership_departure();

ALTER FUNCTION private.m2_sync_profile_membership_lifecycle() OWNER TO postgres;
ALTER FUNCTION private.m2_revoke_branch_roles_on_membership_departure() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.m2_revoke_branch_roles_on_membership_departure()
    FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION private.m2_sync_profile_membership_lifecycle()
    FROM PUBLIC, anon, authenticated, service_role;

COMMENT ON FUNCTION private.m2_sync_profile_membership_lifecycle() IS
    'M2.4-E3: synchronizes global account-eligibility snapshots while retiring a legacy primary-branch link only when no independently granted branch role or active Finance assignment still depends on that branch membership.';

COMMIT;
