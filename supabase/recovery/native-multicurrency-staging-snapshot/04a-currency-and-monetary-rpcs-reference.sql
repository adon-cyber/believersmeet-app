-- STAGING LIVE CURRENCY AND MONETARY ACCOUNT RPC SNAPSHOT
-- Reference only; not an executable migration. Captured 2026-12-14.

-- accounting_configure_monetary_account(p_church_id uuid, p_account_id uuid, p_currency_code text, p_monetary_kind text, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_configure_monetary_account(p_church_id uuid, p_account_id uuid, p_currency_code text, p_monetary_kind text, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_currency text:=pg_catalog.upper(pg_catalog.btrim(p_currency_code));
        v_kind text:=pg_catalog.lower(pg_catalog.btrim(p_monetary_kind));
        v_functional text; v_old_currency text; v_old_kind text; v_old_monetary boolean;
        v_account_type text; v_normal_balance text; v_direct boolean; v_active boolean;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL OR p_account_id IS NULL THEN
        RAISE EXCEPTION 'Authentication, church and account are required.' USING ERRCODE='42501';
    END IF;
    IF v_currency IS NULL OR v_kind IS NULL OR v_kind NOT IN ('cash','bank','mobile_money') THEN
        RAISE EXCEPTION 'Select a supported currency and account kind: cash, bank or mobile_money.' USING ERRCODE='22023';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'A reason of 10 to 500 characters is required.' USING ERRCODE='22023';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::text,0));
    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.accounts.currency.manage');

    SELECT s.functional_currency INTO v_functional
      FROM public.accounting_settings s
     WHERE s.church_id=p_church_id AND s.setup_completed_at IS NOT NULL FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Church accounting is not initialized.' USING ERRCODE='55000'; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_church_currencies cc
        JOIN public.accounting_currency_catalog c ON c.currency_code=cc.currency_code
        WHERE cc.church_id=p_church_id AND cc.currency_code=v_currency
          AND cc.is_enabled IS TRUE AND c.is_current IS TRUE AND c.is_platform_supported IS TRUE
    ) THEN
        RAISE EXCEPTION 'Account currency must be enabled and platform-supported for this church.' USING ERRCODE='23514';
    END IF;

    SELECT a.currency_code,a.monetary_account_kind,a.is_monetary_account,
           a.account_type,a.normal_balance,a.allow_direct_posting,a.is_active
      INTO v_old_currency,v_old_kind,v_old_monetary,v_account_type,v_normal_balance,v_direct,v_active
      FROM public.accounting_accounts a
     WHERE a.church_id=p_church_id AND a.id=p_account_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Ledger account was not found in this church.' USING ERRCODE='P0002'; END IF;
    IF v_active IS NOT TRUE OR v_account_type<>'asset' OR v_normal_balance<>'debit' OR v_direct IS NOT TRUE THEN
        RAISE EXCEPTION 'Only an active, direct-posting, debit-normal asset account can be configured as cash/bank/mobile money.' USING ERRCODE='23514';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.accounting_journal_lines l
        WHERE l.church_id=p_church_id AND l.account_id=p_account_id
    ) AND v_currency IS DISTINCT FROM v_old_currency THEN
        RAISE EXCEPTION 'An account denomination cannot change after journal-line history exists. Create a new ledger subaccount instead.' USING ERRCODE='55000';
    END IF;

    UPDATE public.accounting_accounts
       SET currency_code=v_currency,is_monetary_account=TRUE,monetary_account_kind=v_kind
     WHERE church_id=p_church_id AND id=p_account_id;

    IF v_old_currency IS DISTINCT FROM v_currency OR v_old_monetary IS DISTINCT FROM TRUE
       OR v_old_kind IS DISTINCT FROM v_kind THEN
        INSERT INTO public.accounting_audit_log(
            church_id,actor_user_id,action,entity_type,entity_id,description,metadata
        ) VALUES(
            p_church_id,v_actor,'monetary_account_configured','account',p_account_id,
            'Ledger account configured as a monetary cash/bank/mobile-money account. Reason: '||pg_catalog.btrim(p_reason),
            pg_catalog.jsonb_build_object('old_currency',v_old_currency,'new_currency',v_currency,
              'old_is_monetary_account',v_old_monetary,'new_is_monetary_account',TRUE,
              'old_monetary_account_kind',v_old_kind,'new_monetary_account_kind',v_kind,
              'functional_currency',v_functional,'reason',pg_catalog.btrim(p_reason))
        );
    END IF;
END;
$function$
;

ALTER FUNCTION public.accounting_configure_monetary_account(uuid, uuid, text, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_configure_monetary_account(uuid, uuid, text, text, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_configure_monetary_account(uuid, uuid, text, text, text) TO authenticated;

-- accounting_disable_church_currency(p_church_id uuid, p_currency_code text, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_disable_church_currency(p_church_id uuid, p_currency_code text, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_code text:=pg_catalog.upper(pg_catalog.btrim(p_currency_code));
        v_functional text; v_reporting text;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and church are required.' USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'A reason of 10 to 500 characters is required.' USING ERRCODE='22023';
    END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::text,0));
    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.currencies.manage');

    SELECT s.functional_currency,s.reporting_currency INTO v_functional,v_reporting
      FROM public.accounting_settings s WHERE s.church_id=p_church_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Church accounting has not been initialized.' USING ERRCODE='55000'; END IF;
    IF v_code=v_functional OR v_code=v_reporting THEN
        RAISE EXCEPTION 'A church functional or reporting currency cannot be disabled.' USING ERRCODE='55000';
    END IF;
    IF EXISTS(
        SELECT 1 FROM public.accounting_exchange_rates er
        WHERE er.church_id=p_church_id
          AND (er.base_currency=v_code OR er.quote_currency=v_code)
    ) THEN
        RAISE EXCEPTION 'Currency has exchange-rate history; retain it enabled until dependent accounting history is migrated.'
            USING ERRCODE='55000';
    END IF;

    UPDATE public.accounting_church_currencies cc
       SET is_enabled=FALSE,disabled_by=v_actor,disabled_at=pg_catalog.clock_timestamp(),
           disabled_reason=pg_catalog.btrim(p_reason)
     WHERE cc.church_id=p_church_id AND cc.currency_code=v_code AND cc.is_enabled IS TRUE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Currency is not currently enabled for this church.' USING ERRCODE='55000'; END IF;

    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES(
        p_church_id,v_actor,'currency_disabled','church_currency',NULL,
        'Church currency disabled: '||v_code||'. Reason: '||pg_catalog.btrim(p_reason),
        pg_catalog.jsonb_build_object('currency_code',v_code,'reason',pg_catalog.btrim(p_reason))
    );
END;
$function$
;

ALTER FUNCTION public.accounting_disable_church_currency(uuid, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_disable_church_currency(uuid, text, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_disable_church_currency(uuid, text, text) TO authenticated;

-- accounting_enable_church_currency(p_church_id uuid, p_currency_code text, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_enable_church_currency(p_church_id uuid, p_currency_code text, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_code text:=pg_catalog.upper(pg_catalog.btrim(p_currency_code));
        v_enabled boolean;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and church are required.' USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'A reason of 10 to 500 characters is required.' USING ERRCODE='22023';
    END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::text,0));
    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.currencies.manage');

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_currency_catalog c
        WHERE c.currency_code=v_code AND c.is_current IS TRUE AND c.is_platform_supported IS TRUE
    ) THEN
        RAISE EXCEPTION 'Currency % is not a current platform-supported accounting currency.',v_code
            USING ERRCODE='22023';
    END IF;

    SELECT cc.is_enabled INTO v_enabled
      FROM public.accounting_church_currencies cc
     WHERE cc.church_id=p_church_id AND cc.currency_code=v_code
     FOR UPDATE;
    IF FOUND AND v_enabled IS TRUE THEN RETURN; END IF;

    IF FOUND THEN
        UPDATE public.accounting_church_currencies
           SET is_enabled=TRUE,enabled_by=v_actor,enabled_at=pg_catalog.clock_timestamp(),
               disabled_by=NULL,disabled_at=NULL,disabled_reason=NULL
         WHERE church_id=p_church_id AND currency_code=v_code;
    ELSE
        INSERT INTO public.accounting_church_currencies(
            church_id,currency_code,is_enabled,enabled_by,enabled_at
        ) VALUES(p_church_id,v_code,TRUE,v_actor,pg_catalog.clock_timestamp());
    END IF;

    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES(
        p_church_id,v_actor,'currency_enabled','church_currency',NULL,
        'Church currency enabled: '||v_code||'. Reason: '||pg_catalog.btrim(p_reason),
        pg_catalog.jsonb_build_object('currency_code',v_code,'reason',pg_catalog.btrim(p_reason))
    );
END;
$function$
;

ALTER FUNCTION public.accounting_enable_church_currency(uuid, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_enable_church_currency(uuid, text, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_enable_church_currency(uuid, text, text) TO authenticated;

-- accounting_upsert_fx_account_config(p_church_id uuid, p_fund_id uuid, p_realized_gain_account_id uuid, p_realized_loss_account_id uuid, p_unrealized_gain_account_id uuid, p_unrealized_loss_account_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_upsert_fx_account_config(p_church_id uuid, p_fund_id uuid, p_realized_gain_account_id uuid, p_realized_loss_account_id uuid, p_unrealized_gain_account_id uuid, p_unrealized_loss_account_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_old jsonb; v_new jsonb;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL OR p_fund_id IS NULL THEN
       RAISE EXCEPTION 'Authentication, church and fund are required.' USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
       RAISE EXCEPTION 'A mapping reason of 10 to 500 characters is required.' USING ERRCODE='22023';
    END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::text,0));
    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.fx_accounts.manage');

    SELECT pg_catalog.jsonb_build_object(
      'realized_gain_account_id',c.realized_gain_account_id,
      'realized_loss_account_id',c.realized_loss_account_id,
      'unrealized_gain_account_id',c.unrealized_gain_account_id,
      'unrealized_loss_account_id',c.unrealized_loss_account_id
    ) INTO v_old
    FROM public.accounting_fx_account_config c
    WHERE c.church_id=p_church_id AND c.fund_id=p_fund_id
    FOR UPDATE;

    INSERT INTO public.accounting_fx_account_config(
      church_id,fund_id,realized_gain_account_id,realized_loss_account_id,
      unrealized_gain_account_id,unrealized_loss_account_id,configured_by
    ) VALUES(
      p_church_id,p_fund_id,p_realized_gain_account_id,p_realized_loss_account_id,
      p_unrealized_gain_account_id,p_unrealized_loss_account_id,v_actor
    )
    ON CONFLICT(church_id,fund_id) DO UPDATE SET
      realized_gain_account_id=EXCLUDED.realized_gain_account_id,
      realized_loss_account_id=EXCLUDED.realized_loss_account_id,
      unrealized_gain_account_id=EXCLUDED.unrealized_gain_account_id,
      unrealized_loss_account_id=EXCLUDED.unrealized_loss_account_id,
      configured_by=EXCLUDED.configured_by,
      configured_at=pg_catalog.clock_timestamp(),
      updated_at=pg_catalog.clock_timestamp()
    WHERE (accounting_fx_account_config.realized_gain_account_id,
           accounting_fx_account_config.realized_loss_account_id,
           accounting_fx_account_config.unrealized_gain_account_id,
           accounting_fx_account_config.unrealized_loss_account_id)
       IS DISTINCT FROM
          (EXCLUDED.realized_gain_account_id,EXCLUDED.realized_loss_account_id,
           EXCLUDED.unrealized_gain_account_id,EXCLUDED.unrealized_loss_account_id);

    v_new:=pg_catalog.jsonb_build_object(
      'realized_gain_account_id',p_realized_gain_account_id,
      'realized_loss_account_id',p_realized_loss_account_id,
      'unrealized_gain_account_id',p_unrealized_gain_account_id,
      'unrealized_loss_account_id',p_unrealized_loss_account_id
    );
    IF v_old IS DISTINCT FROM v_new THEN
      INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
      ) VALUES(
        p_church_id,v_actor,'fx_account_mapping_updated','fx_account_config',p_fund_id,
        'Fund-specific FX gain/loss account mapping updated. Reason: '||pg_catalog.btrim(p_reason),
        pg_catalog.jsonb_build_object('fund_id',p_fund_id,'old_mapping',v_old,
          'new_mapping',v_new,'reason',pg_catalog.btrim(p_reason))
      );
    END IF;
END;
$function$
;

ALTER FUNCTION public.accounting_upsert_fx_account_config(uuid, uuid, uuid, uuid, uuid, uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_upsert_fx_account_config(uuid, uuid, uuid, uuid, uuid, uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_upsert_fx_account_config(uuid, uuid, uuid, uuid, uuid, uuid, text) TO authenticated;
