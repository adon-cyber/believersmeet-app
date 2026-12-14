-- CANDIDATE FIX: allow secure initialization to create starter system accounts.
-- Found during disposable Neon validation on 2026-12-14.
-- The current live Staging guard requires setup_completed_at IS NOT NULL,
-- while initialize_church_accounting sets that timestamp only after it creates
-- the starter chart. This prevents fresh Accounting initialization.
--
-- SAFETY DESIGN:
-- 1. Only initialize_church_accounting sets a transaction-local private flag.
-- 2. The guard permits pre-completion inserts only while that flag is on AND
--    the inserted account is a system account.
-- 3. The existing guard still fills/validates the church functional currency,
--    monetary classification, direct-posting and account-type rules.
-- 4. The initializer turns the flag off immediately after the starter chart.
--
-- This file is for disposable Neon validation only. Do not apply to Staging
-- or Production until reviewed, tested and released through a separate PR.

CREATE OR REPLACE FUNCTION public.accounting_guard_account_currency()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_functional text;
    v_setup_completed boolean;
    v_setup_bootstrap boolean := COALESCE(
        pg_catalog.current_setting('app.accounting_setup_in_progress', true), ''
    ) = 'on';
BEGIN
    SELECT s.functional_currency, (s.setup_completed_at IS NOT NULL)
      INTO v_functional, v_setup_completed
      FROM public.accounting_settings s
     WHERE s.church_id=NEW.church_id;
    IF NOT FOUND
       OR (
            v_setup_completed IS NOT TRUE
            AND NOT (v_setup_bootstrap AND NEW.is_system_account IS TRUE)
       ) THEN
        RAISE EXCEPTION 'Initialized Accounting settings are required unless the secure initializer is seeding system accounts.' USING ERRCODE='55000';
    END IF;

    IF NEW.currency_code IS NULL THEN
        NEW.currency_code:=v_functional;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_church_currencies cc
        JOIN public.accounting_currency_catalog c ON c.currency_code=cc.currency_code
        WHERE cc.church_id=NEW.church_id AND cc.currency_code=NEW.currency_code
          AND cc.is_enabled IS TRUE AND c.is_current IS TRUE AND c.is_platform_supported IS TRUE
    ) THEN
        RAISE EXCEPTION 'Account currency must be a current platform-supported currency enabled for this church.' USING ERRCODE='23514';
    END IF;

    IF NEW.currency_code IS DISTINCT FROM v_functional
       AND (NEW.is_monetary_account IS NOT TRUE
            OR NEW.account_type<>'asset'
            OR NEW.normal_balance<>'debit'
            OR NEW.allow_direct_posting IS NOT TRUE
            OR NEW.monetary_account_kind IS NULL
            OR NEW.monetary_account_kind NOT IN ('cash','bank','mobile_money')) THEN
        RAISE EXCEPTION 'Foreign denomination is permitted only on explicitly classified direct-posting cash, bank or mobile-money asset accounts.' USING ERRCODE='23514';
    END IF;

    IF NEW.is_monetary_account IS TRUE
       AND (NEW.account_type<>'asset' OR NEW.normal_balance<>'debit'
            OR NEW.allow_direct_posting IS NOT TRUE
            OR NEW.monetary_account_kind IS NULL
            OR NEW.monetary_account_kind NOT IN ('cash','bank','mobile_money')) THEN
        RAISE EXCEPTION 'A monetary account must be an active-designated, debit-normal, direct-posting cash/bank/mobile-money asset.' USING ERRCODE='23514';
    END IF;

    IF NEW.is_monetary_account IS NOT TRUE AND NEW.currency_code IS DISTINCT FROM v_functional THEN
        RAISE EXCEPTION 'Non-monetary accounts must remain in the church functional currency.' USING ERRCODE='23514';
    END IF;

    IF TG_OP='UPDATE' AND NEW.currency_code IS DISTINCT FROM OLD.currency_code
       AND EXISTS (
          SELECT 1 FROM public.accounting_journal_lines l
          WHERE l.church_id=OLD.church_id AND l.account_id=OLD.id
       ) THEN
        RAISE EXCEPTION 'An account denomination cannot change after any journal-line history exists.' USING ERRCODE='55000';
    END IF;

    RETURN NEW;
END;
$function$
;

ALTER FUNCTION public.accounting_guard_account_currency() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_account_currency() FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.initialize_church_accounting(p_church_id uuid, p_functional_currency text DEFAULT 'UGX'::text, p_timezone_name text DEFAULT 'Africa/Kampala'::text, p_fiscal_year_start_month smallint DEFAULT 1)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor_id UUID := auth.uid();
    v_currency TEXT := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_functional_currency, '')));
    v_timezone TEXT := pg_catalog.btrim(COALESCE(p_timezone_name, ''));
    v_fiscal_month SMALLINT := p_fiscal_year_start_month;
    v_local_today DATE;
    v_fiscal_year_start_year INTEGER;
    v_fiscal_year_start DATE;
    v_month_start DATE;
    v_next_month_start DATE;
    v_month_offset INTEGER;
    v_period_count INTEGER := 0;
    v_account_count INTEGER := 0;
    v_default_fund_id UUID;
    v_parent_account_id UUID;
    v_created_account_id UUID;
    v_seed RECORD;
    v_initialized_at TIMESTAMPTZ;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
    END IF;

    IF p_church_id IS NULL THEN
        RAISE EXCEPTION 'Church is required' USING ERRCODE = '22023';
    END IF;

    IF v_currency !~ '^[A-Z]{3}$' THEN
        RAISE EXCEPTION 'Functional currency must be a three-letter uppercase currency code' USING ERRCODE = '22023';
    END IF;

    IF v_timezone = ''
       OR NOT EXISTS (
            SELECT 1
            FROM pg_catalog.pg_timezone_names tz
            WHERE tz.name = v_timezone
       ) THEN
        RAISE EXCEPTION 'A valid PostgreSQL timezone name is required' USING ERRCODE = '22023';
    END IF;

    IF v_fiscal_month IS NULL OR v_fiscal_month NOT BETWEEN 1 AND 12 THEN
        RAISE EXCEPTION 'Fiscal year start month must be between 1 and 12' USING ERRCODE = '22023';
    END IF;

    -- Use the same per-church advisory lock convention as Migration 002.
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_church_id::TEXT, 0)
    );

    -- Recheck authorization after the lock and hold the actor's membership
    -- and church rows stable until this transaction commits.
    PERFORM public.assert_church_accounting_permission(
        p_church_id,
        'accounting.settings.manage'
    );

    -- Refuse any pre-existing/partial configuration. The setup is atomic:
    -- callers must not silently merge a partially configured church.
    IF EXISTS (
        SELECT 1 FROM public.accounting_settings WHERE church_id = p_church_id
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_periods WHERE church_id = p_church_id
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_departments WHERE church_id = p_church_id
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_funds WHERE church_id = p_church_id
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_accounts WHERE church_id = p_church_id
    ) THEN
        RAISE EXCEPTION 'Accounting configuration already exists or is incomplete; use the reviewed recovery process instead of reinitializing' USING ERRCODE = '23505';
    END IF;

    INSERT INTO public.accounting_settings (
        church_id,
        functional_currency,
        timezone_name,
        fiscal_year_start_month
    )
    VALUES (
        p_church_id,
        v_currency,
        v_timezone,
        v_fiscal_month
    );

    INSERT INTO public.accounting_funds (
        church_id,
        fund_code,
        fund_name,
        fund_type,
        is_default,
        is_active
    )
    VALUES (
        p_church_id,
        'UNRESTRICTED',
        'Unrestricted General Fund',
        'unrestricted',
        TRUE,
        TRUE
    )
    RETURNING id INTO v_default_fund_id;

    -- The trigger permits pre-completion inserts only while this private,
    -- transaction-local flag is active and the row is a system account.
    PERFORM pg_catalog.set_config(
        'app.accounting_setup_in_progress', 'on', TRUE
    );

    -- Starter chart of accounts. Group accounts are non-postable. Churches
    -- can add their actual bank/mobile-money subaccounts through secure RPCs.
    FOR v_seed IN
        SELECT *
        FROM (
            VALUES
                (10, '1000', 'Assets', 'asset', 'debit', NULL::TEXT, FALSE),
                (20, '1100', 'Cash and Cash Equivalents', 'asset', 'debit', '1000', FALSE),
                (30, '1110', 'Cash on Hand', 'asset', 'debit', '1100', TRUE),
                (40, '1120', 'Bank Accounts', 'asset', 'debit', '1100', FALSE),
                (50, '1130', 'Mobile Money Accounts', 'asset', 'debit', '1100', FALSE),
                (60, '1200', 'Receivables', 'asset', 'debit', '1000', FALSE),
                (70, '1210', 'Accounts Receivable', 'asset', 'debit', '1200', TRUE),

                (80, '2000', 'Liabilities', 'liability', 'credit', NULL::TEXT, FALSE),
                (90, '2100', 'Current Liabilities', 'liability', 'credit', '2000', FALSE),
                (100, '2110', 'Accounts Payable', 'liability', 'credit', '2100', TRUE),
                (110, '2120', 'Accrued Expenses Payable', 'liability', 'credit', '2100', TRUE),
                (120, '2200', 'Other Liabilities', 'liability', 'credit', '2000', FALSE),
                (130, '2210', 'Deferred Income', 'liability', 'credit', '2200', TRUE),

                (140, '3000', 'Net Assets', 'net_assets', 'credit', NULL::TEXT, FALSE),
                (150, '3100', 'Net Assets Without Donor Restrictions', 'net_assets', 'credit', '3000', TRUE),
                (160, '3200', 'Net Assets With Donor Restrictions', 'net_assets', 'credit', '3000', TRUE),
                (170, '3300', 'Board-Designated Net Assets', 'net_assets', 'credit', '3000', TRUE),

                (180, '4000', 'Income', 'income', 'credit', NULL::TEXT, FALSE),
                (190, '4100', 'Tithes', 'income', 'credit', '4000', TRUE),
                (200, '4200', 'Offerings', 'income', 'credit', '4000', TRUE),
                (210, '4300', 'Donations and Gifts', 'income', 'credit', '4000', TRUE),
                (220, '4400', 'Other Income', 'income', 'credit', '4000', TRUE),

                (230, '5000', 'Expenses', 'expense', 'debit', NULL::TEXT, FALSE),
                (240, '5100', 'Staff and Ministry Personnel Costs', 'expense', 'debit', '5000', TRUE),
                (250, '5200', 'Ministry Programmes', 'expense', 'debit', '5000', FALSE),
                (260, '5210', 'Worship and Music Ministry', 'expense', 'debit', '5200', TRUE),
                (270, '5220', 'Youth and Children Ministry', 'expense', 'debit', '5200', TRUE),
                (280, '5230', 'Missions and Outreach', 'expense', 'debit', '5200', TRUE),
                (290, '5300', 'Facilities and Operations', 'expense', 'debit', '5000', FALSE),
                (300, '5310', 'Utilities', 'expense', 'debit', '5300', TRUE),
                (310, '5320', 'Building and Maintenance', 'expense', 'debit', '5300', TRUE),
                (320, '5400', 'Administration and Office', 'expense', 'debit', '5000', TRUE),
                (330, '5500', 'Benevolence and Community Care', 'expense', 'debit', '5000', TRUE),
                (340, '5600', 'Depreciation', 'expense', 'debit', '5000', TRUE)
        ) AS seed(
            sort_order,
            account_code,
            account_name,
            account_type,
            normal_balance,
            parent_account_code,
            allow_direct_posting
        )
        ORDER BY sort_order
    LOOP
        v_parent_account_id := NULL;

        IF v_seed.parent_account_code IS NOT NULL THEN
            SELECT a.id
              INTO v_parent_account_id
              FROM public.accounting_accounts AS a
             WHERE a.church_id = p_church_id
               AND a.account_code = v_seed.parent_account_code;

            IF v_parent_account_id IS NULL THEN
                RAISE EXCEPTION 'Starter chart parent account % was not created', v_seed.parent_account_code;
            END IF;
        END IF;

        INSERT INTO public.accounting_accounts (
            church_id,
            account_code,
            account_name,
            account_type,
            normal_balance,
            parent_account_id,
            description,
            allow_direct_posting,
            is_system_account,
            is_active
        )
        VALUES (
            p_church_id,
            v_seed.account_code,
            v_seed.account_name,
            v_seed.account_type,
            v_seed.normal_balance,
            v_parent_account_id,
            'BelieversMeet standard starter chart of accounts.',
            v_seed.allow_direct_posting,
            TRUE,
            TRUE
        )
        RETURNING id INTO v_created_account_id;

        v_account_count := v_account_count + 1;
    END LOOP;

    PERFORM pg_catalog.set_config(
        'app.accounting_setup_in_progress', 'off', TRUE
    );

    -- Create the twelve monthly posting periods for the fiscal year that
    -- contains today's date in the church's configured timezone.
    v_local_today := (pg_catalog.clock_timestamp() AT TIME ZONE v_timezone)::DATE;
    v_fiscal_year_start_year := pg_catalog.date_part('year', v_local_today)::INTEGER;

    IF pg_catalog.date_part('month', v_local_today)::INTEGER < v_fiscal_month THEN
        v_fiscal_year_start_year := v_fiscal_year_start_year - 1;
    END IF;

    v_fiscal_year_start := pg_catalog.make_date(
        v_fiscal_year_start_year,
        v_fiscal_month,
        1
    );

    FOR v_month_offset IN 0..11 LOOP
        v_month_start := (
            v_fiscal_year_start
            + pg_catalog.make_interval(months => v_month_offset)
        )::DATE;

        v_next_month_start := (
            v_fiscal_year_start
            + pg_catalog.make_interval(months => v_month_offset + 1)
        )::DATE;

        INSERT INTO public.accounting_periods (
            church_id,
            period_code,
            period_name,
            period_type,
            start_date,
            end_date,
            status
        )
        VALUES (
            p_church_id,
            pg_catalog.to_char(v_month_start, 'YYYY-MM'),
            pg_catalog.to_char(v_month_start, 'FMMonth YYYY'),
            'monthly',
            v_month_start,
            v_next_month_start - 1,
            'open'
        );

        v_period_count := v_period_count + 1;
    END LOOP;

    v_initialized_at := pg_catalog.clock_timestamp();

    UPDATE public.accounting_settings
       SET setup_completed_at = v_initialized_at,
           setup_completed_by = v_actor_id
     WHERE church_id = p_church_id;

    INSERT INTO public.accounting_audit_log (
        church_id,
        actor_user_id,
        action,
        entity_type,
        entity_id,
        description,
        metadata
    )
    VALUES (
        p_church_id,
        v_actor_id,
        'initialized',
        'church_setup',
        p_church_id,
        'Church accounting environment initialized.',
        pg_catalog.jsonb_build_object(
            'functional_currency', v_currency,
            'timezone_name', v_timezone,
            'fiscal_year_start_month', v_fiscal_month,
            'fiscal_year_start', v_fiscal_year_start,
            'fiscal_year_end', (v_fiscal_year_start + pg_catalog.make_interval(months => 12))::DATE - 1,
            'default_fund_id', v_default_fund_id,
            'accounts_created', v_account_count,
            'periods_created', v_period_count
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'church_id', p_church_id,
        'initialized', TRUE,
        'initialized_at', v_initialized_at,
        'functional_currency', v_currency,
        'timezone_name', v_timezone,
        'fiscal_year_start_month', v_fiscal_month,
        'fiscal_year_start', v_fiscal_year_start,
        'fiscal_year_end', (v_fiscal_year_start + pg_catalog.make_interval(months => 12))::DATE - 1,
        'default_fund_id', v_default_fund_id,
        'accounts_created', v_account_count,
        'periods_created', v_period_count
    );
END;
$function$
;

ALTER FUNCTION public.initialize_church_accounting(uuid, text, text, smallint) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.initialize_church_accounting(uuid, text, text, smallint) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.initialize_church_accounting(uuid, text, text, smallint) TO authenticated;
