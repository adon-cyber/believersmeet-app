-- STAGING LIVE JOURNAL/FX GUARD FUNCTIONS SNAPSHOT
-- Reference only; not an executable migration. Captured 2026-12-14.
-- Exact live definitions and observed ownership/EXECUTE grants.
-- Internal write guards must not be directly executable by API roles.

-- accounting_guard_fx_valuation_item_mutation()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_guard_fx_valuation_item_mutation()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_status text;
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'FX valuation item history cannot be deleted.' USING ERRCODE='55000'; END IF;
 SELECT r.status INTO v_status FROM public.accounting_fx_valuation_runs r
  WHERE r.church_id=COALESCE(NEW.church_id,OLD.church_id)
    AND r.id=COALESCE(NEW.valuation_run_id,OLD.valuation_run_id) FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'FX valuation run for item was not found.' USING ERRCODE='23503'; END IF;
 IF COALESCE(current_setting('app.accounting_allow_fx_item_write',TRUE),'off')<>'on'
    OR (TG_OP='INSERT' AND v_status NOT IN ('draft','calculated'))
    OR (TG_OP='UPDATE' AND v_status NOT IN ('approved','journal_created')) THEN
   RAISE EXCEPTION 'FX valuation item changes are restricted to controlled calculation/journal-generation RPCs.' USING ERRCODE='42501';
 END IF;
 RETURN NEW;
END;
$function$
;

ALTER FUNCTION public.accounting_guard_fx_valuation_item_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_fx_valuation_item_mutation() FROM PUBLIC, anon, authenticated, service_role;

-- accounting_guard_fx_valuation_run_mutation()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_guard_fx_valuation_run_mutation()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'FX valuation run history cannot be deleted.' USING ERRCODE='55000'; END IF;
 IF COALESCE(current_setting('app.accounting_allow_fx_run_transition',TRUE),'off')<>'on' THEN
   RAISE EXCEPTION 'FX valuation run changes are allowed only through controlled lifecycle RPCs.' USING ERRCODE='42501';
 END IF;
 RETURN NEW;
END;
$function$
;

ALTER FUNCTION public.accounting_guard_fx_valuation_run_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_fx_valuation_run_mutation() FROM PUBLIC, anon, authenticated, service_role;

-- accounting_guard_journal_line_functional_compat()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_guard_journal_line_functional_compat()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_account_currency TEXT;
    v_functional_currency TEXT;
    v_journal_date DATE;
    v_is_monetary BOOLEAN;
    v_kind TEXT;
BEGIN
    SELECT a.currency_code,a.is_monetary_account,a.monetary_account_kind,
           j.functional_currency,j.journal_date
      INTO v_account_currency,v_is_monetary,v_kind,v_functional_currency,v_journal_date
      FROM public.accounting_accounts a
      JOIN public.accounting_journals j ON j.church_id=a.church_id
     WHERE a.church_id=NEW.church_id AND a.id=NEW.account_id AND j.id=NEW.journal_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Journal line account or journal does not belong to the supplied church.' USING ERRCODE='23503';
    END IF;


    -- Period-end revaluation is a controlled zero-native-movement exception.
    -- A journal line may use it only when created by the approved FX valuation
    -- journal RPC and linked to the exact immutable valuation item.
    IF v_account_currency<>v_functional_currency
       AND NEW.account_movement_basis='fx_revaluation' THEN
        IF COALESCE(current_setting('app.accounting_allow_fx_valuation_write',TRUE),'off')<>'on'
           OR NEW.fx_valuation_item_id IS NULL
           OR NEW.account_currency IS DISTINCT FROM v_account_currency
           OR NEW.account_debit_amount<>0 OR NEW.account_credit_amount<>0
           OR NEW.account_rate_basis<>'closing'
           OR NEW.account_rate_to_functional IS NULL OR NEW.account_rate_to_functional<=0
           OR NEW.account_exchange_rate_id IS NULL
           OR NEW.account_rate_effective_date IS NULL OR NEW.account_rate_effective_date>v_journal_date
           OR NEW.transaction_currency IS NOT NULL
           OR NEW.transaction_debit_amount IS NOT NULL OR NEW.transaction_credit_amount IS NOT NULL
           OR NEW.transaction_rate_to_functional IS NOT NULL
           OR NEW.transaction_exchange_rate_id IS NOT NULL
           OR NEW.transaction_rate_effective_date IS NOT NULL
           OR NEW.transaction_reference IS NOT NULL
           OR NEW.account_position_id IS NULL
           OR NEW.account_position_version_snapshot IS NULL
           OR NEW.account_position_native_balance_snapshot IS NULL
           OR NEW.account_position_functional_carrying_snapshot IS NULL THEN
            RAISE EXCEPTION 'FX revaluation lines require the privileged valuation writer, zero native movement, closing-rate snapshot and linked position/item.' USING ERRCODE='23514';
        END IF;
        IF NOT EXISTS (
            SELECT 1
              FROM public.accounting_fx_valuation_items i
              JOIN public.accounting_fx_valuation_runs r
                ON r.church_id=i.church_id AND r.id=i.valuation_run_id
             WHERE i.church_id=NEW.church_id AND i.id=NEW.fx_valuation_item_id
               AND r.generated_journal_id=NEW.journal_id
               AND r.status='journal_created'
               AND i.ledger_account_id=NEW.account_id AND i.fund_id=NEW.fund_id
               AND i.currency_code=NEW.account_currency
               AND i.position_id=NEW.account_position_id
               AND i.position_version_snapshot=NEW.account_position_version_snapshot
               AND i.native_balance=NEW.account_position_native_balance_snapshot
               AND i.functional_carrying_amount=NEW.account_position_functional_carrying_snapshot
               AND i.closing_rate_id=NEW.account_exchange_rate_id
               AND i.closing_rate_snapshot=NEW.account_rate_to_functional
               AND i.closing_rate_effective_date=NEW.account_rate_effective_date
               AND ((i.adjustment_amount>0 AND NEW.debit_amount=i.adjustment_amount AND NEW.credit_amount=0)
                 OR (i.adjustment_amount<0 AND NEW.credit_amount=pg_catalog.abs(i.adjustment_amount) AND NEW.debit_amount=0))
        ) THEN
            RAISE EXCEPTION 'FX revaluation line does not match its approved valuation item.' USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;

    -- Reversals of FX revaluation lines preserve their zero-native snapshot.
    IF v_account_currency<>v_functional_currency
       AND NEW.account_movement_basis='reversal_snapshot'
       AND NEW.reversal_of_line_id IS NOT NULL
       AND EXISTS (
            SELECT 1 FROM public.accounting_journal_lines original_line
             WHERE original_line.church_id=NEW.church_id
               AND original_line.id=NEW.reversal_of_line_id
               AND original_line.journal_id<>NEW.journal_id
               AND original_line.account_movement_basis='fx_revaluation'
       ) THEN
        IF NEW.account_debit_amount<>0 OR NEW.account_credit_amount<>0
           OR NEW.account_rate_basis<>'reversal_snapshot'
           OR NEW.account_position_id IS NULL
           OR NEW.account_position_version_snapshot IS NULL
           OR NEW.transaction_currency IS NOT NULL
           OR NEW.transaction_debit_amount IS NOT NULL OR NEW.transaction_credit_amount IS NOT NULL
           OR NEW.transaction_rate_to_functional IS NOT NULL
           OR NEW.transaction_exchange_rate_id IS NOT NULL
           OR NEW.transaction_rate_effective_date IS NOT NULL THEN
            RAISE EXCEPTION 'FX revaluation reversal must preserve the zero-native historical snapshot.' USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;

    IF v_account_currency=v_functional_currency THEN
        IF NEW.account_movement_basis='reversal_snapshot' THEN
            IF NEW.account_currency IS DISTINCT FROM v_functional_currency
               OR NEW.account_debit_amount IS DISTINCT FROM NEW.debit_amount
               OR NEW.account_credit_amount IS DISTINCT FROM NEW.credit_amount
               OR NEW.account_rate_basis<>'reversal_snapshot'
               OR NEW.account_rate_to_functional IS DISTINCT FROM 1::NUMERIC
               OR NEW.account_exchange_rate_id IS NOT NULL THEN
                RAISE EXCEPTION 'Functional-currency reversal lines must preserve the exact identity snapshot.' USING ERRCODE='23514';
            END IF;
            RETURN NEW;
        END IF;
        IF NEW.transaction_currency IS NOT NULL OR NEW.transaction_debit_amount IS NOT NULL
           OR NEW.transaction_credit_amount IS NOT NULL OR NEW.transaction_rate_to_functional IS NOT NULL
           OR NEW.transaction_exchange_rate_id IS NOT NULL OR NEW.transaction_rate_effective_date IS NOT NULL THEN
            RAISE EXCEPTION 'Functional-currency account lines do not accept a separate transaction-currency payload in this phase.' USING ERRCODE='55000';
        END IF;
        NEW.account_currency:=v_functional_currency;
        NEW.account_debit_amount:=NEW.debit_amount;
        NEW.account_credit_amount:=NEW.credit_amount;
        NEW.account_movement_basis:='functional_identity';
        NEW.account_rate_basis:='identity';
        NEW.account_rate_to_functional:=1;
        NEW.account_exchange_rate_id:=NULL;
        NEW.account_rate_effective_date:=v_journal_date;
        RETURN NEW;
    END IF;

    IF COALESCE(current_setting('app.accounting_allow_native_journal_write',TRUE),'off')<>'on' THEN
        RAISE EXCEPTION 'Foreign-denominated journal-line writes are restricted to the controlled journal workflow.' USING ERRCODE='55000';
    END IF;
    IF v_is_monetary IS NOT TRUE OR v_kind NOT IN ('cash','bank','mobile_money')
       OR NEW.account_currency IS DISTINCT FROM v_account_currency
       OR NEW.account_movement_basis NOT IN ('foreign_inflow_spot','foreign_outflow_moving_average','reversal_snapshot')
       OR NEW.account_rate_basis NOT IN ('spot','moving_average','reversal_snapshot')
       OR NEW.account_position_id IS NULL OR NEW.account_position_version_snapshot IS NULL
       OR NEW.account_position_native_balance_snapshot IS NULL
       OR NEW.account_position_functional_carrying_snapshot IS NULL
       OR NEW.account_rate_to_functional IS NULL OR NEW.account_rate_to_functional<=0
       OR NEW.transaction_currency IS DISTINCT FROM v_account_currency
       OR NEW.transaction_rate_to_functional IS NULL OR NEW.transaction_rate_to_functional<=0
       OR NEW.transaction_exchange_rate_id IS NULL OR NEW.transaction_rate_effective_date IS NULL THEN
        RAISE EXCEPTION 'Foreign journal lines require a supported monetary asset and complete server-generated rate/position snapshots.' USING ERRCODE='23514';
    END IF;
    IF NEW.account_movement_basis='foreign_inflow_spot'
       AND (NEW.account_debit_amount<=0 OR NEW.account_credit_amount<>0 OR NEW.account_rate_basis<>'spot'
            OR NEW.account_exchange_rate_id IS NULL)
       OR NEW.account_movement_basis='foreign_outflow_moving_average'
       AND (NEW.account_credit_amount<=0 OR NEW.account_debit_amount<>0 OR NEW.account_rate_basis<>'moving_average'
            OR NEW.account_exchange_rate_id IS NOT NULL)
       OR NEW.account_movement_basis='reversal_snapshot'
       AND NEW.account_rate_basis<>'reversal_snapshot' THEN
        RAISE EXCEPTION 'Foreign native movement side and rate basis do not agree.' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$function$
;

ALTER FUNCTION public.accounting_guard_journal_line_functional_compat() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_journal_line_functional_compat() FROM PUBLIC, anon, authenticated, service_role;

-- accounting_sync_fx_valuation_journal_status()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_sync_fx_valuation_journal_status()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_run record; v_reversal_id uuid; v_rows integer;
BEGIN
 IF NEW.fx_valuation_run_id IS NULL OR NEW.status IS NOT DISTINCT FROM OLD.status THEN RETURN NEW; END IF;
 SELECT r.* INTO v_run FROM public.accounting_fx_valuation_runs r
  WHERE r.church_id=NEW.church_id AND r.id=NEW.fx_valuation_run_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'FX valuation run linked to journal was not found.' USING ERRCODE='23503'; END IF;
 IF OLD.status IN ('draft','submitted','approved') AND NEW.status='posted' THEN
   IF v_run.status<>'journal_created' OR v_run.generated_journal_id IS DISTINCT FROM NEW.id THEN
     RAISE EXCEPTION 'Only the generated journal for a journal-created valuation run can post.' USING ERRCODE='23514';
   END IF;
   IF v_run.supersedes_run_id IS NOT NULL THEN
     PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','on',TRUE);
     UPDATE public.accounting_fx_valuation_runs
        SET status='superseded',superseded_by_run_id=v_run.id,updated_at=pg_catalog.clock_timestamp()
      WHERE church_id=NEW.church_id AND id=v_run.supersedes_run_id AND status IN ('posted','reversed','no_adjustment');
     GET DIAGNOSTICS v_rows=ROW_COUNT;
     PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','off',TRUE);
     IF v_rows<>1 THEN RAISE EXCEPTION 'The prior posted valuation revision is no longer eligible for supersession.' USING ERRCODE='40001'; END IF;
     INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
     VALUES(NEW.church_id,NEW.posted_by,'fx_valuation_superseded','fx_valuation_run',v_run.supersedes_run_id,
       'A later posted period-end valuation revision superseded this revision without deleting its journal history.',
       pg_catalog.jsonb_build_object('superseded_by_run_id',v_run.id,'new_journal_id',NEW.id));
   END IF;
   PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','on',TRUE);
   UPDATE public.accounting_fx_valuation_runs SET status='posted',posted_at=NEW.posted_at,updated_at=pg_catalog.clock_timestamp()
    WHERE church_id=NEW.church_id AND id=v_run.id;
   PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','off',TRUE);
   INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
   VALUES(NEW.church_id,NEW.posted_by,'fx_valuation_posted','fx_valuation_run',v_run.id,
     'Period-end FX valuation journal posted and foreign account/fund carrying positions updated.',
     pg_catalog.jsonb_build_object('journal_id',NEW.id,'posted_at',NEW.posted_at,'revision',v_run.revision));
 ELSIF OLD.status='posted' AND NEW.status='reversed' THEN
   SELECT j.id INTO v_reversal_id FROM public.accounting_journals j
    WHERE j.church_id=NEW.church_id AND j.reversal_of_journal_id=NEW.id AND j.status='posted' LIMIT 1;
   IF v_reversal_id IS NULL THEN RAISE EXCEPTION 'FX valuation journal cannot be marked reversed before its reversal journal posts.' USING ERRCODE='23514'; END IF;
   PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','on',TRUE);
   UPDATE public.accounting_fx_valuation_runs SET status='reversed',reversal_journal_id=v_reversal_id,updated_at=pg_catalog.clock_timestamp()
    WHERE church_id=NEW.church_id AND id=v_run.id AND status='posted';
   GET DIAGNOSTICS v_rows=ROW_COUNT;
   PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','off',TRUE);
   IF v_rows<>1 THEN RAISE EXCEPTION 'FX valuation run state changed before its reversal was finalized.' USING ERRCODE='40001'; END IF;
   INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
   VALUES(NEW.church_id,NEW.reversed_by,'fx_valuation_reversed','fx_valuation_run',v_run.id,
     'Posted period-end FX valuation was reversed through its exact-snapshot reversal journal.',
     pg_catalog.jsonb_build_object('original_journal_id',NEW.id,'reversal_journal_id',v_reversal_id));
 END IF;
 RETURN NEW;
END;
$function$
;

ALTER FUNCTION public.accounting_sync_fx_valuation_journal_status() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_sync_fx_valuation_journal_status() FROM PUBLIC, anon, authenticated, service_role;

-- accounting_validate_journal_line_native_precision()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_validate_journal_line_native_precision()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_account_scale smallint; v_transaction_scale smallint;
BEGIN
    v_account_scale:=public.accounting_currency_minor_unit(NEW.account_currency);
    IF v_account_scale IS NULL
       OR pg_catalog.round(NEW.account_debit_amount,v_account_scale)<>NEW.account_debit_amount
       OR pg_catalog.round(NEW.account_credit_amount,v_account_scale)<>NEW.account_credit_amount THEN
        RAISE EXCEPTION 'Native journal-line amounts exceed the precision for account currency %.',NEW.account_currency USING ERRCODE='22023';
    END IF;
    IF NEW.account_rate_to_functional<=0
       OR NEW.account_rate_to_functional::text IN ('NaN','Infinity','-Infinity') THEN
        RAISE EXCEPTION 'Account conversion rate must be positive and finite.' USING ERRCODE='22023';
    END IF;
    IF NEW.transaction_currency IS NOT NULL THEN
        v_transaction_scale:=public.accounting_currency_minor_unit(NEW.transaction_currency);
        IF v_transaction_scale IS NULL
           OR pg_catalog.round(NEW.transaction_debit_amount,v_transaction_scale)<>NEW.transaction_debit_amount
           OR pg_catalog.round(NEW.transaction_credit_amount,v_transaction_scale)<>NEW.transaction_credit_amount THEN
            RAISE EXCEPTION 'Source-transaction amounts exceed the precision for currency %.',NEW.transaction_currency USING ERRCODE='22023';
        END IF;
    END IF;
    RETURN NEW;
END;
$function$
;

ALTER FUNCTION public.accounting_validate_journal_line_native_precision() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_validate_journal_line_native_precision() FROM PUBLIC, anon, authenticated, service_role;
