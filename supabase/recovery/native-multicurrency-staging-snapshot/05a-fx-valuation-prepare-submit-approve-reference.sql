-- STAGING LIVE FX VALUATION PREPARATION, SUBMISSION AND APPROVAL
-- Reference only; not an executable migration. Captured 2026-12-14.

-- accounting_approve_fx_valuation(p_run_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_approve_fx_valuation(p_run_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_run record;
BEGIN
 IF v_actor IS NULL OR p_run_id IS NULL THEN RAISE EXCEPTION 'Authentication and valuation run are required.' USING ERRCODE='42501'; END IF;
 SELECT r.* INTO v_run FROM public.accounting_fx_valuation_runs r WHERE r.id=p_run_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'FX valuation run was not found.' USING ERRCODE='P0002'; END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_run.church_id::text,0));
 PERFORM public.assert_church_accounting_permission(v_run.church_id,'accounting.fx_valuation.approve');
 IF v_run.status<>'submitted' THEN RAISE EXCEPTION 'Only a submitted FX valuation can be approved.' USING ERRCODE='55000'; END IF;
 IF v_run.prepared_by=v_actor OR v_run.submitted_by=v_actor THEN RAISE EXCEPTION 'The preparer/submitter cannot approve their own FX valuation.' USING ERRCODE='42501'; END IF;
 PERFORM public.accounting_validate_fx_valuation_snapshot(p_run_id);
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','on',TRUE);
 UPDATE public.accounting_fx_valuation_runs SET status='approved',approved_by=v_actor,approved_at=pg_catalog.clock_timestamp(),updated_at=pg_catalog.clock_timestamp()
 WHERE church_id=v_run.church_id AND id=p_run_id;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','off',TRUE);
 INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
 VALUES(v_run.church_id,v_actor,'fx_valuation_approved','fx_valuation_run',p_run_id,'FX valuation independently approved.',pg_catalog.jsonb_build_object('prepared_by',v_run.prepared_by,'submitted_by',v_run.submitted_by,'approved_by',v_actor));
END;
$function$
;

ALTER FUNCTION public.accounting_approve_fx_valuation(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_approve_fx_valuation(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_approve_fx_valuation(uuid) TO authenticated;

-- accounting_prepare_fx_valuation(p_church_id uuid, p_period_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_prepare_fx_valuation(p_church_id uuid, p_period_id uuid, p_reason text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_period record;
    v_functional text;
    v_multicurrency_enabled boolean;
    v_latest_id uuid;
    v_revision integer;
    v_run_id uuid;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL OR p_period_id IS NULL THEN
        RAISE EXCEPTION 'Authentication, church and accounting period are required.' USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Valuation reason must contain 10 to 500 characters.' USING ERRCODE='22023';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::text,0));
    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.fx_valuation.manage');

    SELECT s.functional_currency,s.native_multicurrency_journals_enabled
      INTO v_functional,v_multicurrency_enabled
      FROM public.accounting_settings s
     WHERE s.church_id=p_church_id AND s.setup_completed_at IS NOT NULL
     FOR SHARE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Initialized Accounting settings are required.' USING ERRCODE='55000';
    END IF;
    IF v_multicurrency_enabled IS NOT TRUE THEN
        RAISE EXCEPTION 'New FX valuation preparation is disabled until the church native multicurrency feature gate is enabled.'
            USING ERRCODE='55000';
    END IF;

    SELECT p.id,p.start_date,p.end_date,p.status
      INTO v_period
      FROM public.accounting_periods p
     WHERE p.church_id=p_church_id AND p.id=p_period_id
     FOR UPDATE;
    IF NOT FOUND OR v_period.status<>'open' THEN
        RAISE EXCEPTION 'FX valuation can only be prepared for an open accounting period.' USING ERRCODE='23514';
    END IF;

    SELECT r.id INTO v_latest_id
      FROM public.accounting_fx_valuation_runs r
     WHERE r.church_id=p_church_id AND r.accounting_period_id=p_period_id
       AND r.status IN ('posted','superseded','reversed','no_adjustment')
     ORDER BY r.revision DESC
     LIMIT 1;

    SELECT COALESCE(pg_catalog.max(r.revision),0)+1
      INTO v_revision
      FROM public.accounting_fx_valuation_runs r
     WHERE r.church_id=p_church_id AND r.accounting_period_id=p_period_id;

    INSERT INTO public.accounting_fx_valuation_runs(
        church_id,accounting_period_id,valuation_date,functional_currency,status,revision,
        prepared_by,supersedes_run_id,reason
    ) VALUES(
        p_church_id,p_period_id,v_period.end_date,v_functional,'draft',v_revision,
        v_actor,v_latest_id,pg_catalog.btrim(p_reason)
    ) RETURNING id INTO v_run_id;

    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES(
        p_church_id,v_actor,'fx_valuation_prepared','fx_valuation_run',v_run_id,
        'Period-end foreign-exchange valuation run prepared.',
        pg_catalog.jsonb_build_object(
            'period_id',p_period_id,
            'valuation_date',v_period.end_date,
            'functional_currency',v_functional,
            'revision',v_revision,
            'supersedes_run_id',v_latest_id,
            'reason',pg_catalog.btrim(p_reason),
            'native_multicurrency_gate',v_multicurrency_enabled
        )
    );

    RETURN v_run_id;
END;
$function$
;

ALTER FUNCTION public.accounting_prepare_fx_valuation(uuid, uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_prepare_fx_valuation(uuid, uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_prepare_fx_valuation(uuid, uuid, text) TO authenticated;

-- accounting_submit_fx_valuation(p_run_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_submit_fx_valuation(p_run_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_run record;
BEGIN
 IF v_actor IS NULL OR p_run_id IS NULL THEN RAISE EXCEPTION 'Authentication and valuation run are required.' USING ERRCODE='42501'; END IF;
 SELECT r.* INTO v_run FROM public.accounting_fx_valuation_runs r WHERE r.id=p_run_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'FX valuation run was not found.' USING ERRCODE='P0002'; END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_run.church_id::text,0));
 PERFORM public.assert_church_accounting_permission(v_run.church_id,'accounting.fx_valuation.manage');
 IF v_run.status<>'calculated' OR v_run.prepared_by<>v_actor THEN RAISE EXCEPTION 'Only the preparer may submit their calculated FX valuation.' USING ERRCODE='42501'; END IF;
 PERFORM public.accounting_validate_fx_valuation_snapshot(p_run_id);
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','on',TRUE);
 UPDATE public.accounting_fx_valuation_runs SET status='submitted',submitted_by=v_actor,submitted_at=pg_catalog.clock_timestamp(),updated_at=pg_catalog.clock_timestamp()
 WHERE church_id=v_run.church_id AND id=p_run_id;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','off',TRUE);
 INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
 VALUES(v_run.church_id,v_actor,'fx_valuation_submitted','fx_valuation_run',p_run_id,'FX valuation submitted for independent approval.',pg_catalog.jsonb_build_object('revision',v_run.revision,'valuation_date',v_run.valuation_date));
END;
$function$
;

ALTER FUNCTION public.accounting_submit_fx_valuation(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_submit_fx_valuation(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_submit_fx_valuation(uuid) TO authenticated;
