-- STAGING LIVE ACCOUNTING JOURNAL POSTING RPC
-- Reference only; not an executable migration. Captured 2026-12-14.
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
-- Performs native snapshot validation, period and balance checks, atomic
-- account/fund FX position updates, journal state transition and audit logging.

CREATE OR REPLACE FUNCTION public.accounting_post_journal(p_journal_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_status TEXT;
    v_period_id UUID;
    v_journal_date DATE;
    v_total_debits NUMERIC(20,4);
    v_total_credits NUMERIC(20,4);
    v_actual_debits NUMERIC(20,4);
    v_actual_credits NUMERIC(20,4);
    v_line_count INTEGER;
    v_approval_required BOOLEAN;
    v_approved_by UUID;
    v_created_by UUID;
    v_reversal_of UUID;
    v_source_event_id UUID;
    v_period_status TEXT;
    v_period_start DATE;
    v_period_end DATE;
    v_original_status TEXT;
    v_position RECORD;
    v_rows INTEGER;
    v_native_after NUMERIC(20,4);
    v_carrying_after NUMERIC(20,4);
BEGIN
    IF v_actor IS NULL OR p_journal_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and journal are required' USING ERRCODE = '42501';
    END IF;

    SELECT j.church_id INTO v_church_id FROM public.accounting_journals j WHERE j.id = p_journal_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Journal was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.journals.post');

    SELECT j.status, j.period_id, j.journal_date, j.total_debits,
           j.total_credits, j.approval_required, j.approved_by,
           j.created_by, j.reversal_of_journal_id, j.source_event_id
      INTO v_status, v_period_id, v_journal_date, v_total_debits,
           v_total_credits, v_approval_required, v_approved_by,
           v_created_by, v_reversal_of, v_source_event_id
      FROM public.accounting_journals j
     WHERE j.church_id = v_church_id AND j.id = p_journal_id
     FOR UPDATE;

    IF v_status NOT IN ('submitted', 'approved') THEN
        RAISE EXCEPTION 'Only submitted or approved journals can be posted' USING ERRCODE = '55000';
    END IF;

    SELECT COALESCE(pg_catalog.sum(l.debit_amount), 0),
           COALESCE(pg_catalog.sum(l.credit_amount), 0),
           pg_catalog.count(*)::INTEGER
      INTO v_actual_debits, v_actual_credits, v_line_count
      FROM public.accounting_journal_lines l
     WHERE l.church_id = v_church_id AND l.journal_id = p_journal_id;

    IF v_line_count < 2 OR v_total_debits <= 0 OR v_total_debits <> v_total_credits
       OR v_actual_debits <> v_actual_credits
       OR v_actual_debits <> v_total_debits OR v_actual_credits <> v_total_credits THEN
        RAISE EXCEPTION 'Journal is not balanced or its line totals do not match the journal header' USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT l.fund_id
        FROM public.accounting_journal_lines l
        WHERE l.church_id = v_church_id AND l.journal_id = p_journal_id
        GROUP BY l.fund_id
        HAVING pg_catalog.sum(l.debit_amount) <> pg_catalog.sum(l.credit_amount)
    ) THEN
        RAISE EXCEPTION 'Every fund represented in a journal must balance independently before posting' USING ERRCODE = '23514';
    END IF;

    IF v_approval_required IS TRUE AND (v_status <> 'approved' OR v_approved_by IS NULL) THEN
        RAISE EXCEPTION 'This journal requires independent approval before posting' USING ERRCODE = '42501';
    END IF;

    IF v_approved_by IS NOT NULL AND v_created_by IS NOT NULL
       AND v_approved_by = v_created_by THEN
        RAISE EXCEPTION 'Journal creator and approver must be different users' USING ERRCODE = '42501';
    END IF;

    SELECT p.status, p.start_date, p.end_date
      INTO v_period_status, v_period_start, v_period_end
      FROM public.accounting_periods p
     WHERE p.church_id = v_church_id AND p.id = v_period_id
     FOR UPDATE;

    IF NOT FOUND OR v_period_status <> 'open'
       OR v_journal_date < v_period_start OR v_journal_date > v_period_end THEN
        RAISE EXCEPTION 'Journal cannot post because its accounting period is not open or does not contain its date' USING ERRCODE = '23514';
    END IF;


    PERFORM public.accounting_assert_journal_native_snapshots(p_journal_id);

    -- Completed bank/mobile/cash reconciliations establish a posting cutoff.
    -- No later posting may be backdated into a completed statement period.
    IF EXISTS(
        SELECT 1
          FROM public.accounting_journal_lines jl
          JOIN public.accounting_reconciliation_accounts ra
            ON ra.church_id=jl.church_id AND ra.ledger_account_id=jl.account_id
          JOIN public.accounting_reconciliations r
            ON r.church_id=ra.church_id AND r.reconciliation_account_id=ra.id AND r.status='completed'
          JOIN public.accounting_reconciliation_statements st
            ON st.church_id=r.church_id AND st.id=r.statement_id
         WHERE jl.church_id=v_church_id AND jl.journal_id=p_journal_id
           AND jl.account_movement_basis<>'fx_revaluation'
           AND r.completed_at IS NOT NULL AND v_journal_date<=st.statement_end_date
    ) THEN
        RAISE EXCEPTION 'Journal date is on or before a completed reconciliation cutoff. Use the controlled reconciliation reopen/correction process.' USING ERRCODE='23514';
    END IF;

    IF v_reversal_of IS NULL AND (
        EXISTS (
            SELECT 1
            FROM public.accounting_journal_lines l
            JOIN public.accounting_accounts a
              ON a.church_id = l.church_id AND a.id = l.account_id
            WHERE l.church_id = v_church_id AND l.journal_id = p_journal_id
              AND (a.is_active IS NOT TRUE OR a.allow_direct_posting IS NOT TRUE)
        ) OR EXISTS (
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
        )
    ) THEN
        RAISE EXCEPTION 'Journal contains an inactive, non-postable, or foreign accounting dimension' USING ERRCODE = '23514';
    END IF;

    IF v_reversal_of IS NOT NULL THEN
        SELECT j.status INTO v_original_status
        FROM public.accounting_journals j
        WHERE j.church_id = v_church_id AND j.id = v_reversal_of
        FOR UPDATE;
        IF NOT FOUND OR v_original_status <> 'posted' THEN
            RAISE EXCEPTION 'A reversal can only be posted while its original journal remains posted' USING ERRCODE = '23514';
        END IF;
    END IF;


    -- Apply foreign account/fund movements atomically with journal posting.
    -- Snapshot validation above holds the position rows FOR UPDATE.
    FOR v_position IN
        SELECT l.account_position_id,
               pg_catalog.max(l.account_position_version_snapshot) AS snapshot_version,
               pg_catalog.sum(l.account_debit_amount-l.account_credit_amount) AS native_delta,
               pg_catalog.sum(l.debit_amount-l.credit_amount) AS carrying_delta
          FROM public.accounting_journal_lines l
         WHERE l.church_id=v_church_id AND l.journal_id=p_journal_id
           AND l.account_position_id IS NOT NULL
         GROUP BY l.account_position_id
         ORDER BY l.account_position_id
    LOOP
        SELECT p.native_balance+v_position.native_delta,
               p.functional_carrying_amount+v_position.carrying_delta
          INTO v_native_after,v_carrying_after
          FROM public.accounting_fx_account_fund_positions p
         WHERE p.church_id=v_church_id AND p.id=v_position.account_position_id
           AND p.position_version=v_position.snapshot_version
         FOR UPDATE;
        IF NOT FOUND OR v_native_after<0 OR v_carrying_after<0 THEN
            RAISE EXCEPTION 'Foreign position changed or would become negative during posting; retry after resolving the stale movement.' USING ERRCODE='40001';
        END IF;
        IF v_native_after=0 THEN
            IF pg_catalog.abs(v_carrying_after)>0.0001 THEN
                RAISE EXCEPTION 'A fully depleted foreign position must have zero carrying value.' USING ERRCODE='23514';
            END IF;
            v_carrying_after:=0;
        END IF;
        UPDATE public.accounting_fx_account_fund_positions
           SET native_balance=pg_catalog.round(v_native_after,4),
               functional_carrying_amount=pg_catalog.round(v_carrying_after,4),
               position_version=position_version+1,
               updated_at=pg_catalog.clock_timestamp()
         WHERE church_id=v_church_id AND id=v_position.account_position_id
           AND position_version=v_position.snapshot_version;
        GET DIAGNOSTICS v_rows=ROW_COUNT;
        IF v_rows<>1 THEN
            RAISE EXCEPTION 'Foreign position version changed during atomic journal posting.' USING ERRCODE='40001';
        END IF;
    END LOOP;

    UPDATE public.accounting_journals
       SET status = 'posted',
           posted_by = v_actor,
           posted_at = pg_catalog.clock_timestamp()
     WHERE church_id = v_church_id AND id = p_journal_id;

    IF v_reversal_of IS NOT NULL THEN
        PERFORM pg_catalog.set_config('app.accounting_allow_reversal', 'on', TRUE);
        UPDATE public.accounting_journals
           SET status = 'reversed',
               reversed_by = v_actor,
               reversed_at = pg_catalog.clock_timestamp()
         WHERE church_id = v_church_id AND id = v_reversal_of;
        PERFORM pg_catalog.set_config('app.accounting_allow_reversal', 'off', TRUE);

        INSERT INTO public.accounting_audit_log (
            church_id, actor_user_id, action, entity_type, entity_id,
            description, metadata
        ) VALUES (
            v_church_id, v_actor, 'journal_reversal_posted', 'journal', v_reversal_of,
            'Reversal journal posted; original journal is now reversed.',
            pg_catalog.jsonb_build_object('reversal_journal_id', p_journal_id)
        );
    END IF;

    IF v_source_event_id IS NOT NULL THEN
        UPDATE public.accounting_source_events
           SET status = 'journal_posted',
               processed_at = pg_catalog.clock_timestamp(),
               error_message = NULL
         WHERE id = v_source_event_id
           AND status = 'journal_created';
    END IF;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id,
        description, metadata
    ) VALUES (
        v_church_id, v_actor, 'journal_posted', 'journal', p_journal_id,
        'Journal posted to the church accounting ledger.',
        pg_catalog.jsonb_build_object(
            'total_debits', v_total_debits,
            'total_credits', v_total_credits,
            'reversal_of_journal_id', v_reversal_of,
            'foreign_native_movements', COALESCE((
                SELECT pg_catalog.jsonb_agg(
                    pg_catalog.jsonb_build_object(
                        'journal_line_id',l.id,
                        'account_id',l.account_id,
                        'fund_id',l.fund_id,
                        'account_currency',l.account_currency,
                        'native_debit',l.account_debit_amount,
                        'native_credit',l.account_credit_amount,
                        'functional_debit',l.debit_amount,
                        'functional_credit',l.credit_amount,
                        'movement_basis',l.account_movement_basis,
                        'account_rate_basis',l.account_rate_basis,
                        'account_rate_to_functional',l.account_rate_to_functional,
                        'transaction_rate_to_functional',l.transaction_rate_to_functional,
                        'transaction_rate_id',l.transaction_exchange_rate_id,
                        'transaction_rate_effective_date',l.transaction_rate_effective_date,
                        'position_version_before',l.account_position_version_snapshot,
                        'position_native_before',l.account_position_native_balance_snapshot,
                        'position_carrying_before',l.account_position_functional_carrying_snapshot,
                        'generated_fx_line_ids',(
                            SELECT COALESCE(pg_catalog.jsonb_agg(fx.id ORDER BY fx.line_number),'[]'::jsonb)
                              FROM public.accounting_journal_lines fx
                             WHERE fx.church_id=l.church_id AND fx.journal_id=l.journal_id
                               AND fx.generated_fx_from_line_id=l.id
                        )
                    ) ORDER BY l.line_number
                )
                  FROM public.accounting_journal_lines l
                 WHERE l.church_id=v_church_id AND l.journal_id=p_journal_id
                   AND l.account_position_id IS NOT NULL
            ),'[]'::jsonb),
            'realized_fx_functional_debits', COALESCE((
                SELECT pg_catalog.sum(fx.debit_amount)
                  FROM public.accounting_journal_lines fx
                 WHERE fx.church_id=v_church_id AND fx.journal_id=p_journal_id
                   AND fx.generated_fx_from_line_id IS NOT NULL
            ),0),
            'realized_fx_functional_credits', COALESCE((
                SELECT pg_catalog.sum(fx.credit_amount)
                  FROM public.accounting_journal_lines fx
                 WHERE fx.church_id=v_church_id AND fx.journal_id=p_journal_id
                   AND fx.generated_fx_from_line_id IS NOT NULL
            ),0),
            'foreign_positions_after', COALESCE((
                SELECT pg_catalog.jsonb_agg(
                    pg_catalog.jsonb_build_object(
                        'position_id',p.id,
                        'account_id',p.ledger_account_id,
                        'fund_id',p.fund_id,
                        'currency',p.currency_code,
                        'native_balance',p.native_balance,
                        'functional_carrying_amount',p.functional_carrying_amount,
                        'position_version',p.position_version
                    ) ORDER BY p.id
                )
                  FROM public.accounting_fx_account_fund_positions p
                 WHERE p.church_id=v_church_id
                   AND p.id IN (SELECT DISTINCT l.account_position_id
                                  FROM public.accounting_journal_lines l
                                 WHERE l.church_id=v_church_id AND l.journal_id=p_journal_id
                                   AND l.account_position_id IS NOT NULL)
            ),'[]'::jsonb)
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_post_journal(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_post_journal(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_post_journal(uuid) TO authenticated;
