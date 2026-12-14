-- Live Staging Accounting workflow function snapshots captured 2026-12-14.
-- REFERENCE ONLY: not an executable migration. Reconcile dependencies,
-- table baselines, grants and tests before incorporating into a migration.

-- accounting_update_reporting_currency(p_church_id uuid, p_reporting_currency text, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_update_reporting_currency(p_church_id uuid, p_reporting_currency text, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_code text:=NULLIF(pg_catalog.upper(pg_catalog.btrim(p_reporting_currency)),'');
        v_old text;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and church are required.' USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'A reason of 10 to 500 characters is required.' USING ERRCODE='22023';
    END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::text,0));
    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.settings.manage');
    IF v_code IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.accounting_church_currencies cc
        JOIN public.accounting_currency_catalog c ON c.currency_code=cc.currency_code
        WHERE cc.church_id=p_church_id AND cc.currency_code=v_code
          AND cc.is_enabled IS TRUE AND c.is_current IS TRUE
          AND c.is_platform_supported IS TRUE
    ) THEN
        RAISE EXCEPTION 'Reporting currency must be enabled and platform-supported for this church.' USING ERRCODE='23514';
    END IF;
    SELECT s.reporting_currency INTO v_old
      FROM public.accounting_settings s WHERE s.church_id=p_church_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Church accounting has not been initialized.' USING ERRCODE='55000'; END IF;
    IF v_old IS NOT DISTINCT FROM v_code THEN RETURN; END IF;

    UPDATE public.accounting_settings SET reporting_currency=v_code WHERE church_id=p_church_id;
    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES(
        p_church_id,v_actor,'reporting_currency_updated','accounting_settings',NULL,
        'Reporting currency updated. Reason: '||pg_catalog.btrim(p_reason),
        pg_catalog.jsonb_build_object('old_reporting_currency',v_old,
          'new_reporting_currency',v_code,'reason',pg_catalog.btrim(p_reason))
    );
END;
$function$
;

ALTER FUNCTION public.accounting_update_reporting_currency(uuid, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_update_reporting_currency(uuid, text, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_update_reporting_currency(uuid, text, text) TO authenticated;
