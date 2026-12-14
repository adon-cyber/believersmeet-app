-- STAGING LIVE FX VALUATION SNAPSHOT VALIDATOR
-- Reference only; not an executable migration. Captured 2026-12-14.
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
-- Revalidates valuation period, position versions, native ledger totals,
-- approved closing-rate snapshots and fund account mappings.

CREATE OR REPLACE FUNCTION public.accounting_validate_fx_valuation_snapshot(p_run_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
 v_run record; v_item record; v_position record; v_rate record;
 v_native numeric(20,4); v_carrying numeric(20,4); v_target numeric(20,4); v_adjustment numeric(20,4);
 v_scale smallint; v_item_count integer:=0;
BEGIN
 SELECT r.church_id,r.accounting_period_id,r.valuation_date,r.functional_currency,r.status,
        r.prepared_by,r.approved_by,r.generated_journal_id,p.status AS period_status,p.end_date AS period_end
   INTO v_run
   FROM public.accounting_fx_valuation_runs r
   JOIN public.accounting_periods p ON p.church_id=r.church_id AND p.id=r.accounting_period_id
  WHERE r.id=p_run_id FOR SHARE OF r,p;
 IF NOT FOUND OR v_run.status NOT IN ('calculated','submitted','approved','journal_created')
    OR v_run.period_status<>'open' OR v_run.period_end<>v_run.valuation_date THEN
   RAISE EXCEPTION 'FX valuation run must belong to an open period and remain in a calculable workflow state.' USING ERRCODE='55000';
 END IF;
 IF EXISTS (
    SELECT 1 FROM public.accounting_fx_account_fund_positions p
    JOIN public.accounting_accounts a ON a.church_id=p.church_id AND a.id=p.ledger_account_id
    WHERE p.church_id=v_run.church_id AND p.native_balance=0
      AND p.functional_carrying_amount<>0
      AND a.is_monetary_account IS TRUE AND a.monetary_account_kind IN ('cash','bank','mobile_money')
      AND a.currency_code<>v_run.functional_currency
 ) THEN
   RAISE EXCEPTION 'A foreign monetary position has zero native units but non-zero functional carrying value; investigate before valuation.' USING ERRCODE='23514';
 END IF;
 IF EXISTS (
    SELECT 1 FROM public.accounting_fx_account_fund_positions p
    JOIN public.accounting_accounts a ON a.church_id=p.church_id AND a.id=p.ledger_account_id
    WHERE p.church_id=v_run.church_id AND p.native_balance>0
      AND a.is_monetary_account IS TRUE AND a.monetary_account_kind IN ('cash','bank','mobile_money')
      AND a.currency_code<>v_run.functional_currency
      AND NOT EXISTS(SELECT 1 FROM public.accounting_fx_valuation_items i
                      WHERE i.church_id=v_run.church_id AND i.valuation_run_id=p_run_id AND i.position_id=p.id)
 ) THEN
   RAISE EXCEPTION 'A foreign monetary account/fund position appeared after calculation; cancel and recalculate the run.' USING ERRCODE='40001';
 END IF;
 FOR v_item IN
   SELECT i.* FROM public.accounting_fx_valuation_items i
    WHERE i.church_id=v_run.church_id AND i.valuation_run_id=p_run_id
    ORDER BY i.position_id
 LOOP
   v_item_count:=v_item_count+1;
   SELECT p.position_version,p.native_balance,p.functional_carrying_amount
     INTO v_position FROM public.accounting_fx_account_fund_positions p
    WHERE p.church_id=v_run.church_id AND p.id=v_item.position_id
    FOR UPDATE;
   IF NOT FOUND OR v_position.position_version IS DISTINCT FROM v_item.position_version_snapshot
      OR v_position.native_balance IS DISTINCT FROM v_item.native_balance
      OR v_position.functional_carrying_amount IS DISTINCT FROM v_item.functional_carrying_amount THEN
     RAISE EXCEPTION 'Foreign account/fund position changed after FX valuation calculation. Recalculate and obtain fresh approval.' USING ERRCODE='40001';
   END IF;
   IF EXISTS (
      SELECT 1 FROM public.accounting_journal_lines l
      JOIN public.accounting_journals j ON j.church_id=l.church_id AND j.id=l.journal_id
      WHERE l.church_id=v_run.church_id AND l.account_position_id=v_item.position_id
        AND j.status IN ('posted','reversed') AND j.journal_date>v_run.valuation_date
   ) THEN
     RAISE EXCEPTION 'A later-dated posted movement exists for an account/fund position; period-end valuation cannot safely change the current carrying position.' USING ERRCODE='23514';
   END IF;
   SELECT COALESCE(pg_catalog.sum(l.account_debit_amount-l.account_credit_amount),0),
          COALESCE(pg_catalog.sum(l.debit_amount-l.credit_amount),0)
     INTO v_native,v_carrying
     FROM public.accounting_journal_lines l
     JOIN public.accounting_journals j ON j.church_id=l.church_id AND j.id=l.journal_id
    WHERE l.church_id=v_run.church_id AND l.account_position_id=v_item.position_id
      AND j.status IN ('posted','reversed') AND j.journal_date<=v_run.valuation_date;
   IF v_native IS DISTINCT FROM v_item.native_balance OR v_carrying IS DISTINCT FROM v_item.functional_carrying_amount THEN
     RAISE EXCEPTION 'Historical posted journal totals no longer agree with the saved period-end position snapshot.' USING ERRCODE='23514';
   END IF;
   SELECT r.rate_id,r.rate_value,r.effective_date INTO v_rate
     FROM public.accounting_select_approved_exchange_rate(
       v_run.church_id,v_item.currency_code,v_run.functional_currency,v_run.valuation_date,'closing'
     ) r;
   IF NOT FOUND OR v_rate.rate_id IS DISTINCT FROM v_item.closing_rate_id
      OR v_rate.rate_value IS DISTINCT FROM v_item.closing_rate_snapshot
      OR v_rate.effective_date IS DISTINCT FROM v_item.closing_rate_effective_date
      OR v_rate.effective_date>v_run.valuation_date THEN
     RAISE EXCEPTION 'Closing rate was corrected or superseded after calculation. Cancel and recalculate the valuation.' USING ERRCODE='40001';
   END IF;
   v_scale:=public.accounting_currency_minor_unit(v_run.functional_currency);
   v_target:=pg_catalog.round(v_item.native_balance*v_item.closing_rate_snapshot,v_scale);
   v_adjustment:=v_target-v_item.functional_carrying_amount;
   IF v_target IS DISTINCT FROM v_item.target_functional_amount
      OR v_adjustment IS DISTINCT FROM v_item.adjustment_amount THEN
     RAISE EXCEPTION 'FX valuation target or adjustment no longer agrees with its saved rate/position snapshot.' USING ERRCODE='23514';
   END IF;
   IF NOT EXISTS(
       SELECT 1
         FROM public.accounting_fx_account_config c
         JOIN public.accounting_accounts g ON g.church_id=c.church_id AND g.id=c.unrealized_gain_account_id
         JOIN public.accounting_accounts l ON l.church_id=c.church_id AND l.id=c.unrealized_loss_account_id
        WHERE c.church_id=v_run.church_id AND c.fund_id=v_item.fund_id
          AND c.unrealized_gain_account_id=v_item.unrealized_gain_account_id
          AND c.unrealized_loss_account_id=v_item.unrealized_loss_account_id
          AND g.currency_code=v_run.functional_currency AND g.account_type='income'
          AND g.normal_balance='credit' AND g.is_active IS TRUE AND g.allow_direct_posting IS TRUE
          AND l.currency_code=v_run.functional_currency AND l.account_type='expense'
          AND l.normal_balance='debit' AND l.is_active IS TRUE AND l.allow_direct_posting IS TRUE
   ) THEN
     RAISE EXCEPTION 'Fund unrealized FX mapping or mapped account eligibility changed after calculation; prepare and approve a fresh valuation.' USING ERRCODE='23514';
   END IF;
 END LOOP;
 IF v_item_count=0 THEN RAISE EXCEPTION 'No non-zero foreign monetary account/fund balances were found for period-end valuation.' USING ERRCODE='23514'; END IF;
END;
$function$
;

ALTER FUNCTION public.accounting_validate_fx_valuation_snapshot(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_validate_fx_valuation_snapshot(uuid) FROM PUBLIC, anon, authenticated, service_role;
