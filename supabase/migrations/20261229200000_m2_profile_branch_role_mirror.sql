-- BelieversMeet M2.4-C: keep legacy profile-role mirrors branch-scoped.
--
-- Depends on M2.3, M2.4-A and M2.4-B candidates. The profile membership
-- lifecycle trigger is named earlier and therefore runs first for the same
-- profile write. Candidate only; not applied to Staging or Production.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $m24c_preflight$
BEGIN
    IF to_regclass('public.branch_role_assignments') IS NULL
       OR to_regclass('public.branch_memberships') IS NULL
       OR to_regclass('public.church_organization_branches') IS NULL THEN
        RAISE EXCEPTION 'M2.4-C requires the M2.3 branch-role and branch-membership foundation.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'branch_memberships'
          AND column_name = 'profile_status_snapshot'
    ) THEN
        RAISE EXCEPTION 'M2.4-C requires the M2.4-B account-eligibility snapshots.';
    END IF;
END;
$m24c_preflight$;

CREATE OR REPLACE FUNCTION private.m2_sync_profile_branch_role_mirror()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_pointer_changed boolean := false;
    v_role_changed boolean := false;
    v_target_role text;
    v_target_organization_id uuid;
    v_membership_status text;
    v_account_eligible boolean;
    v_existing_assignment_id uuid;
    v_revoked_assignment_exists boolean;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        v_pointer_changed := OLD.church_id IS DISTINCT FROM NEW.church_id;
        v_role_changed := OLD.role IS DISTINCT FROM NEW.role;
    END IF;

    -- A legacy global profile role belongs only to the legacy primary branch.
    -- When that pointer moves, retire only old legacy mirror rows. Invitation
    -- and administrator-granted branch roles remain independent.
    IF v_pointer_changed AND OLD.church_id IS NOT NULL THEN
        UPDATE public.branch_role_assignments AS bra
           SET assignment_status = 'revoked',
               revoked_at = pg_catalog.statement_timestamp(),
               revoked_by = NULL,
               revocation_reason = 'Legacy primary-branch pointer changed; role mirror retired by M2.4-C.'
         WHERE bra.user_id = NEW.id
           AND bra.church_id = OLD.church_id
           AND bra.assignment_source = 'legacy_profile_role'
           AND bra.assignment_status <> 'revoked';
    END IF;

    IF NEW.church_id IS NULL THEN
        RETURN NEW;
    END IF;

    SELECT b.organization_id
      INTO v_target_organization_id
      FROM public.church_organization_branches AS b
     WHERE b.church_id = NEW.church_id;

    IF v_target_organization_id IS NULL THEN
        RAISE EXCEPTION 'Profile % references primary branch % without an organization mapping.',
            NEW.id, NEW.church_id
            USING ERRCODE = '23503';
    END IF;

    SELECT bm.membership_status
      INTO v_membership_status
      FROM public.branch_memberships AS bm
     WHERE bm.organization_id = v_target_organization_id
       AND bm.church_id = NEW.church_id
       AND bm.user_id = NEW.id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Profile % has no branch membership for primary branch % after M2.4-B synchronization.',
            NEW.id, NEW.church_id
            USING ERRCODE = '23503';
    END IF;

    v_target_role := CASE NEW.role
        WHEN 'church_admin' THEN 'branch_admin'
        WHEN 'pastor' THEN 'pastor'
        WHEN 'deacon' THEN 'deacon'
        ELSE NULL
    END;

    v_account_eligible :=
        NEW.status = 'active'
        AND COALESCE(NEW.is_blocked, false) IS FALSE
        AND v_membership_status = 'active';

    -- Profile roles outside the three supported non-financial mirrors never
    -- create a branch role. Financial permissions stay in their own catalogue.
    IF v_target_role IS NULL THEN
        UPDATE public.branch_role_assignments AS bra
           SET assignment_status = 'revoked',
               revoked_at = pg_catalog.statement_timestamp(),
               revoked_by = NULL,
               revocation_reason = 'Legacy profile role no longer maps to a branch leadership role.'
         WHERE bra.organization_id = v_target_organization_id
           AND bra.church_id = NEW.church_id
           AND bra.user_id = NEW.id
           AND bra.assignment_source = 'legacy_profile_role'
           AND bra.assignment_status <> 'revoked';

        RETURN NEW;
    END IF;

    -- If the global role changed, close a prior legacy mirror of a different
    -- branch role before creating/updating the new mapped role.
    UPDATE public.branch_role_assignments AS bra
       SET assignment_status = 'revoked',
           revoked_at = pg_catalog.statement_timestamp(),
           revoked_by = NULL,
           revocation_reason = 'Legacy profile role changed; prior branch-role mirror retired by M2.4-C.'
     WHERE bra.organization_id = v_target_organization_id
       AND bra.church_id = NEW.church_id
       AND bra.user_id = NEW.id
       AND bra.assignment_source = 'legacy_profile_role'
       AND bra.role_code IS DISTINCT FROM v_target_role
       AND bra.assignment_status <> 'revoked';

    SELECT bra.id
      INTO v_existing_assignment_id
      FROM public.branch_role_assignments AS bra
     WHERE bra.organization_id = v_target_organization_id
       AND bra.church_id = NEW.church_id
       AND bra.user_id = NEW.id
       AND bra.role_code = v_target_role
       AND bra.assignment_source = 'legacy_profile_role'
       AND bra.assignment_status IN ('active', 'suspended')
     ORDER BY CASE WHEN bra.assignment_status = 'active' THEN 0 ELSE 1 END,
              bra.granted_at, bra.id
     LIMIT 1
     FOR UPDATE;

    IF v_existing_assignment_id IS NOT NULL THEN
        -- Re-enable only a suspended legacy mirror. Revoked records are never
        -- selected here and therefore cannot be silently restored by unblock.
        UPDATE public.branch_role_assignments
           SET assignment_status = CASE
                   WHEN v_account_eligible
                    AND NOT EXISTS (
                        SELECT 1
                        FROM public.branch_role_assignments AS other_assignment
                        WHERE other_assignment.church_id = NEW.church_id
                          AND other_assignment.user_id = NEW.id
                          AND other_assignment.role_code = v_target_role
                          AND other_assignment.assignment_status = 'active'
                          AND other_assignment.revoked_at IS NULL
                          AND other_assignment.id <> v_existing_assignment_id
                    )
                       THEN 'active'
                   ELSE 'suspended'
               END,
               revoked_at = NULL,
               revoked_by = NULL,
               revocation_reason = NULL
         WHERE id = v_existing_assignment_id;
    ELSE
        SELECT EXISTS (
            SELECT 1
            FROM public.branch_role_assignments AS bra
            WHERE bra.organization_id = v_target_organization_id
              AND bra.church_id = NEW.church_id
              AND bra.user_id = NEW.id
              AND bra.role_code = v_target_role
              AND bra.assignment_source = 'legacy_profile_role'
              AND bra.assignment_status = 'revoked'
        ) INTO v_revoked_assignment_exists;

        -- A new grant is allowed when the profile role itself has just changed
        -- to a mapped role. A mere unblock/status/branch change cannot revive
        -- an old revoked grant.
        IF NOT v_revoked_assignment_exists OR v_role_changed THEN
            INSERT INTO public.branch_role_assignments (
                organization_id,
                church_id,
                user_id,
                role_code,
                assignment_status,
                assignment_source,
                grant_reason,
                granted_at
            )
            VALUES (
                v_target_organization_id,
                NEW.church_id,
                NEW.id,
                v_target_role,
                CASE
                    WHEN v_account_eligible THEN 'active'
                    ELSE 'suspended'
                END,
                'legacy_profile_role',
                'Legacy primary-branch role mirror from profiles.role, synchronized by M2.4-C.',
                pg_catalog.statement_timestamp()
            )
            ON CONFLICT (church_id, user_id, role_code)
            WHERE assignment_status = 'active' AND revoked_at IS NULL
            DO NOTHING;
        END IF;
    END IF;

    RETURN NEW;
END;
$function$;

-- The name sorts after m2_profile_membership_lifecycle_after_write so M2.4-B
-- first ensures/updates the membership row consumed by this role mirror.
CREATE TRIGGER m2_profile_membership_role_sync_after_write
AFTER INSERT OR UPDATE OF role, church_id, status, is_blocked
ON public.profiles
FOR EACH ROW
EXECUTE FUNCTION private.m2_sync_profile_branch_role_mirror();

REVOKE ALL ON FUNCTION private.m2_sync_profile_branch_role_mirror()
    FROM PUBLIC, anon, authenticated;

COMMENT ON FUNCTION private.m2_sync_profile_branch_role_mirror() IS
    'M2.4-C private trigger: mirrors church_admin/pastor/deacon only to the legacy primary branch; preserves explicit branch roles and never copies finance roles.';

COMMIT;