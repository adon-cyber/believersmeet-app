-- M2.4-B profile membership lifecycle acceptance checks.
-- Read-only. Run only after M2.3, M2.4-A, and M2.4-B on isolated
-- Staging/Preview. Do not run against Production.

DO $m24b_acceptance$
DECLARE
    v_function_count integer;
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'organization_memberships'
          AND column_name = 'profile_status_snapshot'
    ) OR NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'organization_memberships'
          AND column_name = 'profile_is_blocked_snapshot'
    ) OR NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'branch_memberships'
          AND column_name = 'profile_status_snapshot'
    ) OR NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'branch_memberships'
          AND column_name = 'profile_is_blocked_snapshot'
    ) THEN
        RAISE EXCEPTION 'M2.4-B acceptance failed: one or more profile-eligibility snapshot columns are missing.';
    END IF;

    -- Every organization and branch membership carries the current global
    -- account state, irrespective of its independent branch membership state.
    IF EXISTS (
        SELECT 1
        FROM public.organization_memberships AS om
        JOIN public.profiles AS p ON p.id = om.user_id
        WHERE om.profile_status_snapshot IS DISTINCT FROM COALESCE(p.status, 'pending')
           OR om.profile_is_blocked_snapshot IS DISTINCT FROM COALESCE(p.is_blocked, false)
    ) THEN
        RAISE EXCEPTION 'M2.4-B acceptance failed: an organization membership has a stale global account snapshot.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.branch_memberships AS bm
        JOIN public.profiles AS p ON p.id = bm.user_id
        WHERE bm.profile_status_snapshot IS DISTINCT FROM COALESCE(p.status, 'pending')
           OR bm.profile_is_blocked_snapshot IS DISTINCT FROM COALESCE(p.is_blocked, false)
           OR bm.is_billable_member IS DISTINCT FROM (p.role = 'member')
    ) THEN
        RAISE EXCEPTION 'M2.4-B acceptance failed: a branch membership has a stale account or billable-role snapshot.';
    END IF;

    -- The legacy primary-branch mirror must match the current pointer when
    -- active. Explicit branch invitations are deliberately excluded because
    -- their branch approval/status is independent of profiles.is_approved.
    IF EXISTS (
        SELECT 1
        FROM public.branch_memberships AS bm
        JOIN public.profiles AS p ON p.id = bm.user_id
        WHERE bm.membership_source = 'legacy_profile_link'
          AND bm.church_id = p.church_id
          AND bm.membership_status NOT IN ('left', 'revoked', 'removed')
          AND (
              bm.membership_status IS DISTINCT FROM COALESCE(p.status, 'pending')
              OR bm.is_approved IS DISTINCT FROM COALESCE(p.is_approved, false)
          )
    ) THEN
        RAISE EXCEPTION 'M2.4-B acceptance failed: the current legacy primary-branch membership is out of sync.';
    END IF;

    -- A legacy branch link that no longer matches profiles.church_id must be
    -- retired. Explicit branch invitations are never retired by pointer move.
    IF EXISTS (
        SELECT 1
        FROM public.branch_memberships AS bm
        JOIN public.profiles AS p ON p.id = bm.user_id
        WHERE bm.membership_source = 'legacy_profile_link'
          AND bm.church_id IS DISTINCT FROM p.church_id
          AND bm.membership_status NOT IN ('left', 'revoked', 'removed')
    ) THEN
        RAISE EXCEPTION 'M2.4-B acceptance failed: a stale legacy primary-branch membership remains active.';
    END IF;

    -- Every branch membership must have its organization membership parent.
    IF EXISTS (
        SELECT 1
        FROM public.branch_memberships AS bm
        WHERE NOT EXISTS (
            SELECT 1
            FROM public.organization_memberships AS om
            WHERE om.organization_id = bm.organization_id
              AND om.user_id = bm.user_id
        )
    ) THEN
        RAISE EXCEPTION 'M2.4-B acceptance failed: a branch membership has no organization membership parent.';
    END IF;

    -- No profile-link change is allowed to change membership provenance or
    -- mutate explicit branch invitation membership status/approval indirectly.
    IF EXISTS (
        SELECT 1
        FROM public.branch_memberships AS bm
        WHERE bm.membership_source NOT IN (
            'legacy_profile_link',
            'branch_invitation',
            'administrator_assignment',
            'migration_backfill'
        )
    ) THEN
        RAISE EXCEPTION 'M2.4-B acceptance failed: an unknown branch membership provenance was found.';
    END IF;

    SELECT count(*)::integer
      INTO v_function_count
      FROM pg_catalog.pg_proc AS p
      JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
     WHERE n.nspname = 'private'
       AND p.proname = 'm2_sync_profile_membership_lifecycle'
       AND p.prosecdef IS TRUE
       AND p.proconfig @> ARRAY['search_path=""'];

    IF v_function_count <> 1 THEN
        RAISE EXCEPTION 'M2.4-B acceptance failed: the private lifecycle function is missing SECURITY DEFINER or an empty search_path.';
    END IF;

    IF has_function_privilege(
        'anon',
        'private.m2_sync_profile_membership_lifecycle()',
        'EXECUTE'
    ) OR has_function_privilege(
        'authenticated',
        'private.m2_sync_profile_membership_lifecycle()',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'M2.4-B acceptance failed: a client role can directly execute the private lifecycle trigger function.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_trigger AS t
        JOIN pg_catalog.pg_class AS c ON c.oid = t.tgrelid
        JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relname = 'profiles'
          AND t.tgname = 'm2_profile_membership_lifecycle_after_write'
          AND NOT t.tgisinternal
    ) THEN
        RAISE EXCEPTION 'M2.4-B acceptance failed: the profile membership lifecycle trigger is missing.';
    END IF;
END;
$m24b_acceptance$;