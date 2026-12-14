-- Live Staging Accounting workflow function snapshots captured 2026-12-14.
-- REFERENCE ONLY: not an executable migration. Reconcile dependencies,
-- table baselines, grants and tests before incorporating into a migration.

-- accounting_assert_period_close_ready(p_church_id uuid, p_period_id uuid, p_period_start date, p_period_end date, p_functional_currency text, p_timezone_name text, p_excluded_journal_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_assert_period_close_ready(p_church_id uuid, p_period_id uuid, p_period_start date, p_period_end date, p_functional_currency text, p_timezone_name text, p_excluded_journal_id uuid DEFAULT NULL::uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF EXISTS (
        SELECT 1
          FROM public.accounting_journals j
         WHERE j.church_id = p_church_id
           AND j.period_id = p_period_id
           AND j.status IN ('draft','submitted','approved')
           AND (p_excluded_journal_id IS NULL OR j.id <> p_excluded_journal_id)
    ) THEN
        RAISE EXCEPTION
            'Period cannot close: draft, submitted or approved journals remain unresolved.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_source_events e
         WHERE e.church_id = p_church_id
           AND COALESCE(
               (e.source_event_at AT TIME ZONE p_timezone_name)::DATE,
               (e.created_at AT TIME ZONE p_timezone_name)::DATE
           ) BETWEEN p_period_start AND p_period_end
           AND e.status IN ('requires_review','journal_created')
    ) THEN
        RAISE EXCEPTION
            'Period cannot close: unresolved accounting source events remain.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_reconciliation_accounts ra
         WHERE ra.church_id = p_church_id
           AND ra.is_active IS TRUE
           AND NOT EXISTS (
               SELECT 1
                 FROM public.accounting_reconciliations r
                 JOIN public.accounting_reconciliation_statements st
                   ON st.church_id = r.church_id
                  AND st.id = r.statement_id
                WHERE r.church_id = p_church_id
                  AND r.reconciliation_account_id = ra.id
                  AND r.status = 'completed'
                  AND st.status = 'reconciled'
                  AND st.statement_start_date <= p_period_end
                  AND st.statement_end_date >= p_period_end
           )
    ) THEN
        RAISE EXCEPTION
            'Period cannot close: every active reconciliation account needs a completed reconciliation statement covering the period end date.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_fx_account_fund_positions p
         WHERE p.church_id = p_church_id
           AND p.currency_code <> p_functional_currency
           AND p.native_balance <> 0
    ) AND NOT EXISTS (
        SELECT 1
          FROM public.accounting_fx_valuation_runs vr
         WHERE vr.church_id = p_church_id
           AND vr.accounting_period_id = p_period_id
           AND vr.status IN ('posted','no_adjustment')
    ) THEN
        RAISE EXCEPTION
            'Period cannot close: foreign-currency monetary positions require a completed period-end FX valuation.'
            USING ERRCODE = '23514';
    END IF;
END;
$function$
;

ALTER FUNCTION public.accounting_assert_period_close_ready(uuid, uuid, date, date, text, text, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_assert_period_close_ready(uuid, uuid, date, date, text, text, uuid) FROM PUBLIC, anon, authenticated, service_role;

-- accounting_close_period(p_period_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_close_period(p_period_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_start DATE;
    v_end DATE;
    v_status TEXT;
    v_timezone TEXT;
    v_currency TEXT;
    v_local_today DATE;
BEGIN
    IF v_actor IS NULL OR p_period_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and period are required.'
            USING ERRCODE = '42501';
    END IF;
    IF length(btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Close reason must contain 10 to 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT p.church_id, p.start_date, p.end_date, p.status
      INTO v_church_id, v_start, v_end, v_status
      FROM public.accounting_periods p
     WHERE p.id = p_period_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Accounting period was not found.' USING ERRCODE = 'P0002';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_church_id::TEXT, 0)
    );
    PERFORM public.assert_church_accounting_permission(
        v_church_id, 'accounting.periods.manage'
    );

    IF v_status <> 'open' THEN
        RAISE EXCEPTION 'Only an open accounting period can be closed.'
            USING ERRCODE = '55000';
    END IF;

    SELECT s.functional_currency, s.timezone_name,
           pg_catalog.timezone(s.timezone_name, clock_timestamp())::DATE
      INTO v_currency, v_timezone, v_local_today
      FROM public.accounting_settings s
     WHERE s.church_id = v_church_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Accounting settings were not found.' USING ERRCODE = 'P0002';
    END IF;

    IF v_end >= v_local_today THEN
        RAISE EXCEPTION 'A period can only be closed after its end date has fully elapsed in the church timezone.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_fiscal_year_close_runs fr
         WHERE fr.church_id = v_church_id
           AND fr.final_period_id = p_period_id
           AND fr.status = 'prepared'
    ) THEN
        RAISE EXCEPTION 'This is the final period of a prepared fiscal-year close; finalize it through the fiscal-year close workflow.'
            USING ERRCODE = '55000';
    END IF;

    PERFORM public.accounting_assert_period_close_ready(
        v_church_id, p_period_id, v_start, v_end,
        v_currency, v_timezone, NULL
    );

    UPDATE public.accounting_periods
       SET status = 'closed',
           closed_at = clock_timestamp(),
           closed_by = v_actor
     WHERE church_id = v_church_id
       AND id = p_period_id
       AND status = 'open';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Period state changed during close; retry after refreshing.'
            USING ERRCODE = '40001';
    END IF;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        v_church_id, v_actor, 'accounting_period_closed',
        'accounting_period', p_period_id,
        'Accounting period closed after readiness checks passed.',
        pg_catalog.jsonb_build_object(
            'start_date', v_start,
            'end_date', v_end,
            'reason', btrim(p_reason)
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_close_period(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_close_period(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_close_period(uuid, text) TO authenticated;

-- accounting_finalize_fiscal_year_close(p_close_run_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_finalize_fiscal_year_close(p_close_run_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_run RECORD;
    v_period_status TEXT;
    v_timezone TEXT;
    v_currency TEXT;
    v_local_today DATE;
    v_journal RECORD;
    v_opening_nonzero BOOLEAN;
    v_period_start DATE;
    v_month_count INTEGER;
BEGIN
    IF v_actor IS NULL OR p_close_run_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and fiscal-year close run are required.'
            USING ERRCODE = '42501';
    END IF;
    IF length(btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Finalization reason must contain 10 to 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT fr.*
      INTO v_run
      FROM public.accounting_fiscal_year_close_runs fr
     WHERE fr.id = p_close_run_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Fiscal-year close run was not found.'
            USING ERRCODE = 'P0002';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_run.church_id::TEXT, 0)
    );
    PERFORM public.assert_church_accounting_permission(
        v_run.church_id, 'accounting.fiscal_year.close'
    );

    IF v_run.status <> 'prepared' THEN
        RAISE EXCEPTION 'Only a prepared fiscal-year close can be finalized.'
            USING ERRCODE = '55000';
    END IF;
    IF v_run.prepared_by = v_actor THEN
        RAISE EXCEPTION 'The fiscal-year close preparer cannot independently finalize the close.'
            USING ERRCODE = '42501';
    END IF;

    SELECT s.timezone_name, s.functional_currency,
           pg_catalog.timezone(s.timezone_name, clock_timestamp())::DATE
      INTO v_timezone, v_currency, v_local_today
      FROM public.accounting_settings s
     WHERE s.church_id = v_run.church_id;

    IF NOT FOUND OR v_currency <> v_run.functional_currency THEN
        RAISE EXCEPTION 'Accounting settings are missing or the functional currency changed after preparation.'
            USING ERRCODE = '23514';
    END IF;
    IF v_run.fiscal_year_end >= v_local_today THEN
        RAISE EXCEPTION 'Fiscal year has not fully elapsed in the church timezone.'
            USING ERRCODE = '23514';
    END IF;

    SELECT p.status, p.start_date
      INTO v_period_status, v_period_start
      FROM public.accounting_periods p
     WHERE p.church_id = v_run.church_id
       AND p.id = v_run.final_period_id
     FOR UPDATE;

    IF NOT FOUND OR v_period_status <> 'open' THEN
        RAISE EXCEPTION 'The fiscal-year final period must remain open until this close is finalized.'
            USING ERRCODE = '23514';
    END IF;

    SELECT pg_catalog.count(*)::INTEGER
      INTO v_month_count
      FROM pg_catalog.generate_series(0, 11) AS gs(month_offset)
      JOIN public.accounting_periods p
        ON p.church_id = v_run.church_id
       AND p.period_type = 'monthly'
       AND p.start_date =
           (v_run.fiscal_year_start + pg_catalog.make_interval(months => gs.month_offset))::DATE
       AND p.end_date =
           (v_run.fiscal_year_start + pg_catalog.make_interval(months => gs.month_offset)
                                   + INTERVAL '1 month' - INTERVAL '1 day')::DATE
       AND p.status = CASE WHEN gs.month_offset = 11 THEN 'open' ELSE 'closed' END;

    IF v_month_count <> 12 THEN
        RAISE EXCEPTION 'Fiscal-year finalization blocked: the 12 monthly periods are no longer in the required state (first 11 closed, final month open).'
            USING ERRCODE = '23514';
    END IF;

    IF v_run.journal_id IS NOT NULL THEN
        SELECT j.status, j.approved_by, j.created_by, j.posted_by,
               j.journal_date, j.period_id, j.source_type,
               j.functional_currency
          INTO v_journal
          FROM public.accounting_journals j
         WHERE j.church_id = v_run.church_id
           AND j.id = v_run.journal_id
         FOR UPDATE;

        IF NOT FOUND
           OR v_journal.status <> 'posted'
           OR v_journal.approved_by IS NULL
           OR v_journal.approved_by = v_journal.created_by
           OR v_journal.created_by <> v_run.prepared_by
           OR v_journal.source_type <> 'manual'
           OR v_journal.journal_date <> v_run.fiscal_year_end
           OR v_journal.period_id <> v_run.final_period_id
           OR v_journal.functional_currency <> v_run.functional_currency THEN
            RAISE EXCEPTION 'Fiscal-year closing journal must be posted through the standard independently approved manual-journal workflow.'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    -- Re-run end-date readiness checks, excluding only the close journal
    -- associated with this run.
    PERFORM public.accounting_assert_period_close_ready(
        v_run.church_id,
        v_run.final_period_id,
        v_period_start,
        v_run.fiscal_year_end,
        v_run.functional_currency,
        v_timezone,
        v_run.journal_id
    );

    -- Recheck unresolved journals across the entire fiscal year.
    IF EXISTS (
        SELECT 1
          FROM public.accounting_journals j
         WHERE j.church_id = v_run.church_id
           AND j.journal_date BETWEEN v_run.fiscal_year_start AND v_run.fiscal_year_end
           AND j.status IN ('draft','submitted','approved')
           AND (v_run.journal_id IS NULL OR j.id <> v_run.journal_id)
    ) THEN
        RAISE EXCEPTION 'Fiscal-year finalization blocked: unresolved journals remain in the fiscal year.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_source_events e
         WHERE e.church_id = v_run.church_id
           AND COALESCE(
               (e.source_event_at AT TIME ZONE v_timezone)::DATE,
               (e.created_at AT TIME ZONE v_timezone)::DATE
           ) BETWEEN v_run.fiscal_year_start AND v_run.fiscal_year_end
           AND e.status IN ('requires_review','journal_created')
    ) THEN
        RAISE EXCEPTION 'Fiscal-year finalization blocked: unresolved accounting source events were created or returned after preparation.'
            USING ERRCODE = '23514';
    END IF;

    -- Opening temporary-account balances must still be zero.
    SELECT EXISTS (
        SELECT 1
          FROM public.accounting_journals j
          JOIN public.accounting_journal_lines l
            ON l.church_id = j.church_id AND l.journal_id = j.id
          JOIN public.accounting_accounts a
            ON a.church_id = l.church_id AND a.id = l.account_id
         WHERE j.church_id = v_run.church_id
           AND j.journal_date < v_run.fiscal_year_start
           AND j.status IN ('posted','reversed')
           AND a.account_type IN ('income','expense')
         GROUP BY l.account_id, l.fund_id
        HAVING pg_catalog.sum(l.debit_amount - l.credit_amount) <> 0
    ) INTO v_opening_nonzero;

    IF v_opening_nonzero THEN
        RAISE EXCEPTION 'Fiscal-year finalization blocked: prior-year income/expense opening balances are nonzero.'
            USING ERRCODE = '23514';
    END IF;

    -- After the closing journal posts, all income/expense balances for this
    -- fiscal year must net to zero by account and fund.
    IF EXISTS (
        SELECT 1
          FROM public.accounting_journals j
          JOIN public.accounting_journal_lines l
            ON l.church_id = j.church_id AND l.journal_id = j.id
          JOIN public.accounting_accounts a
            ON a.church_id = l.church_id AND a.id = l.account_id
         WHERE j.church_id = v_run.church_id
           AND j.journal_date BETWEEN v_run.fiscal_year_start AND v_run.fiscal_year_end
           AND j.status IN ('posted','reversed')
           AND a.account_type IN ('income','expense')
         GROUP BY l.account_id, l.fund_id
        HAVING pg_catalog.sum(l.debit_amount - l.credit_amount) <> 0
    ) THEN
        RAISE EXCEPTION 'Fiscal-year finalization blocked: income/expense accounts still have nonzero balances after the closing journal.'
            USING ERRCODE = '23514';
    END IF;

    UPDATE public.accounting_periods
       SET status = 'closed',
           closed_at = clock_timestamp(),
           closed_by = v_actor
     WHERE church_id = v_run.church_id
       AND id = v_run.final_period_id
       AND status = 'open';

    UPDATE public.accounting_fiscal_year_close_runs
       SET status = 'closed',
           closed_by = v_actor,
           closed_at = clock_timestamp(),
           updated_at = clock_timestamp()
     WHERE church_id = v_run.church_id
       AND id = p_close_run_id
       AND status = 'prepared';

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        v_run.church_id, v_actor, 'accounting_period_closed',
        'accounting_period', v_run.final_period_id,
        'Final fiscal-year accounting period closed after the approved closing journal was posted.',
        pg_catalog.jsonb_build_object(
            'fiscal_year_close_run_id', p_close_run_id,
            'fiscal_year_end', v_run.fiscal_year_end,
            'reason', btrim(p_reason)
        )
    );

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        v_run.church_id, v_actor, 'fiscal_year_closed',
        'fiscal_year_close', p_close_run_id,
        'Fiscal year closed after independent preparation, journal approval, posting and final readiness checks.',
        pg_catalog.jsonb_build_object(
            'fiscal_year_start', v_run.fiscal_year_start,
            'fiscal_year_end', v_run.fiscal_year_end,
            'final_period_id', v_run.final_period_id,
            'journal_id', v_run.journal_id,
            'prepared_by', v_run.prepared_by,
            'closed_by', v_actor,
            'reason', btrim(p_reason)
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_finalize_fiscal_year_close(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_finalize_fiscal_year_close(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_finalize_fiscal_year_close(uuid, text) TO authenticated;

-- accounting_prepare_fiscal_year_close(p_church_id uuid, p_fiscal_year_start date, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_prepare_fiscal_year_close(p_church_id uuid, p_fiscal_year_start date, p_reason text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_start DATE := p_fiscal_year_start;
    v_end DATE;
    v_period_start DATE;
    v_final_period_id UUID;
    v_currency TEXT;
    v_timezone TEXT;
    v_start_month SMALLINT;
    v_local_today DATE;
    v_month_count INTEGER;
    v_opening_nonzero BOOLEAN;
    v_run_id UUID;
    v_journal_id UUID;
    v_line_count INTEGER;
    v_lines JSONB;
    v_description TEXT;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL OR v_start IS NULL THEN
        RAISE EXCEPTION 'Authentication, church and fiscal-year start are required.'
            USING ERRCODE = '42501';
    END IF;
    IF length(btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Preparation reason must contain 10 to 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    PERFORM public.assert_church_accounting_permission(
        p_church_id, 'accounting.fiscal_year.prepare'
    );
    PERFORM public.assert_church_accounting_permission(
        p_church_id, 'accounting.journals.create'
    );
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_church_id::TEXT, 0)
    );

    SELECT s.functional_currency, s.timezone_name, s.fiscal_year_start_month,
           pg_catalog.timezone(s.timezone_name, clock_timestamp())::DATE
      INTO v_currency, v_timezone, v_start_month, v_local_today
      FROM public.accounting_settings s
     WHERE s.church_id = p_church_id
       AND s.setup_completed_at IS NOT NULL
     FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Completed accounting setup is required before fiscal-year closing.'
            USING ERRCODE = '55000';
    END IF;

    IF EXTRACT(MONTH FROM v_start)::INTEGER <> v_start_month
       OR pg_catalog.date_trunc('month', v_start)::DATE <> v_start THEN
        RAISE EXCEPTION 'Fiscal-year start must be the first day of the configured fiscal-year start month.'
            USING ERRCODE = '22023';
    END IF;

    v_end := (v_start + INTERVAL '1 year' - INTERVAL '1 day')::DATE;

    IF v_end >= v_local_today THEN
        RAISE EXCEPTION 'A fiscal year can only be closed after its end date has fully elapsed in the church timezone.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_fiscal_year_close_runs fr
         WHERE fr.church_id = p_church_id
           AND fr.fiscal_year_start = v_start
    ) THEN
        RAISE EXCEPTION 'A fiscal-year close run already exists for this fiscal year; duplicate preparation is blocked.'
            USING ERRCODE = '23505';
    END IF;

    -- Require all 12 monthly periods, with the first 11 closed and the final
    -- month open so the standard journal workflow can post the close journal.
    SELECT pg_catalog.count(*)::INTEGER
      INTO v_month_count
      FROM pg_catalog.generate_series(0, 11) AS gs(month_offset)
      JOIN public.accounting_periods p
        ON p.church_id = p_church_id
       AND p.period_type = 'monthly'
       AND p.start_date =
           (v_start + pg_catalog.make_interval(months => gs.month_offset))::DATE
       AND p.end_date =
           (v_start + pg_catalog.make_interval(months => gs.month_offset)
                    + INTERVAL '1 month' - INTERVAL '1 day')::DATE
       AND p.status = CASE WHEN gs.month_offset = 11 THEN 'open' ELSE 'closed' END;

    IF v_month_count <> 12 THEN
        RAISE EXCEPTION 'Fiscal-year preparation requires 12 contiguous monthly periods: the first 11 closed and the final month open.'
            USING ERRCODE = '23514';
    END IF;

    SELECT p.id, p.start_date
      INTO v_final_period_id, v_period_start
      FROM public.accounting_periods p
     WHERE p.church_id = p_church_id
       AND p.period_type = 'monthly'
       AND p.start_date = pg_catalog.date_trunc('month', v_end)::DATE
       AND p.end_date = v_end
       AND p.status = 'open'
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The final fiscal-year accounting period is not open.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_journals j
         WHERE j.church_id = p_church_id
           AND j.journal_date BETWEEN v_start AND v_end
           AND j.status IN ('draft','submitted','approved')
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: unresolved draft, submitted or approved journals remain in the fiscal year.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_source_events e
         WHERE e.church_id = p_church_id
           AND COALESCE(
               (e.source_event_at AT TIME ZONE v_timezone)::DATE,
               (e.created_at AT TIME ZONE v_timezone)::DATE
           ) BETWEEN v_start AND v_end
           AND e.status IN ('requires_review','journal_created')
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: unresolved accounting source events remain.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_reconciliation_accounts ra
         WHERE ra.church_id = p_church_id
           AND ra.is_active IS TRUE
           AND NOT EXISTS (
               SELECT 1
                 FROM public.accounting_reconciliations r
                 JOIN public.accounting_reconciliation_statements st
                   ON st.church_id = r.church_id
                  AND st.id = r.statement_id
                WHERE r.church_id = p_church_id
                  AND r.reconciliation_account_id = ra.id
                  AND r.status = 'completed'
                  AND st.status = 'reconciled'
                  AND st.statement_start_date <= v_end
                  AND st.statement_end_date >= v_end
           )
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: every active reconciliation account needs a completed statement covering the fiscal-year end date.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_fx_account_fund_positions p
         WHERE p.church_id = p_church_id
           AND p.currency_code <> v_currency
           AND p.native_balance <> 0
    ) AND NOT EXISTS (
        SELECT 1
          FROM public.accounting_fx_valuation_runs vr
         WHERE vr.church_id = p_church_id
           AND vr.accounting_period_id = v_final_period_id
           AND vr.status IN ('posted','no_adjustment')
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: foreign-currency monetary positions require a completed final-period FX valuation.'
            USING ERRCODE = '23514';
    END IF;

    -- Opening income/expense balances must already be zero. Otherwise the
    -- current year close would accidentally absorb prior-year retained results.
    SELECT EXISTS (
        SELECT 1
          FROM public.accounting_journals j
          JOIN public.accounting_journal_lines l
            ON l.church_id = j.church_id AND l.journal_id = j.id
          JOIN public.accounting_accounts a
            ON a.church_id = l.church_id AND a.id = l.account_id
         WHERE j.church_id = p_church_id
           AND j.journal_date < v_start
           AND j.status IN ('posted','reversed')
           AND a.account_type IN ('income','expense')
         GROUP BY l.account_id, l.fund_id
        HAVING pg_catalog.sum(l.debit_amount - l.credit_amount) <> 0
    ) INTO v_opening_nonzero;

    IF v_opening_nonzero THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: income or expense accounts have nonzero opening balances. Resolve prior-year closing history first.'
            USING ERRCODE = '23514';
    END IF;

    -- Existing posted journal balances must use the current functional currency.
    IF EXISTS (
        SELECT 1
          FROM public.accounting_journals j
         WHERE j.church_id = p_church_id
           AND j.journal_date <= v_end
           AND j.status IN ('posted','reversed')
           AND j.functional_currency <> v_currency
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: posted journal history contains a different functional currency.'
            USING ERRCODE = '23514';
    END IF;

    -- Every posting account with activity must still be eligible for a new
    -- controlled closing entry, and every affected fund must remain active.
    IF EXISTS (
        WITH movement AS (
            SELECT l.fund_id, l.account_id, l.department_id
              FROM public.accounting_journals j
              JOIN public.accounting_journal_lines l
                ON l.church_id = j.church_id AND l.journal_id = j.id
              JOIN public.accounting_accounts a
                ON a.church_id = l.church_id AND a.id = l.account_id
             WHERE j.church_id = p_church_id
               AND j.journal_date BETWEEN v_start AND v_end
               AND j.status IN ('posted','reversed')
               AND a.account_type IN ('income','expense')
             GROUP BY l.fund_id, l.account_id, l.department_id
            HAVING pg_catalog.sum(l.debit_amount - l.credit_amount) <> 0
        )
        SELECT 1
          FROM movement m
          JOIN public.accounting_accounts a
            ON a.church_id = p_church_id AND a.id = m.account_id
          LEFT JOIN public.accounting_funds f
            ON f.church_id = p_church_id AND f.id = m.fund_id
         WHERE a.is_active IS NOT TRUE
            OR a.allow_direct_posting IS NOT TRUE
            OR a.currency_code <> v_currency
            OR f.id IS NULL
            OR f.is_active IS NOT TRUE
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: an income/expense account or fund with a nonzero closing balance is inactive, non-postable or uses a different currency.'
            USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        WITH movement AS (
            SELECT l.fund_id, l.account_id, l.department_id
              FROM public.accounting_journals j
              JOIN public.accounting_journal_lines l
                ON l.church_id = j.church_id AND l.journal_id = j.id
              JOIN public.accounting_accounts a
                ON a.church_id = l.church_id AND a.id = l.account_id
             WHERE j.church_id = p_church_id
               AND j.journal_date BETWEEN v_start AND v_end
               AND j.status IN ('posted','reversed')
               AND a.account_type IN ('income','expense')
               AND l.department_id IS NOT NULL
             GROUP BY l.fund_id, l.account_id, l.department_id
            HAVING pg_catalog.sum(l.debit_amount - l.credit_amount) <> 0
        )
        SELECT 1
          FROM movement m
          JOIN public.accounting_departments d
            ON d.church_id = p_church_id AND d.id = m.department_id
         WHERE d.is_active IS NOT TRUE
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: an inactive department has income/expense activity. Restore the department or resolve the historical dimension before closing.'
            USING ERRCODE = '23514';
    END IF;

    -- A fund with nonzero P&L movement must have an explicit valid mapping.
    IF EXISTS (
        WITH movement AS (
            SELECT l.fund_id
              FROM public.accounting_journals j
              JOIN public.accounting_journal_lines l
                ON l.church_id = j.church_id AND l.journal_id = j.id
              JOIN public.accounting_accounts a
                ON a.church_id = l.church_id AND a.id = l.account_id
             WHERE j.church_id = p_church_id
               AND j.journal_date BETWEEN v_start AND v_end
               AND j.status IN ('posted','reversed')
               AND a.account_type IN ('income','expense')
             GROUP BY l.fund_id, l.account_id, l.department_id
            HAVING pg_catalog.sum(l.debit_amount - l.credit_amount) <> 0
        )
        SELECT 1
          FROM movement m
          LEFT JOIN public.accounting_funds f
            ON f.church_id = p_church_id AND f.id = m.fund_id
          LEFT JOIN public.accounting_fund_net_asset_mappings mp
            ON mp.church_id = p_church_id AND mp.fund_id = m.fund_id
          LEFT JOIN public.accounting_accounts na
            ON na.church_id = p_church_id AND na.id = mp.net_asset_account_id
         WHERE f.id IS NULL
            OR mp.id IS NULL
            OR na.id IS NULL
            OR na.account_type <> 'net_assets'
            OR na.normal_balance <> 'credit'
            OR na.is_active IS NOT TRUE
            OR na.allow_direct_posting IS NOT TRUE
            OR na.currency_code <> v_currency
    ) THEN
        RAISE EXCEPTION 'Fiscal-year preparation blocked: one or more funds with operating activity lack a valid explicit net-asset mapping.'
            USING ERRCODE = '23514';
    END IF;

    INSERT INTO public.accounting_fiscal_year_close_runs (
        church_id, fiscal_year_start, fiscal_year_end, final_period_id,
        functional_currency, status, reason, prepared_by
    ) VALUES (
        p_church_id, v_start, v_end, v_final_period_id,
        v_currency, 'prepared', btrim(p_reason), v_actor
    )
    RETURNING id INTO v_run_id;

    -- Store a deterministic snapshot by account/fund/department. Closing
    -- balances are in the functional currency only.
    WITH movement AS (
        SELECT
            l.fund_id,
            l.account_id,
            l.department_id,
            a.account_code,
            a.account_name,
            f.fund_code,
            pg_catalog.sum(l.debit_amount - l.credit_amount)::NUMERIC(20,4)
                AS signed_balance
        FROM public.accounting_journals j
        JOIN public.accounting_journal_lines l
          ON l.church_id = j.church_id AND l.journal_id = j.id
        JOIN public.accounting_accounts a
          ON a.church_id = l.church_id AND a.id = l.account_id
        JOIN public.accounting_funds f
          ON f.church_id = l.church_id AND f.id = l.fund_id
        WHERE j.church_id = p_church_id
          AND j.journal_date BETWEEN v_start AND v_end
          AND j.status IN ('posted','reversed')
          AND a.account_type IN ('income','expense')
        GROUP BY l.fund_id, l.account_id, l.department_id,
                 a.account_code, a.account_name, f.fund_code
        HAVING pg_catalog.sum(l.debit_amount - l.credit_amount) <> 0
    ),
    fund_totals AS (
        SELECT fund_id, pg_catalog.sum(signed_balance)::NUMERIC(20,4) AS signed_total
          FROM movement
         GROUP BY fund_id
    ),
    candidates AS (
        SELECT
            'temporary_account'::TEXT AS line_kind,
            m.fund_id,
            m.account_id,
            m.department_id,
            m.account_code,
            m.account_name,
            m.signed_balance,
            GREATEST(-m.signed_balance, 0)::NUMERIC(20,4) AS debit_amount,
            GREATEST(m.signed_balance, 0)::NUMERIC(20,4) AS credit_amount,
            pg_catalog.left(
                'Fiscal-year close - ' || m.account_code || ' ' || m.account_name,
                500
            ) AS line_description,
            m.fund_code,
            1 AS sort_group
        FROM movement m

        UNION ALL

        SELECT
            'net_asset_offset'::TEXT,
            ft.fund_id,
            mp.net_asset_account_id,
            NULL::UUID,
            na.account_code,
            na.account_name,
            ft.signed_total,
            GREATEST(ft.signed_total, 0)::NUMERIC(20,4),
            GREATEST(-ft.signed_total, 0)::NUMERIC(20,4),
            pg_catalog.left(
                'Fiscal-year net result transfer - ' || f.fund_code,
                500
            ),
            f.fund_code,
            2
        FROM fund_totals ft
        JOIN public.accounting_funds f
          ON f.church_id = p_church_id AND f.id = ft.fund_id
        JOIN public.accounting_fund_net_asset_mappings mp
          ON mp.church_id = p_church_id AND mp.fund_id = ft.fund_id
        JOIN public.accounting_accounts na
          ON na.church_id = p_church_id AND na.id = mp.net_asset_account_id
        WHERE ft.signed_total <> 0
    ),
    numbered AS (
        SELECT
            row_number() OVER (
                ORDER BY fund_code, sort_group, account_code, account_name,
                         department_id NULLS FIRST
            )::INTEGER AS line_number,
            *
        FROM candidates
    )
    INSERT INTO public.accounting_fiscal_year_close_items (
        church_id, close_run_id, line_number, line_kind, fund_id,
        account_id, department_id, account_code_snapshot,
        account_name_snapshot, line_description_snapshot,
        signed_balance_snapshot, debit_amount, credit_amount
    )
    SELECT
        p_church_id, v_run_id, line_number, line_kind, fund_id,
        account_id, department_id, account_code, account_name,
        line_description, signed_balance, debit_amount, credit_amount
    FROM numbered;

    SELECT pg_catalog.count(*)::INTEGER
      INTO v_line_count
      FROM public.accounting_fiscal_year_close_items i
     WHERE i.church_id = p_church_id
       AND i.close_run_id = v_run_id;

    IF v_line_count = 1 OR v_line_count > 500 THEN
        RAISE EXCEPTION 'Fiscal-year closing journal requires between 2 and 500 lines; generated line count was %.', v_line_count
            USING ERRCODE = '23514';
    END IF;

    IF v_line_count >= 2 THEN
        SELECT pg_catalog.jsonb_agg(
                   pg_catalog.jsonb_build_object(
                       'account_id', i.account_id,
                       'fund_id', i.fund_id,
                       'department_id', i.department_id,
                       'debit_amount', i.debit_amount,
                       'credit_amount', i.credit_amount,
                       'description', i.line_description_snapshot
                   )
                   ORDER BY i.line_number
               )
          INTO v_lines
          FROM public.accounting_fiscal_year_close_items i
         WHERE i.church_id = p_church_id
           AND i.close_run_id = v_run_id;

        v_description := pg_catalog.left(
            'Fiscal-year closing entries for ' ||
            pg_catalog.to_char(v_start, 'YYYY-MM-DD') || ' to ' ||
            pg_catalog.to_char(v_end, 'YYYY-MM-DD') || '. ' ||
            btrim(p_reason),
            500
        );

        -- Uses the existing secure journal creation pipeline. The resulting
        -- journal is a normal manual draft; ordinary submit/approve/post
        -- controls, including independent approval and reconciliation
        -- cutoffs, remain authoritative.
        v_journal_id := public.accounting_create_journal(
            p_church_id, v_final_period_id, v_end, v_description, v_lines
        );

        UPDATE public.accounting_fiscal_year_close_runs
           SET journal_id = v_journal_id,
               updated_at = clock_timestamp()
         WHERE church_id = p_church_id AND id = v_run_id;

        UPDATE public.accounting_fiscal_year_close_items i
           SET journal_line_id = jl.id
          FROM public.accounting_journal_lines jl
         WHERE i.church_id = p_church_id
           AND i.close_run_id = v_run_id
           AND jl.church_id = p_church_id
           AND jl.journal_id = v_journal_id
           AND jl.line_number = i.line_number;
    END IF;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        p_church_id, v_actor, 'fiscal_year_close_prepared',
        'fiscal_year_close', v_run_id,
        'Fiscal-year closing snapshot prepared; generated journal, when needed, remains subject to the standard journal workflow.',
        pg_catalog.jsonb_build_object(
            'fiscal_year_start', v_start,
            'fiscal_year_end', v_end,
            'final_period_id', v_final_period_id,
            'functional_currency', v_currency,
            'journal_id', v_journal_id,
            'line_count', v_line_count,
            'reason', btrim(p_reason)
        )
    );

    RETURN v_run_id;
END;
$function$
;

ALTER FUNCTION public.accounting_prepare_fiscal_year_close(uuid, date, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_prepare_fiscal_year_close(uuid, date, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_prepare_fiscal_year_close(uuid, date, text) TO authenticated;

-- accounting_reopen_period(p_period_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_reopen_period(p_period_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_start DATE;
    v_end DATE;
    v_status TEXT;
    v_closed_by UUID;
BEGIN
    IF v_actor IS NULL OR p_period_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and period are required.'
            USING ERRCODE = '42501';
    END IF;
    IF length(btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Reopen reason must contain 10 to 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT p.church_id, p.start_date, p.end_date, p.status, p.closed_by
      INTO v_church_id, v_start, v_end, v_status, v_closed_by
      FROM public.accounting_periods p
     WHERE p.id = p_period_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Accounting period was not found.' USING ERRCODE = 'P0002';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_church_id::TEXT, 0)
    );
    PERFORM public.assert_church_accounting_permission(
        v_church_id, 'accounting.periods.reopen'
    );

    IF v_status <> 'closed' THEN
        RAISE EXCEPTION 'Only a closed period can be reopened. Locked periods require a separately governed unlock process.'
            USING ERRCODE = '55000';
    END IF;

    IF v_closed_by IS NOT NULL AND v_closed_by = v_actor THEN
        RAISE EXCEPTION 'The user who closed the period cannot independently reopen it.'
            USING ERRCODE = '42501';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_periods later_period
         WHERE later_period.church_id = v_church_id
           AND later_period.start_date > v_end
           AND later_period.status IN ('closed','locked')
    ) THEN
        RAISE EXCEPTION 'A later period is already closed or locked; reopen periods in reverse chronological order.'
            USING ERRCODE = '55000';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_fiscal_year_close_runs fr
         WHERE fr.church_id = v_church_id
           AND fr.status = 'closed'
           AND fr.fiscal_year_start <= v_start
           AND fr.fiscal_year_end >= v_end
    ) THEN
        RAISE EXCEPTION 'A completed fiscal-year close covers this period; use the fiscal-year correction workflow.'
            USING ERRCODE = '55000';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_fiscal_year_close_runs fr
         WHERE fr.church_id = v_church_id
           AND fr.status = 'prepared'
           AND fr.fiscal_year_start <= v_start
           AND fr.fiscal_year_end >= v_end
    ) THEN
        RAISE EXCEPTION 'A prepared fiscal-year close covers this period; finish or resolve that close before reopening an earlier period.'
            USING ERRCODE = '55000';
    END IF;

    UPDATE public.accounting_periods
       SET status = 'open',
           closed_at = NULL,
           closed_by = NULL
     WHERE church_id = v_church_id
       AND id = p_period_id
       AND status = 'closed';

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        v_church_id, v_actor, 'accounting_period_reopened',
        'accounting_period', p_period_id,
        'Accounting period reopened by an independent authorized user.',
        pg_catalog.jsonb_build_object(
            'start_date', v_start,
            'end_date', v_end,
            'previous_closed_by', v_closed_by,
            'reason', btrim(p_reason)
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_reopen_period(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_reopen_period(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_reopen_period(uuid, text) TO authenticated;

-- accounting_set_fund_net_asset_mapping(p_church_id uuid, p_fund_id uuid, p_net_asset_account_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_set_fund_net_asset_mapping(p_church_id uuid, p_fund_id uuid, p_net_asset_account_id uuid, p_reason text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_functional_currency TEXT;
    v_fund_type TEXT;
    v_mapping_id UUID;
    v_account_type TEXT;
    v_account_normal_balance TEXT;
    v_account_active BOOLEAN;
    v_direct_posting BOOLEAN;
    v_account_currency TEXT;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL
       OR p_fund_id IS NULL OR p_net_asset_account_id IS NULL THEN
        RAISE EXCEPTION 'Authentication, church, fund and net-asset account are required.'
            USING ERRCODE = '42501';
    END IF;

    IF length(btrim(COALESCE(p_reason, ''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Mapping reason must contain 10 to 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    PERFORM public.assert_church_accounting_permission(
        p_church_id, 'accounting.fiscal_year.configure'
    );
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_church_id::TEXT, 0)
    );

    SELECT s.functional_currency
      INTO v_functional_currency
      FROM public.accounting_settings s
     WHERE s.church_id = p_church_id
     FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Accounting settings were not found for this church.'
            USING ERRCODE = 'P0002';
    END IF;

    SELECT f.fund_type
      INTO v_fund_type
      FROM public.accounting_funds f
     WHERE f.church_id = p_church_id
       AND f.id = p_fund_id
       AND f.is_active IS TRUE
     FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'An active fund belonging to this church is required.'
            USING ERRCODE = '23503';
    END IF;

    SELECT a.account_type, a.normal_balance, a.is_active, a.allow_direct_posting, a.currency_code
      INTO v_account_type, v_account_normal_balance, v_account_active, v_direct_posting, v_account_currency
      FROM public.accounting_accounts a
     WHERE a.church_id = p_church_id
       AND a.id = p_net_asset_account_id
     FOR SHARE;

    IF NOT FOUND
       OR v_account_type <> 'net_assets'
       OR v_account_normal_balance <> 'credit'
       OR v_account_active IS NOT TRUE
       OR v_direct_posting IS NOT TRUE
       OR v_account_currency <> v_functional_currency THEN
        RAISE EXCEPTION
            'Mapping target must be an active, direct-posting net-assets account in the church functional currency.'
            USING ERRCODE = '23514';
    END IF;

    INSERT INTO public.accounting_fund_net_asset_mappings (
        church_id, fund_id, net_asset_account_id, change_reason,
        created_by, updated_by
    ) VALUES (
        p_church_id, p_fund_id, p_net_asset_account_id, btrim(p_reason),
        v_actor, v_actor
    )
    ON CONFLICT (church_id, fund_id)
    DO UPDATE SET
        net_asset_account_id = EXCLUDED.net_asset_account_id,
        change_reason = EXCLUDED.change_reason,
        updated_by = EXCLUDED.updated_by,
        updated_at = clock_timestamp()
    RETURNING id INTO v_mapping_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        p_church_id, v_actor, 'fund_net_asset_mapping_updated',
        'fund_net_asset_mapping', v_mapping_id,
        'Fund net-asset account mapping was created or updated.',
        pg_catalog.jsonb_build_object(
            'fund_id', p_fund_id,
            'fund_type', v_fund_type,
            'net_asset_account_id', p_net_asset_account_id,
            'reason', btrim(p_reason)
        )
    );

    RETURN v_mapping_id;
END;
$function$
;

ALTER FUNCTION public.accounting_set_fund_net_asset_mapping(uuid, uuid, uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_set_fund_net_asset_mapping(uuid, uuid, uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_set_fund_net_asset_mapping(uuid, uuid, uuid, text) TO authenticated;
