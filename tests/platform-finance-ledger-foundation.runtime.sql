\set ON_ERROR_STOP on

-- Run only against the disposable PostgreSQL 17 fixture after applying
-- 20261218133417_platform_finance_ledger_foundation.sql.
-- All synthetic business records are rolled back at the end.

BEGIN;

DO $runtime$
DECLARE
    v_maker uuid := '10000000-0000-4000-8000-000000000001';
    v_checker uuid := '20000000-0000-4000-8000-000000000002';
    v_period uuid;
    v_ugx_asset uuid;
    v_deferred_ugx uuid;
    v_usd_asset uuid;
    v_event_ugx uuid;
    v_event_usd uuid;
    v_event_stale uuid;
    v_event_precision uuid;
    v_journal_ugx uuid;
    v_journal_usd uuid;
    v_journal_stale uuid;
    v_journal_unbalanced uuid;
    v_journal_reparent_target uuid;
    v_rate_usd_ugx uuid;
    v_rate_stale uuid;
    v_rate_revision uuid;
    v_rate_revision_rejected uuid;
    v_rate_initial_rejected uuid;
    v_rate_initial_recovery uuid;
    v_count bigint;
    v_message text;
BEGIN
    -- Schema, currency master, ownership boundary and RLS/ACL assertions.
    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_class c
        JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'private'
          AND c.relname = 'platform_finance_settings'
          AND c.relrowsecurity IS TRUE
          AND c.relforcerowsecurity IS TRUE
    ) THEN
        RAISE EXCEPTION 'Platform finance settings table is missing RLS/FORCE RLS.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'private'
          AND table_name IN (
              'platform_finance_periods',
              'platform_finance_accounts',
              'platform_finance_journals',
              'platform_finance_journal_lines'
          )
          AND column_name = 'church_id'
    ) THEN
        RAISE EXCEPTION 'Platform ledger ownership must not be church-scoped.';
    END IF;

    IF has_table_privilege('anon','private.platform_finance_journals','SELECT')
       OR has_table_privilege('authenticated','private.platform_finance_journals','SELECT')
       OR has_table_privilege('anon','private.platform_finance_journals','INSERT')
       OR has_table_privilege('authenticated','private.platform_finance_journals','INSERT') THEN
        RAISE EXCEPTION 'Client roles unexpectedly have direct platform journal access.';
    END IF;

    IF NOT has_table_privilege('service_role','private.platform_finance_journals','SELECT')
       OR NOT has_table_privilege('service_role','private.platform_finance_journals','INSERT') THEN
        RAISE EXCEPTION 'Server service_role is missing the intended platform journal privileges.';
    END IF;

    SELECT count(*) INTO v_count
      FROM pg_catalog.pg_proc p
      JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'private'
       AND p.proname LIKE 'platform_finance_%'
       AND p.prosecdef IS TRUE;

    IF v_count <> 0 THEN
        RAISE EXCEPTION 'Foundation trigger functions must not introduce SECURITY DEFINER functions.';
    END IF;

    SELECT count(*) INTO v_count
      FROM pg_catalog.pg_proc p
      JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'private'
       AND p.proname LIKE 'platform_finance_%'
       AND (
           p.proconfig IS NULL
           OR NOT (p.proconfig @> ARRAY['search_path=""']::text[])
       );

    IF v_count <> 0 THEN
        RAISE EXCEPTION 'Every platform finance trigger function must pin an empty search_path.';
    END IF;

    -- UGX is the only enabled currency at bootstrap; others are provisioned.
    IF NOT EXISTS (
        SELECT 1 FROM private.platform_finance_currencies
         WHERE currency_code = 'UGX' AND is_enabled IS TRUE
    ) THEN
        RAISE EXCEPTION 'UGX must be enabled as initial platform functional currency.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM private.platform_finance_currencies
         WHERE currency_code = 'USD' AND is_enabled IS FALSE
    ) THEN
        RAISE EXCEPTION 'USD should be provisioned but disabled at bootstrap.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM private.platform_finance_settings
         WHERE singleton_id = 1
           AND functional_currency_code = 'UGX'
           AND posting_enabled IS FALSE
           AND setup_status = 'setup_required'
    ) THEN
        RAISE EXCEPTION 'UGX platform settings must start with posting disabled.';
    END IF;

    IF (SELECT minor_unit_exponent FROM public.accounting_currency_catalog WHERE currency_code='UGX') <> 0
       OR (SELECT minor_unit_exponent FROM public.accounting_currency_catalog WHERE currency_code='JPY') <> 0
       OR (SELECT minor_unit_exponent FROM public.accounting_currency_catalog WHERE currency_code='USD') <> 2
       OR (SELECT minor_unit_exponent FROM public.accounting_currency_catalog WHERE currency_code='KWD') <> 3 THEN
        RAISE EXCEPTION 'Disposable ISO currency precision fixture is incorrect.';
    END IF;

    -- Enable only the currencies used by this synthetic rollback-only fixture.
    UPDATE private.platform_finance_currencies
       SET is_enabled = true,
           enabled_by = v_maker,
           enabled_at = pg_catalog.clock_timestamp(),
           change_reason = 'Synthetic PostgreSQL 17 runtime fixture.'
     WHERE currency_code IN ('USD','JPY','KWD');

    -- Configure a test legal entity/policy. This is rolled back with the fixture.
    UPDATE private.platform_finance_settings
       SET legal_entity_name = 'BelieversMeet Runtime Test Entity',
           timezone_name = 'Africa/Kampala',
           fiscal_year_start_month = 1,
           fx_rate_max_age_days = 3,
           setup_status = 'ready',
           posting_enabled = true
     WHERE singleton_id = 1;

    -- Create and open a one-day test period.
    INSERT INTO private.platform_finance_periods (
        period_code, period_type, period_start, period_end, created_by
    ) VALUES (
        'RUNTIME-' || pg_catalog.to_char(CURRENT_DATE,'YYYYMMDD'),
        'custom', CURRENT_DATE, CURRENT_DATE, v_maker
    ) RETURNING period_id INTO v_period;

    UPDATE private.platform_finance_periods
       SET status = 'open',
           opened_by = v_checker,
           opened_at = pg_catalog.clock_timestamp()
     WHERE period_id = v_period;

    -- An overlapping period must be rejected.
    BEGIN
        INSERT INTO private.platform_finance_periods (
            period_code, period_type, period_start, period_end, created_by
        ) VALUES (
            'RUNTIME-OVERLAP-' || pg_catalog.to_char(CURRENT_DATE,'YYYYMMDD'),
            'custom', CURRENT_DATE, CURRENT_DATE, v_maker
        );
        RAISE EXCEPTION 'Expected overlapping accounting period rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%may not overlap%' THEN
            RAISE;
        END IF;
    END;

    INSERT INTO private.platform_finance_accounts (
        account_code, account_name, account_type, normal_balance,
        currency_policy, created_by
    ) VALUES (
        'RUNTIME-UGX-CLEARING', 'Runtime UGX Clearing', 'asset','debit',
        'functional_only', v_maker
    ) RETURNING account_id INTO v_ugx_asset;

    INSERT INTO private.platform_finance_accounts (
        account_code, account_name, account_type, normal_balance,
        currency_policy, created_by
    ) VALUES (
        'RUNTIME-DEFERRED-UGX', 'Runtime Deferred Subscription Revenue',
        'liability','credit','functional_only', v_maker
    ) RETURNING account_id INTO v_deferred_ugx;

    INSERT INTO private.platform_finance_accounts (
        account_code, account_name, account_type, normal_balance,
        currency_policy, currency_code, created_by
    ) VALUES (
        'RUNTIME-USD-CLEARING', 'Runtime USD Clearing',
        'asset','debit','single_currency','USD',v_maker
    ) RETURNING account_id INTO v_usd_asset;

    -- An account cannot be changed to a disabled single-currency code.
    UPDATE private.platform_finance_currencies
       SET is_enabled=false,
           disabled_by=v_checker,
           disabled_at=pg_catalog.clock_timestamp(),
           change_reason='Temporary disabled-currency runtime assertion.'
     WHERE currency_code='KWD';

    BEGIN
        UPDATE private.platform_finance_accounts
           SET currency_code = 'KWD'
         WHERE account_id = v_usd_asset;
        RAISE EXCEPTION 'Expected disabled account currency rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%requires an enabled platform currency%' THEN
            RAISE;
        END IF;
    END;

    UPDATE private.platform_finance_currencies
       SET is_enabled=true,
           enabled_by=v_checker,
           enabled_at=pg_catalog.clock_timestamp(),
           change_reason='Re-enabled for ISO precision runtime assertions.'
     WHERE currency_code='KWD';

    -- Dated USD -> UGX rate. Rate convention: UGX per one USD.
    INSERT INTO private.platform_finance_exchange_rates (
        base_currency_code, quote_currency_code, effective_date, rate_type,
        rate_value, rate_source, source_kind, created_by, change_reason
    ) VALUES (
        'USD','UGX',CURRENT_DATE,'spot',3650.000000000000000000,
        'Synthetic test rate','manual',v_maker,'Runtime fixture only.'
    ) RETURNING rate_id INTO v_rate_usd_ugx;

    UPDATE private.platform_finance_exchange_rates
       SET status='submitted',
           submitted_by=v_maker,
           submitted_at=pg_catalog.clock_timestamp()
     WHERE rate_id=v_rate_usd_ugx;

    -- Self-approval must fail.
    BEGIN
        UPDATE private.platform_finance_exchange_rates
           SET status='approved',
               approved_by=v_maker,
               approved_at=pg_catalog.clock_timestamp()
         WHERE rate_id=v_rate_usd_ugx;
        RAISE EXCEPTION 'Expected FX rate self-approval rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%approved by someone other than its creator%' THEN
            RAISE;
        END IF;
    END;

    UPDATE private.platform_finance_exchange_rates
       SET status='approved',
           approved_by=v_checker,
           approved_at=pg_catalog.clock_timestamp()
     WHERE rate_id=v_rate_usd_ugx;

    -- A source event cannot be marked verified without an accountable verifier.
    INSERT INTO private.platform_finance_source_events (
        provider_code,event_type,provider_event_key,idempotency_key,
        transaction_currency_code,transaction_amount,minor_unit_exponent_snapshot,
        payload_sha256
    ) VALUES (
        'manual','manual_adjustment','RUNTIME-NO-VERIFIER','RUNTIME-NO-VERIFIER-IDEMPOTENCY',
        'UGX',1,0,pg_catalog.repeat('9',64)
    );

    BEGIN
        UPDATE private.platform_finance_source_events
           SET status='verified',
               verified_at=pg_catalog.clock_timestamp(),
               verification_source='synthetic runtime attempt without actor'
         WHERE provider_event_key='RUNTIME-NO-VERIFIER';
        RAISE EXCEPTION 'Expected verified source-event actor rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%require actor, timestamp and verification source%' THEN
            RAISE;
        END IF;
    END;

    -- Verified UGX source event and a balanced subscription receipt journal.
    INSERT INTO private.platform_finance_source_events (
        provider_code,event_type,provider_event_key,idempotency_key,
        transaction_currency_code,transaction_amount,minor_unit_exponent_snapshot,
        payload_sha256
    ) VALUES (
        'manual','subscription_payment','RUNTIME-UGX-EVENT','RUNTIME-UGX-IDEMPOTENCY',
        'UGX',1000,0,pg_catalog.repeat('a',64)
    ) RETURNING source_event_id INTO v_event_ugx;

    PERFORM pg_catalog.set_config('app.platform_finance_actor_user_id', v_checker::text, true);

    UPDATE private.platform_finance_source_events
       SET status='verified',
           verified_at=pg_catalog.clock_timestamp(),
           verified_by=v_checker,
           verification_source='synthetic PostgreSQL 17 runtime fixture'
     WHERE source_event_id=v_event_ugx;

    IF NOT EXISTS (
        SELECT 1 FROM private.platform_finance_audit_log a
         WHERE a.entity_type='platform_finance_source_events'
           AND a.entity_id=v_event_ugx::text
           AND a.actor_user_id=v_checker
           AND a.after_data ->> 'status'='verified'
    ) THEN
        RAISE EXCEPTION 'Platform finance audit did not preserve the explicit server actor context.';
    END IF;

    INSERT INTO private.platform_finance_journals (
        journal_date,period_id,journal_type,source_event_id,
        functional_currency_code,functional_currency_exponent_snapshot,
        description,created_by
    ) VALUES (
        CURRENT_DATE,v_period,'subscription_receipt',v_event_ugx,
        'UGX',0,'Synthetic UGX subscription receipt',v_maker
    ) RETURNING journal_id INTO v_journal_ugx;

    INSERT INTO private.platform_finance_journal_lines (
        journal_id,line_number,account_id,line_description,
        transaction_currency_code,transaction_minor_unit_exponent_snapshot,
        native_debit,functional_currency_code,functional_minor_unit_exponent_snapshot,
        conversion_rate_snapshot,functional_debit
    ) VALUES (
        v_journal_ugx,1,v_ugx_asset,'Synthetic provider clearing',
        'UGX',0,1000,'UGX',0,1,1000
    );

    INSERT INTO private.platform_finance_journal_lines (
        journal_id,line_number,account_id,line_description,
        transaction_currency_code,transaction_minor_unit_exponent_snapshot,
        native_credit,functional_currency_code,functional_minor_unit_exponent_snapshot,
        conversion_rate_snapshot,functional_credit
    ) VALUES (
        v_journal_ugx,2,v_deferred_ugx,'Synthetic deferred subscription revenue',
        'UGX',0,1000,'UGX',0,1,1000
    );

    UPDATE private.platform_finance_journals
       SET status='submitted',
           submitted_by=v_maker,
           submitted_at=pg_catalog.clock_timestamp()
     WHERE journal_id=v_journal_ugx;

    INSERT INTO private.platform_finance_journals (
        journal_date,period_id,journal_type,functional_currency_code,
        functional_currency_exponent_snapshot,description,created_by
    ) VALUES (
        CURRENT_DATE,v_period,'manual','UGX',0,
        'Alternate draft journal for parent identity test',v_maker
    ) RETURNING journal_id INTO v_journal_reparent_target;

    BEGIN
        UPDATE private.platform_finance_journal_lines
           SET journal_id=v_journal_reparent_target
         WHERE journal_id=v_journal_ugx AND line_number=1;
        RAISE EXCEPTION 'Expected journal-line parent identity rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%parent journal is immutable%' THEN RAISE; END IF;
    END;

    UPDATE private.platform_finance_journals
       SET status='voided'
     WHERE journal_id=v_journal_reparent_target;

    -- Journal maker cannot approve their own journal.
    BEGIN
        UPDATE private.platform_finance_journals
           SET status='approved',
               approved_by=v_maker,
               approved_at=pg_catalog.clock_timestamp()
         WHERE journal_id=v_journal_ugx;
        RAISE EXCEPTION 'Expected journal self-approval rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%checker distinct from the maker%' THEN
            RAISE;
        END IF;
    END;

    UPDATE private.platform_finance_journals
       SET status='approved',
           approved_by=v_checker,
           approved_at=pg_catalog.clock_timestamp()
     WHERE journal_id=v_journal_ugx;

    -- Submission and approval evidence cannot be rewritten after each transition.
    BEGIN
        UPDATE private.platform_finance_journals
           SET submitted_by=v_checker
         WHERE journal_id=v_journal_ugx;
        RAISE EXCEPTION 'Expected journal submission metadata immutability rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%submission metadata is immutable%' THEN
            RAISE;
        END IF;
    END;

    BEGIN
        UPDATE private.platform_finance_journals
           SET approved_at=approved_at + interval '1 second'
         WHERE journal_id=v_journal_ugx;
        RAISE EXCEPTION 'Expected journal approval metadata immutability rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%approval metadata is immutable%' THEN
            RAISE;
        END IF;
    END;

    -- Submitted/approved journal description and approval cannot be rewritten.
    BEGIN
        UPDATE private.platform_finance_journals
           SET description='Attempt to rewrite an approved journal'
         WHERE journal_id=v_journal_ugx;
        RAISE EXCEPTION 'Expected approved journal description immutability rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%description cannot be modified after submission%' THEN
            RAISE;
        END IF;
    END;

    BEGIN
        UPDATE private.platform_finance_journals
           SET status='submitted'
         WHERE journal_id=v_journal_ugx;
        RAISE EXCEPTION 'Expected approved-to-submitted transition rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%Invalid platform journal transition%' THEN
            RAISE;
        END IF;
    END;

    UPDATE private.platform_finance_journals
       SET status='posted',
           posted_by=v_checker
     WHERE journal_id=v_journal_ugx;

    IF NOT EXISTS (
        SELECT 1 FROM private.platform_finance_source_events
         WHERE source_event_id=v_event_ugx AND status='journaled'
    ) THEN
        RAISE EXCEPTION 'Posted receipt did not atomically mark its source event journaled.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM private.platform_finance_settings
         WHERE singleton_id=1 AND functional_currency_locked_at IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'First posted journal did not lock the functional-currency configuration.';
    END IF;

    -- Posted journal mutation must fail.
    BEGIN
        UPDATE private.platform_finance_journals
           SET description='Attempt to rewrite posted history'
         WHERE journal_id=v_journal_ugx;
        RAISE EXCEPTION 'Expected posted journal immutability rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%cannot be modified%' THEN
            RAISE;
        END IF;
    END;

    -- Functional currency change after first posting must fail.
    BEGIN
        UPDATE private.platform_finance_settings
           SET functional_currency_code='USD'
         WHERE singleton_id=1;
        RAISE EXCEPTION 'Expected functional currency immutability rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%cannot be changed after the first posted journal%' THEN
            RAISE;
        END IF;
    END;

    -- Foreign-currency receipt proves native USD + functional UGX coexist.
    INSERT INTO private.platform_finance_source_events (
        provider_code,event_type,provider_event_key,idempotency_key,
        transaction_currency_code,transaction_amount,minor_unit_exponent_snapshot,
        payload_sha256
    ) VALUES (
        'manual','subscription_payment','RUNTIME-USD-EVENT','RUNTIME-USD-IDEMPOTENCY',
        'USD',1.00,2,pg_catalog.repeat('b',64)
    ) RETURNING source_event_id INTO v_event_usd;

    UPDATE private.platform_finance_source_events
       SET status='verified',
           verified_at=pg_catalog.clock_timestamp(),
           verified_by=v_checker,
           verification_source='synthetic PostgreSQL 17 runtime fixture'
     WHERE source_event_id=v_event_usd;

    INSERT INTO private.platform_finance_journals (
        journal_date,period_id,journal_type,source_event_id,
        functional_currency_code,functional_currency_exponent_snapshot,
        description,created_by
    ) VALUES (
        CURRENT_DATE,v_period,'subscription_receipt',v_event_usd,
        'UGX',0,'Synthetic USD subscription receipt converted to UGX',v_maker
    ) RETURNING journal_id INTO v_journal_usd;

    INSERT INTO private.platform_finance_journal_lines (
        journal_id,line_number,account_id,line_description,
        transaction_currency_code,transaction_minor_unit_exponent_snapshot,
        native_debit,functional_currency_code,functional_minor_unit_exponent_snapshot,
        conversion_rate_snapshot,exchange_rate_id,functional_debit
    ) VALUES (
        v_journal_usd,1,v_usd_asset,'USD provider clearing',
        'USD',2,1.00,'UGX',0,3650.000000000000000000,v_rate_usd_ugx,3650
    );

    INSERT INTO private.platform_finance_journal_lines (
        journal_id,line_number,account_id,line_description,
        transaction_currency_code,transaction_minor_unit_exponent_snapshot,
        native_credit,functional_currency_code,functional_minor_unit_exponent_snapshot,
        conversion_rate_snapshot,functional_credit
    ) VALUES (
        v_journal_usd,2,v_deferred_ugx,'UGX deferred revenue',
        'UGX',0,3650,'UGX',0,1,3650
    );

    UPDATE private.platform_finance_journals
       SET status='submitted',
           submitted_by=v_maker,
           submitted_at=pg_catalog.clock_timestamp()
     WHERE journal_id=v_journal_usd;

    UPDATE private.platform_finance_journals
       SET status='approved',
           approved_by=v_checker,
           approved_at=pg_catalog.clock_timestamp()
     WHERE journal_id=v_journal_usd;

    UPDATE private.platform_finance_journals
       SET status='posted',
           posted_by=v_checker
     WHERE journal_id=v_journal_usd;

    -- A new FX revision must supersede its exact predecessor in sequence.
    INSERT INTO private.platform_finance_exchange_rates (
        base_currency_code,quote_currency_code,effective_date,rate_type,
        rate_value,rate_source,source_kind,revision_no,status,created_by,
        supersedes_rate_id,change_reason
    ) VALUES (
        'USD','UGX',CURRENT_DATE,'spot',3660.000000000000000000,
        'Synthetic revised rate','manual',2,'draft',v_maker,
        v_rate_usd_ugx,'Runtime FX revision lineage fixture.'
    ) RETURNING rate_id INTO v_rate_revision;

    BEGIN
        UPDATE private.platform_finance_exchange_rates
           SET supersedes_rate_id=NULL
         WHERE rate_id=v_rate_revision;
        RAISE EXCEPTION 'Expected FX revision lineage immutability rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%revision lineage are immutable%' THEN
            RAISE;
        END IF;
    END;

    UPDATE private.platform_finance_exchange_rates
       SET status='submitted',
           submitted_by=v_maker,
           submitted_at=pg_catalog.clock_timestamp()
     WHERE rate_id=v_rate_revision;

    UPDATE private.platform_finance_exchange_rates
       SET status='superseded'
     WHERE rate_id=v_rate_usd_ugx;

    UPDATE private.platform_finance_exchange_rates
       SET status='approved',
           approved_by=v_checker,
           approved_at=pg_catalog.clock_timestamp()
     WHERE rate_id=v_rate_revision;

    INSERT INTO private.platform_finance_exchange_rates (
        base_currency_code,quote_currency_code,effective_date,rate_type,
        rate_value,rate_source,source_kind,revision_no,status,created_by,
        supersedes_rate_id,change_reason
    ) VALUES (
        'USD','UGX',CURRENT_DATE,'spot',3670.000000000000000000,
        'Synthetic rejected replacement','manual',3,'draft',v_maker,
        v_rate_revision,'Runtime replacement rejection recovery.'
    ) RETURNING rate_id INTO v_rate_revision_rejected;
    UPDATE private.platform_finance_exchange_rates
       SET status='submitted',submitted_by=v_maker,submitted_at=pg_catalog.clock_timestamp()
     WHERE rate_id=v_rate_revision_rejected;
    UPDATE private.platform_finance_exchange_rates SET status='superseded'
     WHERE rate_id=v_rate_revision;
    UPDATE private.platform_finance_exchange_rates SET status='rejected'
     WHERE rate_id=v_rate_revision_rejected;

    IF NOT EXISTS (SELECT 1 FROM private.platform_finance_exchange_rates
                    WHERE rate_id=v_rate_revision AND status='approved') THEN
        RAISE EXCEPTION 'Rejecting a replacement FX rate did not restore its approved predecessor.';
    END IF;

    INSERT INTO private.platform_finance_exchange_rates (
        base_currency_code,quote_currency_code,effective_date,rate_type,
        rate_value,rate_source,source_kind,revision_no,status,created_by,change_reason
    ) VALUES (
        'USD','UGX',CURRENT_DATE,'average',3655.000000000000000000,
        'Rejected initial test rate','manual',1,'draft',v_maker,'Rejected first attempt.'
    ) RETURNING rate_id INTO v_rate_initial_rejected;
    UPDATE private.platform_finance_exchange_rates
       SET status='submitted',submitted_by=v_maker,submitted_at=pg_catalog.clock_timestamp()
     WHERE rate_id=v_rate_initial_rejected;
    UPDATE private.platform_finance_exchange_rates SET status='rejected'
     WHERE rate_id=v_rate_initial_rejected;

    INSERT INTO private.platform_finance_exchange_rates (
        base_currency_code,quote_currency_code,effective_date,rate_type,
        rate_value,rate_source,source_kind,revision_no,status,created_by,change_reason
    ) VALUES (
        'USD','UGX',CURRENT_DATE,'average',3656.000000000000000000,
        'Recovered initial test rate','manual',2,'draft',v_maker,'Recovery after rejected first attempt.'
    ) RETURNING rate_id INTO v_rate_initial_recovery;
    UPDATE private.platform_finance_exchange_rates
       SET status='submitted',submitted_by=v_maker,submitted_at=pg_catalog.clock_timestamp()
     WHERE rate_id=v_rate_initial_recovery;
    UPDATE private.platform_finance_exchange_rates
       SET status='approved',approved_by=v_checker,approved_at=pg_catalog.clock_timestamp()
     WHERE rate_id=v_rate_initial_recovery;

    IF NOT EXISTS (SELECT 1 FROM private.platform_finance_exchange_rates
                    WHERE rate_id=v_rate_initial_recovery AND status='approved') THEN
        RAISE EXCEPTION 'A replacement for a rejected initial FX rate was not approved.';
    END IF;

    -- Stale approved rate must be rejected for journal-date conversion.
    INSERT INTO private.platform_finance_exchange_rates (
        base_currency_code, quote_currency_code, effective_date, rate_type,
        rate_value, rate_source, source_kind, created_by, change_reason
    ) VALUES (
        'USD','UGX',CURRENT_DATE-10,'spot',3600.000000000000000000,
        'Synthetic stale rate','manual',v_maker,'Runtime stale-rate rejection fixture.'
    ) RETURNING rate_id INTO v_rate_stale;

    UPDATE private.platform_finance_exchange_rates
       SET status='submitted',
           submitted_by=v_maker,
           submitted_at=pg_catalog.clock_timestamp()
     WHERE rate_id=v_rate_stale;

    UPDATE private.platform_finance_exchange_rates
       SET status='approved',
           approved_by=v_checker,
           approved_at=pg_catalog.clock_timestamp()
     WHERE rate_id=v_rate_stale;

    -- A rate cannot be superseded unless its matching replacement exists.
    BEGIN
        UPDATE private.platform_finance_exchange_rates
           SET status='superseded'
         WHERE rate_id=v_rate_stale;
        RAISE EXCEPTION 'Expected missing FX replacement rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%without its matching submitted replacement revision%' THEN
            RAISE;
        END IF;
    END;

    INSERT INTO private.platform_finance_source_events (
        provider_code,event_type,provider_event_key,idempotency_key,
        transaction_currency_code,transaction_amount,minor_unit_exponent_snapshot,
        payload_sha256
    ) VALUES (
        'manual','subscription_payment','RUNTIME-USD-STALE-EVENT','RUNTIME-USD-STALE-IDEMPOTENCY',
        'USD',1.00,2,pg_catalog.repeat('c',64)
    ) RETURNING source_event_id INTO v_event_stale;

    UPDATE private.platform_finance_source_events
       SET status='verified',
           verified_at=pg_catalog.clock_timestamp(),
           verified_by=v_checker,
           verification_source='synthetic PostgreSQL 17 runtime fixture'
     WHERE source_event_id=v_event_stale;

    INSERT INTO private.platform_finance_journals (
        journal_date,period_id,journal_type,source_event_id,
        functional_currency_code,functional_currency_exponent_snapshot,
        description,created_by
    ) VALUES (
        CURRENT_DATE,v_period,'subscription_receipt',v_event_stale,
        'UGX',0,'Synthetic stale FX rate rejection',v_maker
    ) RETURNING journal_id INTO v_journal_stale;

    BEGIN
        INSERT INTO private.platform_finance_journal_lines (
            journal_id,line_number,account_id,line_description,
            transaction_currency_code,transaction_minor_unit_exponent_snapshot,
            native_debit,functional_currency_code,functional_minor_unit_exponent_snapshot,
            conversion_rate_snapshot,exchange_rate_id,functional_debit
        ) VALUES (
            v_journal_stale,1,v_usd_asset,'Stale USD provider clearing',
            'USD',2,1.00,'UGX',0,3600.000000000000000000,v_rate_stale,3600
        );
        RAISE EXCEPTION 'Expected stale FX rate rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%not approved, correctly directed, or current%' THEN
            RAISE;
        END IF;
    END;

    -- Catalogue exponent snapshots: KWD 3 decimals and JPY 0 decimals pass.
    INSERT INTO private.platform_finance_source_events (
        provider_code,event_type,provider_event_key,idempotency_key,
        transaction_currency_code,transaction_amount,minor_unit_exponent_snapshot,
        payload_sha256
    ) VALUES (
        'manual','manual_adjustment','RUNTIME-KWD-EVENT','RUNTIME-KWD-IDEMPOTENCY',
        'KWD',1.234,3,pg_catalog.repeat('d',64)
    ) RETURNING source_event_id INTO v_event_precision;

    INSERT INTO private.platform_finance_source_events (
        provider_code,event_type,provider_event_key,idempotency_key,
        transaction_currency_code,transaction_amount,minor_unit_exponent_snapshot,
        payload_sha256
    ) VALUES (
        'manual','manual_adjustment','RUNTIME-JPY-EVENT','RUNTIME-JPY-IDEMPOTENCY',
        'JPY',500,0,pg_catalog.repeat('e',64)
    );

    -- KWD 4th decimal place must fail.
    BEGIN
        INSERT INTO private.platform_finance_source_events (
            provider_code,event_type,provider_event_key,idempotency_key,
            transaction_currency_code,transaction_amount,minor_unit_exponent_snapshot,
            payload_sha256
        ) VALUES (
            'manual','manual_adjustment','RUNTIME-KWD-BAD-AMOUNT','RUNTIME-KWD-BAD-IDEMPOTENCY',
            'KWD',1.2345,3,pg_catalog.repeat('f',64)
        );
        RAISE EXCEPTION 'Expected KWD precision constraint rejection.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    -- KWD amount with a false two-decimal snapshot must fail closed.
    BEGIN
        INSERT INTO private.platform_finance_source_events (
            provider_code,event_type,provider_event_key,idempotency_key,
            transaction_currency_code,transaction_amount,minor_unit_exponent_snapshot,
            payload_sha256
        ) VALUES (
            'manual','manual_adjustment','RUNTIME-KWD-BAD-EXPONENT','RUNTIME-KWD-BAD-EXPONENT-IDEMPOTENCY',
            'KWD',1.23,2,pg_catalog.repeat('1',64)
        );
        RAISE EXCEPTION 'Expected ISO exponent snapshot rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%precision snapshot%' THEN
            RAISE;
        END IF;
    END;

    -- Close is blocked until every journal in the period is posted or voided.
    UPDATE private.platform_finance_journals
       SET status='voided'
     WHERE journal_id=v_journal_stale;

    INSERT INTO private.platform_finance_journals (
        journal_date,period_id,journal_type,
        functional_currency_code,functional_currency_exponent_snapshot,
        description,created_by
    ) VALUES (
        CURRENT_DATE,v_period,'manual','UGX',0,
        'Synthetic unfinished journal for period-close guard',v_maker
    ) RETURNING journal_id INTO v_journal_unbalanced;

    BEGIN
        UPDATE private.platform_finance_periods
           SET status='closed',
               closed_by=v_checker,
               closed_at=pg_catalog.clock_timestamp()
         WHERE period_id=v_period;
        RAISE EXCEPTION 'Expected period close to reject unfinished journals.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%cannot be closed while %journal(s) remain unfinished%' THEN
            RAISE;
        END IF;
    END;

    UPDATE private.platform_finance_journals
       SET status='voided'
     WHERE journal_id=v_journal_unbalanced;

    UPDATE private.platform_finance_periods
       SET status='closed',
           closed_by=v_checker,
           closed_at=pg_catalog.clock_timestamp()
     WHERE period_id=v_period;

    BEGIN
        UPDATE private.platform_finance_periods
           SET closed_at=closed_at + interval '1 second'
         WHERE period_id=v_period;
        RAISE EXCEPTION 'Expected period close metadata immutability rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%closing metadata is immutable%' THEN
            RAISE;
        END IF;
    END;

    UPDATE private.platform_finance_periods
       SET status='locked',
           locked_by=v_checker,
           locked_at=pg_catalog.clock_timestamp()
     WHERE period_id=v_period;

    BEGIN
        UPDATE private.platform_finance_periods
           SET period_end=period_end + 1
         WHERE period_id=v_period;
        RAISE EXCEPTION 'Expected locked period immutability rejection.';
    EXCEPTION WHEN raise_exception THEN
        GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
        IF v_message NOT LIKE '%locked platform accounting period is immutable%' THEN
            RAISE;
        END IF;
    END;

    -- Every successful/synthetic write must have generated audit history.
    SELECT count(*) INTO v_count
      FROM private.platform_finance_audit_log
     WHERE entity_type IN (
         'platform_finance_settings',
         'platform_finance_currencies',
         'platform_finance_exchange_rates',
         'platform_finance_periods',
         'platform_finance_accounts',
         'platform_finance_source_events',
         'platform_finance_journals',
         'platform_finance_journal_lines'
     );

    IF v_count < 20 THEN
        RAISE EXCEPTION 'Expected platform finance audit rows; found %.', v_count;
    END IF;
END;
$runtime$;

ROLLBACK;

\echo 'Platform finance ledger PostgreSQL 17 runtime fixture passed; all synthetic records rolled back.'
