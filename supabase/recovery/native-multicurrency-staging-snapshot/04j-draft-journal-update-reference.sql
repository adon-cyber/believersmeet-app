-- STAGING LIVE DRAFT JOURNAL UPDATE RPC
-- Reference only; not an executable migration. Captured 2026-12-14.
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
-- Rebuilds line snapshots through accounting_replace_journal_lines and
-- recalculates FX rates/position snapshots after draft edits.

CREATE OR REPLACE FUNCTION public.accounting_update_draft_journal(p_journal_id uuid, p_period_id uuid, p_journal_date date, p_description text, p_lines jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_created_by UUID;
    v_status TEXT;
    v_period_start DATE;
    v_period_end DATE;
    v_period_status TEXT;
    v_totals RECORD;
    v_previous_date DATE;
    v_previous_period UUID;
BEGIN
    IF v_actor IS NULL OR p_journal_id IS NULL OR p_period_id IS NULL OR p_journal_date IS NULL THEN
        RAISE EXCEPTION 'Authentication, journal, period, and journal date are required' USING ERRCODE = '42501';
    END IF;

    SELECT j.church_id INTO v_church_id
    FROM public.accounting_journals j
    WHERE j.id = p_journal_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Journal was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.journals.create');

    SELECT j.created_by, j.status, j.journal_date, j.period_id
      INTO v_created_by, v_status, v_previous_date, v_previous_period
      FROM public.accounting_journals j
     WHERE j.church_id = v_church_id AND j.id = p_journal_id
     FOR UPDATE;

    IF NOT FOUND OR v_status <> 'draft' OR v_created_by IS DISTINCT FROM v_actor THEN
        RAISE EXCEPTION 'Only the creator may edit their own draft journal' USING ERRCODE = '42501';
    END IF;

    SELECT p.start_date, p.end_date, p.status
      INTO v_period_start, v_period_end, v_period_status
      FROM public.accounting_periods p
     WHERE p.church_id = v_church_id AND p.id = p_period_id
     FOR SHARE;

    IF NOT FOUND OR v_period_status <> 'open'
       OR p_journal_date < v_period_start OR p_journal_date > v_period_end THEN
        RAISE EXCEPTION 'Journal date must fall within an open accounting period belonging to this church' USING ERRCODE = '23514';
    END IF;

    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_description, ''))) NOT BETWEEN 1 AND 500 THEN
        RAISE EXCEPTION 'Journal description must contain 1 to 500 characters' USING ERRCODE = '22023';
    END IF;

    UPDATE public.accounting_journals
       SET period_id = p_period_id,
           journal_date = p_journal_date,
           description = pg_catalog.btrim(p_description)
     WHERE church_id = v_church_id AND id = p_journal_id;

    SELECT * INTO v_totals
      FROM public.accounting_replace_journal_lines(v_church_id, p_journal_id, p_lines);

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        v_church_id, v_actor, 'journal_updated', 'journal', p_journal_id,
        'Draft journal updated.',
        pg_catalog.jsonb_build_object(
            'previous_period_id', v_previous_period,
            'period_id', p_period_id,
            'previous_journal_date', v_previous_date,
            'journal_date', p_journal_date,
            'native_rates_recalculated', TRUE,
            'total_debits', v_totals.total_debits,
            'total_credits', v_totals.total_credits,
            'line_count', v_totals.line_count
        )
    );

    RETURN p_journal_id;
END;
$function$
;

ALTER FUNCTION public.accounting_update_draft_journal(uuid, uuid, date, text, jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_update_draft_journal(uuid, uuid, date, text, jsonb) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_update_draft_journal(uuid, uuid, date, text, jsonb) TO authenticated;
