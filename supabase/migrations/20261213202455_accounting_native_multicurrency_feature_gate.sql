-- Finance-Administrator controlled native multicurrency feature gate.
-- All writes remain server-side, permission-checked and audited.

CREATE OR REPLACE FUNCTION public.accounting_get_native_multicurrency_readiness(p_church_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_functional_currency text;
    v_enabled boolean;
    v_latest_open_period_end date;
    v_foreign_currencies text[] := ARRAY[]::text[];
    v_missing_monetary_currencies text[] := ARRAY[]::text[];
    v_missing_closing_rate_currencies text[] := ARRAY[]::text[];
    v_funds_without_fx_mapping jsonb := '[]'::jsonb;
    v_active_fund_count integer := 0;
    v_configured_fund_count integer := 0;
    v_foreign_monetary_account_count integer := 0;
    v_open_position_count integer := 0;
    v_unsettled_valuation_count integer := 0;
    v_blockers jsonb := '[]'::jsonb;
    v_disable_blockers jsonb := '[]'::jsonb;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and church context are required.'
            USING ERRCODE = '42501';
    END IF;

    PERFORM public.assert_church_accounting_permission(
        p_church_id,
        'accounting.settings.manage'
    );

    SELECT s.functional_currency, s.native_multicurrency_journals_enabled
      INTO v_functional_currency, v_enabled
      FROM public.accounting_settings AS s
     WHERE s.church_id = p_church_id
       AND s.setup_completed_at IS NOT NULL;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Church accounting must be initialized first.'
            USING ERRCODE = '55000';
    END IF;

    SELECT pg_catalog.max(period.end_date)
      INTO v_latest_open_period_end
      FROM public.accounting_periods AS period
     WHERE period.church_id = p_church_id
       AND period.status = 'open';

    SELECT COALESCE(pg_catalog.array_agg(currency.currency_code ORDER BY currency.currency_code), ARRAY[]::text[])
      INTO v_foreign_currencies
      FROM public.accounting_church_currencies AS currency
     WHERE currency.church_id = p_church_id
       AND currency.is_enabled IS TRUE
       AND currency.currency_code <> v_functional_currency;

    SELECT COALESCE(pg_catalog.array_agg(required.currency_code ORDER BY required.currency_code), ARRAY[]::text[])
      INTO v_missing_monetary_currencies
      FROM pg_catalog.unnest(v_foreign_currencies) AS required(currency_code)
     WHERE NOT EXISTS (
         SELECT 1
           FROM public.accounting_accounts AS account
          WHERE account.church_id = p_church_id
            AND account.currency_code = required.currency_code
            AND account.is_active IS TRUE
            AND account.is_monetary_account IS TRUE
            AND account.account_type = 'asset'
            AND account.normal_balance = 'debit'
            AND account.allow_direct_posting IS TRUE
            AND account.monetary_account_kind IN ('cash','bank','mobile_money')
     );

    SELECT COALESCE(pg_catalog.count(*)::integer, 0)
      INTO v_foreign_monetary_account_count
      FROM public.accounting_accounts AS account
     WHERE account.church_id = p_church_id
       AND account.currency_code = ANY(v_foreign_currencies)
       AND account.is_active IS TRUE
       AND account.is_monetary_account IS TRUE
       AND account.account_type = 'asset'
       AND account.normal_balance = 'debit'
       AND account.allow_direct_posting IS TRUE
       AND account.monetary_account_kind IN ('cash','bank','mobile_money');

    SELECT COALESCE(pg_catalog.array_agg(required.currency_code ORDER BY required.currency_code), ARRAY[]::text[])
      INTO v_missing_closing_rate_currencies
      FROM pg_catalog.unnest(v_foreign_currencies) AS required(currency_code)
     WHERE v_latest_open_period_end IS NULL
        OR NOT EXISTS (
            SELECT 1
              FROM public.accounting_exchange_rates AS rate
             WHERE rate.church_id = p_church_id
               AND rate.base_currency = required.currency_code
               AND rate.quote_currency = v_functional_currency
               AND rate.rate_type = 'closing'
               AND rate.status = 'approved'
               AND rate.approved_at IS NOT NULL
               AND rate.approved_by IS NOT NULL
               AND rate.effective_date <= v_latest_open_period_end
               AND NOT EXISTS (
                   SELECT 1
                     FROM public.accounting_exchange_rates AS newer
                    WHERE newer.church_id = rate.church_id
                      AND newer.base_currency = rate.base_currency
                      AND newer.quote_currency = rate.quote_currency
                      AND newer.effective_date = rate.effective_date
                      AND newer.rate_type = rate.rate_type
                      AND newer.revision_no > rate.revision_no
               )
        );

    SELECT pg_catalog.count(*)::integer
      INTO v_active_fund_count
      FROM public.accounting_funds AS fund
     WHERE fund.church_id = p_church_id
       AND fund.is_active IS TRUE;

    SELECT pg_catalog.count(*)::integer
      INTO v_configured_fund_count
      FROM public.accounting_funds AS fund
      JOIN public.accounting_fx_account_config AS config
        ON config.church_id = fund.church_id
       AND config.fund_id = fund.id
      JOIN public.accounting_accounts AS realized_gain
        ON realized_gain.church_id = config.church_id
       AND realized_gain.id = config.realized_gain_account_id
      JOIN public.accounting_accounts AS realized_loss
        ON realized_loss.church_id = config.church_id
       AND realized_loss.id = config.realized_loss_account_id
      JOIN public.accounting_accounts AS unrealized_gain
        ON unrealized_gain.church_id = config.church_id
       AND unrealized_gain.id = config.unrealized_gain_account_id
      JOIN public.accounting_accounts AS unrealized_loss
        ON unrealized_loss.church_id = config.church_id
       AND unrealized_loss.id = config.unrealized_loss_account_id
     WHERE fund.church_id = p_church_id
       AND fund.is_active IS TRUE
       AND realized_gain.is_active IS TRUE
       AND realized_gain.allow_direct_posting IS TRUE
       AND realized_gain.account_type = 'income'
       AND realized_gain.normal_balance = 'credit'
       AND realized_gain.currency_code = v_functional_currency
       AND realized_loss.is_active IS TRUE
       AND realized_loss.allow_direct_posting IS TRUE
       AND realized_loss.account_type = 'expense'
       AND realized_loss.normal_balance = 'debit'
       AND realized_loss.currency_code = v_functional_currency
       AND unrealized_gain.is_active IS TRUE
       AND unrealized_gain.allow_direct_posting IS TRUE
       AND unrealized_gain.account_type = 'income'
       AND unrealized_gain.normal_balance = 'credit'
       AND unrealized_gain.currency_code = v_functional_currency
       AND unrealized_loss.is_active IS TRUE
       AND unrealized_loss.allow_direct_posting IS TRUE
       AND unrealized_loss.account_type = 'expense'
       AND unrealized_loss.normal_balance = 'debit'
       AND unrealized_loss.currency_code = v_functional_currency;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object('fund_id', missing.fund_id, 'fund_code', missing.fund_code, 'fund_name', missing.fund_name)
            ORDER BY missing.fund_code
        ),
        '[]'::jsonb
    )
      INTO v_funds_without_fx_mapping
      FROM (
          SELECT fund.id AS fund_id, fund.fund_code, fund.fund_name
            FROM public.accounting_funds AS fund
           WHERE fund.church_id = p_church_id
             AND fund.is_active IS TRUE
             AND NOT EXISTS (
                 SELECT 1
                   FROM public.accounting_fx_account_config AS config
                   JOIN public.accounting_accounts AS realized_gain
                     ON realized_gain.church_id = config.church_id
                    AND realized_gain.id = config.realized_gain_account_id
                   JOIN public.accounting_accounts AS realized_loss
                     ON realized_loss.church_id = config.church_id
                    AND realized_loss.id = config.realized_loss_account_id
                   JOIN public.accounting_accounts AS unrealized_gain
                     ON unrealized_gain.church_id = config.church_id
                    AND unrealized_gain.id = config.unrealized_gain_account_id
                   JOIN public.accounting_accounts AS unrealized_loss
                     ON unrealized_loss.church_id = config.church_id
                    AND unrealized_loss.id = config.unrealized_loss_account_id
                  WHERE config.church_id = fund.church_id
                    AND config.fund_id = fund.id
                    AND realized_gain.is_active IS TRUE
                    AND realized_gain.allow_direct_posting IS TRUE
                    AND realized_gain.account_type = 'income'
                    AND realized_gain.normal_balance = 'credit'
                    AND realized_gain.currency_code = v_functional_currency
                    AND realized_loss.is_active IS TRUE
                    AND realized_loss.allow_direct_posting IS TRUE
                    AND realized_loss.account_type = 'expense'
                    AND realized_loss.normal_balance = 'debit'
                    AND realized_loss.currency_code = v_functional_currency
                    AND unrealized_gain.is_active IS TRUE
                    AND unrealized_gain.allow_direct_posting IS TRUE
                    AND unrealized_gain.account_type = 'income'
                    AND unrealized_gain.normal_balance = 'credit'
                    AND unrealized_gain.currency_code = v_functional_currency
                    AND unrealized_loss.is_active IS TRUE
                    AND unrealized_loss.allow_direct_posting IS TRUE
                    AND unrealized_loss.account_type = 'expense'
                    AND unrealized_loss.normal_balance = 'debit'
                    AND unrealized_loss.currency_code = v_functional_currency
             )
      ) AS missing;

    SELECT pg_catalog.count(*)::integer
      INTO v_open_position_count
      FROM public.accounting_fx_account_fund_positions AS position
     WHERE position.church_id = p_church_id
       AND (
           position.native_balance <> 0
           OR position.functional_carrying_amount <> 0
       );

    SELECT pg_catalog.count(*)::integer
      INTO v_unsettled_valuation_count
      FROM public.accounting_fx_valuation_runs AS run
     WHERE run.church_id = p_church_id
       AND run.status IN ('draft','calculated','submitted','approved','journal_created');

    IF pg_catalog.cardinality(v_foreign_currencies) = 0 THEN
        v_blockers := v_blockers || pg_catalog.jsonb_build_array(
            'Enable at least one foreign currency before activating native-currency journals.'
        );
    END IF;
    IF pg_catalog.cardinality(v_missing_monetary_currencies) > 0 THEN
        v_blockers := v_blockers || pg_catalog.jsonb_build_array(
            'Configure an active, direct-posting monetary asset account for each foreign currency.'
        );
    END IF;
    IF v_latest_open_period_end IS NULL THEN
        v_blockers := v_blockers || pg_catalog.jsonb_build_array(
            'At least one open accounting period is required to determine the closing-rate horizon.'
        );
    END IF;
    IF pg_catalog.cardinality(v_missing_closing_rate_currencies) > 0 THEN
        v_blockers := v_blockers || pg_catalog.jsonb_build_array(
            'Add independently approved closing exchange rates from every enabled foreign currency to the functional currency.'
        );
    END IF;
    IF v_active_fund_count = 0 THEN
        v_blockers := v_blockers || pg_catalog.jsonb_build_array(
            'Create at least one active accounting fund before enabling FX valuation.'
        );
    ELSIF v_configured_fund_count <> v_active_fund_count THEN
        v_blockers := v_blockers || pg_catalog.jsonb_build_array(
            'Configure valid realized and unrealized gain/loss accounts for every active fund.'
        );
    END IF;

    IF v_open_position_count > 0 THEN
        v_disable_blockers := v_disable_blockers || pg_catalog.jsonb_build_array(
            'Settle or clear every non-zero foreign-currency position before disabling native multicurrency.'
        );
    END IF;
    IF v_unsettled_valuation_count > 0 THEN
        v_disable_blockers := v_disable_blockers || pg_catalog.jsonb_build_array(
            'Complete, cancel or reverse all unfinished FX valuation runs before disabling native multicurrency.'
        );
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'enabled', v_enabled,
        'functional_currency', v_functional_currency,
        'enabled_foreign_currencies', to_jsonb(v_foreign_currencies),
        'latest_open_period_end', v_latest_open_period_end,
        'foreign_monetary_account_count', v_foreign_monetary_account_count,
        'missing_monetary_account_currencies', to_jsonb(v_missing_monetary_currencies),
        'missing_closing_rate_currencies', to_jsonb(v_missing_closing_rate_currencies),
        'active_fund_count', v_active_fund_count,
        'configured_fx_fund_count', v_configured_fund_count,
        'funds_without_valid_fx_mapping', v_funds_without_fx_mapping,
        'nonzero_fx_position_count', v_open_position_count,
        'unsettled_fx_valuation_count', v_unsettled_valuation_count,
        'can_enable', pg_catalog.jsonb_array_length(v_blockers) = 0,
        'enable_blockers', v_blockers,
        'can_disable', pg_catalog.jsonb_array_length(v_disable_blockers) = 0,
        'disable_blockers', v_disable_blockers
    );
END;
$function$;


ALTER FUNCTION public.accounting_get_native_multicurrency_readiness(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_get_native_multicurrency_readiness(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.accounting_get_native_multicurrency_readiness(uuid) TO authenticated;
COMMENT ON FUNCTION public.accounting_get_native_multicurrency_readiness(uuid) IS
'Returns the current native-multicurrency feature state and server-calculated blockers. Requires accounting.settings.manage and exposes no user or account secrets.';

CREATE OR REPLACE FUNCTION public.accounting_set_native_multicurrency_journals_enabled(p_church_id uuid, p_enabled boolean, p_reason text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_previous_enabled boolean;
    v_readiness jsonb;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL OR p_enabled IS NULL THEN
        RAISE EXCEPTION 'Authentication, church and a feature-gate state are required.'
            USING ERRCODE = '22023';
    END IF;

    IF p_reason IS NULL OR pg_catalog.length(pg_catalog.btrim(p_reason)) < 10
       OR pg_catalog.length(pg_catalog.btrim(p_reason)) > 500 THEN
        RAISE EXCEPTION 'Enter an activation/deactivation reason of 10 to 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_church_id::text, 0)
    );

    PERFORM public.assert_church_accounting_permission(
        p_church_id,
        'accounting.settings.manage'
    );

    SELECT s.native_multicurrency_journals_enabled
      INTO v_previous_enabled
      FROM public.accounting_settings AS s
     WHERE s.church_id = p_church_id
       AND s.setup_completed_at IS NOT NULL
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Church accounting must be initialized first.'
            USING ERRCODE = '55000';
    END IF;

    IF v_previous_enabled = p_enabled THEN
        RAISE EXCEPTION 'Native multicurrency is already %.',
            CASE WHEN p_enabled THEN 'enabled' ELSE 'disabled' END
            USING ERRCODE = '55000';
    END IF;

    v_readiness := public.accounting_get_native_multicurrency_readiness(p_church_id);

    IF p_enabled AND COALESCE((v_readiness->>'can_enable')::boolean, false) IS NOT TRUE THEN
        RAISE EXCEPTION 'Native multicurrency cannot be enabled yet. Complete the prerequisites shown in Accounting readiness.'
            USING ERRCODE = '55000',
                  DETAIL = COALESCE(v_readiness->'enable_blockers', '[]'::jsonb)::text;
    END IF;

    IF NOT p_enabled AND COALESCE((v_readiness->>'can_disable')::boolean, false) IS NOT TRUE THEN
        RAISE EXCEPTION 'Native multicurrency cannot be disabled while foreign-currency balances or unfinished valuations remain.'
            USING ERRCODE = '55000',
                  DETAIL = COALESCE(v_readiness->'disable_blockers', '[]'::jsonb)::text;
    END IF;

    UPDATE public.accounting_settings
       SET native_multicurrency_journals_enabled = p_enabled
     WHERE church_id = p_church_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    )
    VALUES (
        p_church_id,
        v_actor,
        CASE WHEN p_enabled THEN 'native_multicurrency_journals_enabled' ELSE 'native_multicurrency_journals_disabled' END,
        'accounting_settings',
        p_church_id,
        CASE WHEN p_enabled THEN 'Native multicurrency journals feature gate enabled.' ELSE 'Native multicurrency journals feature gate disabled.' END,
        pg_catalog.jsonb_build_object(
            'previous_enabled', v_previous_enabled,
            'enabled', p_enabled,
            'reason', pg_catalog.btrim(p_reason),
            'readiness', v_readiness
        )
    );

    RETURN p_enabled;
END;
$function$;


ALTER FUNCTION public.accounting_set_native_multicurrency_journals_enabled(uuid, boolean, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_set_native_multicurrency_journals_enabled(uuid, boolean, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.accounting_set_native_multicurrency_journals_enabled(uuid, boolean, text) TO authenticated;
COMMENT ON FUNCTION public.accounting_set_native_multicurrency_journals_enabled(uuid, boolean, text) IS
'Finance Administrator-only audited native multicurrency feature gate. Rechecks currency accounts, approved closing rates and fund FX mappings before enabling; blocks disabling while non-zero FX positions or unfinished valuation runs exist.';
