-- STAGING LIVE ACCOUNTING JOURNAL REVERSAL RPC
-- Reference only; not an executable migration. Captured 2026-12-14.
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
-- Creates an exact line-for-line native/functional/rate snapshot reversal,
-- rejects unsafe FX valuation reversal after later foreign movements, and
-- submits the reversal journal for independent approval.

CREATE OR REPLACE FUNCTION public.accounting_reverse_journal(p_journal_id uuid, p_reversal_date date, p_reason text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID:=auth.uid();
    v_church_id UUID;
    v_original_status TEXT;
    v_original_number TEXT;
    v_period_id UUID;
    v_period_count INTEGER;
    v_currency TEXT;
    v_total NUMERIC(20,4);
    v_prefix TEXT;
    v_next_number BIGINT;
    v_reversal_number TEXT;
    v_reversal_id UUID;
    v_fx_run_id UUID;
    v_fx_run_status TEXT;
    v_fx_valuation_date DATE;
BEGIN
    IF v_actor IS NULL OR p_journal_id IS NULL OR p_reversal_date IS NULL THEN
        RAISE EXCEPTION 'Authentication, journal and reversal date are required.' USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Reversal reason must contain 10 to 500 characters.' USING ERRCODE='22023';
    END IF;
    SELECT j.church_id INTO v_church_id FROM public.accounting_journals j WHERE j.id=p_journal_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Original journal was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT,0));
    PERFORM public.assert_church_accounting_permission(v_church_id,'accounting.journals.reverse');

    SELECT j.status,j.journal_number,j.functional_currency,j.total_debits,j.fx_valuation_run_id
      INTO v_original_status,v_original_number,v_currency,v_total,v_fx_run_id
      FROM public.accounting_journals j
     WHERE j.church_id=v_church_id AND j.id=p_journal_id FOR UPDATE;
    IF v_original_status<>'posted' THEN
        RAISE EXCEPTION 'Only a posted journal can be reversed.' USING ERRCODE='55000';
    END IF;
    IF v_fx_run_id IS NOT NULL THEN
        SELECT r.status,r.valuation_date INTO v_fx_run_status,v_fx_valuation_date
          FROM public.accounting_fx_valuation_runs r
         WHERE r.church_id=v_church_id AND r.id=v_fx_run_id
         FOR UPDATE;
        IF NOT FOUND OR v_fx_run_status<>'posted' THEN
            RAISE EXCEPTION 'Only the current posted FX valuation revision may be reversed. A superseded revision is retained as the basis for later corrections.' USING ERRCODE='55000';
        END IF;
        IF p_reversal_date<v_fx_valuation_date THEN
            RAISE EXCEPTION 'FX valuation reversal date cannot precede its original valuation date.' USING ERRCODE='23514';
        END IF;
        IF EXISTS (
            SELECT 1
              FROM public.accounting_fx_valuation_items i
              JOIN public.accounting_journal_lines later_line
                ON later_line.church_id=i.church_id AND later_line.account_position_id=i.position_id
              JOIN public.accounting_journals later_journal
                ON later_journal.church_id=later_line.church_id AND later_journal.id=later_line.journal_id
              JOIN public.accounting_journals valuation_journal
                ON valuation_journal.church_id=v_church_id AND valuation_journal.id=p_journal_id
             WHERE i.church_id=v_church_id AND i.valuation_run_id=v_fx_run_id
               AND later_journal.id<>p_journal_id
               AND later_journal.status IN ('posted','reversed')
               AND later_journal.posted_at>valuation_journal.posted_at
        ) THEN
            RAISE EXCEPTION 'This FX valuation cannot be reversed after later foreign-currency movements have consumed its carrying-value basis. Use a current-period correcting valuation instead.' USING ERRCODE='55000';
        END IF;
    END IF;
    IF EXISTS(
        SELECT 1 FROM public.accounting_journals j
         WHERE j.church_id=v_church_id AND j.reversal_of_journal_id=p_journal_id AND j.status<>'voided'
    ) THEN
        RAISE EXCEPTION 'A non-voided reversal journal already exists.' USING ERRCODE='23505';
    END IF;
    IF EXISTS(
        SELECT 1 FROM public.accounting_journal_lines l
         WHERE l.church_id=v_church_id AND l.journal_id=p_journal_id
           AND l.account_currency<>v_currency AND l.transaction_rate_effective_date>p_reversal_date
    ) THEN
        RAISE EXCEPTION 'Reversal date cannot precede an original transaction-rate effective date.' USING ERRCODE='23514';
    END IF;

    SELECT pg_catalog.count(*) INTO v_period_count
      FROM public.accounting_periods p
     WHERE p.church_id=v_church_id AND p.status='open'
       AND p.start_date<=p_reversal_date AND p.end_date>=p_reversal_date;
    IF v_period_count<>1 THEN
        RAISE EXCEPTION 'Reversal date must fall in exactly one open accounting period.' USING ERRCODE='23514';
    END IF;
    SELECT p.id INTO v_period_id FROM public.accounting_periods p
     WHERE p.church_id=v_church_id AND p.status='open'
       AND p.start_date<=p_reversal_date AND p.end_date>=p_reversal_date FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'The selected reversal period was closed during the operation.' USING ERRCODE='23514'; END IF;
    PERFORM 1 FROM public.accounting_settings s
     WHERE s.church_id=v_church_id AND s.setup_completed_at IS NOT NULL FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Initialized Accounting settings were not found.' USING ERRCODE='55000'; END IF;

    -- Lock foreign positions in deterministic order and save current versions.
    PERFORM p.id
      FROM public.accounting_fx_account_fund_positions p
     WHERE p.church_id=v_church_id
       AND EXISTS (
           SELECT 1
             FROM public.accounting_journal_lines l
            WHERE l.church_id=v_church_id
              AND l.journal_id=p_journal_id
              AND l.account_position_id=p.id
       )
     ORDER BY p.id
     FOR UPDATE;

    v_prefix:='RJ-'||pg_catalog.to_char(p_reversal_date,'YYYY')||'-';
    SELECT pg_catalog.count(*)+1 INTO v_next_number
      FROM public.accounting_journals j
     WHERE j.church_id=v_church_id AND j.journal_number LIKE v_prefix||'%';
    v_reversal_number:=v_prefix||pg_catalog.lpad(v_next_number::TEXT,6,'0');

    INSERT INTO public.accounting_journals(
        church_id,journal_number,period_id,journal_date,description,functional_currency,
        source_type,reversal_of_journal_id,status,total_debits,total_credits,approval_required,created_by
    ) VALUES(
        v_church_id,v_reversal_number,v_period_id,p_reversal_date,
        pg_catalog.left('Reversal of '||v_original_number||': '||pg_catalog.btrim(p_reason),500),
        v_currency,'manual_reversal',p_journal_id,'draft',v_total,v_total,TRUE,v_actor
    ) RETURNING id INTO v_reversal_id;

    PERFORM pg_catalog.set_config('app.accounting_allow_native_journal_write','on',TRUE);
    INSERT INTO public.accounting_journal_lines(
        church_id,journal_id,line_number,account_id,fund_id,department_id,line_description,
        debit_amount,credit_amount,account_currency,account_debit_amount,account_credit_amount,
        account_movement_basis,account_rate_basis,account_rate_to_functional,account_exchange_rate_id,
        account_rate_effective_date,transaction_currency,transaction_debit_amount,transaction_credit_amount,
        transaction_rate_to_functional,transaction_exchange_rate_id,transaction_rate_effective_date,
        transaction_reference,account_position_id,account_position_version_snapshot,
        account_position_native_balance_snapshot,account_position_functional_carrying_snapshot,
        reversal_of_line_id
    )
    SELECT
        o.church_id,v_reversal_id,o.line_number,o.account_id,o.fund_id,o.department_id,
        pg_catalog.left('Reversal: '||COALESCE(o.line_description,'Original journal line'),500),
        o.credit_amount,o.debit_amount,o.account_currency,o.account_credit_amount,o.account_debit_amount,
        'reversal_snapshot','reversal_snapshot',o.account_rate_to_functional,o.account_exchange_rate_id,
        o.account_rate_effective_date,o.transaction_currency,o.transaction_credit_amount,o.transaction_debit_amount,
        o.transaction_rate_to_functional,o.transaction_exchange_rate_id,o.transaction_rate_effective_date,
        o.transaction_reference,o.account_position_id,p.position_version,p.native_balance,p.functional_carrying_amount,
        o.id
      FROM public.accounting_journal_lines o
      LEFT JOIN public.accounting_fx_account_fund_positions p
        ON p.church_id=o.church_id AND p.id=o.account_position_id
     WHERE o.church_id=v_church_id AND o.journal_id=p_journal_id
     ORDER BY o.line_number;

    -- A reversed system-generated FX line points to the reversed foreign line,
    -- while reversal_of_line_id retains its exact original line counterpart.
    UPDATE public.accounting_journal_lines rev_fx
       SET generated_fx_from_line_id=rev_native.id
      FROM public.accounting_journal_lines original_fx
      JOIN public.accounting_journal_lines rev_native
        ON rev_native.church_id=original_fx.church_id
       AND rev_native.journal_id=v_reversal_id
       AND rev_native.reversal_of_line_id=original_fx.generated_fx_from_line_id
     WHERE rev_fx.church_id=v_church_id AND rev_fx.journal_id=v_reversal_id
       AND rev_fx.reversal_of_line_id=original_fx.id
       AND original_fx.church_id=v_church_id AND original_fx.journal_id=p_journal_id
       AND original_fx.generated_fx_from_line_id IS NOT NULL;
    PERFORM pg_catalog.set_config('app.accounting_allow_native_journal_write','off',TRUE);

    UPDATE public.accounting_journals
       SET status='submitted',submitted_by=v_actor,submitted_at=pg_catalog.clock_timestamp()
     WHERE church_id=v_church_id AND id=v_reversal_id;

    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES(
        v_church_id,v_actor,'journal_reversal_requested','journal',p_journal_id,
        'Exact native and functional snapshot reversal created and submitted for independent approval.',
        pg_catalog.jsonb_build_object(
            'reversal_journal_id',v_reversal_id,'reversal_journal_number',v_reversal_number,
            'reversal_date',p_reversal_date,'reason',pg_catalog.btrim(p_reason),
            'original_snapshots_reused',TRUE
        )
    );
    RETURN v_reversal_id;
END;
$function$
;

ALTER FUNCTION public.accounting_reverse_journal(uuid, date, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_reverse_journal(uuid, date, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_reverse_journal(uuid, date, text) TO authenticated;
