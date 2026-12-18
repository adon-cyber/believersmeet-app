\set ON_ERROR_STOP on

-- Run only after the foundation and typed currency mutation migrations have
-- been applied to the disposable PostgreSQL 17 fixture.
-- All state changes and audit rows are rolled back at the end.

BEGIN;

DO $currency_rpc_runtime$
DECLARE
    v_actor uuid := '11111111-1111-4111-8111-111111111111';
    v_spoofed_actor uuid := 'ffffffff-ffff-4fff-8fff-ffffffffffff';
    v_result jsonb;
    v_audit_count_before bigint;
    v_audit_count_after bigint;
    v_audit_actor uuid;
    v_audit_reason text;
    v_message text;
    v_enabled boolean;
BEGIN
    IF NOT has_function_privilege(
        'authenticated',
        'public.platform_finance_set_currency_enabled(text,boolean,text)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'authenticated role must be allowed to call the typed currency RPC.';
    END IF;

    IF has_function_privilege(
        'anon',
        'public.platform_finance_set_currency_enabled(text,boolean,text)',
        'EXECUTE'
    ) OR has_function_privilege(
        'service_role',
        'public.platform_finance_set_currency_enabled(text,boolean,text)',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'anon and service_role must not receive execute on the user-context currency RPC.';
    END IF;

    IF has_table_privilege('authenticated','private.platform_finance_currencies','UPDATE')
       OR has_table_privilege('authenticated','private.platform_finance_currencies','SELECT') THEN
        RAISE EXCEPTION 'authenticated must not receive direct platform currency table access.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM pg_catalog.pg_proc p
          JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public'
           AND p.proname = 'platform_finance_set_currency_enabled'
           AND p.prosecdef IS TRUE
           AND p.proconfig @> ARRAY['search_path=""']::text[]
           AND p.proowner = 'postgres'::regrole
    ) THEN
        RAISE EXCEPTION 'Currency RPC must be owned by postgres, SECURITY DEFINER and pin an empty search_path.';
    END IF;

    -- A signed-in but non-admin user must be denied by the database function.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_actor::text, true);
    PERFORM pg_catalog.set_config('app.test_super_admin', 'false', true);
    SET LOCAL ROLE authenticated;
    BEGIN
        PERFORM public.platform_finance_set_currency_enabled(
            'USD', true, 'Non-admin denial fixture.'
        );
        RAISE EXCEPTION 'Expected non-Super-Admin currency mutation rejection.';
    EXCEPTION WHEN insufficient_privilege THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%Super Admin access is required%' THEN
            RAISE;
        END IF;
    END;
    RESET ROLE;

    -- A forged transaction-local actor value must be overwritten by auth.uid().
    PERFORM pg_catalog.set_config('app.test_super_admin', 'true', true);
    PERFORM pg_catalog.set_config('app.platform_finance_actor_user_id', v_spoofed_actor::text, true);
    PERFORM pg_catalog.set_config('app.platform_finance_reason', 'forged reason', true);

    SET LOCAL ROLE authenticated;
    SELECT public.platform_finance_set_currency_enabled(
        ' usd ', true, 'Enable USD for controlled settlement testing.'
    ) INTO v_result;
    RESET ROLE;

    IF v_result ->> 'currency_code' <> 'USD'
       OR (v_result ->> 'is_enabled')::boolean IS NOT TRUE
       OR (v_result ->> 'change_applied')::boolean IS NOT TRUE THEN
        RAISE EXCEPTION 'Currency RPC returned an unexpected successful result: %.', v_result;
    END IF;

    SELECT a.actor_user_id, a.reason
      INTO v_audit_actor, v_audit_reason
      FROM private.platform_finance_audit_log a
     WHERE a.entity_type = 'platform_finance_currencies'
       AND a.entity_id = 'USD'
       AND a.action = 'UPDATE'
     ORDER BY a.audit_id DESC
     LIMIT 1;

    IF v_audit_actor IS DISTINCT FROM v_actor THEN
        RAISE EXCEPTION 'Currency audit actor must come from auth.uid(), not a pre-set actor value; got %.', v_audit_actor;
    END IF;

    IF v_audit_reason IS DISTINCT FROM 'Enable USD for controlled settlement testing.' THEN
        RAISE EXCEPTION 'Currency audit reason must come from the typed RPC argument.';
    END IF;

    SELECT count(*) INTO v_audit_count_before
      FROM private.platform_finance_audit_log a
     WHERE a.entity_type = 'platform_finance_currencies'
       AND a.entity_id = 'USD'
       AND a.action = 'UPDATE';

    -- Idempotent re-request returns success but must not add another audit row.
    SET LOCAL ROLE authenticated;
    SELECT public.platform_finance_set_currency_enabled(
        'USD', true, 'This is an idempotent no-op request.'
    ) INTO v_result;
    RESET ROLE;

    SELECT count(*) INTO v_audit_count_after
      FROM private.platform_finance_audit_log a
     WHERE a.entity_type = 'platform_finance_currencies'
       AND a.entity_id = 'USD'
       AND a.action = 'UPDATE';

    IF (v_result ->> 'change_applied')::boolean IS NOT FALSE
       OR v_audit_count_after <> v_audit_count_before THEN
        RAISE EXCEPTION 'An idempotent currency enablement call must not create an audit update.';
    END IF;

    -- The current functional currency may not be disabled by the RPC.
    SET LOCAL ROLE authenticated;
    BEGIN
        PERFORM public.platform_finance_set_currency_enabled(
            'UGX', false, 'This must be rejected because UGX is functional currency.'
        );
        RAISE EXCEPTION 'Expected functional-currency disablement rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%functional currency cannot be disabled%' THEN
            RAISE;
        END IF;
    END;
    RESET ROLE;

    SELECT c.is_enabled INTO v_enabled
      FROM private.platform_finance_currencies c
     WHERE c.currency_code = 'UGX';

    IF v_enabled IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'UGX must remain enabled after rejected functional-currency disablement.';
    END IF;

    -- Missing auth.uid() is rejected even if the synthetic admin switch is true.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', true);
    SET LOCAL ROLE authenticated;
    BEGIN
        PERFORM public.platform_finance_set_currency_enabled(
            'USD', false, 'No actor must be rejected.'
        );
        RAISE EXCEPTION 'Expected missing-actor currency mutation rejection.';
    EXCEPTION WHEN invalid_authorization_specification THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%signed-in session is required%' THEN
            RAISE;
        END IF;
    END;
    RESET ROLE;

    -- Currency USD remains enabled within this test transaction; all data rolls back.
    SELECT c.is_enabled INTO v_enabled
      FROM private.platform_finance_currencies c
     WHERE c.currency_code = 'USD';

    IF v_enabled IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'The successful currency RPC mutation did not persist within its transaction.';
    END IF;
END;
$currency_rpc_runtime$;

ROLLBACK;

\echo 'Platform finance currency mutation PostgreSQL 17 runtime fixture passed; all synthetic changes rolled back.'
