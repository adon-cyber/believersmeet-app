-- STAGING LIVE FX VALUATION CALCULATION RPC
-- Reference only; not an executable migration. Captured 2026-12-14.
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
-- Produces immutable valuation item snapshots from the approved closing rates,
-- posted native positions, and fund-specific unrealized FX mappings.

CREATE OR REPLACE FUNCTION public.accounting_calculate_fx_valuation(p_run_id uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_run record; v_pos record; v_rate record;
 v_native numeric(20,4); v_carrying numeric(20,4); v_target numeric(20,4); v_adjust numeric(20,4);
 v_scale smallint; v_count integer:=0; v_mapping record;
BEGIN
 IF v_actor IS NULL OR p_run_id IS NULL THEN RAISE EXCEPTION 'Authentication and valuation run are required.' USING ERRCODE='42501'; END IF;
 SELECT r.* INTO v_run FROM public.accounting_fx_valuation_runs r WHERE r.id=p_run_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'FX valuation run was not found.' USING ERRCODE='P0002'; END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_run.church_id::text,0));
 PERFORM public.assert_church_accounting_permission(v_run.church_id,'accounting.fx_valuation.manage');
 IF v_run.status<>'draft' OR v_run.prepared_by<>v_actor THEN RAISE EXCEPTION 'Only the run preparer may calculate a draft FX valuation.' USING ERRCODE='42501'; END IF;
 IF EXISTS(SELECT 1 FROM public.accounting_fx_valuation_items i WHERE i.church_id=v_run.church_id AND i.valuation_run_id=p_run_id) THEN
   RAISE EXCEPTION 'This valuation run already contains calculated items. Cancel it and prepare a new revision rather than overwriting snapshots.' USING ERRCODE='55000';
 END IF;
 PERFORM 1 FROM public.accounting_periods p WHERE p.church_id=v_run.church_id AND p.id=v_run.accounting_period_id
   AND p.status='open' AND p.end_date=v_run.valuation_date FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'The valuation period must remain open and valuation date must be its exact end date.' USING ERRCODE='23514'; END IF;
 v_scale:=public.accounting_currency_minor_unit(v_run.functional_currency);
 IF v_scale IS NULL THEN RAISE EXCEPTION 'Functional-currency minor-unit metadata is unavailable.' USING ERRCODE='23514'; END IF;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_item_write','on',TRUE);
 FOR v_pos IN
   SELECT p.id,p.ledger_account_id,p.fund_id,p.currency_code,p.native_balance,p.functional_carrying_amount,p.position_version
     FROM public.accounting_fx_account_fund_positions p
     JOIN public.accounting_accounts a ON a.church_id=p.church_id AND a.id=p.ledger_account_id
    WHERE p.church_id=v_run.church_id AND p.native_balance>0
      AND a.currency_code<>v_run.functional_currency
      AND a.is_monetary_account IS TRUE AND a.monetary_account_kind IN ('cash','bank','mobile_money')
    ORDER BY p.id FOR UPDATE OF p
 LOOP
   IF EXISTS(
      SELECT 1 FROM public.accounting_journal_lines l
      JOIN public.accounting_journals j ON j.church_id=l.church_id AND j.id=l.journal_id
      WHERE l.church_id=v_run.church_id AND l.account_position_id=v_pos.id
        AND j.status IN ('posted','reversed') AND j.journal_date>v_run.valuation_date
   ) THEN
     RAISE EXCEPTION 'A later-dated posted foreign movement exists; a historical FX valuation cannot safely be applied to the current position.' USING ERRCODE='23514';
   END IF;
   SELECT COALESCE(pg_catalog.sum(l.account_debit_amount-l.account_credit_amount),0),
          COALESCE(pg_catalog.sum(l.debit_amount-l.credit_amount),0)
     INTO v_native,v_carrying
     FROM public.accounting_journal_lines l
     JOIN public.accounting_journals j ON j.church_id=l.church_id AND j.id=l.journal_id
    WHERE l.church_id=v_run.church_id AND l.account_position_id=v_pos.id
      AND j.status IN ('posted','reversed') AND j.journal_date<=v_run.valuation_date;
   IF v_native IS DISTINCT FROM v_pos.native_balance OR v_carrying IS DISTINCT FROM v_pos.functional_carrying_amount THEN
     RAISE EXCEPTION 'The account/fund position does not equal the posted ledger balance through period end; investigate before valuation.' USING ERRCODE='23514';
   END IF;
   SELECT c.unrealized_gain_account_id,c.unrealized_loss_account_id INTO v_mapping
     FROM public.accounting_fx_account_config c
    WHERE c.church_id=v_run.church_id AND c.fund_id=v_pos.fund_id;
   IF NOT FOUND THEN
     RAISE EXCEPTION 'Configure realized/unrealized FX accounts for every fund with a foreign monetary balance before valuation.' USING ERRCODE='23514';
   END IF;
   SELECT r.rate_id,r.rate_value,r.effective_date INTO v_rate
     FROM public.accounting_select_approved_exchange_rate(v_run.church_id,v_pos.currency_code,v_run.functional_currency,v_run.valuation_date,'closing') r;
   IF NOT FOUND OR v_rate.rate_id IS NULL THEN
     RAISE EXCEPTION 'No approved closing rate is available for % to % on %.',v_pos.currency_code,v_run.functional_currency,v_run.valuation_date USING ERRCODE='23514';
   END IF;
   v_target:=pg_catalog.round(v_pos.native_balance*v_rate.rate_value,v_scale);
   v_adjust:=v_target-v_pos.functional_carrying_amount;
   INSERT INTO public.accounting_fx_valuation_items(
     church_id,valuation_run_id,position_id,position_version_snapshot,ledger_account_id,fund_id,currency_code,
     native_balance,functional_carrying_amount,unrealized_gain_account_id,unrealized_loss_account_id,
     closing_rate_id,closing_rate_snapshot,closing_rate_effective_date,target_functional_amount,adjustment_amount
   ) VALUES(
     v_run.church_id,p_run_id,v_pos.id,v_pos.position_version,v_pos.ledger_account_id,v_pos.fund_id,v_pos.currency_code,
     v_pos.native_balance,v_pos.functional_carrying_amount,v_mapping.unrealized_gain_account_id,v_mapping.unrealized_loss_account_id,
     v_rate.rate_id,v_rate.rate_value,v_rate.effective_date,v_target,v_adjust
   );
   v_count:=v_count+1;
 END LOOP;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_item_write','off',TRUE);
 IF v_count=0 THEN RAISE EXCEPTION 'No non-zero foreign monetary cash, bank or mobile-money positions exist for this period.' USING ERRCODE='23514'; END IF;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','on',TRUE);
 UPDATE public.accounting_fx_valuation_runs
    SET status='calculated',calculated_at=pg_catalog.clock_timestamp(),calculated_by=v_actor,updated_at=pg_catalog.clock_timestamp()
  WHERE church_id=v_run.church_id AND id=p_run_id;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','off',TRUE);
 PERFORM public.accounting_validate_fx_valuation_snapshot(p_run_id);
 INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
 VALUES(v_run.church_id,v_actor,'fx_valuation_calculated','fx_valuation_run',p_run_id,
   'Period-end FX valuation calculated using approved closing-rate and immutable position snapshots.',
   pg_catalog.jsonb_build_object('item_count',v_count,'valuation_date',v_run.valuation_date));
 RETURN v_count;
END;
$function$
;

ALTER FUNCTION public.accounting_calculate_fx_valuation(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_calculate_fx_valuation(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_calculate_fx_valuation(uuid) TO authenticated;
