\set ON_ERROR_STOP on

-- Rollback-only maker/checker setup approval runtime fixture.
-- Requires the platform finance foundation, typed settings, setup review and
-- maker/checker migrations on a disposable PostgreSQL 17 database.

BEGIN;

DO $setup_approval_runtime$
DECLARE
    v_maker uuid := '22222222-2222-4222-8222-222222222222';
    v_checker uuid := '33333333-3333-4333-8333-333333333333';
    v_non_admin uuid := '44444444-4444-4444-8444-444444444444';
    v_submit jsonb;
    v_approval jsonb;
    v_review jsonb;
    v_request_id uuid;
    v_second_request_id uuid;
    v_audit_actor uuid;
    v_audit_reason text;
    v_audit_count_before bigint;
    v_audit_count_after bigint;
    v_message text;
    v_status text;
    v_posting_enabled boolean;
    v_request_status text;
BEGIN
    -- RPC grants and direct-table denial.
    IF NOT has_function_privilege(
        'authenticated',
        'public.platform_finance_approve_setup(uuid,text)',
        'EXECUTE'
    ) OR NOT has_function_privilege(
        'authenticated',
        'public.platform_finance_reject_setup(uuid,text)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'authenticated must be able to call both typed setup decision RPCs.';
    END IF;

    IF has_function_privilege('anon','public.platform_finance_approve_setup(uuid,text)','EXECUTE')
       OR has_function_privilege('service_role','public.platform_finance_approve_setup(uuid,text)','EXECUTE')
       OR has_function_privilege('anon','public.platform_finance_reject_setup(uuid,text)','EXECUTE')
       OR has_function_privilege('service_role','public.platform_finance_reject_setup(uuid,text)','EXECUTE') THEN
        RAISE EXCEPTION 'anon and service_role must not receive the user-context setup decision RPCs.';
    END IF;

    IF has_table_privilege('authenticated','private.platform_finance_setup_approvals','SELECT')
       OR has_table_privilege('authenticated','private.platform_finance_setup_approvals','INSERT')
       OR has_table_privilege('authenticated','private.platform_finance_setup_approvals','UPDATE')
       OR has_table_privilege('authenticated','private.platform_finance_setup_approvals','DELETE') THEN
        RAISE EXCEPTION 'Authenticated clients must have no direct setup approval table privileges.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM pg_catalog.pg_class c
          JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = 'private'
           AND c.relname = 'platform_finance_setup_approvals'
           AND c.relrowsecurity IS TRUE
           AND c.relforcerowsecurity IS TRUE
    ) THEN
        RAISE EXCEPTION 'Setup approval history must have RLS enabled and forced.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM pg_catalog.pg_proc p
          JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public'
           AND p.proname IN (
               'platform_finance_update_setup',
               'platform_finance_approve_setup',
               'platform_finance_reject_setup',
               'platform_finance_get_setup_review'
           )
           AND p.prosecdef IS TRUE
           AND p.proconfig @> ARRAY['search_path=""']::text[]
           AND p.proowner = 'postgres'::regrole
         GROUP BY n.nspname
        HAVING pg_catalog.count(*) = 4
    ) THEN
        RAISE EXCEPTION 'All setup submit, decision and review RPCs must be postgres-owned SECURITY DEFINER functions with an empty search_path.';
    END IF;

    -- A signed-in non-admin cannot make a decision.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_non_admin::text, true);
    PERFORM pg_catalog.set_config('app.test_super_admin', 'false', true);
    SET LOCAL ROLE authenticated;
    BEGIN
        PERFORM public.platform_finance_approve_setup(
            'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
            'Non-admin approval denial fixture.'
        );
        RAISE EXCEPTION 'Expected non-Super-Admin setup approval rejection.';
    EXCEPTION WHEN insufficient_privilege THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%Super Admin access is required%' THEN RAISE; END IF;
    END;
    RESET ROLE;

    -- Maker submits. A forged actor GUC must be replaced with auth.uid().
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_maker::text, true);
    PERFORM pg_catalog.set_config('app.test_super_admin', 'true', true);
    PERFORM pg_catalog.set_config('app.platform_finance_actor_user_id', 'ffffffff-ffff-4fff-8fff-ffffffffffff', true);
    PERFORM pg_catalog.set_config('app.platform_finance_reason', 'forged reason', true);

    SET LOCAL ROLE authenticated;
    SELECT public.platform_finance_update_setup(
        'BelieversMeet Runtime Entity',
        'Africa/Kampala',
        1,
        3,
        'Initial platform setup submitted for independent approval.'
    ) INTO v_submit;
    RESET ROLE;

    v_request_id := (v_submit ->> 'setup_approval_id')::uuid;
    IF v_request_id IS NULL
       OR v_submit ->> 'approval_status' <> 'pending'
       OR v_submit ->> 'setup_status' <> 'configuration_review'
       OR (v_submit ->> 'posting_enabled')::boolean IS NOT FALSE
       OR (v_submit ->> 'change_applied')::boolean IS NOT TRUE THEN
        RAISE EXCEPTION 'Setup submission did not create a pending approval snapshot: %.', v_submit;
    END IF;

    SELECT r.status INTO v_request_status
      FROM private.platform_finance_setup_approvals r
     WHERE r.setup_approval_id = v_request_id;
    IF v_request_status <> 'pending' THEN
        RAISE EXCEPTION 'A submitted configuration must be recorded as pending.';
    END IF;

    SELECT a.actor_user_id, a.reason
      INTO v_audit_actor, v_audit_reason
      FROM private.platform_finance_audit_log a
     WHERE a.entity_type = 'platform_finance_setup_approvals'
       AND a.entity_id = v_request_id::text
       AND a.action = 'INSERT'
     ORDER BY a.audit_id DESC LIMIT 1;
    IF v_audit_actor IS DISTINCT FROM v_maker
       OR v_audit_reason IS DISTINCT FROM 'Initial platform setup submitted for independent approval.' THEN
        RAISE EXCEPTION 'Submission audit actor/reason must come from the authenticated maker and typed reason.';
    END IF;

    -- Idempotent retry returns the same request and does not create audit noise.
    SELECT pg_catalog.count(*) INTO v_audit_count_before
      FROM private.platform_finance_audit_log
     WHERE entity_type IN ('platform_finance_settings','platform_finance_setup_approvals');
    SET LOCAL ROLE authenticated;
    SELECT public.platform_finance_update_setup(
        'BelieversMeet Runtime Entity',
        'Africa/Kampala',
        1,
        3,
        'This retry must not replace the original pending maker.'
    ) INTO v_submit;
    RESET ROLE;
    SELECT pg_catalog.count(*) INTO v_audit_count_after
      FROM private.platform_finance_audit_log
     WHERE entity_type IN ('platform_finance_settings','platform_finance_setup_approvals');
    IF (v_submit ->> 'change_applied')::boolean IS NOT FALSE
       OR (v_submit ->> 'setup_approval_id')::uuid IS DISTINCT FROM v_request_id
       OR v_audit_count_after <> v_audit_count_before THEN
        RAISE EXCEPTION 'Identical pending submission retry must be idempotent and preserve its original maker.';
    END IF;

    -- The maker cannot approve or reject their own request.
    SET LOCAL ROLE authenticated;
    BEGIN
        PERFORM public.platform_finance_approve_setup(v_request_id, 'Self-approval is forbidden.');
        RAISE EXCEPTION 'Expected setup self-approval rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%cannot approve their own submission%' THEN RAISE; END IF;
    END;
    BEGIN
        PERFORM public.platform_finance_reject_setup(v_request_id, 'Self-rejection is forbidden.');
        RAISE EXCEPTION 'Expected setup self-rejection rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%cannot return their own submission%' THEN RAISE; END IF;
    END;
    RESET ROLE;

    -- A checker must decide another maker's request instead of overwriting it.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_checker::text, true);
    SET LOCAL ROLE authenticated;
    BEGIN
        PERFORM public.platform_finance_update_setup(
            'Replacement Entity',
            'Africa/Nairobi',
            2,
            4,
            'A checker must not replace another maker pending request.'
        );
        RAISE EXCEPTION 'Expected checker overwrite rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%must be approved or returned before a new configuration can be submitted%' THEN RAISE; END IF;
    END;
    RESET ROLE;

    SELECT r.status, r.submitted_by
      INTO v_request_status, v_audit_actor
      FROM private.platform_finance_setup_approvals r
     WHERE r.setup_approval_id = v_request_id;
    IF v_request_status <> 'pending' OR v_audit_actor IS DISTINCT FROM v_maker
       OR NOT EXISTS (
            SELECT 1 FROM private.platform_finance_settings s
             WHERE s.singleton_id = 1
               AND s.legal_entity_name = 'BelieversMeet Runtime Entity'
               AND s.timezone_name = 'Africa/Kampala'
               AND s.fiscal_year_start_month = 1
               AND s.fx_rate_max_age_days = 3
               AND s.setup_status = 'configuration_review'
               AND s.posting_enabled IS FALSE
       ) THEN
        RAISE EXCEPTION 'A checker overwrite attempt must leave the maker submission and current setup unchanged.';
    END IF;

    -- An independent Super Admin sees a pending review but no maker UUID.
    -- An independent Super Admin sees a pending review but no maker UUID.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_checker::text, true);
    SET LOCAL ROLE authenticated;
    SELECT public.platform_finance_get_setup_review() INTO v_review;
    RESET ROLE;
    IF v_review -> 'setup_approval' ->> 'status' <> 'pending'
       OR (v_review -> 'setup_approval' ->> 'approval_action_available')::boolean IS NOT TRUE
       OR (v_review -> 'setup_approval' ->> 'rejection_action_available')::boolean IS NOT TRUE
       OR (v_review -> 'setup_approval' ->> 'submitted_by_is_viewer')::boolean IS NOT FALSE
       OR v_review -> 'setup_approval' ? 'submitted_by'
       OR v_review -> 'approval_controls' ->> 'posting_activation_available' <> 'false' THEN
        RAISE EXCEPTION 'Independent reviewer received an unsafe or incomplete setup approval snapshot: %.', v_review;
    END IF;

    -- Checker approves; setup becomes ready but posting stays disabled.
    SET LOCAL ROLE authenticated;
    SELECT public.platform_finance_approve_setup(
        v_request_id,
        'Independent review confirms legal entity, Uganda timezone, fiscal year and UGX configuration.'
    ) INTO v_approval;
    RESET ROLE;
    IF v_approval ->> 'approval_status' <> 'approved'
       OR v_approval ->> 'setup_status' <> 'ready'
       OR (v_approval ->> 'posting_enabled')::boolean IS NOT FALSE
       OR (v_approval ->> 'decision_applied')::boolean IS NOT TRUE THEN
        RAISE EXCEPTION 'Independent approval must set configuration ready without enabling posting: %.', v_approval;
    END IF;

    SELECT r.status INTO v_request_status
      FROM private.platform_finance_setup_approvals r
     WHERE r.setup_approval_id = v_request_id;
    SELECT s.setup_status, s.posting_enabled
      INTO v_status, v_posting_enabled
      FROM private.platform_finance_settings s WHERE s.singleton_id = 1;
    IF v_request_status <> 'approved' OR v_status <> 'ready' OR v_posting_enabled IS TRUE THEN
        RAISE EXCEPTION 'Approved setup lifecycle or posting boundary is incorrect.';
    END IF;

    SELECT a.actor_user_id, a.reason
      INTO v_audit_actor, v_audit_reason
      FROM private.platform_finance_audit_log a
     WHERE a.entity_type = 'platform_finance_setup_approvals'
       AND a.entity_id = v_request_id::text
       AND a.action = 'UPDATE'
     ORDER BY a.audit_id DESC LIMIT 1;
    IF v_audit_actor IS DISTINCT FROM v_checker
       OR v_audit_reason IS DISTINCT FROM 'Independent review confirms legal entity, Uganda timezone, fiscal year and UGX configuration.' THEN
        RAISE EXCEPTION 'Approval audit must record the independent checker and approval reason.';
    END IF;

    -- Approved decision metadata and snapshot cannot be rewritten or deleted.
    BEGIN
        UPDATE private.platform_finance_setup_approvals
           SET legal_entity_name = 'Tampered Entity'
         WHERE setup_approval_id = v_request_id;
        RAISE EXCEPTION 'Expected immutable approval snapshot rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%snapshot is immutable%' THEN RAISE; END IF;
    END;
    BEGIN
        DELETE FROM private.platform_finance_setup_approvals
         WHERE setup_approval_id = v_request_id;
        RAISE EXCEPTION 'Expected immutable approval history deletion rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%cannot be deleted%' THEN RAISE; END IF;
    END;

    -- A new edit invalidates the earlier approved state and creates a new request.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_maker::text, true);
    SET LOCAL ROLE authenticated;
    SELECT public.platform_finance_update_setup(
        'BelieversMeet Runtime Entity',
        'Africa/Nairobi',
        1,
        3,
        'Timezone corrected and resubmitted for independent approval.'
    ) INTO v_submit;
    RESET ROLE;
    v_second_request_id := (v_submit ->> 'setup_approval_id')::uuid;
    IF v_second_request_id IS NULL OR v_second_request_id = v_request_id
       OR v_submit ->> 'approval_status' <> 'pending'
       OR v_submit ->> 'setup_status' <> 'configuration_review'
       OR (v_submit ->> 'posting_enabled')::boolean IS NOT FALSE THEN
        RAISE EXCEPTION 'Updated configuration must create a new pending approval revision.';
    END IF;

    -- Checker may return the request with a reason; this does not approve or post.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_checker::text, true);
    SET LOCAL ROLE authenticated;
    SELECT public.platform_finance_reject_setup(
        v_second_request_id,
        'Please attach confirmation of the legal entity name before approval.'
    ) INTO v_approval;
    RESET ROLE;
    IF v_approval ->> 'approval_status' <> 'rejected'
       OR v_approval ->> 'setup_status' <> 'configuration_review'
       OR (v_approval ->> 'posting_enabled')::boolean IS NOT FALSE THEN
        RAISE EXCEPTION 'Rejection must leave setup in review and posting disabled.';
    END IF;

    SELECT r.status, r.rejected_by, r.rejection_reason
      INTO v_request_status, v_audit_actor, v_audit_reason
      FROM private.platform_finance_setup_approvals r
     WHERE r.setup_approval_id = v_second_request_id;
    IF v_request_status <> 'rejected'
       OR v_audit_actor IS DISTINCT FROM v_checker
       OR v_audit_reason IS DISTINCT FROM 'Please attach confirmation of the legal entity name before approval.' THEN
        RAISE EXCEPTION 'Rejection must preserve the checker and decision reason.';
    END IF;

    -- The maker may resubmit after a rejection; that becomes a new immutable revision.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_maker::text, true);
    SET LOCAL ROLE authenticated;
    SELECT public.platform_finance_update_setup(
        'BelieversMeet Runtime Entity',
        'Africa/Nairobi',
        1,
        3,
        'Resubmitting the corrected configuration after addressing review feedback.'
    ) INTO v_submit;
    RESET ROLE;
    IF (v_submit ->> 'setup_approval_id')::uuid = v_second_request_id
       OR v_submit ->> 'approval_status' <> 'pending' THEN
        RAISE EXCEPTION 'A rejected setup submission must be resubmittable as a new pending revision.';
    END IF;

    -- Non-admin decision remains blocked, even for a pending request id.
    v_request_id := (v_submit ->> 'setup_approval_id')::uuid;
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_non_admin::text, true);
    PERFORM pg_catalog.set_config('app.test_super_admin', 'false', true);
    SET LOCAL ROLE authenticated;
    BEGIN
        PERFORM public.platform_finance_approve_setup(v_request_id, 'Non-admin decision attempt.');
        RAISE EXCEPTION 'Expected non-admin decision rejection.';
    EXCEPTION WHEN insufficient_privilege THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%Super Admin access is required%' THEN RAISE; END IF;
    END;
    RESET ROLE;

    -- Missing auth.uid() is rejected inside PostgreSQL.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', true);
    PERFORM pg_catalog.set_config('app.test_super_admin', 'true', true);
    SET LOCAL ROLE authenticated;
    BEGIN
        PERFORM public.platform_finance_reject_setup(v_request_id, 'Missing actor decision fixture.');
        RAISE EXCEPTION 'Expected missing-actor decision rejection.';
    EXCEPTION WHEN invalid_authorization_specification THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%signed-in session is required%' THEN RAISE; END IF;
    END;
    RESET ROLE;

    -- The review surface shows the latest rejection/resubmission state and never posting controls.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_checker::text, true);
    SET LOCAL ROLE authenticated;
    SELECT public.platform_finance_get_setup_review() INTO v_review;
    RESET ROLE;
    IF v_review -> 'setup_approval' ->> 'status' <> 'pending'
       OR (v_review -> 'setup_approval' ->> 'approval_action_available')::boolean IS NOT TRUE
       OR (v_review -> 'approval_controls' ->> 'posting_activation_available')::boolean IS NOT FALSE THEN
        RAISE EXCEPTION 'Latest setup approval review does not expose the pending revision safely.';
    END IF;
END;
$setup_approval_runtime$;

ROLLBACK;

\echo 'Platform finance maker/checker setup approval PostgreSQL 17 runtime fixture passed; all synthetic changes rolled back.'
