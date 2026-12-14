-- STAGING LIVE JOURNAL SUBMISSION AND APPROVAL FUNCTIONS
-- Reference only; not an executable migration. Captured 2026-12-14.

-- accounting_approve_journal(p_journal_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_approve_journal(p_journal_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_created_by UUID;
    v_status TEXT;
    v_total NUMERIC(20,4);
BEGIN
    IF v_actor IS NULL OR p_journal_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and journal are required' USING ERRCODE = '42501';
    END IF;

    SELECT j.church_id INTO v_church_id FROM public.accounting_journals j WHERE j.id = p_journal_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Journal was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.journals.approve');

    SELECT j.created_by, j.status, j.total_debits
      INTO v_created_by, v_status, v_total
      FROM public.accounting_journals j
     WHERE j.church_id = v_church_id AND j.id = p_journal_id
     FOR UPDATE;

    IF v_status <> 'submitted' THEN
        RAISE EXCEPTION 'Only submitted journals can be approved' USING ERRCODE = '55000';
    END IF;

    IF v_created_by IS NOT NULL AND v_created_by = v_actor THEN
        RAISE EXCEPTION 'The journal creator cannot approve their own journal' USING ERRCODE = '42501';
    END IF;

    PERFORM public.accounting_assert_journal_native_snapshots(p_journal_id);

    UPDATE public.accounting_journals
       SET status = 'approved',
           approved_by = v_actor,
           approved_at = pg_catalog.clock_timestamp()
     WHERE church_id = v_church_id AND id = p_journal_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        v_church_id, v_actor, 'journal_approved', 'journal', p_journal_id,
        'Journal approved by an authorized independent approver.',
        pg_catalog.jsonb_build_object('total_debits', v_total)
    );
END;
$function$
;

ALTER FUNCTION public.accounting_approve_journal(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_approve_journal(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_approve_journal(uuid) TO authenticated;

-- accounting_submit_journal(p_journal_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_submit_journal(p_journal_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_created_by UUID;
    v_status TEXT;
    v_period_id UUID;
    v_journal_date DATE;
    v_period_status TEXT;
    v_start_date DATE;
    v_end_date DATE;
    v_threshold NUMERIC(20,4);
    v_debits NUMERIC(20,4);
    v_credits NUMERIC(20,4);
    v_actual_debits NUMERIC(20,4);
    v_actual_credits NUMERIC(20,4);
    v_line_count INTEGER;
    v_currency TEXT;
    v_requires_approval BOOLEAN;
BEGIN
    IF v_actor IS NULL OR p_journal_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and journal are required' USING ERRCODE = '42501';
    END IF;

    SELECT j.church_id INTO v_church_id FROM public.accounting_journals j WHERE j.id = p_journal_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Journal was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.journals.create');

    SELECT j.created_by, j.status, j.period_id, j.journal_date,
           j.total_debits, j.total_credits, j.functional_currency
      INTO v_created_by, v_status, v_period_id, v_journal_date,
           v_debits, v_credits, v_currency
      FROM public.accounting_journals j
     WHERE j.church_id = v_church_id AND j.id = p_journal_id
     FOR UPDATE;

    IF v_status <> 'draft' OR v_created_by IS DISTINCT FROM v_actor THEN
        RAISE EXCEPTION 'Only the creator may submit their own draft journal' USING ERRCODE = '42501';
    END IF;

    PERFORM public.accounting_assert_journal_native_snapshots(p_journal_id);

    SELECT p.status, p.start_date, p.end_date
      INTO v_period_status, v_start_date, v_end_date
      FROM public.accounting_periods p
     WHERE p.church_id = v_church_id AND p.id = v_period_id
     FOR SHARE;

    IF NOT FOUND OR v_period_status <> 'open'
       OR v_journal_date < v_start_date OR v_journal_date > v_end_date THEN
        RAISE EXCEPTION 'Journal period is no longer open or does not contain the journal date' USING ERRCODE = '23514';
    END IF;

    SELECT COALESCE(pg_catalog.sum(l.debit_amount), 0),
           COALESCE(pg_catalog.sum(l.credit_amount), 0),
           pg_catalog.count(*)::INTEGER
      INTO v_actual_debits, v_actual_credits, v_line_count
      FROM public.accounting_journal_lines l
     WHERE l.church_id = v_church_id AND l.journal_id = p_journal_id;

    IF v_line_count < 2 OR v_debits <= 0 OR v_debits <> v_credits
       OR v_actual_debits <> v_actual_credits
       OR v_actual_debits <> v_debits OR v_actual_credits <> v_credits THEN
        RAISE EXCEPTION 'Only a balanced journal with at least two matching debit/credit lines can be submitted' USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT l.fund_id
        FROM public.accounting_journal_lines l
        WHERE l.church_id = v_church_id AND l.journal_id = p_journal_id
        GROUP BY l.fund_id
        HAVING pg_catalog.sum(l.debit_amount) <> pg_catalog.sum(l.credit_amount)
    ) THEN
        RAISE EXCEPTION 'Every fund represented in a journal must balance independently before submission' USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.accounting_journal_lines l
        JOIN public.accounting_accounts a
          ON a.church_id = l.church_id AND a.id = l.account_id
        WHERE l.church_id = v_church_id AND l.journal_id = p_journal_id
          AND (a.is_active IS NOT TRUE OR a.allow_direct_posting IS NOT TRUE)
    ) THEN
        RAISE EXCEPTION 'All journal accounts must remain active and direct-postable before submission' USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.accounting_journal_lines l
        LEFT JOIN public.accounting_funds f
          ON f.church_id = l.church_id AND f.id = l.fund_id
        WHERE l.church_id = v_church_id AND l.journal_id = p_journal_id
          AND l.fund_id IS NOT NULL AND (f.id IS NULL OR f.is_active IS NOT TRUE)
    ) OR EXISTS (
        SELECT 1
        FROM public.accounting_journal_lines l
        LEFT JOIN public.accounting_departments d
          ON d.church_id = l.church_id AND d.id = l.department_id
        WHERE l.church_id = v_church_id AND l.journal_id = p_journal_id
          AND l.department_id IS NOT NULL AND (d.id IS NULL OR d.is_active IS NOT TRUE)
    ) THEN
        RAISE EXCEPTION 'All journal funds and departments must remain active before submission' USING ERRCODE = '23514';
    END IF;

    SELECT s.journal_approval_threshold
      INTO v_threshold
      FROM public.accounting_settings s
     WHERE s.church_id = v_church_id
       AND s.functional_currency = v_currency
       AND s.setup_completed_at IS NOT NULL
     FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Initialized church accounting settings were not found' USING ERRCODE = '55000';
    END IF;

    v_requires_approval := v_debits >= v_threshold;

    UPDATE public.accounting_journals
       SET status = 'submitted',
           approval_required = v_requires_approval,
           submitted_by = v_actor,
           submitted_at = pg_catalog.clock_timestamp()
     WHERE church_id = v_church_id AND id = p_journal_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        v_church_id, v_actor, 'journal_submitted', 'journal', p_journal_id,
        'Journal submitted for posting review.',
        pg_catalog.jsonb_build_object(
            'total_debits', v_debits,
            'functional_currency', v_currency,
            'approval_required', v_requires_approval,
            'approval_threshold', v_threshold
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_submit_journal(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_submit_journal(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_submit_journal(uuid) TO authenticated;
