\set ON_ERROR_STOP on

-- Run only after the ledger foundation and both typed mutation migrations have
-- been applied to the disposable PostgreSQL 17 fixture.
-- All configuration changes and audit rows are rolled back at the end.

BEGIN;

DO $settings_rpc_runtime$
DECLARE
    v_actor uuid := '22222222-2222-4222-8222-222222222222';
    v_spoofed_actor uuid := 'ffffffff-ffff-4fff-8fff-ffffffffffff';
    v_result jsonb;
    v_audit_count_before bigint;
    v_audit_count_after bigint;
    v_audit_actor uuid;
    v_audit_reason text;
    v_message text;
    v_status text;
    v_posting_enabled boolean;
    v_entity_name text;
BEGIN
    IF NOT has_function_privilege(
        'authenticated',
        'public.platform_finance_update_setup(text,text,integer,integer,text)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'authenticated role must be allowed to call the typed setup RPC.';
    END IF;

    IF has_function_privilege(
        'anon',
        'public.platform_finance_update_setup(text,text,integer,integer,text)',
        'EXECUTE'
    ) OR has_function_privilege(
        'service_role',
        'public.platform_finance_update_setup(text,text,integer,integer,text)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'anon and service_role must not receive execute on the user-context setup RPC.';
    END IF;

    IF has_table_privilege('authenticated','private.platform_finance_settings','UPDATE')
       OR has_table_privilege('authenticated','private.platform_finance_settings','SELECT') THEN
        RAISE EXCEPTION 'authenticated must not receive direct platform settings table access.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM pg_catalog.pg_proc p
          JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public'
           AND p.proname = 'platform_finance_update_setup'
           AND p.prosecdef IS TRUE
           AND p.proconfig @> ARRAY['search_path=""']::text[]
           AND p.proowner = 'postgres'::regrole
    ) THEN
        RAISE EXCEPTION 'Setup RPC must be owned by postgres, SECURITY DEFINER and pin an empty search_path.';
    END IF;

    -- A signed-in but non-admin user must be denied inside PostgreSQL.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_actor::text, true);
    PERFORM pg_catalog.set_config('app.test_super_admin', 'false', true);
    SET LOCAL ROLE authenticated;
    BEGIN
        PERFORM public.platform_finance_update_setup(
            'BelieversMeet Runtime Entity','Africa/Kampala',1,3,'Non-admin denial fixture.'
        );
        RAISE EXCEPTION 'Expected non-Super-Admin setup mutation rejection.';
    EXCEPTION WHEN insufficient_privilege THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%Super Admin access is required%' THEN
            RAISE;
        END IF;
    END;
    RESET ROLE;

    -- A forged actor context must be replaced with auth.uid() by the RPC.
    PERFORM pg_catalog.set_config('app.test_super_admin', 'true', true);
    PERFORM pg_catalog.set_config('app.platform_finance_actor_user_id', v_spoofed_actor::text, true);
    PERFORM pg_catalog.set_config('app.platform_finance_reason', 'forged reason', true);

    SET LOCAL ROLE authenticated;
    SELECT public.platform_finance_update_setup(
        ' BelieversMeet Runtime Entity ','Africa/Kampala',1,3,
        'Initial accounting setup submitted for independent review.'
    ) INTO v_result;
    RESET ROLE;

    IF v_result ->> 'legal_entity_name' <> 'BelieversMeet Runtime Entity'
       OR v_result ->> 'timezone_name' <> 'Africa/Kampala'
       OR (v_result ->> 'fiscal_year_start_month')::integer <> 1
       OR (v_result ->> 'fx_rate_max_age_days')::integer <> 3
       OR v_result ->> 'setup_status' <> 'configuration_review'
       OR (v_result ->> 'posting_enabled')::boolean IS NOT FALSE
       OR (v_result ->> 'change_applied')::boolean IS NOT TRUE THEN
        RAISE EXCEPTION 'Setup RPC returned an unexpected state: %.', v_result;
    END IF;

    SELECT a.actor_user_id, a.reason
      INTO v_audit_actor, v_audit_reason
      FROM private.platform_finance_audit_log a
     WHERE a.entity_type = 'platform_finance_settings'
       AND a.entity_id = '1'
       AND a.action = 'UPDATE'
     ORDER BY a.audit_id DESC
     LIMIT 1;

    IF v_audit_actor IS DISTINCT FROM v_actor THEN
        RAISE EXCEPTION 'Setup audit actor must come from auth.uid(), not a pre-set actor GUC; got %.', v_audit_actor;
    END IF;

    IF v_audit_reason IS DISTINCT FROM 'Initial accounting setup submitted for independent review.' THEN
        RAISE EXCEPTION 'Setup audit reason must come from the typed RPC argument.';
    END IF;

    SELECT count(*) INTO v_audit_count_before
      FROM private.platform_finance_audit_log a
     WHERE a.entity_type = 'platform_finance_settings'
       AND a.entity_id = '1'
       AND a.action = 'UPDATE';

    -- An identical resubmission during configuration_review is an idempotent no-op.
    SET LOCAL ROLE authenticated;
    SELECT public.platform_finance_update_setup(
        'BelieversMeet Runtime Entity','Africa/Kampala',1,3,
        'This reason is ignored for an unchanged setup.'
    ) INTO v_result;
    RESET ROLE;

    SELECT count(*) INTO v_audit_count_after
      FROM private.platform_finance_audit_log a
     WHERE a.entity_type = 'platform_finance_settings'
       AND a.entity_id = '1'
       AND a.action = 'UPDATE';

    IF (v_result ->> 'change_applied')::boolean IS NOT FALSE
       OR v_audit_count_after <> v_audit_count_before THEN
        RAISE EXCEPTION 'An unchanged setup save must not create another audit row.';
    END IF;

    -- Invalid IANA timezone is rejected in the database, not trusted from the HTTP layer.
    SET LOCAL ROLE authenticated;
    BEGIN
        PERFORM public.platform_finance_update_setup(
            'BelieversMeet Runtime Entity','Definitely/Not_A_Timezone',1,3,
            'Invalid timezone validation fixture.'
        );
        RAISE EXCEPTION 'Expected invalid timezone rejection.';
    EXCEPTION WHEN invalid_parameter_value THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%valid IANA timezone%' THEN
            RAISE;
        END IF;
    END;
    RESET ROLE;

    -- Missing auth.uid() is rejected even when the test authorization switch is true.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', true);
    SET LOCAL ROLE authenticated;
    BEGIN
        PERFORM public.platform_finance_update_setup(
            'BelieversMeet Runtime Entity','Africa/Kampala',1,3,
            'Missing actor validation fixture.'
        );
        RAISE EXCEPTION 'Expected missing-actor setup mutation rejection.';
    EXCEPTION WHEN invalid_authorization_specification THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%signed-in session is required%' THEN
            RAISE;
        END IF;
    END;
    RESET ROLE;

    -- A suspended configuration cannot be silently reactivated by the draft-save RPC.
    UPDATE private.platform_finance_settings
       SET setup_status = 'suspended'
     WHERE singleton_id = 1;
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_actor::text, true);
    SET LOCAL ROLE authenticated;
    BEGIN
        PERFORM public.platform_finance_update_setup(
            'BelieversMeet Runtime Entity','Africa/Kampala',1,3,
            'Suspended state must require a separate recovery approval.'
        );
        RAISE EXCEPTION 'Expected suspended setup rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%separate recovery approval%' THEN
            RAISE;
        END IF;
    END;
    RESET ROLE;

    SELECT s.setup_status, s.posting_enabled, s.legal_entity_name
      INTO v_status, v_posting_enabled, v_entity_name
      FROM private.platform_finance_settings s
     WHERE s.singleton_id = 1;

    IF v_status <> 'suspended'
       OR v_posting_enabled IS TRUE
       OR v_entity_name <> 'BelieversMeet Runtime Entity' THEN
        RAISE EXCEPTION 'Rejected suspended setup mutation changed settings.';
    END IF;

    -- Null FX age is intentionally allowed so FX posting remains blocked until policy is selected.
    UPDATE private.platform_finance_settings
       SET setup_status='configuration_review'
     WHERE singleton_id=1;
    SET LOCAL ROLE authenticated;
    SELECT public.platform_finance_update_setup(
        'BelieversMeet Runtime Entity','Africa/Kampala',1,NULL,
        'Hold foreign-currency posting until the FX freshness policy is approved.'
    ) INTO v_result;
    RESET ROLE;

    IF (v_result ->> 'fx_rate_max_age_days') IS NOT NULL
       OR (v_result ->> 'posting_enabled')::boolean IS NOT FALSE THEN
        RAISE EXCEPTION 'Null FX age must remain an explicit no-policy state with posting disabled.';
    END IF;
END;
$settings_rpc_runtime$;

ROLLBACK;

\echo 'Platform finance settings mutation PostgreSQL 17 runtime fixture passed; all synthetic changes rolled back.'
