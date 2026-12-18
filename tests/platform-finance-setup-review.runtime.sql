\set ON_ERROR_STOP on

-- Read-only setup review RPC fixture.
-- Run after the platform finance foundation and typed setup mutation migrations.
-- The surrounding transaction is rolled back; no shared database is used.

BEGIN;

DO $setup_review_runtime$
DECLARE
    v_actor uuid := '22222222-2222-4222-8222-222222222222';
    v_review jsonb;
    v_latest_change jsonb;
    v_audit_before bigint;
    v_audit_after bigint;
    v_message text;
BEGIN
    IF NOT has_function_privilege(
        'authenticated',
        'public.platform_finance_get_setup_review()',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'authenticated role must be allowed to call the read-only setup review RPC.';
    END IF;

    IF has_function_privilege(
        'anon',
        'public.platform_finance_get_setup_review()',
        'EXECUTE'
    ) OR has_function_privilege(
        'service_role',
        'public.platform_finance_get_setup_review()',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'anon and service_role must not receive execute on the user-context setup review RPC.';
    END IF;

    IF has_table_privilege('authenticated','private.platform_finance_settings','SELECT')
       OR has_table_privilege('authenticated','private.platform_finance_audit_log','SELECT')
       OR has_table_privilege('authenticated','private.platform_finance_accounts','SELECT') THEN
        RAISE EXCEPTION 'authenticated must not receive direct private platform-finance table access.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM pg_catalog.pg_proc p
          JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = 'public'
           AND p.proname = 'platform_finance_get_setup_review'
           AND p.prosecdef IS TRUE
           AND p.proconfig @> ARRAY['search_path=""']::text[]
           AND p.proowner = 'postgres'::regrole
           AND p.provolatile = 'v'
    ) THEN
        RAISE EXCEPTION 'Setup review RPC must be owned by postgres, SECURITY DEFINER and pin an empty search_path.';
    END IF;

    -- A signed-in non-admin is denied inside PostgreSQL, even if the request
    -- body or another user-controlled field claims Super Admin authority.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_actor::text, true);
    PERFORM pg_catalog.set_config('app.test_super_admin', 'false', true);
    SET LOCAL ROLE authenticated;
    BEGIN
        PERFORM public.platform_finance_get_setup_review();
        RAISE EXCEPTION 'Expected non-Super-Admin setup review rejection.';
    EXCEPTION WHEN insufficient_privilege THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%Super Admin access is required%' THEN
            RAISE;
        END IF;
    END;
    RESET ROLE;

    -- Missing auth.uid() is rejected even if the fixture authorization switch
    -- is set to true.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', true);
    PERFORM pg_catalog.set_config('app.test_super_admin', 'true', true);
    SET LOCAL ROLE authenticated;
    BEGIN
        PERFORM public.platform_finance_get_setup_review();
        RAISE EXCEPTION 'Expected missing-actor setup review rejection.';
    EXCEPTION WHEN invalid_authorization_specification THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%signed-in session is required%' THEN
            RAISE;
        END IF;
    END;
    RESET ROLE;

    -- Authorized review starts with the UGX-only foundation state. Capture
    -- audit count around the read to prove this endpoint is non-mutating.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_actor::text, true);
    SELECT pg_catalog.count(*) INTO v_audit_before
      FROM private.platform_finance_audit_log;

    SET LOCAL ROLE authenticated;
    SELECT public.platform_finance_get_setup_review() INTO v_review;
    RESET ROLE;

    SELECT pg_catalog.count(*) INTO v_audit_after
      FROM private.platform_finance_audit_log;

    IF v_audit_after <> v_audit_before THEN
        RAISE EXCEPTION 'Read-only setup review must not create audit records.';
    END IF;

    IF v_review -> 'setup' ->> 'functional_currency_code' <> 'UGX'
       OR v_review -> 'functional_currency' ->> 'currency_code' <> 'UGX'
       OR (v_review -> 'functional_currency' ->> 'is_enabled')::boolean IS NOT TRUE
       OR (v_review -> 'functional_currency' ->> 'minor_unit_exponent')::integer <> 0
       OR v_review -> 'setup' ->> 'setup_status' <> 'setup_required'
       OR (v_review -> 'setup' ->> 'posting_enabled')::boolean IS NOT FALSE THEN
        RAISE EXCEPTION 'Setup review did not return the expected safe foundation state: %.', v_review;
    END IF;

    IF (v_review -> 'operational_counts' ->> 'account_count')::bigint <> 0
       OR (v_review -> 'operational_counts' ->> 'open_period_count')::bigint <> 0
       OR (v_review -> 'operational_counts' ->> 'posted_journal_count')::bigint <> 0
       OR jsonb_typeof(v_review -> 'review_checks') <> 'array'
       OR jsonb_typeof(v_review -> 'recent_setup_changes') <> 'array' THEN
        RAISE EXCEPTION 'Setup review summary counts or collections are incomplete.';
    END IF;

    IF (v_review -> 'approval_controls' ->> 'approval_action_available')::boolean IS NOT FALSE
       OR (v_review -> 'approval_controls' ->> 'posting_activation_available')::boolean IS NOT FALSE THEN
        RAISE EXCEPTION 'A read-only review RPC must not advertise approval or posting activation.';
    END IF;

    -- Deliberately use the already-tested narrow setup draft RPC to produce a
    -- representative review item. This fixture remains rollback-only.
    SET LOCAL ROLE authenticated;
    PERFORM public.platform_finance_update_setup(
        'BelieversMeet Review Fixture',
        'Africa/Kampala',
        1,
        3,
        'Setup submitted for independent review fixture.'
    );
    SELECT public.platform_finance_get_setup_review() INTO v_review;
    RESET ROLE;

    IF v_review -> 'setup' ->> 'setup_status' <> 'configuration_review'
       OR v_review -> 'setup' ->> 'legal_entity_name' <> 'BelieversMeet Review Fixture'
       OR (v_review -> 'setup' ->> 'posting_enabled')::boolean IS NOT FALSE THEN
        RAISE EXCEPTION 'Setup review did not reflect the latest configuration draft.';
    END IF;

    v_latest_change := v_review -> 'recent_setup_changes' -> 0;

    IF v_latest_change ->> 'action' <> 'UPDATE'
       OR v_latest_change ->> 'actor_user_id' <> v_actor::text
       OR v_latest_change ->> 'reason' <> 'Setup submitted for independent review fixture.' THEN
        RAISE EXCEPTION 'Setup review must return the latest verified setup audit metadata.';
    END IF;

    IF v_latest_change ? 'before_data'
       OR v_latest_change ? 'after_data'
       OR v_latest_change ? 'database_role' THEN
        RAISE EXCEPTION 'Setup review must not expose raw audit payloads or database internals.';
    END IF;
END;
$setup_review_runtime$;

ROLLBACK;

\echo 'Platform finance setup review PostgreSQL 17 runtime fixture passed; all synthetic changes rolled back.'
