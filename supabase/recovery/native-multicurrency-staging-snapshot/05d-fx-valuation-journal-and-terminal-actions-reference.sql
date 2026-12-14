-- STAGING LIVE FX VALUATION JOURNAL / COMPLETION / CANCELLATION RPCS
-- Reference only; not an executable migration. Captured 2026-12-14.

-- accounting_cancel_fx_valuation(p_run_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_cancel_fx_valuation(p_run_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_run record; v_journal record;
BEGIN
 IF v_actor IS NULL OR p_run_id IS NULL THEN RAISE EXCEPTION 'Authentication and valuation run are required.' USING ERRCODE='42501'; END IF;
 IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN RAISE EXCEPTION 'Cancellation reason must contain 10 to 500 characters.' USING ERRCODE='22023'; END IF;
 SELECT r.* INTO v_run FROM public.accounting_fx_valuation_runs r WHERE r.id=p_run_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'FX valuation run was not found.' USING ERRCODE='P0002'; END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_run.church_id::text,0));
 PERFORM public.assert_church_accounting_permission(v_run.church_id,'accounting.fx_valuation.manage');
 IF v_run.status NOT IN ('draft','calculated','submitted','approved','journal_created') THEN RAISE EXCEPTION 'Only an unposted FX valuation run can be cancelled.' USING ERRCODE='55000'; END IF;
 IF v_run.generated_journal_id IS NOT NULL THEN
   SELECT j.status INTO v_journal FROM public.accounting_journals j
    WHERE j.church_id=v_run.church_id AND j.id=v_run.generated_journal_id FOR UPDATE;
   IF NOT FOUND OR v_journal.status NOT IN ('draft','submitted','approved') THEN
     RAISE EXCEPTION 'A generated FX journal can only be cancelled before posting.' USING ERRCODE='55000';
   END IF;
   UPDATE public.accounting_journals
      SET status='voided',voided_by=v_actor,voided_at=pg_catalog.clock_timestamp(),void_reason=pg_catalog.btrim(p_reason)
    WHERE church_id=v_run.church_id AND id=v_run.generated_journal_id;
   INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
   VALUES(v_run.church_id,v_actor,'journal_voided','journal',v_run.generated_journal_id,
     'Unposted FX valuation journal voided because its parent valuation run was cancelled.',
     pg_catalog.jsonb_build_object('fx_valuation_run_id',p_run_id,'reason',pg_catalog.btrim(p_reason)));
 END IF;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','on',TRUE);
 UPDATE public.accounting_fx_valuation_runs SET status='cancelled',cancelled_at=pg_catalog.clock_timestamp(),reason=pg_catalog.left(reason||' | Cancelled: '||pg_catalog.btrim(p_reason),500),updated_at=pg_catalog.clock_timestamp()
  WHERE church_id=v_run.church_id AND id=p_run_id;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','off',TRUE);
 INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
 VALUES(v_run.church_id,v_actor,'fx_valuation_cancelled','fx_valuation_run',p_run_id,'Unposted FX valuation run cancelled.',pg_catalog.jsonb_build_object('reason',pg_catalog.btrim(p_reason),'journal_id',v_run.generated_journal_id));
END;
$function$
;

ALTER FUNCTION public.accounting_cancel_fx_valuation(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_cancel_fx_valuation(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_cancel_fx_valuation(uuid, text) TO authenticated;

-- accounting_complete_fx_valuation_no_adjustment(p_run_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_complete_fx_valuation_no_adjustment(p_run_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_run record; v_nonzero integer; v_rows integer;
BEGIN
 IF v_actor IS NULL OR p_run_id IS NULL THEN RAISE EXCEPTION 'Authentication and valuation run are required.' USING ERRCODE='42501'; END IF;
 SELECT r.* INTO v_run FROM public.accounting_fx_valuation_runs r WHERE r.id=p_run_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'FX valuation run was not found.' USING ERRCODE='P0002'; END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_run.church_id::text,0));
 PERFORM public.assert_church_accounting_permission(v_run.church_id,'accounting.fx_valuation.manage');
 IF v_run.status<>'approved' OR v_run.approved_by IS NULL OR v_run.approved_by=v_run.prepared_by THEN
   RAISE EXCEPTION 'Only an independently approved valuation can be completed without an adjustment journal.' USING ERRCODE='42501';
 END IF;
 PERFORM public.accounting_validate_fx_valuation_snapshot(p_run_id);
 SELECT count(*)::integer INTO v_nonzero FROM public.accounting_fx_valuation_items i
  WHERE i.church_id=v_run.church_id AND i.valuation_run_id=p_run_id AND i.adjustment_amount<>0;
 IF v_nonzero<>0 THEN RAISE EXCEPTION 'This valuation contains non-zero adjustments and requires a generated journal.' USING ERRCODE='23514'; END IF;
 IF v_run.supersedes_run_id IS NOT NULL THEN
   PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','on',TRUE);
   UPDATE public.accounting_fx_valuation_runs
      SET status='superseded',superseded_by_run_id=p_run_id,updated_at=pg_catalog.clock_timestamp()
    WHERE church_id=v_run.church_id AND id=v_run.supersedes_run_id AND status IN ('posted','reversed','no_adjustment');
   GET DIAGNOSTICS v_rows=ROW_COUNT;
   PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','off',TRUE);
   IF v_rows<>1 THEN RAISE EXCEPTION 'The prior valuation revision cannot be superseded.' USING ERRCODE='40001'; END IF;
   INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
   VALUES(v_run.church_id,v_actor,'fx_valuation_superseded','fx_valuation_run',v_run.supersedes_run_id,
     'A later approved no-adjustment valuation revision superseded this revision.',
     pg_catalog.jsonb_build_object('superseded_by_run_id',p_run_id));
 END IF;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','on',TRUE);
 UPDATE public.accounting_fx_valuation_runs SET status='no_adjustment',posted_at=pg_catalog.clock_timestamp(),updated_at=pg_catalog.clock_timestamp()
  WHERE church_id=v_run.church_id AND id=p_run_id;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','off',TRUE);
 INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
 VALUES(v_run.church_id,v_actor,'fx_valuation_no_adjustment','fx_valuation_run',p_run_id,
   'Approved period-end valuation completed; no functional carrying-value adjustment was required.',
   pg_catalog.jsonb_build_object('item_count',(SELECT count(*) FROM public.accounting_fx_valuation_items i WHERE i.church_id=v_run.church_id AND i.valuation_run_id=p_run_id)));
END;
$function$
;

ALTER FUNCTION public.accounting_complete_fx_valuation_no_adjustment(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_complete_fx_valuation_no_adjustment(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_complete_fx_valuation_no_adjustment(uuid) TO authenticated;

-- accounting_create_fx_valuation_journal(p_run_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_create_fx_valuation_journal(p_run_id uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_run record; v_item record; v_mapping record;
 v_journal_id uuid; v_journal_number text; v_prefix text; v_next bigint; v_line integer:=0;
 v_asset_line_id uuid; v_total numeric(20,4):=0; v_expected integer:=0;
BEGIN
 IF v_actor IS NULL OR p_run_id IS NULL THEN RAISE EXCEPTION 'Authentication and valuation run are required.' USING ERRCODE='42501'; END IF;
 SELECT r.* INTO v_run FROM public.accounting_fx_valuation_runs r WHERE r.id=p_run_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'FX valuation run was not found.' USING ERRCODE='P0002'; END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_run.church_id::text,0));
 PERFORM public.assert_church_accounting_permission(v_run.church_id,'accounting.fx_valuation.manage');
 IF v_run.status<>'approved' OR v_run.approved_by IS NULL OR v_run.approved_by=v_run.prepared_by THEN
   RAISE EXCEPTION 'Only an independently approved valuation can generate a revaluation journal.' USING ERRCODE='42501';
 END IF;
 IF v_run.generated_journal_id IS NOT NULL THEN RAISE EXCEPTION 'A journal has already been generated for this valuation run.' USING ERRCODE='23505'; END IF;
 PERFORM public.accounting_validate_fx_valuation_snapshot(p_run_id);
 v_prefix:='FX-'||pg_catalog.to_char(v_run.valuation_date,'YYYY')||'-';
 SELECT pg_catalog.count(*)+1 INTO v_next FROM public.accounting_journals j
  WHERE j.church_id=v_run.church_id AND j.journal_number LIKE v_prefix||'%';
 v_journal_number:=v_prefix||pg_catalog.lpad(v_next::text,6,'0');
 SELECT pg_catalog.count(*)::integer INTO v_expected FROM public.accounting_fx_valuation_items i
  WHERE i.church_id=v_run.church_id AND i.valuation_run_id=p_run_id AND i.adjustment_amount<>0;
 IF v_expected=0 THEN RAISE EXCEPTION 'No functional carrying-value adjustment is required; do not create a zero-value journal.' USING ERRCODE='23514'; END IF;
 SELECT pg_catalog.sum(pg_catalog.abs(i.adjustment_amount)) INTO v_total
  FROM public.accounting_fx_valuation_items i WHERE i.church_id=v_run.church_id AND i.valuation_run_id=p_run_id AND i.adjustment_amount<>0;
 INSERT INTO public.accounting_journals(
   church_id,journal_number,period_id,journal_date,description,functional_currency,source_type,
   status,total_debits,total_credits,approval_required,created_by,submitted_by,submitted_at,approved_by,approved_at,fx_valuation_run_id
 ) VALUES(
   v_run.church_id,v_journal_number,v_run.accounting_period_id,v_run.valuation_date,
   pg_catalog.left('Period-end FX valuation revision '||v_run.revision||' — '||v_run.reason,500),
   v_run.functional_currency,'fx_valuation','draft',v_total,v_total,FALSE,v_run.prepared_by,
   v_run.submitted_by,v_run.submitted_at,v_run.approved_by,v_run.approved_at,p_run_id
 ) RETURNING id INTO v_journal_id;

 -- Publish run/journal linkage before asset-line insertion so the guarded
 -- line trigger can validate the approved run and item relationship.
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','on',TRUE);
 UPDATE public.accounting_fx_valuation_runs SET status='journal_created',generated_journal_id=v_journal_id,updated_at=pg_catalog.clock_timestamp()
  WHERE church_id=v_run.church_id AND id=p_run_id;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','off',TRUE);

 PERFORM pg_catalog.set_config('app.accounting_allow_native_journal_write','on',TRUE);
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_valuation_write','on',TRUE);
 FOR v_item IN
   SELECT i.* FROM public.accounting_fx_valuation_items i
    WHERE i.church_id=v_run.church_id AND i.valuation_run_id=p_run_id AND i.adjustment_amount<>0
    ORDER BY i.position_id
 LOOP
   v_line:=v_line+1;
   INSERT INTO public.accounting_journal_lines(
     church_id,journal_id,line_number,account_id,fund_id,line_description,debit_amount,credit_amount,
     account_currency,account_debit_amount,account_credit_amount,account_movement_basis,account_rate_basis,
     account_rate_to_functional,account_exchange_rate_id,account_rate_effective_date,
     account_position_id,account_position_version_snapshot,account_position_native_balance_snapshot,
     account_position_functional_carrying_snapshot,fx_valuation_item_id
   ) VALUES(
     v_run.church_id,v_journal_id,v_line,v_item.ledger_account_id,v_item.fund_id,
     'Period-end foreign-currency monetary asset revaluation',
     GREATEST(v_item.adjustment_amount,0),GREATEST(-v_item.adjustment_amount,0),
     v_item.currency_code,0,0,'fx_revaluation','closing',v_item.closing_rate_snapshot,
     v_item.closing_rate_id,v_item.closing_rate_effective_date,
     v_item.position_id,v_item.position_version_snapshot,v_item.native_balance,
     v_item.functional_carrying_amount,v_item.id
   ) RETURNING id INTO v_asset_line_id;
   v_line:=v_line+1;
   INSERT INTO public.accounting_journal_lines(
     church_id,journal_id,line_number,account_id,fund_id,line_description,debit_amount,credit_amount,generated_fx_from_line_id
   ) VALUES(
     v_run.church_id,v_journal_id,v_line,
     CASE WHEN v_item.adjustment_amount>0 THEN v_item.unrealized_gain_account_id ELSE v_item.unrealized_loss_account_id END,
     v_item.fund_id,
     CASE WHEN v_item.adjustment_amount>0 THEN 'Unrealized foreign-exchange gain' ELSE 'Unrealized foreign-exchange loss' END,
     GREATEST(-v_item.adjustment_amount,0),GREATEST(v_item.adjustment_amount,0),v_asset_line_id
   );
   PERFORM pg_catalog.set_config('app.accounting_allow_fx_item_write','on',TRUE);
   UPDATE public.accounting_fx_valuation_items SET generated_journal_line_id=v_asset_line_id
    WHERE church_id=v_run.church_id AND id=v_item.id;
   PERFORM pg_catalog.set_config('app.accounting_allow_fx_item_write','off',TRUE);
 END LOOP;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_valuation_write','off',TRUE);
 PERFORM pg_catalog.set_config('app.accounting_allow_native_journal_write','off',TRUE);
 IF v_line<>v_expected*2 THEN RAISE EXCEPTION 'Generated FX valuation journal line count is inconsistent.' USING ERRCODE='23514'; END IF;
 UPDATE public.accounting_journals SET status='approved' WHERE church_id=v_run.church_id AND id=v_journal_id;
 INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
 VALUES(v_run.church_id,v_actor,'fx_valuation_journal_created','fx_valuation_run',p_run_id,
   'Controlled revaluation journal generated from an independently approved FX valuation.',
   pg_catalog.jsonb_build_object('journal_id',v_journal_id,'journal_number',v_journal_number,'line_count',v_line,'functional_total',v_total));
 RETURN v_journal_id;
END;
$function$
;

ALTER FUNCTION public.accounting_create_fx_valuation_journal(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_create_fx_valuation_journal(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_create_fx_valuation_journal(uuid) TO authenticated;
