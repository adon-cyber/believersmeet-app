-- M2.3 organization/branch acceptance checks.
-- Run after the M2.3 migration on an isolated Staging/Preview database.
-- Read-only: raises an exception on invariant failure and performs no writes.

DO $m2_organization_branch_acceptance$
DECLARE
    v_table record;
    v_rls_enabled boolean;
BEGIN
    IF to_regclass('public.church_organizations') IS NULL
       OR to_regclass('public.church_organization_branches') IS NULL
       OR to_regclass('public.organization_memberships') IS NULL
       OR to_regclass('public.branch_memberships') IS NULL
       OR to_regclass('public.organization_role_assignments') IS NULL
       OR to_regclass('public.branch_role_assignments') IS NULL
       OR to_regclass('public.organization_billing_accounts') IS NULL
       OR to_regclass('private.organization_audit_log') IS NULL THEN
        RAISE EXCEPTION 'M2.3 acceptance failed: one or more organization/branch tables are missing.';
    END IF;

    -- All new API-exposed tables must remain RLS-enabled, have no client
    -- policies yet, and grant no direct table privileges to anon/authenticated.
    FOR v_table IN
        SELECT t.table_name
        FROM (VALUES
            ('church_organizations'),
            ('church_organization_branches'),
            ('organization_memberships'),
            ('branch_memberships'),
            ('organization_role_assignments'),
            ('branch_role_assignments'),
            ('organization_billing_accounts')
        ) AS t(table_name)
    LOOP
        SELECT c.relrowsecurity
          INTO v_rls_enabled
          FROM pg_catalog.pg_class AS c
          JOIN pg_catalog.pg_namespace AS n
            ON n.oid = c.relnamespace
         WHERE n.nspname = 'public'
           AND c.relname = v_table.table_name
           AND c.relkind = 'r';

        IF COALESCE(v_rls_enabled, false) IS FALSE THEN
            RAISE EXCEPTION 'M2.3 acceptance failed: RLS is not enabled on public.%.', v_table.table_name;
        END IF;

        IF EXISTS (
            SELECT 1
            FROM pg_catalog.pg_policies AS p
            WHERE p.schemaname = 'public'
              AND p.tablename = v_table.table_name
        ) THEN
            RAISE EXCEPTION 'M2.3 acceptance failed: direct policies exist on public.% before M2.4.', v_table.table_name;
        END IF;

        IF has_table_privilege('anon', 'public.' || v_table.table_name, 'SELECT')
           OR has_table_privilege('anon', 'public.' || v_table.table_name, 'INSERT')
           OR has_table_privilege('anon', 'public.' || v_table.table_name, 'UPDATE')
           OR has_table_privilege('anon', 'public.' || v_table.table_name, 'DELETE')
           OR has_table_privilege('authenticated', 'public.' || v_table.table_name, 'SELECT')
           OR has_table_privilege('authenticated', 'public.' || v_table.table_name, 'INSERT')
           OR has_table_privilege('authenticated', 'public.' || v_table.table_name, 'UPDATE')
           OR has_table_privilege('authenticated', 'public.' || v_table.table_name, 'DELETE') THEN
            RAISE EXCEPTION 'M2.3 acceptance failed: direct client privileges exist on public.%.', v_table.table_name;
        END IF;
    END LOOP;

    SELECT c.relrowsecurity
      INTO v_rls_enabled
      FROM pg_catalog.pg_class AS c
      JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
     WHERE n.nspname = 'private'
       AND c.relname = 'organization_audit_log'
       AND c.relkind = 'r';

    IF COALESCE(v_rls_enabled, false) IS FALSE THEN
        RAISE EXCEPTION 'M2.3 acceptance failed: RLS is not enabled on private.organization_audit_log.';
    END IF;

    IF has_table_privilege('anon', 'private.organization_audit_log', 'SELECT')
       OR has_table_privilege('authenticated', 'private.organization_audit_log', 'SELECT') THEN
        RAISE EXCEPTION 'M2.3 acceptance failed: private organization audit history is directly readable by a client role.';
    END IF;

    -- Every existing church remains mapped to exactly one organization branch.
    IF EXISTS (
        SELECT 1
        FROM public.churches AS c
        LEFT JOIN public.church_organization_branches AS b
          ON b.church_id = c.id
        WHERE b.church_id IS NULL
    ) THEN
        RAISE EXCEPTION 'M2.3 acceptance failed: one or more churches have no organization mapping.';
    END IF;

    -- Every organization primary branch must be part of that organization.
    IF EXISTS (
        SELECT 1
        FROM public.church_organizations AS o
        LEFT JOIN public.church_organization_branches AS b
          ON b.organization_id = o.id
         AND b.church_id = o.primary_church_id
        WHERE b.church_id IS NULL
    ) THEN
        RAISE EXCEPTION 'M2.3 acceptance failed: an organization primary branch is not mapped.';
    END IF;

    -- Every legacy church-linked profile must have an explicit branch membership.
    IF EXISTS (
        SELECT 1
        FROM public.profiles AS p
        WHERE p.church_id IS NOT NULL
          AND NOT EXISTS (
              SELECT 1
              FROM public.branch_memberships AS bm
              WHERE bm.church_id = p.church_id
                AND bm.user_id = p.id
          )
    ) THEN
        RAISE EXCEPTION 'M2.3 acceptance failed: a church-linked profile has no matching branch membership.';
    END IF;

    -- A branch membership always has its corresponding organization membership.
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
        RAISE EXCEPTION 'M2.3 acceptance failed: a branch member lacks organization membership.';
    END IF;

    -- Each subscription must bill through a branch of its own organization,
    -- and no organization may have more than one subscription.
    IF EXISTS (
        SELECT 1
        FROM public.church_subscriptions AS s
        WHERE NOT EXISTS (
            SELECT 1
            FROM public.church_organization_branches AS b
            WHERE b.organization_id = s.organization_id
              AND b.church_id = s.church_id
        )
    ) THEN
        RAISE EXCEPTION 'M2.3 acceptance failed: a subscription bill-to church is not a branch of its organization.';
    END IF;

    IF EXISTS (
        SELECT organization_id
        FROM public.church_subscriptions
        GROUP BY organization_id
        HAVING count(*) > 1
    ) THEN
        RAISE EXCEPTION 'M2.3 acceptance failed: an organization has multiple subscriptions.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.church_organizations AS o
        LEFT JOIN public.organization_billing_accounts AS ba
          ON ba.organization_id = o.id
        WHERE ba.organization_id IS NULL
    ) THEN
        RAISE EXCEPTION 'M2.3 acceptance failed: an organization is missing its billing account.';
    END IF;

    -- The initial backfill must preserve the profile's approval/status
    -- fields and the current scheduler's member-role billable rule as
    -- branch-level snapshots. No legacy profile column is rewritten.
    IF EXISTS (
        SELECT 1
        FROM public.branch_memberships AS bm
        JOIN public.profiles AS p ON p.id = bm.user_id
        WHERE bm.membership_source = 'legacy_profile_link'
          AND (
              bm.membership_status IS DISTINCT FROM COALESCE(p.status, 'pending')
              OR bm.is_approved IS DISTINCT FROM COALESCE(p.is_approved, false)
              OR bm.is_billable_member IS DISTINCT FROM (p.role = 'member')
          )
    ) THEN
        RAISE EXCEPTION 'M2.3 acceptance failed: a migration-backfilled branch membership does not preserve its legacy status/approval/billing snapshots.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.organization_memberships AS om
        JOIN public.profiles AS p ON p.id = om.user_id
        JOIN public.church_organization_branches AS b
          ON b.organization_id = om.organization_id
        WHERE om.membership_source = 'legacy_profile_link'
          AND b.church_id = p.church_id
          AND om.membership_status IS DISTINCT FROM COALESCE(p.status, 'pending')
    ) THEN
        RAISE EXCEPTION 'M2.3 acceptance failed: a migration-backfilled organization membership does not preserve the legacy profile status.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.branch_role_assignments
        WHERE assignment_source = 'legacy_profile_role'
          AND grant_reason NOT LIKE 'M2.3 compatibility backfill from profiles.role%'
    ) THEN
        RAISE EXCEPTION 'M2.3 acceptance failed: a migration-backfilled branch role is missing its provenance reason.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.organization_role_assignments
        WHERE assignment_source = 'legacy_applicant_owner'
          AND role_code = 'owner'
          AND grant_reason NOT LIKE 'Initial owner mapped from churches.applicant_user_id%'
    ) THEN
        RAISE EXCEPTION 'M2.3 acceptance failed: a migration-backfilled owner assignment is missing its provenance reason.';
    END IF;

    -- Initial Organization Owners must come only from approved churches
    -- and the same-branch active, unblocked Church Admin applicant.
    IF EXISTS (
        SELECT 1
        FROM public.organization_role_assignments AS ora
        JOIN public.churches AS c
          ON c.applicant_user_id = ora.user_id
        JOIN public.church_organization_branches AS b
          ON b.organization_id = ora.organization_id
         AND b.church_id = c.id
        JOIN public.profiles AS p
          ON p.id = ora.user_id
        WHERE ora.role_code = 'owner'
          AND ora.assignment_status = 'active'
          AND (
              c.status IS DISTINCT FROM 'approved'
              OR p.church_id IS DISTINCT FROM c.id
              OR p.role IS DISTINCT FROM 'church_admin'
              OR p.status IS DISTINCT FROM 'active'
              OR COALESCE(p.is_blocked, false) IS TRUE
          )
    ) THEN
        RAISE EXCEPTION 'M2.3 acceptance failed: an active Organization Owner does not meet the initial approved-applicant gate.';
    END IF;

    -- Role assignment and branch authorization are separate. The role may
    -- remain assigned while a church is pending; the authorization helpers
    -- added in M2.4 must also require an approved branch and entitlement.
    IF EXISTS (
        SELECT 1
        FROM public.branch_role_assignments AS bra
        JOIN public.churches AS c ON c.id = bra.church_id
        JOIN public.profiles AS p ON p.id = bra.user_id
        WHERE bra.assignment_status = 'active'
          AND (
              p.status IS DISTINCT FROM 'active'
              OR COALESCE(p.is_blocked, false) IS TRUE
          )
    ) THEN
        RAISE EXCEPTION 'M2.3 acceptance failed: an active branch role is attached to an inactive or blocked profile.';
    END IF;

    -- Branch-role assignments must stay inside the branch-role catalogue.
    IF EXISTS (
        SELECT 1
        FROM public.branch_role_assignments
        WHERE role_code NOT IN ('branch_admin', 'pastor', 'deacon', 'group_leader', 'event_manager')
    ) THEN
        RAISE EXCEPTION 'M2.3 acceptance failed: a non-branch role was copied into branch_role_assignments.';
    END IF;
END;
$m2_organization_branch_acceptance$;
