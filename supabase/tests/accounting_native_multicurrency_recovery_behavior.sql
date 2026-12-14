-- Structural/security regression test for the recovered native Accounting package.
-- Run on an empty-replay database after the tracked Accounting baseline and all
-- recovered migrations. This file performs catalogue reads only.
BEGIN;
DO $test$
DECLARE
    v_count integer;
    v_definition text;
    v_setting text;
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Run the Accounting recovery behavior test as postgres.';
    END IF;

    SELECT count(*) INTO v_count
      FROM information_schema.tables
     WHERE table_schema='public'
       AND table_type='BASE TABLE'
       AND table_name LIKE 'accounting_%';
    IF v_count <> 34 THEN
        RAISE EXCEPTION 'Expected 34 Accounting tables; found %.',v_count;
    END IF;

    SELECT count(*) INTO v_count
      FROM pg_catalog.pg_proc p
      JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public' AND p.proname LIKE 'accounting_%';
    IF v_count <> 123 THEN
        RAISE EXCEPTION 'Expected 123 Accounting function signatures; found %.',v_count;
    END IF;

    SELECT count(*) INTO v_count FROM public.church_financial_role_permissions;
    IF v_count <> 139 THEN
        RAISE EXCEPTION 'Expected 139 Staging financial role/permission grants; found %.',v_count;
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_catalog.pg_class c
          JOIN pg_catalog.pg_namespace n ON n.oid=c.relnamespace
         WHERE n.nspname='public'
           AND c.relname IN (
             'accounting_church_currencies',
             'accounting_exchange_rates',
             'accounting_fx_account_config',
             'accounting_fx_account_fund_positions',
             'accounting_fx_valuation_runs',
             'accounting_fx_valuation_items'
           )
           AND (c.relrowsecurity IS NOT TRUE OR c.relforcerowsecurity IS NOT TRUE)
    ) THEN
        RAISE EXCEPTION 'Every native multicurrency table must have RLS enabled and forced.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_policy p
        JOIN pg_catalog.pg_class c ON c.oid=p.polrelid
        WHERE c.relname='accounting_fx_account_fund_positions'
    ) THEN
        RAISE EXCEPTION 'The internal FX position ledger must not expose a browser SELECT policy.';
    END IF;

    IF has_table_privilege('anon','public.accounting_fx_account_fund_positions','SELECT')
       OR has_table_privilege('authenticated','public.accounting_fx_account_fund_positions','SELECT') THEN
        RAISE EXCEPTION 'The internal FX position ledger must not grant direct browser SELECT.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
        WHERE n.nspname='public'
          AND p.proname='accounting_approve_exchange_rate'
          AND pg_catalog.position('creator cannot approve their own exchange rate' IN pg_catalog.lower(p.prosrc))>0
    ) THEN
        RAISE EXCEPTION 'Exchange-rate approval must reject creator self-approval.';
    END IF;

    SELECT p.prosrc INTO v_definition
      FROM pg_catalog.pg_proc p
      JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public' AND p.proname='accounting_approve_fx_valuation';
    IF v_definition IS NULL
       OR pg_catalog.position('prepared_by' IN v_definition)=0
       OR pg_catalog.position('submitted_by' IN v_definition)=0 THEN
        RAISE EXCEPTION 'FX valuation approval must retain both preparer and submitter separation checks.';
    END IF;

    SELECT pg_catalog.pg_get_functiondef(
      'public.accounting_post_journal(uuid)'::regprocedure
    ) INTO v_definition;
    IF pg_catalog.position('FOR UPDATE' IN pg_catalog.upper(v_definition))=0
       OR pg_catalog.position('accounting_fx_account_fund_positions' IN v_definition)=0
       OR pg_catalog.position('position_version' IN v_definition)=0 THEN
        RAISE EXCEPTION 'Journal posting must atomically lock and version native FX positions.';
    END IF;

    SELECT p.prosrc INTO v_definition
      FROM pg_catalog.pg_proc p
      JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
     WHERE n.nspname='public' AND p.proname='accounting_guard_fx_valuation_run_mutation';
    IF v_definition IS NULL
       OR pg_catalog.position('app.accounting_allow_fx_run_transition' IN v_definition)=0
       OR pg_catalog.position('cannot be deleted' IN pg_catalog.lower(v_definition))=0 THEN
        RAISE EXCEPTION 'FX valuation run mutations must remain controlled and history-preserving.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_catalog.pg_proc p
          JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
         WHERE n.nspname='public'
           AND p.proname IN (
             'accounting_approve_exchange_rate',
             'accounting_approve_fx_valuation',
             'accounting_prepare_fx_valuation',
             'accounting_post_journal',
             'accounting_reverse_journal',
             'accounting_trial_balance'
           )
           AND (
             pg_catalog.pg_get_userbyid(p.proowner) <> 'postgres'
             OR p.prosecdef IS NOT TRUE
             OR NOT (COALESCE(p.proconfig,ARRAY[]::text[]) @> ARRAY['search_path=""']::text[])
             OR has_function_privilege('anon',p.oid,'EXECUTE')
             OR NOT has_function_privilege('authenticated',p.oid,'EXECUTE')
           )
    ) THEN
        RAISE EXCEPTION 'Public Accounting RPCs must be postgres-owned SECURITY DEFINER functions with empty search_path, authenticated-only EXECUTE.';
    END IF;

    IF has_function_privilege('authenticated','public.accounting_assert_journal_native_snapshots(uuid)'::regprocedure,'EXECUTE')
       OR has_function_privilege('authenticated','public.accounting_select_approved_exchange_rate(uuid,text,text,date,text)'::regprocedure,'EXECUTE')
       OR has_function_privilege('authenticated','public.accounting_validate_fx_valuation_snapshot(uuid)'::regprocedure,'EXECUTE') THEN
        RAISE EXCEPTION 'Internal Accounting helpers must not grant direct authenticated EXECUTE.';
    END IF;

    SELECT column_default INTO v_setting
      FROM information_schema.columns
     WHERE table_schema='public'
       AND table_name='accounting_settings'
       AND column_name='native_multicurrency_journals_enabled';
    IF v_setting IS NULL OR v_setting NOT LIKE '%false%' THEN
        RAISE EXCEPTION 'Native multicurrency feature gate must default to disabled.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.accounting_settings
        WHERE native_multicurrency_journals_enabled IS TRUE
    ) THEN
        RAISE EXCEPTION 'Clean replay must not enable native multicurrency on any church.';
    END IF;

    IF EXISTS (SELECT 1 FROM public.accounting_fx_account_fund_positions)
       OR EXISTS (SELECT 1 FROM public.accounting_fx_valuation_runs)
       OR EXISTS (SELECT 1 FROM public.accounting_fx_valuation_items) THEN
        RAISE EXCEPTION 'Clean replay must not manufacture FX positions or valuation records.';
    END IF;
END;
$test$;
ROLLBACK;
