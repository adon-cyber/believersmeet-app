-- STAGING LIVE CURRENCY/FX ACCOUNT GUARD FUNCTION SNAPSHOT
-- Reference only; not an executable migration. Captured 2026-12-14.
-- The functions in this file are internal trigger/guard helpers.

-- accounting_guard_account_currency()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_guard_account_currency()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_functional text;
BEGIN
    SELECT s.functional_currency INTO v_functional
      FROM public.accounting_settings s
     WHERE s.church_id=NEW.church_id AND s.setup_completed_at IS NOT NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Initialized Accounting settings are required for an account denomination.' USING ERRCODE='55000';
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

-- accounting_guard_currency_disable_account_dependency()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_guard_currency_disable_account_dependency()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF OLD.is_enabled IS TRUE AND NEW.is_enabled IS FALSE
       AND EXISTS (
          SELECT 1 FROM public.accounting_accounts a
          WHERE a.church_id=OLD.church_id AND a.currency_code=OLD.currency_code
       ) THEN
        RAISE EXCEPTION 'A church currency cannot be disabled while a ledger account uses it. Re-denominate through a controlled migration or retain the currency enabled.'
            USING ERRCODE='55000';
    END IF;
    RETURN NEW;
END;
$function$
;

ALTER FUNCTION public.accounting_guard_currency_disable_account_dependency() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_currency_disable_account_dependency() FROM PUBLIC, anon, authenticated, service_role;

-- accounting_guard_enabled_currency_settings()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_guard_enabled_currency_settings()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF NEW.functional_currency IS DISTINCT FROM OLD.functional_currency
       AND NOT EXISTS (
          SELECT 1 FROM public.accounting_church_currencies cc
          WHERE cc.church_id=NEW.church_id
            AND cc.currency_code=NEW.functional_currency
            AND cc.is_enabled IS TRUE
       ) THEN
        RAISE EXCEPTION 'A functional currency must already be enabled for this church.'
            USING ERRCODE='23514';
    END IF;

    IF NEW.reporting_currency IS NOT NULL
       AND NOT EXISTS (
          SELECT 1 FROM public.accounting_church_currencies cc
          WHERE cc.church_id=NEW.church_id
            AND cc.currency_code=NEW.reporting_currency
            AND cc.is_enabled IS TRUE
       ) THEN
        RAISE EXCEPTION 'A reporting currency must be enabled for this church.'
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$function$
;

ALTER FUNCTION public.accounting_guard_enabled_currency_settings() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_enabled_currency_settings() FROM PUBLIC, anon, authenticated, service_role;

-- accounting_guard_fx_position()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_guard_fx_position()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_functional text; v_monetary boolean; v_kind text; v_account_currency text;
BEGIN
    SELECT s.functional_currency INTO v_functional
      FROM public.accounting_settings s
     WHERE s.church_id=NEW.church_id AND s.setup_completed_at IS NOT NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'Initialized Accounting settings are required for an FX position.' USING ERRCODE='55000'; END IF;
    SELECT a.is_monetary_account,a.monetary_account_kind,a.currency_code
      INTO v_monetary,v_kind,v_account_currency
      FROM public.accounting_accounts a
     WHERE a.church_id=NEW.church_id AND a.id=NEW.ledger_account_id;
    IF NOT FOUND OR v_monetary IS NOT TRUE
       OR v_kind NOT IN ('cash','bank','mobile_money')
       OR v_account_currency IS DISTINCT FROM NEW.currency_code
       OR NEW.currency_code IS NOT DISTINCT FROM v_functional THEN
       RAISE EXCEPTION 'FX positions require a foreign-currency cash/bank/mobile-money GL account; transaction posting RPCs validate active status except controlled historical reversals.' USING ERRCODE='23514';
    END IF;
    IF NOT EXISTS (
       SELECT 1 FROM public.accounting_church_currencies cc
       JOIN public.accounting_currency_catalog c ON c.currency_code=cc.currency_code
       WHERE cc.church_id=NEW.church_id AND cc.currency_code=NEW.currency_code
         AND cc.is_enabled IS TRUE AND c.is_current IS TRUE AND c.is_platform_supported IS TRUE
    ) THEN
       RAISE EXCEPTION 'FX position currency must remain enabled and supported for the church.' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$function$
;

ALTER FUNCTION public.accounting_guard_fx_position() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_fx_position() FROM PUBLIC, anon, authenticated, service_role;

-- accounting_seed_initial_functional_currency()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_seed_initial_functional_currency()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_currency_catalog c
        WHERE c.currency_code=NEW.functional_currency
          AND c.is_current IS TRUE AND c.is_platform_supported IS TRUE
    ) THEN
        RAISE EXCEPTION 'Initial functional currency is not a current supported accounting currency.'
            USING ERRCODE='22023';
    END IF;

    INSERT INTO public.accounting_church_currencies(
        church_id,currency_code,is_enabled,enabled_by,enabled_at
    ) VALUES (
        NEW.church_id,NEW.functional_currency,TRUE,auth.uid(),pg_catalog.clock_timestamp()
    ) ON CONFLICT (church_id,currency_code) DO NOTHING;
    RETURN NEW;
END;
$function$
;

ALTER FUNCTION public.accounting_seed_initial_functional_currency() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_seed_initial_functional_currency() FROM PUBLIC, anon, authenticated, service_role;
