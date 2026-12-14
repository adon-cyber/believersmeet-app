-- Live Staging Accounting workflow function snapshots captured 2026-12-14.
-- REFERENCE ONLY: not an executable migration. Reconcile dependencies,
-- table baselines, grants and tests before incorporating into a migration.

-- accounting_approve_reconciliation(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_approve_reconciliation(p_reconciliation_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_status TEXT;
    v_prepared_by UUID;
    v_submitted_by UUID;
    v_statement_id UUID;
    v_ledger_account_id UUID;
    v_account_kind TEXT;
    v_statement_type TEXT;
    v_start_date DATE;
    v_end_date DATE;
    v_statement_opening NUMERIC(20,4);
    v_statement_closing NUMERIC(20,4);
    v_has_prior_completed BOOLEAN := FALSE;
    v_saved_opening NUMERIC(20,4);
    v_saved_closing NUMERIC(20,4);
    v_current_opening NUMERIC(20,4);
    v_current_closing NUMERIC(20,4);
    v_outstanding_ledger_balance NUMERIC(20,4);
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and reconciliation are required' USING ERRCODE = '42501';
    END IF;

    SELECT r.church_id INTO v_church_id
      FROM public.accounting_reconciliations r
     WHERE r.id = p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.approve');

    SELECT r.status, r.prepared_by, r.submitted_by, r.statement_id,
           a.ledger_account_id, a.account_kind, s.statement_type,
           s.statement_start_date, s.statement_end_date, s.opening_balance, s.closing_balance,
           r.ledger_opening_balance, r.ledger_closing_balance
      INTO v_status, v_prepared_by, v_submitted_by, v_statement_id,
           v_ledger_account_id, v_account_kind, v_statement_type,
           v_start_date, v_end_date, v_statement_opening, v_statement_closing,
           v_saved_opening, v_saved_closing
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts a
        ON a.church_id = r.church_id AND a.id = r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s
        ON s.church_id = r.church_id AND s.id = r.statement_id
     WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
     FOR UPDATE OF r, s;

    SELECT EXISTS (
        SELECT 1
          FROM public.accounting_reconciliations prior_r
          JOIN public.accounting_reconciliation_statements prior_s
            ON prior_s.church_id = prior_r.church_id AND prior_s.id = prior_r.statement_id
         WHERE prior_r.church_id = v_church_id
           AND prior_r.reconciliation_account_id = (
               SELECT r.reconciliation_account_id
                 FROM public.accounting_reconciliations r
                WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
           )
           AND prior_r.status = 'completed'
           AND prior_s.statement_end_date = v_start_date - 1
    ) INTO v_has_prior_completed;

    IF v_status <> 'submitted' THEN
        RAISE EXCEPTION 'Only submitted reconciliations can be approved' USING ERRCODE = '55000';
    END IF;
    IF v_prepared_by = v_actor OR v_submitted_by = v_actor THEN
        RAISE EXCEPTION 'The preparer/submitter cannot approve their own reconciliation' USING ERRCODE = '42501';
    END IF;

    IF v_statement_type IN ('bank_statement', 'mobile_money_statement') AND EXISTS (
        SELECT 1
          FROM public.accounting_reconciliation_statement_lines sl
          LEFT JOIN public.accounting_reconciliation_matches m
            ON m.church_id = sl.church_id
           AND m.statement_line_id = sl.id
           AND m.reconciliation_id = p_reconciliation_id
         WHERE sl.church_id = v_church_id AND sl.statement_id = v_statement_id
         GROUP BY sl.id, sl.amount
        HAVING COALESCE(pg_catalog.sum(m.matched_amount), 0) <> sl.amount
    ) THEN
        RAISE EXCEPTION 'Statement matching changed or is incomplete; return the reconciliation for correction' USING ERRCODE = '23514';
    END IF;

    v_current_opening := public.accounting_reconciliation_ledger_balance(
        v_church_id, v_ledger_account_id, v_start_date, TRUE
    );
    v_current_closing := public.accounting_reconciliation_ledger_balance(
        v_church_id, v_ledger_account_id, v_end_date, FALSE
    );

    IF v_account_kind IN ('bank', 'mobile_money') THEN
        SELECT COALESCE(pg_catalog.sum(
            CASE WHEN jl.debit_amount > 0
                 THEN jl.debit_amount - COALESCE(used_matches.matched_amount, 0)
                 ELSE -(jl.credit_amount - COALESCE(used_matches.matched_amount, 0))
            END
        ), 0)::NUMERIC(20,4)
          INTO v_outstanding_ledger_balance
          FROM public.accounting_journal_lines jl
          JOIN public.accounting_journals j
            ON j.church_id = jl.church_id AND j.id = jl.journal_id
          LEFT JOIN (
              SELECT m.church_id, m.journal_line_id,
                     pg_catalog.sum(m.matched_amount) AS matched_amount
                FROM public.accounting_reconciliation_matches m
                JOIN public.accounting_reconciliations mr
                  ON mr.church_id = m.church_id AND mr.id = m.reconciliation_id
               WHERE m.church_id = v_church_id
                 AND mr.status <> 'cancelled'
               GROUP BY m.church_id, m.journal_line_id
          ) used_matches
            ON used_matches.church_id = jl.church_id
           AND used_matches.journal_line_id = jl.id
         WHERE jl.church_id = v_church_id
           AND jl.account_id = v_ledger_account_id
           AND j.status IN ('posted', 'reversed')
           AND j.journal_date <= v_end_date;
    END IF;

    IF v_current_opening IS DISTINCT FROM v_saved_opening
       OR v_current_closing IS DISTINCT FROM v_saved_closing THEN
        RAISE EXCEPTION 'The posted ledger changed after submission. Return and resubmit the reconciliation so its balances can be refreshed.' USING ERRCODE = '23514';
    END IF;

    IF v_account_kind IN ('bank', 'mobile_money')
       AND (v_current_closing - v_statement_closing)
             IS DISTINCT FROM v_outstanding_ledger_balance THEN
        RAISE EXCEPTION 'Closing ledger-to-bank difference (%) no longer equals the signed net of outstanding ledger items (%). Return and resubmit after correcting the reconciliation.',
            (v_current_closing - v_statement_closing), v_outstanding_ledger_balance
            USING ERRCODE = '23514';
    END IF;

    IF v_account_kind IN ('bank', 'mobile_money')
       AND v_has_prior_completed IS NOT TRUE
       AND v_current_opening IS DISTINCT FROM v_statement_opening THEN
        RAISE EXCEPTION 'The first reconciliation opening balance no longer agrees with the posted ledger. Return and correct the opening journal before approval.' USING ERRCODE = '23514';
    END IF;

    IF v_account_kind = 'cash' AND v_current_closing <> v_statement_closing THEN
        RAISE EXCEPTION 'Cash count no longer agrees with the posted ledger closing balance' USING ERRCODE = '23514';
    END IF;

    UPDATE public.accounting_reconciliations
       SET status = 'approved',
           approved_by = v_actor,
           approved_at = pg_catalog.clock_timestamp(),
           updated_at = pg_catalog.clock_timestamp()
     WHERE church_id = v_church_id AND id = p_reconciliation_id;

    UPDATE public.accounting_reconciliation_statements
       SET status = 'reconciled'
     WHERE church_id = v_church_id AND id = v_statement_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_approved', 'reconciliation', p_reconciliation_id,
        'Reconciliation approved by an independent Financial Approver.',
        pg_catalog.jsonb_build_object(
            'ledger_opening_balance', v_current_opening,
            'statement_opening_balance', v_statement_opening,
            'opening_difference', v_current_opening - v_statement_opening,
            'ledger_closing_balance', v_current_closing,
            'statement_closing_balance', v_statement_closing,
            'closing_difference', v_current_closing - v_statement_closing,
            'net_outstanding_ledger_balance', v_outstanding_ledger_balance
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_approve_reconciliation(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_approve_reconciliation(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_approve_reconciliation(uuid) TO authenticated;

-- accounting_approve_reconciliation_v2(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_approve_reconciliation_v2(p_reconciliation_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid(); v_church uuid; v_account uuid; v_status text;
    v_prepared uuid; v_submitted uuid; v_statement uuid; v_ledger uuid; v_kind text; v_type text;
    v_currency text; v_functional text; v_start date; v_end date;
    v_statement_open numeric(20,4); v_statement_close numeric(20,4);
    v_saved_open_native numeric(20,4); v_saved_close_native numeric(20,4);
    v_saved_open_functional numeric(20,4); v_saved_close_functional numeric(20,4);
    v_open_native numeric(20,4); v_close_native numeric(20,4);
    v_open_functional numeric(20,4); v_close_functional numeric(20,4);
    v_outstanding numeric(20,4):=0; v_prior_end date; v_prior_close numeric(20,4);
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN RAISE EXCEPTION 'Authentication and reconciliation are required.' USING ERRCODE='42501'; END IF;
    SELECT r.church_id INTO v_church FROM public.accounting_reconciliations r WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.approve');
    SELECT r.reconciliation_account_id INTO v_account FROM public.accounting_reconciliations r
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account::text,0));
    SELECT r.reconciliation_account_id,r.status,r.prepared_by,r.submitted_by,r.statement_id,
           ra.ledger_account_id,ra.account_kind,ra.currency,s.statement_type,
           s.statement_start_date,s.statement_end_date,s.opening_balance,s.closing_balance,
           cfg.functional_currency,r.ledger_opening_balance,r.ledger_closing_balance,
           r.functional_ledger_opening_balance,r.functional_ledger_closing_balance
      INTO v_account,v_status,v_prepared,v_submitted,v_statement,v_ledger,v_kind,v_currency,v_type,
           v_start,v_end,v_statement_open,v_statement_close,v_functional,
           v_saved_open_native,v_saved_close_native,v_saved_open_functional,v_saved_close_functional
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts ra ON ra.church_id=r.church_id AND ra.id=r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s ON s.church_id=r.church_id AND s.id=r.statement_id
      JOIN public.accounting_settings cfg ON cfg.church_id=r.church_id
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id FOR UPDATE OF r,s;
    IF v_status<>'submitted' THEN RAISE EXCEPTION 'Only submitted reconciliations can be approved.' USING ERRCODE='55000'; END IF;
    IF v_actor=v_prepared OR v_actor=v_submitted THEN RAISE EXCEPTION 'The preparer/submitter cannot approve their own reconciliation.' USING ERRCODE='42501'; END IF;
    IF v_type IN ('bank_statement','mobile_money_statement') AND EXISTS(
      SELECT 1 FROM public.accounting_reconciliation_statement_lines sl
      LEFT JOIN public.accounting_reconciliation_matches m
        ON m.church_id=sl.church_id AND m.reconciliation_id=p_reconciliation_id AND m.statement_line_id=sl.id
      WHERE sl.church_id=v_church AND sl.statement_id=v_statement
      GROUP BY sl.id,sl.amount
      HAVING COALESCE(pg_catalog.sum(m.matched_amount),0)<>sl.amount
    ) THEN RAISE EXCEPTION 'Statement matching is incomplete or has changed; return the reconciliation for correction.' USING ERRCODE='23514'; END IF;

    SELECT s.statement_end_date,s.closing_balance INTO v_prior_end,v_prior_close
      FROM public.accounting_reconciliations pr
      JOIN public.accounting_reconciliation_statements s ON s.church_id=pr.church_id AND s.id=pr.statement_id
     WHERE pr.church_id=v_church AND pr.reconciliation_account_id=v_account AND pr.status='completed'
     ORDER BY s.statement_end_date DESC LIMIT 1;
    v_open_native:=public.accounting_reconciliation_native_ledger_balance_v2(v_church,v_ledger,v_start,TRUE);
    v_close_native:=public.accounting_reconciliation_native_ledger_balance_v2(v_church,v_ledger,v_end,FALSE);
    v_open_functional:=public.accounting_reconciliation_functional_ledger_balance_v2(v_church,v_ledger,v_start,TRUE);
    v_close_functional:=public.accounting_reconciliation_functional_ledger_balance_v2(v_church,v_ledger,v_end,FALSE);
    IF v_open_native IS DISTINCT FROM v_saved_open_native OR v_close_native IS DISTINCT FROM v_saved_close_native
       OR v_open_functional IS DISTINCT FROM v_saved_open_functional OR v_close_functional IS DISTINCT FROM v_saved_close_functional THEN
      RAISE EXCEPTION 'Native or functional ledger changed after submission. Return and resubmit to refresh the snapshots.' USING ERRCODE='23514';
    END IF;
    IF v_kind IN ('bank','mobile_money') THEN
      IF v_prior_end IS NULL AND v_open_native IS DISTINCT FROM v_statement_open THEN
        RAISE EXCEPTION 'First statement opening balance no longer agrees with native ledger opening.' USING ERRCODE='23514';
      ELSIF v_prior_end IS NOT NULL AND (v_start<>v_prior_end+1 OR v_statement_open IS DISTINCT FROM v_prior_close OR v_open_native IS DISTINCT FROM v_statement_open) THEN
        RAISE EXCEPTION 'Prior completed statement continuity or native opening balance no longer agrees.' USING ERRCODE='23514';
      END IF;
      SELECT COALESCE(pg_catalog.sum(CASE WHEN jl.account_debit_amount>0
          THEN jl.account_debit_amount-COALESCE(used.amount,0)
          ELSE -(jl.account_credit_amount-COALESCE(used.amount,0)) END),0)::numeric(20,4)
        INTO v_outstanding
        FROM public.accounting_journal_lines jl
        JOIN public.accounting_journals j ON j.church_id=jl.church_id AND j.id=jl.journal_id
        LEFT JOIN LATERAL (SELECT public.accounting_reconciliation_used_match_amount_v2(p_reconciliation_id,jl.id) AS amount) used ON TRUE
       WHERE jl.church_id=v_church AND jl.account_id=v_ledger
         AND j.status IN ('posted','reversed') AND j.journal_date<=v_end
         AND jl.account_movement_basis<>'fx_revaluation'
         AND (jl.account_debit_amount>0 OR jl.account_credit_amount>0);
      IF (v_close_native-v_statement_close) IS DISTINCT FROM v_outstanding THEN
        RAISE EXCEPTION 'Native closing difference (%) does not equal remaining signed native ledger movements (%).',
          v_close_native-v_statement_close,v_outstanding USING ERRCODE='23514';
      END IF;
    ELSIF v_kind='cash' AND v_close_native IS DISTINCT FROM v_statement_close THEN
      RAISE EXCEPTION 'Cash count no longer agrees with native ledger closing balance.' USING ERRCODE='23514';
    END IF;

    UPDATE public.accounting_reconciliations
       SET status='approved',approved_by=v_actor,approved_at=pg_catalog.clock_timestamp(),updated_at=pg_catalog.clock_timestamp()
     WHERE church_id=v_church AND id=p_reconciliation_id;
    UPDATE public.accounting_reconciliation_statements SET status='reconciled'
     WHERE church_id=v_church AND id=v_statement;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church,v_actor,'reconciliation_approved','reconciliation',p_reconciliation_id,
      'Native-currency reconciliation independently approved; completion remains a separate step.',
      pg_catalog.jsonb_build_object('native_currency',v_currency,'functional_currency',v_functional,
        'statement_opening_native',v_statement_open,'statement_closing_native',v_statement_close,
        'ledger_opening_native',v_open_native,'ledger_closing_native',v_close_native,
        'ledger_opening_functional',v_open_functional,'ledger_closing_functional',v_close_functional,
        'signed_unmatched_native_movements',v_outstanding,
        'native_opening_difference',v_open_native-v_statement_open,
        'native_closing_difference',v_close_native-v_statement_close));
END;
$function$
;

ALTER FUNCTION public.accounting_approve_reconciliation_v2(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_approve_reconciliation_v2(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_approve_reconciliation_v2(uuid) TO authenticated;

-- accounting_cancel_reconciliation(p_reconciliation_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_cancel_reconciliation(p_reconciliation_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_status TEXT;
    v_statement_id UUID;
    v_prepared_by UUID;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and reconciliation are required' USING ERRCODE = '42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason, ''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Cancellation reason must contain 10 to 500 characters' USING ERRCODE = '22023';
    END IF;

    SELECT r.church_id INTO v_church_id
      FROM public.accounting_reconciliations r
     WHERE r.id = p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.manage');

    SELECT r.status, r.statement_id, r.prepared_by
      INTO v_status, v_statement_id, v_prepared_by
      FROM public.accounting_reconciliations r
     WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
     FOR UPDATE;

    IF v_status NOT IN ('draft', 'returned') THEN
        RAISE EXCEPTION 'Only draft or returned reconciliations can be cancelled' USING ERRCODE = '55000';
    END IF;

    UPDATE public.accounting_reconciliations
       SET status = 'cancelled',
           updated_at = pg_catalog.clock_timestamp()
     WHERE church_id = v_church_id AND id = p_reconciliation_id;

    UPDATE public.accounting_reconciliation_statements
       SET status = 'voided'
     WHERE church_id = v_church_id AND id = v_statement_id AND status = 'imported';

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_cancelled', 'reconciliation', p_reconciliation_id,
        'Draft/returned reconciliation cancelled by an authorized finance user.',
        pg_catalog.jsonb_build_object(
            'statement_id', v_statement_id,
            'prepared_by', v_prepared_by,
            'reason', pg_catalog.btrim(p_reason)
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_cancel_reconciliation(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_cancel_reconciliation(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_cancel_reconciliation(uuid, text) TO authenticated;

-- accounting_cancel_reconciliation_v2(p_reconciliation_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_cancel_reconciliation_v2(p_reconciliation_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_church uuid; v_account uuid; v_status text; v_statement uuid; v_prepared uuid;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN RAISE EXCEPTION 'Authentication and reconciliation are required.' USING ERRCODE='42501'; END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
      RAISE EXCEPTION 'Cancellation reason must contain 10–500 characters.' USING ERRCODE='22023';
    END IF;
    SELECT r.church_id INTO v_church FROM public.accounting_reconciliations r WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.manage');
    SELECT r.reconciliation_account_id INTO v_account FROM public.accounting_reconciliations r
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account::text,0));
    SELECT r.status,r.statement_id,r.prepared_by INTO v_status,v_statement,v_prepared
      FROM public.accounting_reconciliations r WHERE r.church_id=v_church AND r.id=p_reconciliation_id FOR UPDATE;
    IF v_status NOT IN ('draft','returned') THEN
      RAISE EXCEPTION 'Only draft or returned reconciliations can be cancelled. A submitted item must first be returned by an independent approver.' USING ERRCODE='55000';
    END IF;
    UPDATE public.accounting_reconciliations SET status='cancelled',updated_at=pg_catalog.clock_timestamp()
     WHERE church_id=v_church AND id=p_reconciliation_id;
    UPDATE public.accounting_reconciliation_statements SET status='voided'
     WHERE church_id=v_church AND id=v_statement AND status='imported';
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church,v_actor,'reconciliation_cancelled','reconciliation',p_reconciliation_id,
      'Draft/returned native-currency reconciliation cancelled; match history retained for audit.',
      pg_catalog.jsonb_build_object('statement_id',v_statement,'prepared_by',v_prepared,'reason',pg_catalog.btrim(p_reason)));
END;
$function$
;

ALTER FUNCTION public.accounting_cancel_reconciliation_v2(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_cancel_reconciliation_v2(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_cancel_reconciliation_v2(uuid, text) TO authenticated;

-- accounting_complete_reconciliation(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_complete_reconciliation(p_reconciliation_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_status TEXT;
    v_prepared_by UUID;
    v_approved_by UUID;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and reconciliation are required' USING ERRCODE = '42501';
    END IF;

    SELECT r.church_id INTO v_church_id
      FROM public.accounting_reconciliations r
     WHERE r.id = p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    SELECT r.status, r.prepared_by, r.approved_by
      INTO v_status, v_prepared_by, v_approved_by
      FROM public.accounting_reconciliations r
     WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
     FOR UPDATE;

    IF v_status <> 'approved' THEN
        RAISE EXCEPTION 'Only an approved reconciliation can be completed' USING ERRCODE = '55000';
    END IF;
    IF v_prepared_by = v_actor THEN
        RAISE EXCEPTION 'The preparer cannot complete their own reconciliation' USING ERRCODE = '42501';
    END IF;
    IF v_approved_by = v_actor
       AND public.has_church_financial_permission(v_church_id, 'accounting.reconciliation.approve') THEN
        PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.approve');
    ELSE
        PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.manage');
    END IF;

    UPDATE public.accounting_reconciliations
       SET status = 'completed',
           completed_by = v_actor,
           completed_at = pg_catalog.clock_timestamp(),
           updated_at = pg_catalog.clock_timestamp()
     WHERE church_id = v_church_id AND id = p_reconciliation_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_completed', 'reconciliation', p_reconciliation_id,
        'Approved reconciliation finalized and locked.',
        pg_catalog.jsonb_build_object('completed_by', v_actor)
    );
END;
$function$
;

ALTER FUNCTION public.accounting_complete_reconciliation(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_complete_reconciliation(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_complete_reconciliation(uuid) TO authenticated;

-- accounting_complete_reconciliation_v2(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_complete_reconciliation_v2(p_reconciliation_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_church uuid; v_account uuid; v_status text; v_prepared uuid; v_approved uuid;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN RAISE EXCEPTION 'Authentication and reconciliation are required.' USING ERRCODE='42501'; END IF;
    SELECT r.church_id INTO v_church FROM public.accounting_reconciliations r WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    SELECT r.reconciliation_account_id INTO v_account FROM public.accounting_reconciliations r
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account::text,0));
    SELECT r.status,r.prepared_by,r.approved_by INTO v_status,v_prepared,v_approved
      FROM public.accounting_reconciliations r WHERE r.church_id=v_church AND r.id=p_reconciliation_id FOR UPDATE;
    IF v_status<>'approved' THEN RAISE EXCEPTION 'Only an approved reconciliation can be completed.' USING ERRCODE='55000'; END IF;
    IF v_prepared=v_actor THEN RAISE EXCEPTION 'The preparer cannot complete their own reconciliation.' USING ERRCODE='42501'; END IF;
    IF v_approved=v_actor AND public.has_church_financial_permission(v_church,'accounting.reconciliation.approve') THEN
      PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.approve');
    ELSE
      PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.manage');
    END IF;
    UPDATE public.accounting_reconciliations
       SET status='completed',completed_by=v_actor,completed_at=pg_catalog.clock_timestamp(),updated_at=pg_catalog.clock_timestamp()
     WHERE church_id=v_church AND id=p_reconciliation_id;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church,v_actor,'reconciliation_completed','reconciliation',p_reconciliation_id,
      'Approved native-currency reconciliation completed and locked.',pg_catalog.jsonb_build_object('completed_by',v_actor));
END;
$function$
;

ALTER FUNCTION public.accounting_complete_reconciliation_v2(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_complete_reconciliation_v2(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_complete_reconciliation_v2(uuid) TO authenticated;

-- accounting_create_reconciliation(p_statement_id uuid, p_period_id uuid, p_notes text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_create_reconciliation(p_statement_id uuid, p_period_id uuid, p_notes text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_account_id UUID;
    v_statement_status TEXT;
    v_statement_start DATE;
    v_statement_end DATE;
    v_statement_opening NUMERIC(20,4);
    v_statement_closing NUMERIC(20,4);
    v_statement_type TEXT;
    v_statement_currency TEXT;
    v_account_currency TEXT;
    v_account_active BOOLEAN;
    v_period_start DATE;
    v_period_end DATE;
    v_functional_currency TEXT;
    v_new_id UUID;
BEGIN
    IF v_actor IS NULL OR p_statement_id IS NULL OR p_period_id IS NULL THEN
        RAISE EXCEPTION 'Authentication, statement, and accounting period are required' USING ERRCODE = '42501';
    END IF;

    SELECT s.church_id INTO v_church_id
      FROM public.accounting_reconciliation_statements s
     WHERE s.id = p_statement_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Statement was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.manage');

    SELECT s.reconciliation_account_id, s.status, s.statement_start_date,
           s.statement_end_date, s.opening_balance, s.closing_balance,
           s.statement_type, s.currency, a.currency, a.is_active
      INTO v_account_id, v_statement_status, v_statement_start,
           v_statement_end, v_statement_opening, v_statement_closing,
           v_statement_type, v_statement_currency, v_account_currency, v_account_active
      FROM public.accounting_reconciliation_statements s
      JOIN public.accounting_reconciliation_accounts a
        ON a.church_id = s.church_id AND a.id = s.reconciliation_account_id
     WHERE s.church_id = v_church_id AND s.id = p_statement_id
     FOR UPDATE OF s, a;

    IF v_statement_status <> 'imported' OR v_account_active IS NOT TRUE THEN
        RAISE EXCEPTION 'Only an imported statement for an active reconciliation account can be reconciled' USING ERRCODE = '55000';
    END IF;

    IF v_statement_currency IS DISTINCT FROM v_account_currency THEN
        RAISE EXCEPTION 'Statement and reconciliation account currencies do not match' USING ERRCODE = '23514';
    END IF;

    SELECT p.start_date, p.end_date
      INTO v_period_start, v_period_end
      FROM public.accounting_periods p
     WHERE p.church_id = v_church_id AND p.id = p_period_id
     FOR SHARE;

    IF NOT FOUND OR v_period_start > v_statement_start OR v_period_end < v_statement_end THEN
        RAISE EXCEPTION 'One accounting period must fully contain the statement date range' USING ERRCODE = '23514';
    END IF;

    SELECT s.functional_currency INTO v_functional_currency
      FROM public.accounting_settings s
     WHERE s.church_id = v_church_id;

    IF v_statement_currency IS DISTINCT FROM v_functional_currency THEN
        RAISE EXCEPTION 'Statement currency must match the church functional currency' USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_reconciliation_statements earlier_s
         WHERE earlier_s.church_id = v_church_id
           AND earlier_s.reconciliation_account_id = v_account_id
           AND earlier_s.status = 'imported'
           AND earlier_s.id <> p_statement_id
           AND earlier_s.statement_start_date < v_statement_start
    ) THEN
        RAISE EXCEPTION 'Complete or void the earlier imported statement for this account first' USING ERRCODE = '23514';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.accounting_reconciliations prior_r
          JOIN public.accounting_reconciliation_statements prior_s
            ON prior_s.church_id = prior_r.church_id AND prior_s.id = prior_r.statement_id
         WHERE prior_r.church_id = v_church_id
           AND prior_r.reconciliation_account_id = v_account_id
           AND prior_r.status = 'completed'
           AND prior_s.statement_end_date >= v_statement_start
    ) THEN
        RAISE EXCEPTION 'Reconciliations for this account must be completed in chronological order without overlapping statement dates' USING ERRCODE = '23514';
    END IF;

    IF p_notes IS NOT NULL AND pg_catalog.length(p_notes) > 2000 THEN
        RAISE EXCEPTION 'Notes cannot exceed 2,000 characters' USING ERRCODE = '22023';
    END IF;

    INSERT INTO public.accounting_reconciliations (
        church_id, reconciliation_account_id, statement_id, period_id,
        status, statement_opening_balance, statement_closing_balance,
        prepared_by, notes
    ) VALUES (
        v_church_id, v_account_id, p_statement_id, p_period_id,
        'draft', v_statement_opening, v_statement_closing,
        v_actor, NULLIF(pg_catalog.btrim(COALESCE(p_notes, '')), '')
    ) RETURNING id INTO v_new_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_created', 'reconciliation', v_new_id,
        'Reconciliation draft created from an imported statement.',
        pg_catalog.jsonb_build_object(
            'statement_id', p_statement_id,
            'reconciliation_account_id', v_account_id,
            'period_id', p_period_id,
            'statement_type', v_statement_type
        )
    );

    RETURN v_new_id;
END;
$function$
;

ALTER FUNCTION public.accounting_create_reconciliation(uuid, uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_create_reconciliation(uuid, uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_create_reconciliation(uuid, uuid, text) TO authenticated;

-- accounting_create_reconciliation_v2(p_statement_id uuid, p_period_id uuid, p_notes text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_create_reconciliation_v2(p_statement_id uuid, p_period_id uuid, p_notes text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid(); v_church_id uuid; v_account_id uuid; v_status text;
    v_start date; v_end date; v_opening numeric(20,4); v_closing numeric(20,4);
    v_currency text; v_account_currency text; v_active boolean;
    v_period_start date; v_period_end date; v_period_status text;
    v_prior_end date; v_prior_close numeric(20,4); v_functional text; v_new_id uuid;
BEGIN
    IF v_actor IS NULL OR p_statement_id IS NULL OR p_period_id IS NULL THEN
      RAISE EXCEPTION 'Authentication, statement, and accounting period are required.' USING ERRCODE='42501';
    END IF;
    SELECT s.church_id INTO v_church_id FROM public.accounting_reconciliation_statements s WHERE s.id=p_statement_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Statement was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_church_id,'accounting.reconciliation.manage');
    SELECT s.reconciliation_account_id INTO v_account_id
      FROM public.accounting_reconciliation_statements s
     WHERE s.church_id=v_church_id AND s.id=p_statement_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Statement was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account_id::text,0));
    SELECT s.reconciliation_account_id,s.status,s.statement_start_date,s.statement_end_date,
           s.opening_balance,s.closing_balance,s.currency,ra.currency,ra.is_active
      INTO v_account_id,v_status,v_start,v_end,v_opening,v_closing,
           v_currency,v_account_currency,v_active
      FROM public.accounting_reconciliation_statements s
      JOIN public.accounting_reconciliation_accounts ra
        ON ra.church_id=s.church_id AND ra.id=s.reconciliation_account_id
     WHERE s.church_id=v_church_id AND s.id=p_statement_id
     FOR UPDATE OF s,ra;
    IF v_status<>'imported' OR v_active IS NOT TRUE THEN
      RAISE EXCEPTION 'Only an imported statement for an active reconciliation account can be reconciled.' USING ERRCODE='55000';
    END IF;
    IF v_currency IS DISTINCT FROM v_account_currency THEN
      RAISE EXCEPTION 'Statement and ledger account native currencies differ.' USING ERRCODE='23514';
    END IF;
    SELECT p.start_date,p.end_date,p.status INTO v_period_start,v_period_end,v_period_status
      FROM public.accounting_periods p
     WHERE p.church_id=v_church_id AND p.id=p_period_id FOR SHARE;
    IF NOT FOUND OR v_period_start>v_start OR v_period_end<v_end OR v_period_status<>'open' THEN
      RAISE EXCEPTION 'One open accounting period must fully contain the statement date range.' USING ERRCODE='23514';
    END IF;
    IF EXISTS (SELECT 1 FROM public.accounting_reconciliations r
               WHERE r.church_id=v_church_id AND r.reconciliation_account_id=v_account_id
                 AND r.status IN ('draft','submitted','returned','approved')) THEN
      RAISE EXCEPTION 'Another reconciliation workflow for this account is still active.' USING ERRCODE='55000';
    END IF;
    IF EXISTS (SELECT 1 FROM public.accounting_reconciliation_statements s
               WHERE s.church_id=v_church_id AND s.reconciliation_account_id=v_account_id
                 AND s.status='imported' AND s.id<>p_statement_id
                 AND s.statement_start_date<v_start) THEN
      RAISE EXCEPTION 'An earlier imported statement must be reconciled or voided first.' USING ERRCODE='55000';
    END IF;
    SELECT s.statement_end_date,s.closing_balance INTO v_prior_end,v_prior_close
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_statements s
        ON s.church_id=r.church_id AND s.id=r.statement_id
     WHERE r.church_id=v_church_id AND r.reconciliation_account_id=v_account_id AND r.status='completed'
     ORDER BY s.statement_end_date DESC LIMIT 1;
    IF v_prior_end IS NOT NULL AND v_start<>v_prior_end+1 THEN
      RAISE EXCEPTION 'Reconciliation periods must follow the previous completed statement without gaps or overlap.' USING ERRCODE='23514';
    END IF;
    IF v_prior_end IS NOT NULL AND v_opening IS DISTINCT FROM v_prior_close THEN
      RAISE EXCEPTION 'The statement opening balance must equal the previous completed statement closing balance.' USING ERRCODE='23514';
    END IF;
    IF p_notes IS NOT NULL AND pg_catalog.length(p_notes)>2000 THEN
      RAISE EXCEPTION 'Notes cannot exceed 2,000 characters.' USING ERRCODE='22023';
    END IF;
    SELECT s.functional_currency INTO v_functional FROM public.accounting_settings s WHERE s.church_id=v_church_id;
    INSERT INTO public.accounting_reconciliations(
      church_id,reconciliation_account_id,statement_id,period_id,status,
      statement_opening_balance,statement_closing_balance,currency,prepared_by,notes
    ) VALUES(
      v_church_id,v_account_id,p_statement_id,p_period_id,'draft',
      v_opening,v_closing,v_currency,v_actor,NULLIF(pg_catalog.btrim(COALESCE(p_notes,'')),'')
    ) RETURNING id INTO v_new_id;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church_id,v_actor,'reconciliation_created','reconciliation',v_new_id,
      'Native-currency reconciliation draft created.',
      pg_catalog.jsonb_build_object('statement_id',p_statement_id,'reconciliation_account_id',v_account_id,
        'period_id',p_period_id,'native_currency',v_currency,'functional_currency',v_functional,
        'statement_opening_native',v_opening,'statement_closing_native',v_closing));
    RETURN v_new_id;
END;
$function$
;

ALTER FUNCTION public.accounting_create_reconciliation_v2(uuid, uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_create_reconciliation_v2(uuid, uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_create_reconciliation_v2(uuid, uuid, text) TO authenticated;

-- accounting_get_reconciliation_detail_v2(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_get_reconciliation_detail_v2(p_reconciliation_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_church_id uuid; v_result jsonb;
BEGIN
    IF auth.uid() IS NULL OR p_reconciliation_id IS NULL THEN RAISE EXCEPTION 'Authentication and reconciliation are required.' USING ERRCODE='42501'; END IF;
    SELECT r.church_id INTO v_church_id FROM public.accounting_reconciliations r WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    IF NOT (public.has_church_financial_permission(v_church_id,'accounting.reconciliation.read')
        OR public.has_church_financial_permission(v_church_id,'accounting.reconciliation.manage')
        OR public.has_church_financial_permission(v_church_id,'accounting.reconciliation.approve')) THEN
      RAISE EXCEPTION 'Reconciliation read permission is required.' USING ERRCODE='42501';
    END IF;
    SELECT pg_catalog.jsonb_build_object(
      'reconciliation',pg_catalog.to_jsonb(r)||pg_catalog.jsonb_build_object(
        'functional_currency',cfg.functional_currency,
        'native_currency',r.currency,
        'ledger_opening_native',r.ledger_opening_balance,
        'ledger_closing_native',r.ledger_closing_balance,
        'ledger_opening_functional',r.functional_ledger_opening_balance,
        'ledger_closing_functional',r.functional_ledger_closing_balance),
      'account',pg_catalog.to_jsonb(ra)||pg_catalog.jsonb_build_object(
        'ledger_account_code',la.account_code,'ledger_account_name',la.account_name,
        'ledger_currency',la.currency_code),
      'statement',pg_catalog.to_jsonb(s),
      'statement_lines',COALESCE((SELECT pg_catalog.jsonb_agg(
        pg_catalog.to_jsonb(sl)||pg_catalog.jsonb_build_object(
          'native_currency',s.currency,
          'matches',COALESCE((SELECT pg_catalog.jsonb_agg(pg_catalog.to_jsonb(m)||pg_catalog.jsonb_build_object(
            'native_currency',m.currency,'functional_equivalent',m.functional_matched_amount,
            'journal_line',pg_catalog.jsonb_build_object('debit_functional',jl.debit_amount,
              'credit_functional',jl.credit_amount,'debit_native',jl.account_debit_amount,
              'credit_native',jl.account_credit_amount,'native_currency',jl.account_currency)))
            FROM public.accounting_reconciliation_matches m
            JOIN public.accounting_journal_lines jl ON jl.church_id=m.church_id AND jl.id=m.journal_line_id
           WHERE m.church_id=sl.church_id AND m.reconciliation_id=r.id AND m.statement_line_id=sl.id), '[]'::jsonb))
        ORDER BY sl.line_number) FROM public.accounting_reconciliation_statement_lines sl
        WHERE sl.church_id=r.church_id AND sl.statement_id=s.id), '[]'::jsonb)
    ) INTO v_result
    FROM public.accounting_reconciliations r
    JOIN public.accounting_reconciliation_accounts ra ON ra.church_id=r.church_id AND ra.id=r.reconciliation_account_id
    JOIN public.accounting_accounts la ON la.church_id=ra.church_id AND la.id=ra.ledger_account_id
    JOIN public.accounting_reconciliation_statements s ON s.church_id=r.church_id AND s.id=r.statement_id
    JOIN public.accounting_settings cfg ON cfg.church_id=r.church_id
    WHERE r.church_id=v_church_id AND r.id=p_reconciliation_id;
    RETURN v_result;
END;
$function$
;

ALTER FUNCTION public.accounting_get_reconciliation_detail_v2(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_get_reconciliation_detail_v2(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_get_reconciliation_detail_v2(uuid) TO authenticated;

-- accounting_list_reconciliation_candidate_lines(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_list_reconciliation_candidate_lines(p_reconciliation_id uuid)
 RETURNS TABLE(journal_line_id uuid, journal_id uuid, journal_number text, journal_date date, journal_description text, line_number integer, line_description text, debit_amount numeric, credit_amount numeric, matched_amount numeric, remaining_amount numeric)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_church_id UUID;
    v_ledger_account_id UUID;
    v_statement_end DATE;
BEGIN
    IF auth.uid() IS NULL OR p_reconciliation_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and reconciliation are required' USING ERRCODE = '42501';
    END IF;

    SELECT r.church_id, a.ledger_account_id, s.statement_end_date
      INTO v_church_id, v_ledger_account_id, v_statement_end
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts a
        ON a.church_id = r.church_id AND a.id = r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s
        ON s.church_id = r.church_id AND s.id = r.statement_id
     WHERE r.id = p_reconciliation_id;

    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE = 'P0002'; END IF;
    IF NOT (
        public.has_church_financial_permission(v_church_id, 'accounting.reconciliation.manage')
        OR public.has_church_financial_permission(v_church_id, 'accounting.reconciliation.approve')
    ) THEN
        RAISE EXCEPTION 'Reconciliation management or approval permission is required to view unmatched ledger candidates' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT jl.id,
           j.id,
           j.journal_number,
           j.journal_date,
           j.description,
           jl.line_number,
           jl.line_description,
           jl.debit_amount,
           jl.credit_amount,
           COALESCE(match_totals.matched_amount, 0)::NUMERIC(20,4),
           (CASE WHEN jl.debit_amount > 0 THEN jl.debit_amount ELSE jl.credit_amount END
              - COALESCE(match_totals.matched_amount, 0))::NUMERIC(20,4)
      FROM public.accounting_journal_lines jl
      JOIN public.accounting_journals j
        ON j.church_id = jl.church_id AND j.id = jl.journal_id
      LEFT JOIN LATERAL (
          SELECT pg_catalog.sum(m.matched_amount) AS matched_amount
            FROM public.accounting_reconciliation_matches m
            JOIN public.accounting_reconciliations mr
              ON mr.church_id = m.church_id AND mr.id = m.reconciliation_id
           WHERE m.church_id = jl.church_id
             AND m.journal_line_id = jl.id
             AND mr.status <> 'cancelled'
      ) match_totals ON TRUE
     WHERE jl.church_id = v_church_id
       AND jl.account_id = v_ledger_account_id
       AND j.status IN ('posted', 'reversed')
       AND j.journal_date <= v_statement_end
       AND (CASE WHEN jl.debit_amount > 0 THEN jl.debit_amount ELSE jl.credit_amount END)
             > COALESCE(match_totals.matched_amount, 0)
     ORDER BY j.journal_date DESC, j.journal_number DESC, jl.line_number
     LIMIT 1000;
END;
$function$
;

ALTER FUNCTION public.accounting_list_reconciliation_candidate_lines(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_list_reconciliation_candidate_lines(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_list_reconciliation_candidate_lines(uuid) TO authenticated;

-- accounting_list_reconciliation_candidate_lines_v2(p_reconciliation_id uuid, p_limit integer, p_offset integer)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_list_reconciliation_candidate_lines_v2(p_reconciliation_id uuid, p_limit integer DEFAULT 500, p_offset integer DEFAULT 0)
 RETURNS TABLE(journal_line_id uuid, journal_id uuid, journal_number text, journal_date date, journal_description text, line_number integer, line_description text, native_currency text, account_debit_amount numeric, account_credit_amount numeric, functional_currency text, debit_amount_functional numeric, credit_amount_functional numeric, movement_basis text, matched_amount_native numeric, remaining_amount_native numeric, candidate_total_count bigint)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_church_id uuid; v_account_id uuid; v_ledger_id uuid; v_start date; v_end date; v_has_prior boolean;
BEGIN
    IF auth.uid() IS NULL OR p_reconciliation_id IS NULL THEN RAISE EXCEPTION 'Authentication and reconciliation are required.' USING ERRCODE='42501'; END IF;
    SELECT r.church_id,r.reconciliation_account_id,ra.ledger_account_id,s.statement_start_date,s.statement_end_date
      INTO v_church_id,v_account_id,v_ledger_id,v_start,v_end
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts ra ON ra.church_id=r.church_id AND ra.id=r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s ON s.church_id=r.church_id AND s.id=r.statement_id
     WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 1000
       OR p_offset IS NULL OR p_offset NOT BETWEEN 0 AND 1000000 THEN
      RAISE EXCEPTION 'Candidate page limit must be 1–1,000 and offset 0–1,000,000.' USING ERRCODE='22023';
    END IF;
    IF NOT (public.has_church_financial_permission(v_church_id,'accounting.reconciliation.read')
        OR public.has_church_financial_permission(v_church_id,'accounting.reconciliation.manage')
        OR public.has_church_financial_permission(v_church_id,'accounting.reconciliation.approve')) THEN
      RAISE EXCEPTION 'Reconciliation read permission is required.' USING ERRCODE='42501';
    END IF;
    SELECT EXISTS(SELECT 1 FROM public.accounting_reconciliations pr
      JOIN public.accounting_reconciliation_statements ps ON ps.church_id=pr.church_id AND ps.id=pr.statement_id
      WHERE pr.church_id=v_church_id AND pr.reconciliation_account_id=v_account_id
        AND pr.status='completed' AND ps.statement_end_date=v_start-1) INTO v_has_prior;
    RETURN QUERY
    SELECT jl.id,j.id,j.journal_number,j.journal_date,j.description,jl.line_number,jl.line_description,
           jl.account_currency,jl.account_debit_amount,jl.account_credit_amount,
           j.functional_currency,jl.debit_amount,jl.credit_amount,jl.account_movement_basis,
           COALESCE(public.accounting_reconciliation_used_match_amount_v2(p_reconciliation_id,jl.id),0)::numeric(20,4),
           (pg_catalog.abs(jl.account_debit_amount-jl.account_credit_amount)
             -COALESCE(public.accounting_reconciliation_used_match_amount_v2(p_reconciliation_id,jl.id),0))::numeric(20,4),
           pg_catalog.count(*) OVER()::bigint
      FROM public.accounting_journal_lines jl
      JOIN public.accounting_journals j ON j.church_id=jl.church_id AND j.id=jl.journal_id
     WHERE jl.church_id=v_church_id AND jl.account_id=v_ledger_id
       AND j.status IN ('posted','reversed') AND j.journal_date<=v_end
       AND (j.journal_date>=v_start OR v_has_prior IS TRUE OR EXISTS(
            SELECT 1 FROM public.accounting_reconciliation_statement_lines opening_sl
            JOIN public.accounting_reconciliations opening_r
              ON opening_r.church_id=v_church_id AND opening_r.id=p_reconciliation_id
            WHERE opening_sl.church_id=v_church_id AND opening_sl.statement_id=opening_r.statement_id
              AND opening_sl.is_opening_balance IS TRUE))
       AND jl.account_movement_basis<>'fx_revaluation'
       AND (jl.account_debit_amount>0 OR jl.account_credit_amount>0)
       AND pg_catalog.abs(jl.account_debit_amount-jl.account_credit_amount)
          >COALESCE(public.accounting_reconciliation_used_match_amount_v2(p_reconciliation_id,jl.id),0)
     ORDER BY j.journal_date DESC,j.journal_number DESC,jl.line_number,jl.id
     LIMIT p_limit OFFSET p_offset;
END;
$function$
;

ALTER FUNCTION public.accounting_list_reconciliation_candidate_lines_v2(uuid, integer, integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_list_reconciliation_candidate_lines_v2(uuid, integer, integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_list_reconciliation_candidate_lines_v2(uuid, integer, integer) TO authenticated;

-- accounting_list_reconciliations_v2(p_church_id uuid, p_limit integer)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_list_reconciliations_v2(p_church_id uuid, p_limit integer DEFAULT 100)
 RETURNS TABLE(reconciliation_id uuid, reconciliation_account_id uuid, statement_id uuid, statement_start_date date, statement_end_date date, account_display_name text, native_currency text, functional_currency text, status text, statement_opening_native numeric, statement_closing_native numeric, ledger_opening_native numeric, ledger_closing_native numeric, ledger_opening_functional numeric, ledger_closing_functional numeric, prepared_by uuid, submitted_by uuid, approved_by uuid, completed_by uuid, prepared_at timestamp with time zone, submitted_at timestamp with time zone, approved_at timestamp with time zone, completed_at timestamp with time zone)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_church_id IS NULL THEN RAISE EXCEPTION 'Authentication and church are required.' USING ERRCODE='42501'; END IF;
    IF NOT (public.has_church_financial_permission(p_church_id,'accounting.reconciliation.read')
        OR public.has_church_financial_permission(p_church_id,'accounting.reconciliation.manage')
        OR public.has_church_financial_permission(p_church_id,'accounting.reconciliation.approve')) THEN
      RAISE EXCEPTION 'Reconciliation read permission is required.' USING ERRCODE='42501';
    END IF;
    IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 500 THEN RAISE EXCEPTION 'Limit must be from 1 to 500.' USING ERRCODE='22023'; END IF;
    RETURN QUERY
    SELECT r.id,r.reconciliation_account_id,r.statement_id,s.statement_start_date,s.statement_end_date,
           ra.display_name,r.currency,st.functional_currency,r.status,
           r.statement_opening_balance,r.statement_closing_balance,r.ledger_opening_balance,r.ledger_closing_balance,
           r.functional_ledger_opening_balance,r.functional_ledger_closing_balance,
           r.prepared_by,r.submitted_by,r.approved_by,r.completed_by,
           r.prepared_at,r.submitted_at,r.approved_at,r.completed_at
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts ra ON ra.church_id=r.church_id AND ra.id=r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s ON s.church_id=r.church_id AND s.id=r.statement_id
      JOIN public.accounting_settings st ON st.church_id=r.church_id
     WHERE r.church_id=p_church_id
     ORDER BY r.prepared_at DESC
     LIMIT p_limit;
END;
$function$
;

ALTER FUNCTION public.accounting_list_reconciliations_v2(uuid, integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_list_reconciliations_v2(uuid, integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_list_reconciliations_v2(uuid, integer) TO authenticated;

-- accounting_match_reconciliation_line(p_reconciliation_id uuid, p_statement_line_id uuid, p_journal_line_id uuid, p_matched_amount numeric)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_match_reconciliation_line(p_reconciliation_id uuid, p_statement_line_id uuid, p_journal_line_id uuid, p_matched_amount numeric)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_status TEXT;
    v_statement_id UUID;
    v_ledger_account_id UUID;
    v_statement_start DATE;
    v_statement_end DATE;
    v_statement_kind TEXT;
    v_currency TEXT;
    v_has_prior_completed BOOLEAN := FALSE;
    v_statement_line_amount NUMERIC(20,4);
    v_direction TEXT;
    v_statement_line_date DATE;
    v_is_opening_balance BOOLEAN;
    v_journal_account_id UUID;
    v_debit_amount NUMERIC(20,4);
    v_credit_amount NUMERIC(20,4);
    v_journal_status TEXT;
    v_journal_date DATE;
    v_line_capacity NUMERIC(20,4);
    v_statement_matched NUMERIC(20,4);
    v_journal_matched NUMERIC(20,4);
    v_match_id UUID;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL OR p_statement_line_id IS NULL
       OR p_journal_line_id IS NULL OR p_matched_amount IS NULL OR p_matched_amount <= 0 THEN
        RAISE EXCEPTION 'Authentication, reconciliation, both lines, and a positive matched amount are required' USING ERRCODE = '22023';
    END IF;

    SELECT r.church_id INTO v_church_id
      FROM public.accounting_reconciliations r
     WHERE r.id = p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.manage');

    SELECT r.status, r.statement_id, a.ledger_account_id,
           s.statement_start_date, s.statement_end_date, a.account_kind, a.currency
      INTO v_status, v_statement_id, v_ledger_account_id,
           v_statement_start, v_statement_end, v_statement_kind, v_currency
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts a
        ON a.church_id = r.church_id AND a.id = r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s
        ON s.church_id = r.church_id AND s.id = r.statement_id
     WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
     FOR UPDATE OF r;

    IF v_status NOT IN ('draft', 'returned') THEN
        RAISE EXCEPTION 'Matches can only be changed on a draft or returned reconciliation' USING ERRCODE = '55000';
    END IF;
    IF v_statement_kind = 'cash' THEN
        RAISE EXCEPTION 'Cash-count reconciliations do not use statement-line matching' USING ERRCODE = '22023';
    END IF;

    SELECT EXISTS (
        SELECT 1
          FROM public.accounting_reconciliations prior_r
          JOIN public.accounting_reconciliation_statements prior_s
            ON prior_s.church_id = prior_r.church_id AND prior_s.id = prior_r.statement_id
         WHERE prior_r.church_id = v_church_id
           AND prior_r.reconciliation_account_id = (
               SELECT r.reconciliation_account_id
                 FROM public.accounting_reconciliations r
                WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
           )
           AND prior_r.status = 'completed'
           AND prior_s.statement_end_date = v_statement_start - 1
    ) INTO v_has_prior_completed;

    SELECT l.amount, l.direction, l.transaction_date, l.is_opening_balance
      INTO v_statement_line_amount, v_direction, v_statement_line_date, v_is_opening_balance
      FROM public.accounting_reconciliation_statement_lines l
     WHERE l.church_id = v_church_id
       AND l.statement_id = v_statement_id
       AND l.id = p_statement_line_id
     FOR UPDATE;

    IF NOT FOUND THEN RAISE EXCEPTION 'Statement line does not belong to this reconciliation statement' USING ERRCODE = '23514'; END IF;

    SELECT jl.account_id, jl.debit_amount, jl.credit_amount,
           j.status, j.journal_date
      INTO v_journal_account_id, v_debit_amount, v_credit_amount,
           v_journal_status, v_journal_date
      FROM public.accounting_journal_lines jl
      JOIN public.accounting_journals j
        ON j.church_id = jl.church_id AND j.id = jl.journal_id
     WHERE jl.church_id = v_church_id AND jl.id = p_journal_line_id
     FOR UPDATE OF jl, j;

    IF NOT FOUND OR v_journal_status NOT IN ('posted', 'reversed') THEN
        RAISE EXCEPTION 'Only a line from a posted ledger journal can be matched' USING ERRCODE = '23514';
    END IF;
    IF v_journal_account_id IS DISTINCT FROM v_ledger_account_id THEN
        RAISE EXCEPTION 'Journal line belongs to a different ledger account' USING ERRCODE = '23514';
    END IF;
    IF (v_is_opening_balance IS TRUE
            AND (v_statement_line_date <> (v_statement_start - 1)
                 OR v_journal_date > v_statement_line_date))
       OR (v_is_opening_balance IS NOT TRUE
            AND (v_statement_line_date < v_statement_start
                 OR v_statement_line_date > v_statement_end
                 OR v_journal_date > v_statement_end
                 OR (v_journal_date < v_statement_start AND v_has_prior_completed IS NOT TRUE))) THEN
        RAISE EXCEPTION 'The opening balance may match a pre-period journal line. Ordinary statement lines must be in-period; older ledger lines may be matched only after the preceding reconciliation has been completed.' USING ERRCODE = '23514';
    END IF;

    IF (v_direction = 'credit' AND NOT (v_debit_amount > 0 AND v_credit_amount = 0))
       OR (v_direction = 'debit' AND NOT (v_credit_amount > 0 AND v_debit_amount = 0)) THEN
        RAISE EXCEPTION 'Statement direction does not match the ledger journal line side' USING ERRCODE = '23514';
    END IF;

    IF p_matched_amount <> pg_catalog.round(p_matched_amount, 4)
       OR (v_currency = 'UGX' AND p_matched_amount <> pg_catalog.trunc(p_matched_amount))
       OR (v_currency = 'USD' AND p_matched_amount <> pg_catalog.round(p_matched_amount, 2)) THEN
        RAISE EXCEPTION 'Matched amount uses an invalid precision for currency %', v_currency USING ERRCODE = '22023';
    END IF;

    v_line_capacity := CASE WHEN v_debit_amount > 0 THEN v_debit_amount ELSE v_credit_amount END;

    IF EXISTS (
        SELECT 1 FROM public.accounting_reconciliation_matches m
        WHERE m.church_id = v_church_id
          AND m.reconciliation_id = p_reconciliation_id
          AND m.statement_line_id = p_statement_line_id
          AND m.journal_line_id = p_journal_line_id
    ) THEN
        RAISE EXCEPTION 'These two lines are already matched; remove the existing match before replacing it' USING ERRCODE = '23505';
    END IF;

    SELECT COALESCE(pg_catalog.sum(m.matched_amount), 0)
      INTO v_statement_matched
      FROM public.accounting_reconciliation_matches m
      JOIN public.accounting_reconciliations r
        ON r.church_id = m.church_id AND r.id = m.reconciliation_id
     WHERE m.church_id = v_church_id
       AND m.statement_line_id = p_statement_line_id
       AND r.status <> 'cancelled';

    SELECT COALESCE(pg_catalog.sum(m.matched_amount), 0)
      INTO v_journal_matched
      FROM public.accounting_reconciliation_matches m
      JOIN public.accounting_reconciliations r
        ON r.church_id = m.church_id AND r.id = m.reconciliation_id
     WHERE m.church_id = v_church_id
       AND m.journal_line_id = p_journal_line_id
       AND r.status <> 'cancelled';

    IF v_statement_matched + p_matched_amount > v_statement_line_amount
       OR v_journal_matched + p_matched_amount > v_line_capacity THEN
        RAISE EXCEPTION 'Matched amount exceeds the remaining amount on the statement or journal line' USING ERRCODE = '23514';
    END IF;

    INSERT INTO public.accounting_reconciliation_matches (
        church_id, reconciliation_id, statement_line_id, journal_line_id,
        matched_amount, matched_by
    ) VALUES (
        v_church_id, p_reconciliation_id, p_statement_line_id, p_journal_line_id,
        p_matched_amount, v_actor
    ) RETURNING id INTO v_match_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_match_created', 'reconciliation_match', v_match_id,
        'Statement line matched to a posted ledger journal line.',
        pg_catalog.jsonb_build_object(
            'reconciliation_id', p_reconciliation_id,
            'statement_line_id', p_statement_line_id,
            'journal_line_id', p_journal_line_id,
            'matched_amount', p_matched_amount
        )
    );

    RETURN v_match_id;
END;
$function$
;

ALTER FUNCTION public.accounting_match_reconciliation_line(uuid, uuid, uuid, numeric) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_match_reconciliation_line(uuid, uuid, uuid, numeric) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_match_reconciliation_line(uuid, uuid, uuid, numeric) TO authenticated;

-- accounting_match_reconciliation_line_v2(p_reconciliation_id uuid, p_statement_line_id uuid, p_journal_line_id uuid, p_matched_amount numeric)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_match_reconciliation_line_v2(p_reconciliation_id uuid, p_statement_line_id uuid, p_journal_line_id uuid, p_matched_amount numeric)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid(); v_church uuid; v_account uuid; v_ledger uuid; v_status text;
    v_statement uuid; v_start date; v_end date; v_kind text; v_currency text; v_functional text;
    v_line_amount numeric(20,4); v_direction text; v_line_date date; v_opening boolean;
    v_native_debit numeric(20,4); v_native_credit numeric(20,4); v_functional_debit numeric(20,4); v_functional_credit numeric(20,4);
    v_movement text; v_journal_account uuid; v_journal_status text; v_journal_date date;
    v_capacity numeric(20,4); v_stmt_used numeric(20,4); v_journal_used numeric(20,4);
    v_minor smallint; v_functional_minor smallint; v_functional_equiv numeric(20,4); v_match_id uuid;
    v_prior boolean;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL OR p_statement_line_id IS NULL
       OR p_journal_line_id IS NULL OR p_matched_amount IS NULL OR p_matched_amount<=0
       OR p_matched_amount::text IN ('NaN','Infinity','-Infinity') THEN
      RAISE EXCEPTION 'Authentication, reconciliation, both lines, and a positive native matched amount are required.' USING ERRCODE='22023';
    END IF;
    SELECT r.church_id,r.reconciliation_account_id,r.status,r.statement_id,
           ra.ledger_account_id,ra.account_kind,ra.currency,cfg.functional_currency,
           s.statement_start_date,s.statement_end_date
      INTO v_church,v_account,v_status,v_statement,v_ledger,v_kind,v_currency,v_functional,v_start,v_end
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts ra ON ra.church_id=r.church_id AND ra.id=r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s ON s.church_id=r.church_id AND s.id=r.statement_id
      JOIN public.accounting_settings cfg ON cfg.church_id=r.church_id
     WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.manage');
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account::text,0));
    SELECT r.status INTO v_status FROM public.accounting_reconciliations r
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id FOR UPDATE;
    IF v_status NOT IN ('draft','returned') THEN RAISE EXCEPTION 'Matches can only change on draft or returned reconciliations.' USING ERRCODE='55000'; END IF;
    IF v_kind='cash' THEN RAISE EXCEPTION 'Cash-count reconciliations do not use statement-line matching.' USING ERRCODE='22023'; END IF;

    SELECT sl.amount,sl.direction,sl.transaction_date,sl.is_opening_balance
      INTO v_line_amount,v_direction,v_line_date,v_opening
      FROM public.accounting_reconciliation_statement_lines sl
     WHERE sl.church_id=v_church AND sl.statement_id=v_statement AND sl.id=p_statement_line_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Statement line does not belong to this reconciliation.' USING ERRCODE='23514'; END IF;
    SELECT jl.account_id,jl.account_currency,jl.account_debit_amount,jl.account_credit_amount,
           jl.debit_amount,jl.credit_amount,jl.account_movement_basis,j.status,j.journal_date
      INTO v_journal_account,v_currency,v_native_debit,v_native_credit,
           v_functional_debit,v_functional_credit,v_movement,v_journal_status,v_journal_date
      FROM public.accounting_journal_lines jl
      JOIN public.accounting_journals j ON j.church_id=jl.church_id AND j.id=jl.journal_id
     WHERE jl.church_id=v_church AND jl.id=p_journal_line_id FOR UPDATE OF jl,j;
    IF NOT FOUND OR v_journal_status NOT IN ('posted','reversed') THEN
      RAISE EXCEPTION 'Only a posted/reversed journal movement may be matched.' USING ERRCODE='23514';
    END IF;
    IF v_journal_account IS DISTINCT FROM v_ledger THEN RAISE EXCEPTION 'Journal line belongs to a different ledger account.' USING ERRCODE='23514'; END IF;
    IF v_currency IS DISTINCT FROM (SELECT ra.currency FROM public.accounting_reconciliation_accounts ra WHERE ra.church_id=v_church AND ra.id=v_account) THEN
      RAISE EXCEPTION 'Journal line native currency does not match the reconciliation account.' USING ERRCODE='23514';
    END IF;
    IF v_movement='fx_revaluation' OR (v_native_debit=0 AND v_native_credit=0) THEN
      RAISE EXCEPTION 'FX revaluation-only lines have zero native movement and cannot match a statement transaction.' USING ERRCODE='23514';
    END IF;
    SELECT EXISTS(SELECT 1 FROM public.accounting_reconciliations pr
      JOIN public.accounting_reconciliation_statements ps ON ps.church_id=pr.church_id AND ps.id=pr.statement_id
      WHERE pr.church_id=v_church AND pr.reconciliation_account_id=v_account
        AND pr.status='completed' AND ps.statement_end_date=v_start-1) INTO v_prior;
    IF (v_opening IS TRUE AND (v_line_date<>v_start-1 OR v_journal_date>v_line_date))
       OR (v_opening IS NOT TRUE AND (v_line_date<v_start OR v_line_date>v_end OR v_journal_date>v_end
           OR (v_journal_date<v_start AND v_prior IS NOT TRUE))) THEN
      RAISE EXCEPTION 'Opening balance can match a pre-period item one day before start; ordinary items must be in-period, except prior-period outstanding items from the contiguous completed history.' USING ERRCODE='23514';
    END IF;
    IF (v_direction='credit' AND NOT (v_native_debit>0 AND v_native_credit=0))
       OR (v_direction='debit' AND NOT (v_native_credit>0 AND v_native_debit=0)) THEN
      RAISE EXCEPTION 'Statement direction does not match the native ledger movement side.' USING ERRCODE='23514';
    END IF;
    v_minor:=public.accounting_currency_minor_unit(v_currency);
    v_functional_minor:=public.accounting_currency_minor_unit(v_functional);
    IF pg_catalog.round(p_matched_amount,v_minor)<>p_matched_amount THEN
      RAISE EXCEPTION 'Matched amount exceeds the % minor-unit precision.',v_currency USING ERRCODE='22023';
    END IF;
    v_capacity:=pg_catalog.abs(v_native_debit-v_native_credit);
    SELECT COALESCE(pg_catalog.sum(m.matched_amount),0)::numeric(20,4) INTO v_stmt_used
      FROM public.accounting_reconciliation_matches m
     WHERE m.church_id=v_church AND m.reconciliation_id=p_reconciliation_id AND m.statement_line_id=p_statement_line_id;
    v_journal_used:=public.accounting_reconciliation_used_match_amount_v2(p_reconciliation_id,p_journal_line_id);
    IF v_stmt_used+p_matched_amount>v_line_amount OR v_journal_used+p_matched_amount>v_capacity THEN
      RAISE EXCEPTION 'Matched amount exceeds remaining statement-line or native journal-line capacity.' USING ERRCODE='23514';
    END IF;
    IF EXISTS(SELECT 1 FROM public.accounting_reconciliation_matches m
      WHERE m.church_id=v_church AND m.reconciliation_id=p_reconciliation_id
        AND m.statement_line_id=p_statement_line_id AND m.journal_line_id=p_journal_line_id) THEN
      RAISE EXCEPTION 'These two lines are already matched; remove the existing match before replacing it.' USING ERRCODE='23505';
    END IF;
    v_functional_equiv:=CASE WHEN v_native_debit>0
      THEN pg_catalog.round(v_functional_debit*(p_matched_amount/v_capacity),v_functional_minor)
      ELSE pg_catalog.round(v_functional_credit*(p_matched_amount/v_capacity),v_functional_minor) END;
    INSERT INTO public.accounting_reconciliation_matches(
      church_id,reconciliation_id,statement_line_id,journal_line_id,matched_amount,
      currency,functional_matched_amount,matched_by
    ) VALUES(v_church,p_reconciliation_id,p_statement_line_id,p_journal_line_id,
      p_matched_amount,v_currency,v_functional_equiv,v_actor) RETURNING id INTO v_match_id;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church,v_actor,'reconciliation_match_created','reconciliation_match',v_match_id,
      'Native-currency statement amount matched to a posted native ledger movement.',
      pg_catalog.jsonb_build_object('reconciliation_id',p_reconciliation_id,'statement_line_id',p_statement_line_id,
        'journal_line_id',p_journal_line_id,'native_currency',v_currency,'matched_amount_native',p_matched_amount,
        'functional_currency',v_functional,'functional_matched_amount',v_functional_equiv,
        'native_line_capacity',v_capacity));
    RETURN v_match_id;
END;
$function$
;

ALTER FUNCTION public.accounting_match_reconciliation_line_v2(uuid, uuid, uuid, numeric) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_match_reconciliation_line_v2(uuid, uuid, uuid, numeric) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_match_reconciliation_line_v2(uuid, uuid, uuid, numeric) TO authenticated;

-- accounting_reconciliation_functional_ledger_balance_v2(p_church_id uuid, p_ledger_account_id uuid, p_cutoff_date date, p_before_cutoff boolean)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_reconciliation_functional_ledger_balance_v2(p_church_id uuid, p_ledger_account_id uuid, p_cutoff_date date, p_before_cutoff boolean)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT COALESCE(pg_catalog.sum(jl.debit_amount-jl.credit_amount),0)::numeric(20,4)
    FROM public.accounting_journal_lines jl
    JOIN public.accounting_journals j
      ON j.church_id=jl.church_id AND j.id=jl.journal_id
    WHERE jl.church_id=p_church_id AND jl.account_id=p_ledger_account_id
      AND j.status IN ('posted','reversed')
      AND ((p_before_cutoff IS TRUE AND j.journal_date<p_cutoff_date)
        OR (p_before_cutoff IS FALSE AND j.journal_date<=p_cutoff_date));
$function$
;

ALTER FUNCTION public.accounting_reconciliation_functional_ledger_balance_v2(uuid, uuid, date, boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_reconciliation_functional_ledger_balance_v2(uuid, uuid, date, boolean) FROM PUBLIC, anon, authenticated, service_role;

-- accounting_reconciliation_ledger_balance(p_church_id uuid, p_ledger_account_id uuid, p_cutoff_date date, p_before_cutoff boolean)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_reconciliation_ledger_balance(p_church_id uuid, p_ledger_account_id uuid, p_cutoff_date date, p_before_cutoff boolean)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT COALESCE(pg_catalog.sum(jl.debit_amount - jl.credit_amount), 0)::NUMERIC(20,4)
      FROM public.accounting_journal_lines jl
      JOIN public.accounting_journals j
        ON j.church_id = jl.church_id AND j.id = jl.journal_id
     WHERE jl.church_id = p_church_id
       AND jl.account_id = p_ledger_account_id
       AND j.status IN ('posted', 'reversed')
       AND ((p_before_cutoff IS TRUE AND j.journal_date < p_cutoff_date)
         OR (p_before_cutoff IS FALSE AND j.journal_date <= p_cutoff_date));
$function$
;

ALTER FUNCTION public.accounting_reconciliation_ledger_balance(uuid, uuid, date, boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_reconciliation_ledger_balance(uuid, uuid, date, boolean) FROM PUBLIC, anon, authenticated, service_role;

-- accounting_reconciliation_native_ledger_balance_v2(p_church_id uuid, p_ledger_account_id uuid, p_cutoff_date date, p_before_cutoff boolean)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_reconciliation_native_ledger_balance_v2(p_church_id uuid, p_ledger_account_id uuid, p_cutoff_date date, p_before_cutoff boolean)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT COALESCE(pg_catalog.sum(jl.account_debit_amount-jl.account_credit_amount),0)::numeric(20,4)
    FROM public.accounting_journal_lines jl
    JOIN public.accounting_journals j
      ON j.church_id=jl.church_id AND j.id=jl.journal_id
    WHERE jl.church_id=p_church_id AND jl.account_id=p_ledger_account_id
      AND j.status IN ('posted','reversed')
      AND ((p_before_cutoff IS TRUE AND j.journal_date<p_cutoff_date)
        OR (p_before_cutoff IS FALSE AND j.journal_date<=p_cutoff_date));
$function$
;

ALTER FUNCTION public.accounting_reconciliation_native_ledger_balance_v2(uuid, uuid, date, boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_reconciliation_native_ledger_balance_v2(uuid, uuid, date, boolean) FROM PUBLIC, anon, authenticated, service_role;

-- accounting_reconciliation_used_match_amount_v2(p_reconciliation_id uuid, p_journal_line_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_reconciliation_used_match_amount_v2(p_reconciliation_id uuid, p_journal_line_id uuid)
 RETURNS numeric
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
    v_account_id uuid;
    v_statement_start date;
    v_total numeric(20,4);
BEGIN
    SELECT r.church_id,r.reconciliation_account_id,s.statement_start_date
      INTO v_church_id,v_account_id,v_statement_start
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_statements s
        ON s.church_id=r.church_id AND s.id=r.statement_id
     WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE='P0002'; END IF;

    SELECT COALESCE(pg_catalog.sum(m.matched_amount),0)::numeric(20,4)
      INTO v_total
      FROM public.accounting_reconciliation_matches m
      JOIN public.accounting_reconciliations mr
        ON mr.church_id=m.church_id AND mr.id=m.reconciliation_id
      LEFT JOIN public.accounting_reconciliation_statements ms
        ON ms.church_id=mr.church_id AND ms.id=mr.statement_id
     WHERE m.church_id=v_church_id AND m.journal_line_id=p_journal_line_id
       AND (
          mr.id=p_reconciliation_id
          OR (mr.status='completed'
              AND mr.reconciliation_account_id=v_account_id
              AND ms.statement_end_date<v_statement_start)
       );
    RETURN v_total;
END;
$function$
;

ALTER FUNCTION public.accounting_reconciliation_used_match_amount_v2(uuid, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_reconciliation_used_match_amount_v2(uuid, uuid) FROM PUBLIC, anon, authenticated, service_role;

-- accounting_return_reconciliation(p_reconciliation_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_return_reconciliation(p_reconciliation_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_prepared_by UUID;
    v_status TEXT;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and reconciliation are required' USING ERRCODE = '42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason, ''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Return reason must contain 10 to 500 characters' USING ERRCODE = '22023';
    END IF;

    SELECT r.church_id INTO v_church_id
      FROM public.accounting_reconciliations r
     WHERE r.id = p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.approve');

    SELECT r.status, r.prepared_by
      INTO v_status, v_prepared_by
      FROM public.accounting_reconciliations r
     WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
     FOR UPDATE;

    IF v_status <> 'submitted' THEN
        RAISE EXCEPTION 'Only submitted reconciliations can be returned' USING ERRCODE = '55000';
    END IF;
    IF v_prepared_by = v_actor THEN
        RAISE EXCEPTION 'The preparer cannot return their own reconciliation' USING ERRCODE = '42501';
    END IF;

    UPDATE public.accounting_reconciliations
       SET status = 'returned',
           return_reason = pg_catalog.btrim(p_reason),
           updated_at = pg_catalog.clock_timestamp()
     WHERE church_id = v_church_id AND id = p_reconciliation_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_returned', 'reconciliation', p_reconciliation_id,
        'Reconciliation returned to its preparer for correction.',
        pg_catalog.jsonb_build_object('reason', pg_catalog.btrim(p_reason))
    );
END;
$function$
;

ALTER FUNCTION public.accounting_return_reconciliation(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_return_reconciliation(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_return_reconciliation(uuid, text) TO authenticated;

-- accounting_return_reconciliation_v2(p_reconciliation_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_return_reconciliation_v2(p_reconciliation_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_church uuid; v_account uuid; v_status text; v_prepared uuid; v_submitted uuid;
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN RAISE EXCEPTION 'Authentication and reconciliation are required.' USING ERRCODE='42501'; END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
      RAISE EXCEPTION 'Return reason must contain 10–500 characters.' USING ERRCODE='22023';
    END IF;
    SELECT r.church_id INTO v_church FROM public.accounting_reconciliations r WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.approve');
    SELECT r.reconciliation_account_id INTO v_account FROM public.accounting_reconciliations r
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account::text,0));
    SELECT r.status,r.prepared_by,r.submitted_by INTO v_status,v_prepared,v_submitted
      FROM public.accounting_reconciliations r WHERE r.church_id=v_church AND r.id=p_reconciliation_id FOR UPDATE;
    IF v_status<>'submitted' THEN RAISE EXCEPTION 'Only a submitted reconciliation can be returned.' USING ERRCODE='55000'; END IF;
    IF v_actor=v_prepared OR v_actor=v_submitted THEN RAISE EXCEPTION 'The preparer/submitter cannot return their own reconciliation.' USING ERRCODE='42501'; END IF;
    UPDATE public.accounting_reconciliations
       SET status='returned',return_reason=pg_catalog.btrim(p_reason),updated_at=pg_catalog.clock_timestamp()
     WHERE church_id=v_church AND id=p_reconciliation_id;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church,v_actor,'reconciliation_returned','reconciliation',p_reconciliation_id,
      'Submitted reconciliation returned to the preparer for correction.',
      pg_catalog.jsonb_build_object('reason',pg_catalog.btrim(p_reason),'submitted_by',v_submitted,'prepared_by',v_prepared));
END;
$function$
;

ALTER FUNCTION public.accounting_return_reconciliation_v2(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_return_reconciliation_v2(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_return_reconciliation_v2(uuid, text) TO authenticated;

-- accounting_submit_reconciliation(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_submit_reconciliation(p_reconciliation_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_status TEXT;
    v_prepared_by UUID;
    v_statement_id UUID;
    v_account_id UUID;
    v_ledger_account_id UUID;
    v_account_kind TEXT;
    v_statement_type TEXT;
    v_start_date DATE;
    v_end_date DATE;
    v_statement_opening NUMERIC(20,4);
    v_statement_closing NUMERIC(20,4);
    v_has_prior_completed BOOLEAN := FALSE;
    v_ledger_opening NUMERIC(20,4);
    v_ledger_closing NUMERIC(20,4);
    v_outstanding_ledger_balance NUMERIC(20,4);
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and reconciliation are required' USING ERRCODE = '42501';
    END IF;

    SELECT r.church_id INTO v_church_id
      FROM public.accounting_reconciliations r
     WHERE r.id = p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.manage');

    SELECT r.status, r.prepared_by, r.statement_id, r.reconciliation_account_id,
           a.ledger_account_id, a.account_kind, s.statement_type,
           s.statement_start_date, s.statement_end_date, s.opening_balance, s.closing_balance
      INTO v_status, v_prepared_by, v_statement_id, v_account_id,
           v_ledger_account_id, v_account_kind, v_statement_type,
           v_start_date, v_end_date, v_statement_opening, v_statement_closing
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts a
        ON a.church_id = r.church_id AND a.id = r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s
        ON s.church_id = r.church_id AND s.id = r.statement_id
     WHERE r.church_id = v_church_id AND r.id = p_reconciliation_id
     FOR UPDATE OF r, s;

    SELECT EXISTS (
        SELECT 1
          FROM public.accounting_reconciliations prior_r
          JOIN public.accounting_reconciliation_statements prior_s
            ON prior_s.church_id = prior_r.church_id AND prior_s.id = prior_r.statement_id
         WHERE prior_r.church_id = v_church_id
           AND prior_r.reconciliation_account_id = v_account_id
           AND prior_r.status = 'completed'
           AND prior_s.statement_end_date = v_start_date - 1
    ) INTO v_has_prior_completed;

    IF v_status NOT IN ('draft', 'returned') THEN
        RAISE EXCEPTION 'Only a draft or returned reconciliation can be submitted' USING ERRCODE = '55000';
    END IF;
    IF v_prepared_by IS DISTINCT FROM v_actor THEN
        RAISE EXCEPTION 'Only the reconciliation preparer may submit this reconciliation' USING ERRCODE = '42501';
    END IF;

    IF v_statement_type IN ('bank_statement', 'mobile_money_statement') THEN
        IF EXISTS (
            SELECT 1
              FROM public.accounting_reconciliation_statement_lines sl
              LEFT JOIN public.accounting_reconciliation_matches m
                ON m.church_id = sl.church_id
               AND m.statement_line_id = sl.id
               AND m.reconciliation_id = p_reconciliation_id
             WHERE sl.church_id = v_church_id AND sl.statement_id = v_statement_id
             GROUP BY sl.id, sl.amount
            HAVING COALESCE(pg_catalog.sum(m.matched_amount), 0) <> sl.amount
        ) THEN
            RAISE EXCEPTION 'Every bank/mobile-money statement line must be fully matched before submission. Record missing ledger transactions first.' USING ERRCODE = '23514';
        END IF;
    END IF;

    v_ledger_opening := public.accounting_reconciliation_ledger_balance(
        v_church_id, v_ledger_account_id, v_start_date, TRUE
    );
    v_ledger_closing := public.accounting_reconciliation_ledger_balance(
        v_church_id, v_ledger_account_id, v_end_date, FALSE
    );

    IF v_account_kind IN ('bank', 'mobile_money') THEN
        SELECT COALESCE(pg_catalog.sum(
            CASE WHEN jl.debit_amount > 0
                 THEN jl.debit_amount - COALESCE(used_matches.matched_amount, 0)
                 ELSE -(jl.credit_amount - COALESCE(used_matches.matched_amount, 0))
            END
        ), 0)::NUMERIC(20,4)
          INTO v_outstanding_ledger_balance
          FROM public.accounting_journal_lines jl
          JOIN public.accounting_journals j
            ON j.church_id = jl.church_id AND j.id = jl.journal_id
          LEFT JOIN (
              SELECT m.church_id, m.journal_line_id,
                     pg_catalog.sum(m.matched_amount) AS matched_amount
                FROM public.accounting_reconciliation_matches m
                JOIN public.accounting_reconciliations mr
                  ON mr.church_id = m.church_id AND mr.id = m.reconciliation_id
               WHERE m.church_id = v_church_id
                 AND mr.status <> 'cancelled'
               GROUP BY m.church_id, m.journal_line_id
          ) used_matches
            ON used_matches.church_id = jl.church_id
           AND used_matches.journal_line_id = jl.id
         WHERE jl.church_id = v_church_id
           AND jl.account_id = v_ledger_account_id
           AND j.status IN ('posted', 'reversed')
           AND j.journal_date <= v_end_date;

        IF (v_ledger_closing - v_statement_closing)
             IS DISTINCT FROM v_outstanding_ledger_balance THEN
            RAISE EXCEPTION 'Closing ledger-to-bank difference (%) must equal the signed net of outstanding ledger items (%). Investigate missing, duplicated, or incorrectly matched entries before submission.',
                (v_ledger_closing - v_statement_closing), v_outstanding_ledger_balance
                USING ERRCODE = '23514';
        END IF;
    END IF;

    IF v_account_kind IN ('bank', 'mobile_money')
       AND v_has_prior_completed IS NOT TRUE
       AND v_ledger_opening IS DISTINCT FROM v_statement_opening THEN
        RAISE EXCEPTION 'The first reconciliation must start with matching posted-ledger and bank/mobile statement opening balances (ledger %, statement %). Correct the opening journal or choose the proper first statement period before submission.',
            v_ledger_opening, v_statement_opening USING ERRCODE = '23514';
    END IF;

    IF v_account_kind = 'cash' AND v_ledger_closing <> v_statement_closing THEN
        RAISE EXCEPTION 'Cash count (%) does not equal the posted ledger closing balance (%). Post and approve an adjustment journal, then recount.',
            v_statement_closing, v_ledger_closing USING ERRCODE = '23514';
    END IF;

    UPDATE public.accounting_reconciliations
       SET status = 'submitted',
           submitted_by = v_actor,
           submitted_at = pg_catalog.clock_timestamp(),
           ledger_opening_balance = v_ledger_opening,
           ledger_closing_balance = v_ledger_closing,
           return_reason = NULL,
           updated_at = pg_catalog.clock_timestamp()
     WHERE church_id = v_church_id AND id = p_reconciliation_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_submitted', 'reconciliation', p_reconciliation_id,
        'Reconciliation submitted for independent approval.',
        pg_catalog.jsonb_build_object(
            'statement_id', v_statement_id,
            'statement_type', v_statement_type,
            'ledger_opening_balance', v_ledger_opening,
            'statement_opening_balance', v_statement_opening,
            'opening_difference', v_ledger_opening - v_statement_opening,
            'ledger_closing_balance', v_ledger_closing,
            'statement_closing_balance', v_statement_closing,
            'closing_difference', v_ledger_closing - v_statement_closing,
            'net_outstanding_ledger_balance', v_outstanding_ledger_balance
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_submit_reconciliation(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_submit_reconciliation(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_submit_reconciliation(uuid) TO authenticated;

-- accounting_submit_reconciliation_v2(p_reconciliation_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_submit_reconciliation_v2(p_reconciliation_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid(); v_church uuid; v_account uuid; v_status text; v_prepared uuid;
    v_statement uuid; v_ledger uuid; v_kind text; v_type text; v_currency text; v_functional text;
    v_start date; v_end date; v_statement_open numeric(20,4); v_statement_close numeric(20,4);
    v_open_native numeric(20,4); v_close_native numeric(20,4);
    v_open_functional numeric(20,4); v_close_functional numeric(20,4);
    v_outstanding numeric(20,4):=0; v_prior_end date; v_prior_close numeric(20,4);
BEGIN
    IF v_actor IS NULL OR p_reconciliation_id IS NULL THEN RAISE EXCEPTION 'Authentication and reconciliation are required.' USING ERRCODE='42501'; END IF;
    SELECT r.church_id INTO v_church FROM public.accounting_reconciliations r WHERE r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.manage');
    SELECT r.reconciliation_account_id INTO v_account FROM public.accounting_reconciliations r
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account::text,0));
    SELECT r.status,r.prepared_by,r.statement_id,r.reconciliation_account_id,ra.ledger_account_id,
           ra.account_kind,ra.currency,s.statement_type,s.statement_start_date,s.statement_end_date,
           s.opening_balance,s.closing_balance,cfg.functional_currency
      INTO v_status,v_prepared,v_statement,v_account,v_ledger,v_kind,v_currency,v_type,
           v_start,v_end,v_statement_open,v_statement_close,v_functional
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_accounts ra ON ra.church_id=r.church_id AND ra.id=r.reconciliation_account_id
      JOIN public.accounting_reconciliation_statements s ON s.church_id=r.church_id AND s.id=r.statement_id
      JOIN public.accounting_settings cfg ON cfg.church_id=r.church_id
     WHERE r.church_id=v_church AND r.id=p_reconciliation_id FOR UPDATE OF r,s;
    IF v_status NOT IN ('draft','returned') THEN RAISE EXCEPTION 'Only a draft or returned reconciliation can be submitted.' USING ERRCODE='55000'; END IF;
    IF v_prepared IS DISTINCT FROM v_actor THEN RAISE EXCEPTION 'Only the preparer may submit this reconciliation.' USING ERRCODE='42501'; END IF;

    IF v_type IN ('bank_statement','mobile_money_statement') AND EXISTS(
      SELECT 1 FROM public.accounting_reconciliation_statement_lines sl
      LEFT JOIN public.accounting_reconciliation_matches m
        ON m.church_id=sl.church_id AND m.reconciliation_id=p_reconciliation_id AND m.statement_line_id=sl.id
      WHERE sl.church_id=v_church AND sl.statement_id=v_statement
      GROUP BY sl.id,sl.amount
      HAVING COALESCE(pg_catalog.sum(m.matched_amount),0)<>sl.amount
    ) THEN
      RAISE EXCEPTION 'Every bank/mobile-money statement line, including any opening-balance line, must be fully matched before submission.' USING ERRCODE='23514';
    END IF;

    SELECT s.statement_end_date,s.closing_balance INTO v_prior_end,v_prior_close
      FROM public.accounting_reconciliations pr
      JOIN public.accounting_reconciliation_statements s ON s.church_id=pr.church_id AND s.id=pr.statement_id
     WHERE pr.church_id=v_church AND pr.reconciliation_account_id=v_account AND pr.status='completed'
     ORDER BY s.statement_end_date DESC LIMIT 1;

    v_open_native:=public.accounting_reconciliation_native_ledger_balance_v2(v_church,v_ledger,v_start,TRUE);
    v_close_native:=public.accounting_reconciliation_native_ledger_balance_v2(v_church,v_ledger,v_end,FALSE);
    v_open_functional:=public.accounting_reconciliation_functional_ledger_balance_v2(v_church,v_ledger,v_start,TRUE);
    v_close_functional:=public.accounting_reconciliation_functional_ledger_balance_v2(v_church,v_ledger,v_end,FALSE);

    IF v_kind IN ('bank','mobile_money') THEN
      IF v_prior_end IS NULL AND v_open_native IS DISTINCT FROM v_statement_open THEN
        RAISE EXCEPTION 'First statement opening balance (%) must agree with native ledger opening balance (%).',v_statement_open,v_open_native USING ERRCODE='23514';
      ELSIF v_prior_end IS NOT NULL AND (v_start<>v_prior_end+1 OR v_statement_open IS DISTINCT FROM v_prior_close
            OR v_open_native IS DISTINCT FROM v_statement_open) THEN
        RAISE EXCEPTION 'Statement opening balance must continue the last completed native statement and agree with the ledger.' USING ERRCODE='23514';
      END IF;

      SELECT COALESCE(pg_catalog.sum(
        CASE WHEN jl.account_debit_amount>0
          THEN jl.account_debit_amount-COALESCE(used.amount,0)
          ELSE -(jl.account_credit_amount-COALESCE(used.amount,0)) END
      ),0)::numeric(20,4)
      INTO v_outstanding
      FROM public.accounting_journal_lines jl
      JOIN public.accounting_journals j ON j.church_id=jl.church_id AND j.id=jl.journal_id
      LEFT JOIN LATERAL (
        SELECT public.accounting_reconciliation_used_match_amount_v2(p_reconciliation_id,jl.id) AS amount
      ) used ON TRUE
      WHERE jl.church_id=v_church AND jl.account_id=v_ledger
        AND j.status IN ('posted','reversed') AND j.journal_date<=v_end
        AND jl.account_movement_basis<>'fx_revaluation'
        AND (jl.account_debit_amount>0 OR jl.account_credit_amount>0);
      IF (v_close_native-v_statement_close) IS DISTINCT FROM v_outstanding THEN
        RAISE EXCEPTION 'Native ledger closing difference (%) does not equal signed unmatched native ledger movements (%).',
          (v_close_native-v_statement_close),v_outstanding USING ERRCODE='23514';
      END IF;
    ELSIF v_kind='cash' AND v_close_native IS DISTINCT FROM v_statement_close THEN
      RAISE EXCEPTION 'Physical cash count (%) does not equal native ledger closing balance (%).',v_statement_close,v_close_native USING ERRCODE='23514';
    END IF;

    UPDATE public.accounting_reconciliations
       SET status='submitted',submitted_by=v_actor,submitted_at=pg_catalog.clock_timestamp(),
           ledger_opening_balance=v_open_native,ledger_closing_balance=v_close_native,
           functional_ledger_opening_balance=v_open_functional,
           functional_ledger_closing_balance=v_close_functional,
           return_reason=NULL,updated_at=pg_catalog.clock_timestamp()
     WHERE church_id=v_church AND id=p_reconciliation_id;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church,v_actor,'reconciliation_submitted','reconciliation',p_reconciliation_id,
      'Native-currency reconciliation submitted for independent approval.',
      pg_catalog.jsonb_build_object('statement_id',v_statement,'native_currency',v_currency,
        'functional_currency',v_functional,'statement_opening_native',v_statement_open,
        'statement_closing_native',v_statement_close,'ledger_opening_native',v_open_native,
        'ledger_closing_native',v_close_native,'ledger_opening_functional',v_open_functional,
        'ledger_closing_functional',v_close_functional,'signed_unmatched_native_movements',v_outstanding,
        'closing_native_difference',v_close_native-v_statement_close));
END;
$function$
;

ALTER FUNCTION public.accounting_submit_reconciliation_v2(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_submit_reconciliation_v2(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_submit_reconciliation_v2(uuid) TO authenticated;

-- accounting_unmatch_reconciliation_line(p_match_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_unmatch_reconciliation_line(p_match_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_church_id UUID;
    v_reconciliation_id UUID;
    v_status TEXT;
    v_statement_line_id UUID;
    v_journal_line_id UUID;
    v_amount NUMERIC(20,4);
BEGIN
    IF v_actor IS NULL OR p_match_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and match are required' USING ERRCODE = '42501';
    END IF;

    SELECT m.church_id INTO v_church_id
      FROM public.accounting_reconciliation_matches m
     WHERE m.id = p_match_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation match was not found' USING ERRCODE = 'P0002'; END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church_id::TEXT, 0));
    PERFORM public.assert_church_accounting_permission(v_church_id, 'accounting.reconciliation.manage');

    SELECT m.reconciliation_id, m.statement_line_id, m.journal_line_id, m.matched_amount
      INTO v_reconciliation_id, v_statement_line_id, v_journal_line_id, v_amount
      FROM public.accounting_reconciliation_matches m
     WHERE m.church_id = v_church_id AND m.id = p_match_id
     FOR UPDATE;

    SELECT r.status INTO v_status
      FROM public.accounting_reconciliations r
     WHERE r.church_id = v_church_id AND r.id = v_reconciliation_id
     FOR UPDATE;

    IF v_status NOT IN ('draft', 'returned') THEN
        RAISE EXCEPTION 'Matches can only be removed from a draft or returned reconciliation' USING ERRCODE = '55000';
    END IF;

    DELETE FROM public.accounting_reconciliation_matches
     WHERE church_id = v_church_id AND id = p_match_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    ) VALUES (
        v_church_id, v_actor, 'reconciliation_match_removed', 'reconciliation_match', p_match_id,
        'Statement-to-ledger match removed from an editable reconciliation.',
        pg_catalog.jsonb_build_object(
            'reconciliation_id', v_reconciliation_id,
            'statement_line_id', v_statement_line_id,
            'journal_line_id', v_journal_line_id,
            'matched_amount', v_amount
        )
    );
END;
$function$
;

ALTER FUNCTION public.accounting_unmatch_reconciliation_line(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_unmatch_reconciliation_line(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_unmatch_reconciliation_line(uuid) TO authenticated;

-- accounting_unmatch_reconciliation_line_v2(p_match_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_unmatch_reconciliation_line_v2(p_match_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_church uuid; v_account uuid; v_rec uuid; v_status text;
        v_stmt_line uuid; v_journal_line uuid; v_amount numeric(20,4); v_currency text; v_functional numeric(20,4);
BEGIN
    IF v_actor IS NULL OR p_match_id IS NULL THEN RAISE EXCEPTION 'Authentication and match are required.' USING ERRCODE='42501'; END IF;
    SELECT m.church_id,r.reconciliation_account_id INTO v_church,v_account
      FROM public.accounting_reconciliation_matches m
      JOIN public.accounting_reconciliations r ON r.church_id=m.church_id AND r.id=m.reconciliation_id
     WHERE m.id=p_match_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Reconciliation match was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.reconciliation.manage');
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_account::text,0));
    SELECT m.reconciliation_id,m.statement_line_id,m.journal_line_id,m.matched_amount,m.currency,
           m.functional_matched_amount,r.status
      INTO v_rec,v_stmt_line,v_journal_line,v_amount,v_currency,v_functional,v_status
      FROM public.accounting_reconciliation_matches m
      JOIN public.accounting_reconciliations r ON r.church_id=m.church_id AND r.id=m.reconciliation_id
     WHERE m.church_id=v_church AND m.id=p_match_id FOR UPDATE OF m,r;
    IF v_status NOT IN ('draft','returned') THEN RAISE EXCEPTION 'Matches can only be removed from draft or returned reconciliations.' USING ERRCODE='55000'; END IF;
    DELETE FROM public.accounting_reconciliation_matches WHERE church_id=v_church AND id=p_match_id;
    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(v_church,v_actor,'reconciliation_match_removed','reconciliation_match',p_match_id,
      'Native-currency statement-to-ledger match removed from an editable reconciliation.',
      pg_catalog.jsonb_build_object('reconciliation_id',v_rec,'statement_line_id',v_stmt_line,
        'journal_line_id',v_journal_line,'native_currency',v_currency,
        'matched_amount_native',v_amount,'functional_matched_amount',v_functional));
END;
$function$
;

ALTER FUNCTION public.accounting_unmatch_reconciliation_line_v2(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_unmatch_reconciliation_line_v2(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_unmatch_reconciliation_line_v2(uuid) TO authenticated;
