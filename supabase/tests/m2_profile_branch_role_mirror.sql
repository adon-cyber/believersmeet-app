-- M2.4-C branch role mirror acceptance checks.
-- Read-only. Run after M2.3, M2.4-A, M2.4-B and M2.4-C on isolated
-- Staging/Preview. Never run against Production.

DO $m24c_acceptance$
DECLARE
    v_trigger_order_ok boolean;
    v_function_count integer;
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_trigger AS t
        JOIN pg_catalog.pg_class AS c ON c.oid = t.tgrelid
        JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relname = 'profiles'
          AND t.tgname = 'm2_profile_membership_lifecycle_after_write'
          AND NOT t.tgisinternal
    ) OR NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_trigger AS t
        JOIN pg_catalog.pg_class AS c ON c.oid = t.tgrelid
        JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relname = 'profiles'
          AND t.tgname = 'm2_profile_membership_role_sync_after_write'
          AND NOT t.tgisinternal
    ) THEN
        RAISE EXCEPTION 'M2.4-C acceptance failed: membership or role-mirror trigger is missing.';
    END IF;

    SELECT membership_trigger.tgname < role_trigger.tgname
      INTO v_trigger_order_ok
      FROM pg_catalog.pg_trigger AS membership_trigger
      JOIN pg_catalog.pg_trigger AS role_trigger
        ON role_trigger.tgrelid = membership_trigger.tgrelid
      JOIN pg_catalog.pg_class AS c ON c.oid = membership_trigger.tgrelid
      JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public'
       AND c.relname = 'profiles'
       AND membership_trigger.tgname = 'm2_profile_membership_lifecycle_after_write'
       AND role_trigger.tgname = 'm2_profile_membership_role_sync_after_write';

    IF COALESCE(v_trigger_order_ok, false) IS FALSE THEN
        RAISE EXCEPTION 'M2.4-C acceptance failed: membership synchronizer does not sort before the role mirror trigger.';
    END IF;

    -- An active legacy role mirror must match the current profile role and
    -- current legacy primary branch, never a second branch.
    IF EXISTS (
        SELECT 1
        FROM public.branch_role_assignments AS bra
        JOIN public.profiles AS p ON p.id = bra.user_id
        WHERE bra.assignment_source = 'legacy_profile_role'
          AND bra.assignment_status = 'active'
          AND bra.revoked_at IS NULL
          AND (
              bra.church_id IS DISTINCT FROM p.church_id
              OR bra.role_code IS DISTINCT FROM CASE p.role
                  WHEN 'church_admin' THEN 'branch_admin'
                  WHEN 'pastor' THEN 'pastor'
                  WHEN 'deacon' THEN 'deacon'
                  ELSE NULL
              END
          )
    ) THEN
        RAISE EXCEPTION 'M2.4-C acceptance failed: an active legacy role mirror does not match the current primary branch/profile role.';
    END IF;

    -- Active legacy role assignments require an active, unblocked account and
    -- active membership in that exact branch. Church approval/entitlement
    -- remains a separate check in feature authorization helpers.
    IF EXISTS (
        SELECT 1
        FROM public.branch_role_assignments AS bra
        JOIN public.profiles AS p ON p.id = bra.user_id
        LEFT JOIN public.branch_memberships AS bm
          ON bm.organization_id = bra.organization_id
         AND bm.church_id = bra.church_id
         AND bm.user_id = bra.user_id
        WHERE bra.assignment_source = 'legacy_profile_role'
          AND bra.assignment_status = 'active'
          AND (
              p.status IS DISTINCT FROM 'active'
              OR COALESCE(p.is_blocked, false) IS TRUE
              OR bm.membership_status IS DISTINCT FROM 'active'
              OR bm.profile_status_snapshot IS DISTINCT FROM 'active'
              OR bm.profile_is_blocked_snapshot IS DISTINCT FROM false
          )
    ) THEN
        RAISE EXCEPTION 'M2.4-C acceptance failed: an active legacy role mirror lacks an active eligible branch membership.';
    END IF;

    -- A primary-branch pointer move retires the old legacy mirror. A distinct
    -- explicit branch grant may still exist there and is deliberately exempt.
    IF EXISTS (
        SELECT 1
        FROM public.branch_role_assignments AS bra
        JOIN public.profiles AS p ON p.id = bra.user_id
        WHERE bra.assignment_source = 'legacy_profile_role'
          AND bra.church_id IS DISTINCT FROM p.church_id
          AND bra.assignment_status <> 'revoked'
    ) THEN
        RAISE EXCEPTION 'M2.4-C acceptance failed: a stale legacy branch-role mirror remains active or suspended.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.branch_role_assignments
        WHERE assignment_source = 'legacy_profile_role'
          AND role_code NOT IN ('branch_admin', 'pastor', 'deacon')
    ) THEN
        RAISE EXCEPTION 'M2.4-C acceptance failed: a non-leadership role was copied into the legacy branch-role mirror.';
    END IF;

    -- Explicit branch grants are not rewritten by the profile-role mirror.
    -- The supported provenance catalog remains enforced by the M2.3 schema.
    IF EXISTS (
        SELECT 1
        FROM public.branch_role_assignments
        WHERE assignment_source NOT IN (
            'migration_backfill',
            'legacy_profile_role',
            'branch_invitation',
            'administrator_assignment'
        )
    ) THEN
        RAISE EXCEPTION 'M2.4-C acceptance failed: an unknown branch-role assignment provenance was found.';
    END IF;

    SELECT count(*)::integer
      INTO v_function_count
      FROM pg_catalog.pg_proc AS p
      JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
     WHERE n.nspname = 'private'
       AND p.proname = 'm2_sync_profile_branch_role_mirror'
       AND p.prosecdef IS TRUE
       AND p.proconfig @> ARRAY['search_path=""'];

    IF v_function_count <> 1 THEN
        RAISE EXCEPTION 'M2.4-C acceptance failed: the private role mirror function lacks SECURITY DEFINER or an empty search_path.';
    END IF;

    IF has_function_privilege(
        'anon',
        'private.m2_sync_profile_branch_role_mirror()',
        'EXECUTE'
    ) OR has_function_privilege(
        'authenticated',
        'private.m2_sync_profile_branch_role_mirror()',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'M2.4-C acceptance failed: a client role can directly execute the private role mirror function.';
    END IF;
END;
$m24c_acceptance$;