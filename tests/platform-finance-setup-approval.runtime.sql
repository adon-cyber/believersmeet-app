\set ON_ERROR_STOP on

-- Rollback-only single-Super-Admin setup confirmation runtime fixture.
-- This runs only against the disposable PostgreSQL 17 database created by CI.

BEGIN;

DO $single_admin_setup_runtime$
DECLARE
    v_super_admin uuid := '22222222-2222-4222-8222-222222222222';
    v_other_identity uuid := '33333333-3333-4333-8333-333333333333';
    v_non_admin uuid := '44444444-4444-4444-8444-444444444444';
    v_submit jsonb;
    v_decision jsonb;
    v_review jsonb;
    v_request_id uuid;
    v_next_request_id uuid;
    v_audit_actor uuid;
    v_audit_reason text;
    v_audit_count_before bigint;
    v_audit_count_after bigint;
    v_message text;
    v_status text;
    v_posting_enabled boolean;
    v_request_status text;
    v_submitted_by uuid;
    v_decision_actor uuid;
BEGIN
    IF NOT has_function_privilege('authenticated','public.platform_finance_approve_setup(uuid,text)','EXECUTE')
       OR NOT has_function_privilege('authenticated','public.platform_finance_reject_setup(uuid,text)','EXECUTE') THEN
        RAISE EXCEPTION 'authenticated must be able to call the typed confirm/cancel RPCs.';
    END IF;

    IF has_function_privilege('anon','public.platform_finance_approve_setup(uuid,text)','EXECUTE')
       OR has_function_privilege('service_role','public.platform_finance_approve_setup(uuid,text)','EXECUTE')
       OR has_function_privilege('anon','public.platform_finance_reject_setup(uuid,text)','EXECUTE')
       OR has_function_privilege('service_role','public.platform_finance_reject_setup(uuid,text)','EXECUTE') THEN
        RAISE EXCEPTION 'anon and service_role must not receive the user-context setup confirmation RPCs.';
    END IF;

    IF has_table_privilege('authenticated','private.platform_finance_setup_approvals','SELECT')
       OR has_table_privilege('authenticated','private.platform_finance_setup_approvals','INSERT')
       OR has_table_privilege('authenticated','private.platform_finance_setup_approvals','UPDATE')
       OR has_table_privilege('authenticated','private.platform_finance_setup_approvals','DELETE') THEN
        RAISE EXCEPTION 'Authenticated clients must have no direct setup confirmation table privileges.';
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
        RAISE EXCEPTION 'Setup confirmation history must have RLS enabled and forced.';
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
        RAISE EXCEPTION 'Setup save, confirm, cancel and review RPCs must be postgres-owned SECURITY DEFINER functions with an empty search_path.';
    END IF;

    -- A signed-in non-admin cannot confirm platform setup.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_non_admin::text, true);
    PERFORM pg_catalog.set_config('app.test_super_admin', 'false', true);
    SET LOCAL ROLE authenticated;
    BEGIN
        PERFORM public.platform_finance_approve_setup(
            'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
            'Non-admin confirmation denial fixture.'
        );
        RAISE EXCEPTION 'Expected non-Super-Admin confirmation rejection.';
    EXCEPTION WHEN insufficient_privilege THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%Super Admin access is required%' THEN RAISE; END IF;
    END;
    RESET ROLE;

    -- The sole Super Admin saves the configuration. A forged actor GUC is replaced.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_super_admin::text, true);
    PERFORM pg_catalog.set_config('app.test_super_admin', 'true', true);
    PERFORM pg_catalog.set_config('app.platform_finance_actor_user_id', 'ffffffff-ffff-4fff-8fff-ffffffffffff', true);
    PERFORM pg_catalog.set_config('app.platform_finance_reason', 'forged reason', true);

    SET LOCAL ROLE authenticated;
    SELECT public.platform_finance_update_setup(
        'BelieversMeet Runtime Entity',
        'Africa/Kampala',
        1,
        3,
        'Create the initial BelieversMeet platform finance configuration.'
    ) INTO v_submit;
    RESET ROLE;

    v_request_id := (v_submit ->> 'setup_approval_id')::uuid;
    IF v_request_id IS NULL
       OR v_submit ->> 'approval_status' <> 'pending'
       OR v_submit ->> 'setup_status' <> 'configuration_review'
       OR (v_submit ->> 'posting_enabled')::boolean IS NOT FALSE
       OR (v_submit ->> 'change_applied')::boolean IS NOT TRUE THEN
        RAISE EXCEPTION 'Setup save did not create a pending confirmation snapshot: %.', v_submit;
    END IF;

    SELECT r.status, r.submitted_by
      INTO v_request_status, v_submitted_by
      FROM private.platform_finance_setup_approvals r
     WHERE r.setup_approval_id = v_request_id;
    IF v_request_status <> 'pending' OR v_submitted_by IS DISTINCT FROM v_super_admin THEN
        RAISE EXCEPTION 'Pending setup snapshot must be attributed to the authenticated sole Super Admin.';
    END IF;

    SELECT a.actor_user_id, a.reason
      INTO v_audit_actor, v_audit_reason
      FROM private.platform_finance_audit_log a
     WHERE a.entity_type = 'platform_finance_setup_approvals'
       AND a.entity_id = v_request_id::text
       AND a.action = 'INSERT'
     ORDER BY a.audit_id DESC LIMIT 1;
    IF v_audit_actor IS DISTINCT FROM v_super_admin
       OR v_audit_reason IS DISTINCT FROM 'Create the initial BelieversMeet platform finance configuration.' THEN
        RAISE EXCEPTION 'Setup-save audit must use auth.uid() and the submitted reason.';
    END IF;

    -- An identical retry returns the same snapshot without adding audit noise.
    SELECT pg_catalog.count(*) INTO v_audit_count_before
      FROM private.platform_finance_audit_log
     WHERE entity_type IN ('platform_finance_settings','platform_finance_setup_approvals');
    SET LOCAL ROLE authenticated;
    SELECT public.platform_finance_update_setup(
        'BelieversMeet Runtime Entity',
        'Africa/Kampala',
        1,
        3,
        'Retry reason must not replace the original snapshot.'
    ) INTO v_submit;
    RESET ROLE;
    SELECT pg_catalog.count(*) INTO v_audit_count_after
      FROM private.platform_finance_audit_log
     WHERE entity_type IN ('platform_finance_settings','platform_finance_setup_approvals');
    IF (v_submit ->> 'change_applied')::boolean IS NOT FALSE
       OR (v_submit ->> 'setup_approval_id')::uuid IS DISTINCT FROM v_request_id
       OR v_audit_count_after <> v_audit_count_before THEN
        RAISE EXCEPTION 'An identical pending setup retry must be idempotent.';
    END IF;

    -- Even another identity marked as Super Admin cannot confirm, cancel or replace
    -- a pending snapshot owned by the designated Super Admin account.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_other_identity::text, true);
    PERFORM pg_catalog.set_config('app.test_super_admin', 'true', true);
    SET LOCAL ROLE authenticated;
    BEGIN
        PERFORM public.platform_finance_approve_setup(v_request_id, 'A different identity must not confirm.');
        RAISE EXCEPTION 'Expected different-identity confirmation rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%Only the original submitting Super Admin may confirm%' THEN RAISE; END IF;
    END;
    BEGIN
        PERFORM public.platform_finance_reject_setup(v_request_id, 'A different identity must not cancel.');
        RAISE EXCEPTION 'Expected different-identity cancellation rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%Only the original submitting Super Admin may cancel%' THEN RAISE; END IF;
    END;
    BEGIN
        PERFORM public.platform_finance_update_setup(
            'Replacement Platform Entity',
            'Africa/Nairobi',
            2,
            4,
            'A different identity must not replace the sole Super Admin setup.'
        );
        RAISE EXCEPTION 'Expected different-identity replacement rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%belongs to a different Super Admin identity%' THEN RAISE; END IF;
    END;
    SELECT public.platform_finance_get_setup_review() INTO v_review;
    RESET ROLE;

    IF v_review -> 'setup_approval' ->> 'status' <> 'pending'
       OR (v_review -> 'setup_approval' ->> 'approval_action_available')::boolean IS NOT FALSE
       OR (v_review -> 'setup_approval' ->> 'rejection_action_available')::boolean IS NOT FALSE
       OR (v_review -> 'setup_approval' ->> 'submitted_by_is_viewer')::boolean IS NOT FALSE
       OR v_review -> 'setup_approval' ? 'submitted_by' THEN
        RAISE EXCEPTION 'A different identity must see the pending snapshot without confirmation controls or raw submitter identity: %.', v_review;
    END IF;

    -- The same submitting Super Admin can review and explicitly confirm the snapshot.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_super_admin::text, true);
    SET LOCAL ROLE authenticated;
    SELECT public.platform_finance_get_setup_review() INTO v_review;
    IF v_review -> 'setup_approval' ->> 'status' <> 'pending'
       OR (v_review -> 'setup_approval' ->> 'approval_action_available')::boolean IS NOT TRUE
       OR (v_review -> 'setup_approval' ->> 'rejection_action_available')::boolean IS NOT TRUE
       OR (v_review -> 'setup_approval' ->> 'submitted_by_is_viewer')::boolean IS NOT TRUE
       OR v_review -> 'approval_controls' ->> 'posting_activation_available' <> 'false' THEN
        RAISE EXCEPTION 'The original Super Admin should see their own reasoned confirmation controls: %.', v_review;
    END IF;

    SELECT public.platform_finance_approve_setup(
        v_request_id,
        'I rechecked the legal entity, Uganda timezone, fiscal year and UGX configuration.'
    ) INTO v_decision;
    RESET ROLE;
    IF v_decision ->> 'approval_status' <> 'approved'
       OR v_decision ->> 'setup_status' <> 'ready'
       OR (v_decision ->> 'posting_enabled')::boolean IS NOT FALSE
       OR (v_decision ->> 'decision_applied')::boolean IS NOT TRUE THEN
        RAISE EXCEPTION 'Same-admin confirmation must set setup ready without enabling posting: %.', v_decision;
    END IF;

    SELECT r.status, r.submitted_by, r.approved_by
      INTO v_request_status, v_submitted_by, v_decision_actor
      FROM private.platform_finance_setup_approvals r
     WHERE r.setup_approval_id = v_request_id;
    IF v_request_status <> 'approved'
       OR v_submitted_by IS DISTINCT FROM v_super_admin
       OR v_decision_actor IS DISTINCT FROM v_super_admin THEN
        RAISE EXCEPTION 'The saved configuration and its confirmation must be attributed to the same Super Admin account.';
    END IF;

    SELECT a.actor_user_id, a.reason
      INTO v_audit_actor, v_audit_reason
      FROM private.platform_finance_audit_log a
     WHERE a.entity_type = 'platform_finance_setup_approvals'
       AND a.entity_id = v_request_id::text
       AND a.action = 'UPDATE'
     ORDER BY a.audit_id DESC LIMIT 1;
    IF v_audit_actor IS DISTINCT FROM v_super_admin
       OR v_audit_reason IS DISTINCT FROM 'I rechecked the legal entity, Uganda timezone, fiscal year and UGX configuration.' THEN
        RAISE EXCEPTION 'Confirmation audit must record the same authenticated Super Admin and separate confirmation reason.';
    END IF;

    SELECT s.setup_status, s.posting_enabled
      INTO v_status, v_posting_enabled
      FROM private.platform_finance_settings s WHERE s.singleton_id = 1;
    IF v_status <> 'ready' OR v_posting_enabled IS TRUE THEN
        RAISE EXCEPTION 'Setup confirmation must never enable journal posting.';
    END IF;

    -- Confirmed snapshots and decision metadata cannot be rewritten or deleted.
    RESET ROLE;
    BEGIN
        UPDATE private.platform_finance_setup_approvals
           SET legal_entity_name = 'Tampered Entity'
         WHERE setup_approval_id = v_request_id;
        RAISE EXCEPTION 'Expected immutable setup snapshot rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%snapshot is immutable%' THEN RAISE; END IF;
    END;
    BEGIN
        DELETE FROM private.platform_finance_setup_approvals
         WHERE setup_approval_id = v_request_id;
        RAISE EXCEPTION 'Expected immutable setup history deletion rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%cannot be deleted%' THEN RAISE; END IF;
    END;

    -- A later configuration change creates a new snapshot; the sole admin can cancel it.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_super_admin::text, true);
    SET LOCAL ROLE authenticated;
    SELECT public.platform_finance_update_setup(
        'BelieversMeet Runtime Entity',
        'Africa/Nairobi',
        1,
        3,
        'Update the platform timezone after reviewing the first setup.'
    ) INTO v_submit;
    v_next_request_id := (v_submit ->> 'setup_approval_id')::uuid;
    IF v_next_request_id IS NULL OR v_next_request_id = v_request_id
       OR v_submit ->> 'approval_status' <> 'pending'
       OR v_submit ->> 'setup_status' <> 'configuration_review'
       OR (v_submit ->> 'posting_enabled')::boolean IS NOT FALSE THEN
        RAISE EXCEPTION 'A later setup change must create a new pending immutable snapshot.';
    END IF;

    SELECT public.platform_finance_reject_setup(
        v_next_request_id,
        'Cancel this draft while the platform timezone is being verified.'
    ) INTO v_decision;
    RESET ROLE;
    IF v_decision ->> 'approval_status' <> 'rejected'
       OR v_decision ->> 'setup_status' <> 'configuration_review'
       OR (v_decision ->> 'posting_enabled')::boolean IS NOT FALSE THEN
        RAISE EXCEPTION 'Cancelling a setup draft must retain configuration review and keep posting disabled.';
    END IF;

    SELECT r.status, r.submitted_by, r.rejected_by, r.rejection_reason
      INTO v_request_status, v_submitted_by, v_decision_actor, v_audit_reason
      FROM private.platform_finance_setup_approvals r
     WHERE r.setup_approval_id = v_next_request_id;
    IF v_request_status <> 'rejected'
       OR v_submitted_by IS DISTINCT FROM v_super_admin
       OR v_decision_actor IS DISTINCT FROM v_super_admin
       OR v_audit_reason IS DISTINCT FROM 'Cancel this draft while the platform timezone is being verified.' THEN
        RAISE EXCEPTION 'Cancellation metadata must record the same Super Admin and the cancellation reason.';
    END IF;

    -- The same Super Admin can create a fresh snapshot after cancellation.
    SET LOCAL ROLE authenticated;
    SELECT public.platform_finance_update_setup(
        'BelieversMeet Runtime Entity',
        'Africa/Kampala',
        1,
        3,
        'Resave the platform configuration after cancelling the prior draft.'
    ) INTO v_submit;
    RESET ROLE;
    IF (v_submit ->> 'setup_approval_id')::uuid = v_next_request_id
       OR v_submit ->> 'approval_status' <> 'pending' THEN
        RAISE EXCEPTION 'A cancelled setup draft must be resubmittable as a new immutable snapshot.';
    END IF;

    -- Non-admin and missing-actor calls remain denied by PostgreSQL.
    v_request_id := (v_submit ->> 'setup_approval_id')::uuid;
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_non_admin::text, true);
    PERFORM pg_catalog.set_config('app.test_super_admin', 'false', true);
    SET LOCAL ROLE authenticated;
    BEGIN
        PERFORM public.platform_finance_approve_setup(v_request_id, 'Non-admin confirmation attempt.');
        RAISE EXCEPTION 'Expected non-admin confirmation denial.';
    EXCEPTION WHEN insufficient_privilege THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%Super Admin access is required%' THEN RAISE; END IF;
    END;
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', true);
    PERFORM pg_catalog.set_config('app.test_super_admin', 'true', true);
    BEGIN
        PERFORM public.platform_finance_reject_setup(v_request_id, 'Missing actor cancellation fixture.');
        RAISE EXCEPTION 'Expected missing-auth-actor rejection.';
    EXCEPTION WHEN invalid_authorization_specification THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%signed-in session is required%' THEN RAISE; END IF;
    END;
    RESET ROLE;
END;
$single_admin_setup_runtime$;

ROLLBACK;

\echo 'Platform finance single-Super-Admin setup confirmation PostgreSQL 17 runtime fixture passed; all synthetic changes rolled back.'
