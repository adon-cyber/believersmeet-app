-- M2.4-A acceptance checks. Read-only; run after M2.3 and M2.4-A
-- on an isolated Staging/Preview database. Never run against Production.

DO $m24a_acceptance$
DECLARE
    v_config text[];
    v_snapshot_trigger text;
BEGIN
    IF to_regclass('public.church_organizations') IS NULL
       OR to_regclass('public.church_organization_branches') IS NULL
       OR to_regclass('public.organization_memberships') IS NULL
       OR to_regclass('public.branch_memberships') IS NULL
       OR to_regclass('public.organization_role_assignments') IS NULL
       OR to_regclass('public.organization_billing_accounts') IS NULL THEN
        RAISE EXCEPTION 'M2.4-A acceptance failed: M2.3 organization/branch foundation is missing.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'church_organizations'
          AND column_name = 'status_control'
    ) THEN
        RAISE EXCEPTION 'M2.4-A acceptance failed: organization status-control column is missing.';
    END IF;

    -- Existing churches and new church inserts must always have one mapped
    -- primary branch and one initial billing account per organization.
    IF EXISTS (
        SELECT 1
        FROM public.churches AS c
        LEFT JOIN public.church_organization_branches AS b
          ON b.church_id = c.id
        WHERE b.church_id IS NULL
    ) THEN
        RAISE EXCEPTION 'M2.4-A acceptance failed: a church has no organization branch mapping.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.church_organizations AS o
        LEFT JOIN public.organization_billing_accounts AS ba
          ON ba.organization_id = o.id
         AND ba.bill_to_church_id = o.primary_church_id
        WHERE ba.organization_id IS NULL
    ) THEN
        RAISE EXCEPTION 'M2.4-A acceptance failed: an organization lacks its primary-branch billing account.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.church_subscriptions AS s
        LEFT JOIN public.church_organization_branches AS b
          ON b.organization_id = s.organization_id
         AND b.church_id = s.church_id
        WHERE s.organization_id IS NULL OR b.church_id IS NULL
    ) THEN
        RAISE EXCEPTION 'M2.4-A acceptance failed: a subscription is unmapped or has a cross-organization bill-to branch.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.church_organizations AS o
        WHERE o.status_control NOT IN ('branch_derived', 'administrator')
    ) THEN
        RAISE EXCEPTION 'M2.4-A acceptance failed: an organization has an invalid lifecycle control mode.';
    END IF;

    -- The derived state must reflect all branches, not the latest updated
    -- branch alone. Administrator-controlled organization states are exempt.
    IF EXISTS (
        SELECT 1
        FROM public.church_organizations AS o
        CROSS JOIN LATERAL (
            SELECT CASE
                WHEN pg_catalog.bool_or(b.branch_status = 'approved') THEN 'active'
                WHEN pg_catalog.bool_and(b.branch_status IN ('rejected', 'closed')) THEN 'closed'
                WHEN pg_catalog.bool_or(b.branch_status = 'suspended') THEN 'suspended'
                ELSE 'pending'
            END AS expected_status
            FROM public.church_organization_branches AS b
            WHERE b.organization_id = o.id
        ) AS derived
        WHERE o.status_control = 'branch_derived'
          AND o.status IS DISTINCT FROM derived.expected_status
    ) THEN
        RAISE EXCEPTION 'M2.4-A acceptance failed: a branch-derived organization status is inconsistent with its branch lifecycle.';
    END IF;

    -- Approved applicant-owner assignments are only valid for the same-branch
    -- active, unblocked Church Admin applicant, and the two membership rows
    -- must exist before the owner grant is written.
    IF EXISTS (
        SELECT 1
        FROM public.churches AS c
        JOIN public.church_organization_branches AS b
          ON b.church_id = c.id
        JOIN public.profiles AS p
          ON p.id = c.applicant_user_id
         AND p.church_id = c.id
         AND p.role = 'church_admin'
         AND p.status = 'active'
         AND COALESCE(p.is_blocked, false) IS FALSE
        JOIN public.church_organizations AS o
          ON o.id = b.organization_id
        WHERE c.status = 'approved'
          AND o.primary_church_id = c.id
          AND NOT EXISTS (
              SELECT 1
              FROM public.organization_role_assignments AS ora
              WHERE ora.organization_id = b.organization_id
                AND ora.user_id = p.id
                AND ora.role_code = 'owner'
                AND ora.assignment_status = 'active'
                AND ora.revoked_at IS NULL
          )
    ) THEN
        RAISE EXCEPTION 'M2.4-A acceptance failed: an eligible approved applicant has no active Organization Owner assignment.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.organization_role_assignments AS ora
        WHERE ora.assignment_source = 'legacy_applicant_owner'
          AND ora.assignment_status = 'active'
          AND (
              NOT EXISTS (
                  SELECT 1
                  FROM public.organization_memberships AS om
                  WHERE om.organization_id = ora.organization_id
                    AND om.user_id = ora.user_id
              )
              OR NOT EXISTS (
                  SELECT 1
                  FROM public.branch_memberships AS bm
                  JOIN public.church_organization_branches AS b
                    ON b.organization_id = bm.organization_id
                   AND b.church_id = bm.church_id
                  WHERE bm.organization_id = ora.organization_id
                    AND bm.user_id = ora.user_id
              )
          )
    ) THEN
        RAISE EXCEPTION 'M2.4-A acceptance failed: an active applicant-owner assignment lacks organization or branch membership.';
    END IF;

    -- Verify trigger coverage and ordering. The subscription mapper must sort
    -- before the pre-existing pricing-version snapshot trigger.
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_trigger AS t
        JOIN pg_catalog.pg_class AS c ON c.oid = t.tgrelid
        JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relname = 'churches'
          AND t.tgname = 'm2_organization_branch_provision_after_insert'
          AND NOT t.tgisinternal
    ) THEN
        RAISE EXCEPTION 'M2.4-A acceptance failed: church insert provisioning trigger is missing.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_trigger AS t
        JOIN pg_catalog.pg_class AS c ON c.oid = t.tgrelid
        JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relname = 'churches'
          AND t.tgname = 'm2_organization_branch_lifecycle_after_status'
          AND NOT t.tgisinternal
    ) THEN
        RAISE EXCEPTION 'M2.4-A acceptance failed: church status lifecycle trigger is missing.';
    END IF;

    SELECT t.tgname
      INTO v_snapshot_trigger
      FROM pg_catalog.pg_trigger AS t
      JOIN pg_catalog.pg_class AS c ON c.oid = t.tgrelid
      JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public'
       AND c.relname = 'church_subscriptions'
       AND t.tgname = 'trg_snapshot_church_subscription_pricing_version'
       AND NOT t.tgisinternal;

    IF v_snapshot_trigger IS NULL OR NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_trigger AS t
        JOIN pg_catalog.pg_class AS c ON c.oid = t.tgrelid
        JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relname = 'church_subscriptions'
          AND t.tgname = 'm2_organization_subscription_mapping_before_write'
          AND t.tgname < v_snapshot_trigger
          AND NOT t.tgisinternal
    ) THEN
        RAISE EXCEPTION 'M2.4-A acceptance failed: subscription organization mapping trigger is missing or ordered after the pricing snapshot trigger.';
    END IF;

    -- All trigger functions must be private SECURITY DEFINER functions with an
    -- empty search_path and no direct client EXECUTE grant.
    FOR v_config IN
        SELECT p.proconfig
        FROM pg_catalog.pg_proc AS p
        JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
        WHERE n.nspname = 'private'
          AND p.proname IN (
              'm2_refresh_organization_lifecycle',
              'm2_provision_church_organization_branch',
              'm2_sync_church_branch_lifecycle',
              'm2_map_church_subscription_organization'
          )
    LOOP
        IF v_config IS NULL OR NOT ('search_path=""' = ANY (v_config)) THEN
            RAISE EXCEPTION 'M2.4-A acceptance failed: a private M2.4-A function does not pin an empty search_path.';
        END IF;
    END LOOP;

    IF (
        SELECT count(*)
        FROM pg_catalog.pg_proc AS p
        JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
        WHERE n.nspname = 'private'
          AND p.proname IN (
              'm2_refresh_organization_lifecycle',
              'm2_provision_church_organization_branch',
              'm2_sync_church_branch_lifecycle',
              'm2_map_church_subscription_organization'
          )
          AND p.prosecdef IS TRUE
    ) <> 4 THEN
        RAISE EXCEPTION 'M2.4-A acceptance failed: one or more private trigger functions are not SECURITY DEFINER.';
    END IF;

    IF has_function_privilege('anon', 'private.m2_refresh_organization_lifecycle(uuid)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'private.m2_refresh_organization_lifecycle(uuid)', 'EXECUTE')
       OR has_function_privilege('anon', 'private.m2_provision_church_organization_branch()', 'EXECUTE')
       OR has_function_privilege('authenticated', 'private.m2_provision_church_organization_branch()', 'EXECUTE')
       OR has_function_privilege('anon', 'private.m2_sync_church_branch_lifecycle()', 'EXECUTE')
       OR has_function_privilege('authenticated', 'private.m2_sync_church_branch_lifecycle()', 'EXECUTE')
       OR has_function_privilege('anon', 'private.m2_map_church_subscription_organization()', 'EXECUTE')
       OR has_function_privilege('authenticated', 'private.m2_map_church_subscription_organization()', 'EXECUTE') THEN
        RAISE EXCEPTION 'M2.4-A acceptance failed: a private trigger function is executable directly by a client role.';
    END IF;
END;
$m24a_acceptance$;