-- BelieversMeet M2.4-B: synchronize legacy profile and explicit membership
-- account-eligibility snapshots without overwriting branch invitation state.
--
-- Depends on M2.3 and M2.4-A candidates.
-- Candidate only: do not apply before the canonical Staging migration-source
-- manifest and replay preflight are accepted. Staging/Production untouched.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $m24b_preflight$
BEGIN
    IF to_regclass('public.organization_memberships') IS NULL
       OR to_regclass('public.branch_memberships') IS NULL
       OR to_regclass('public.church_organization_branches') IS NULL
       OR to_regclass('public.church_organizations') IS NULL THEN
        RAISE EXCEPTION 'M2.4-B requires the M2.3 organization and branch membership foundation.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'branch_memberships'
          AND column_name = 'membership_source'
    ) OR NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'organization_memberships'
          AND column_name = 'membership_source'
    ) THEN
        RAISE EXCEPTION 'M2.4-B requires membership provenance from M2.3.';
    END IF;
END;
$m24b_preflight$;

-- Keep branch membership state (active/pending/left/revoked) independent from
-- the global account state. These snapshots let authorization fail closed for
-- blocked/deactivated accounts without overwriting separately invited branch
-- membership or reviving a revoked membership.
ALTER TABLE public.organization_memberships
    ADD COLUMN profile_status_snapshot text NOT NULL DEFAULT 'pending',
    ADD COLUMN profile_is_blocked_snapshot boolean NOT NULL DEFAULT false;

ALTER TABLE public.branch_memberships
    ADD COLUMN profile_status_snapshot text NOT NULL DEFAULT 'pending',
    ADD COLUMN profile_is_blocked_snapshot boolean NOT NULL DEFAULT false;

UPDATE public.organization_memberships AS om
   SET profile_status_snapshot = COALESCE(p.status, 'pending'),
       profile_is_blocked_snapshot = COALESCE(p.is_blocked, false),
       updated_at = pg_catalog.statement_timestamp()
  FROM public.profiles AS p
 WHERE p.id = om.user_id;

UPDATE public.branch_memberships AS bm
   SET profile_status_snapshot = COALESCE(p.status, 'pending'),
       profile_is_blocked_snapshot = COALESCE(p.is_blocked, false),
       updated_at = pg_catalog.statement_timestamp()
  FROM public.profiles AS p
 WHERE p.id = bm.user_id;

CREATE INDEX organization_memberships_account_eligibility_idx
    ON public.organization_memberships (
        user_id,
        profile_status_snapshot,
        profile_is_blocked_snapshot
    );

CREATE INDEX branch_memberships_account_eligibility_idx
    ON public.branch_memberships (
        user_id,
        profile_status_snapshot,
        profile_is_blocked_snapshot,
        membership_status
    );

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
           AND bm.membership_status NOT IN ('left', 'revoked', 'removed');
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

CREATE TRIGGER m2_profile_membership_lifecycle_after_write
AFTER INSERT OR UPDATE OF church_id, role, status, is_blocked, is_approved
ON public.profiles
FOR EACH ROW
EXECUTE FUNCTION private.m2_sync_profile_membership_lifecycle();

REVOKE ALL ON FUNCTION private.m2_sync_profile_membership_lifecycle()
    FROM PUBLIC, anon, authenticated;

COMMENT ON COLUMN public.organization_memberships.profile_status_snapshot IS
    'Global profile status snapshot used for account eligibility. It is distinct from organization membership_status.';
COMMENT ON COLUMN public.organization_memberships.profile_is_blocked_snapshot IS
    'Global profile block snapshot used to deny organization access without changing independent membership state.';
COMMENT ON COLUMN public.branch_memberships.profile_status_snapshot IS
    'Global profile status snapshot used for account eligibility. It is distinct from branch membership_status.';
COMMENT ON COLUMN public.branch_memberships.profile_is_blocked_snapshot IS
    'Global profile block snapshot used to deny branch access without overwriting an invitation or branch-specific membership state.';
COMMENT ON FUNCTION private.m2_sync_profile_membership_lifecycle() IS
    'M2.4-B private trigger: synchronizes primary-branch membership provenance and global account-eligibility snapshots without overwriting explicit branch invitations.';

COMMIT;