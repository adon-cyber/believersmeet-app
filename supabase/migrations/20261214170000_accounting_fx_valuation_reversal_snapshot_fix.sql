-- BelieversMeet Accounting: exact reversal support for period-end FX valuation journals.
-- FX valuation asset lines have zero native movement by design. Preserve their
-- fx_revaluation/closing basis in the exact reversal snapshot while ordinary
-- native movements continue to use reversal_snapshot.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '180s';

DO $preflight$
BEGIN
  IF pg_catalog.to_regprocedure('public.accounting_assert_journal_native_snapshots(uuid)') IS NULL
     OR pg_catalog.to_regprocedure('public.accounting_reverse_journal(uuid,date,text)') IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM pg_catalog.pg_constraint
        WHERE conrelid='public.accounting_journal_lines'::regclass
          AND conname='accounting_journal_lines_account_native_amount_chk'
     ) THEN
    RAISE EXCEPTION 'FX valuation reversal fix preflight failed: native journal workflows or amount constraint are missing.';
  END IF;
END;
$preflight$;

CREATE OR REPLACE FUNCTION public.accounting_assert_journal_native_snapshots(p_journal_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_church_id UUID;
    v_journal_date DATE;
    v_functional_currency TEXT;
    v_reversal_of UUID;
    v_fx_valuation_run_id UUID;
    v_fx_run RECORD;
    v_fx_item RECORD;
    v_fx_asset_line_id UUID;
    v_fx_expected_line_count INTEGER;
    v_fx_actual_line_count INTEGER;
    v_multicurrency_enabled BOOLEAN;
    v_line RECORD;
    v_position RECORD;
    v_live_position RECORD;
    v_rate RECORD;
    v_scale SMALLINT;
    v_native_amount NUMERIC(20,4);
    v_expected_carrying NUMERIC(20,4);
    v_spot_value NUMERIC(20,4);
    v_fx_difference NUMERIC(20,4);
    v_gain_account UUID;
    v_loss_account UUID;
    v_fx_count INTEGER;
    v_expected_native_after NUMERIC(20,4);
    v_expected_carrying_after NUMERIC(20,4);
BEGIN
    SELECT j.church_id,j.journal_date,j.functional_currency,j.reversal_of_journal_id,
           j.fx_valuation_run_id,s.native_multicurrency_journals_enabled
      INTO v_church_id,v_journal_date,v_functional_currency,v_reversal_of,
           v_fx_valuation_run_id,v_multicurrency_enabled
      FROM public.accounting_journals j
      JOIN public.accounting_settings s ON s.church_id=j.church_id
     WHERE j.id=p_journal_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Journal or Accounting settings were not found.' USING ERRCODE='P0002'; END IF;

    -- Valuation journals are not ordinary foreign-currency receipts/disposals.
    -- Validate their exact approved run/item/rate/position linkage, then return
    -- to the normal posting function, which applies their zero-native carrying
    -- adjustments atomically to the position ledger.
    IF v_fx_valuation_run_id IS NOT NULL THEN
        SELECT r.* INTO v_fx_run
          FROM public.accounting_fx_valuation_runs r
         WHERE r.church_id=v_church_id AND r.id=v_fx_valuation_run_id
           AND r.status='journal_created'
           AND r.generated_journal_id=p_journal_id
           AND r.valuation_date=v_journal_date;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'FX valuation journal is not linked to a journal-created approved valuation run.' USING ERRCODE='23514';
        END IF;
        PERFORM public.accounting_validate_fx_valuation_snapshot(v_fx_valuation_run_id);

        SELECT (count(*) FILTER (WHERE i.adjustment_amount<>0))*2
          INTO v_fx_expected_line_count
          FROM public.accounting_fx_valuation_items i
         WHERE i.church_id=v_church_id AND i.valuation_run_id=v_fx_valuation_run_id;
        SELECT count(*)::INTEGER INTO v_fx_actual_line_count
          FROM public.accounting_journal_lines l
         WHERE l.church_id=v_church_id AND l.journal_id=p_journal_id;
        IF v_fx_expected_line_count=0 OR v_fx_actual_line_count<>v_fx_expected_line_count THEN
            RAISE EXCEPTION 'FX valuation journal line count does not equal the approved non-zero valuation items.' USING ERRCODE='23514';
        END IF;

        IF EXISTS (
            SELECT 1 FROM public.accounting_journal_lines l
             WHERE l.church_id=v_church_id AND l.journal_id=p_journal_id
               AND l.fx_valuation_item_id IS NULL AND l.generated_fx_from_line_id IS NULL
        ) THEN
            RAISE EXCEPTION 'FX valuation journal contains an unlinked manual line.' USING ERRCODE='23514';
        END IF;

        FOR v_fx_item IN
            SELECT i.*
              FROM public.accounting_fx_valuation_items i
             WHERE i.church_id=v_church_id AND i.valuation_run_id=v_fx_valuation_run_id
               AND i.adjustment_amount<>0
             ORDER BY i.position_id
        LOOP
            SELECT l.id INTO v_fx_asset_line_id
              FROM public.accounting_journal_lines l
             WHERE l.church_id=v_church_id AND l.journal_id=p_journal_id
               AND l.fx_valuation_item_id=v_fx_item.id
               AND l.account_id=v_fx_item.ledger_account_id
               AND l.fund_id=v_fx_item.fund_id
               AND l.account_currency=v_fx_item.currency_code
               AND l.account_movement_basis='fx_revaluation'
               AND l.account_rate_basis='closing'
               AND l.account_debit_amount=0 AND l.account_credit_amount=0
               AND l.account_position_id=v_fx_item.position_id
               AND l.account_position_version_snapshot=v_fx_item.position_version_snapshot
               AND l.account_position_native_balance_snapshot=v_fx_item.native_balance
               AND l.account_position_functional_carrying_snapshot=v_fx_item.functional_carrying_amount
               AND l.account_exchange_rate_id=v_fx_item.closing_rate_id
               AND l.account_rate_to_functional=v_fx_item.closing_rate_snapshot
               AND l.account_rate_effective_date=v_fx_item.closing_rate_effective_date
               AND l.debit_amount=GREATEST(v_fx_item.adjustment_amount,0)
               AND l.credit_amount=GREATEST(-v_fx_item.adjustment_amount,0);
            IF NOT FOUND OR v_fx_item.generated_journal_line_id IS DISTINCT FROM v_fx_asset_line_id THEN
                RAISE EXCEPTION 'FX valuation asset line does not exactly match its immutable item snapshot.' USING ERRCODE='23514';
            END IF;

            IF v_fx_item.adjustment_amount>0 THEN
                IF NOT EXISTS (
                    SELECT 1 FROM public.accounting_journal_lines fx
                     WHERE fx.church_id=v_church_id AND fx.journal_id=p_journal_id
                       AND fx.generated_fx_from_line_id=v_fx_asset_line_id
                       AND fx.account_id=v_fx_item.unrealized_gain_account_id
                       AND fx.fund_id=v_fx_item.fund_id
                       AND fx.debit_amount=0 AND fx.credit_amount=v_fx_item.adjustment_amount
                       AND fx.account_currency=v_functional_currency
                ) THEN
                    RAISE EXCEPTION 'Unrealized FX gain line is missing or does not match its fund mapping.' USING ERRCODE='23514';
                END IF;
            ELSE
                IF NOT EXISTS (
                    SELECT 1 FROM public.accounting_journal_lines fx
                     WHERE fx.church_id=v_church_id AND fx.journal_id=p_journal_id
                       AND fx.generated_fx_from_line_id=v_fx_asset_line_id
                       AND fx.account_id=v_fx_item.unrealized_loss_account_id
                       AND fx.fund_id=v_fx_item.fund_id
                       AND fx.debit_amount=pg_catalog.abs(v_fx_item.adjustment_amount) AND fx.credit_amount=0
                       AND fx.account_currency=v_functional_currency
                ) THEN
                    RAISE EXCEPTION 'Unrealized FX loss line is missing or does not match its fund mapping.' USING ERRCODE='23514';
                END IF;
            END IF;
        END LOOP;
        RETURN;
    END IF;


    IF EXISTS(
        SELECT l.account_position_id FROM public.accounting_journal_lines l
         WHERE l.church_id=v_church_id AND l.journal_id=p_journal_id AND l.account_position_id IS NOT NULL
         GROUP BY l.account_position_id HAVING count(*)>1
    ) THEN
        RAISE EXCEPTION 'A journal contains multiple foreign movements for the same account/fund position; split them into separate journals.' USING ERRCODE='23514';
    END IF;

    -- Lock all affected positions in stable order and reject stale snapshots.
    FOR v_position IN
        SELECT DISTINCT l.account_position_id,l.account_position_version_snapshot,
               l.account_position_native_balance_snapshot,l.account_position_functional_carrying_snapshot
          FROM public.accounting_journal_lines l
         WHERE l.church_id=v_church_id AND l.journal_id=p_journal_id AND l.account_position_id IS NOT NULL
         ORDER BY l.account_position_id
    LOOP
        SELECT p.id,p.position_version,p.native_balance,p.functional_carrying_amount
          INTO v_live_position
          FROM public.accounting_fx_account_fund_positions p
         WHERE p.church_id=v_church_id AND p.id=v_position.account_position_id
         FOR UPDATE;
        IF NOT FOUND
           OR v_live_position.position_version IS DISTINCT FROM v_position.account_position_version_snapshot
           OR v_live_position.native_balance IS DISTINCT FROM v_position.account_position_native_balance_snapshot
           OR v_live_position.functional_carrying_amount IS DISTINCT FROM v_position.account_position_functional_carrying_snapshot THEN
            RAISE EXCEPTION 'Foreign account/fund carrying position changed after this journal was prepared. Return/rebuild the draft and obtain fresh approval.' USING ERRCODE='40001';
        END IF;
    END LOOP;

    IF EXISTS(
        SELECT 1
          FROM public.accounting_journal_lines current_line
          JOIN public.accounting_journal_lines prior_line
            ON prior_line.church_id=current_line.church_id
           AND prior_line.account_position_id=current_line.account_position_id
          JOIN public.accounting_journals prior_journal
            ON prior_journal.church_id=prior_line.church_id AND prior_journal.id=prior_line.journal_id
         WHERE current_line.church_id=v_church_id AND current_line.journal_id=p_journal_id
           AND current_line.account_position_id IS NOT NULL
           AND prior_line.journal_id<>p_journal_id
           AND prior_journal.status IN ('posted','reversed')
           AND prior_journal.journal_date>v_journal_date
    ) THEN
        RAISE EXCEPTION 'Foreign movement date is earlier than an already-posted movement on the same account/fund position.' USING ERRCODE='23514';
    END IF;

    -- Reversals must be exact line-for-line inverses of the posted original;
    -- no current spot or moving-average rate is applied to a reversal.
    IF v_reversal_of IS NOT NULL THEN
        IF (SELECT count(*) FROM public.accounting_journal_lines l WHERE l.church_id=v_church_id AND l.journal_id=p_journal_id)
           <> (SELECT count(*) FROM public.accounting_journal_lines o WHERE o.church_id=v_church_id AND o.journal_id=v_reversal_of) THEN
            RAISE EXCEPTION 'Reversal line count does not match the posted original journal.' USING ERRCODE='23514';
        END IF;
        IF EXISTS(
            SELECT 1
              FROM public.accounting_journal_lines l
              LEFT JOIN public.accounting_journal_lines o
                ON o.church_id=l.church_id AND o.id=l.reversal_of_line_id
             WHERE l.church_id=v_church_id AND l.journal_id=p_journal_id
               AND (o.id IS NULL OR o.journal_id<>v_reversal_of
                 OR l.account_id IS DISTINCT FROM o.account_id
                 OR l.fund_id IS DISTINCT FROM o.fund_id
                 OR l.department_id IS DISTINCT FROM o.department_id
                 OR l.debit_amount IS DISTINCT FROM o.credit_amount
                 OR l.credit_amount IS DISTINCT FROM o.debit_amount
                 OR l.account_currency IS DISTINCT FROM o.account_currency
                 OR l.account_position_id IS DISTINCT FROM o.account_position_id
                 OR l.transaction_reference IS DISTINCT FROM o.transaction_reference
                 OR l.account_debit_amount IS DISTINCT FROM o.account_credit_amount
                 OR l.account_credit_amount IS DISTINCT FROM o.account_debit_amount
                 OR l.account_rate_to_functional IS DISTINCT FROM o.account_rate_to_functional
                 OR l.account_exchange_rate_id IS DISTINCT FROM o.account_exchange_rate_id
                 OR l.account_rate_effective_date IS DISTINCT FROM o.account_rate_effective_date
                 OR l.transaction_currency IS DISTINCT FROM o.transaction_currency
                 OR l.transaction_debit_amount IS DISTINCT FROM o.transaction_credit_amount
                 OR l.transaction_credit_amount IS DISTINCT FROM o.transaction_debit_amount
                 OR l.transaction_rate_to_functional IS DISTINCT FROM o.transaction_rate_to_functional
                 OR l.transaction_exchange_rate_id IS DISTINCT FROM o.transaction_exchange_rate_id
                 OR l.transaction_rate_effective_date IS DISTINCT FROM o.transaction_rate_effective_date
                 OR (
                    o.account_movement_basis='fx_revaluation'
                    AND (l.account_movement_basis<>'fx_revaluation' OR l.account_rate_basis<>'closing')
                 )
                 OR (
                    o.account_movement_basis<>'fx_revaluation'
                    AND (l.account_movement_basis<>'reversal_snapshot' OR l.account_rate_basis<>'reversal_snapshot')
                 ))
        ) THEN
            RAISE EXCEPTION 'Reversal lines do not exactly preserve the native, functional and exchange-rate snapshots of the original journal.' USING ERRCODE='23514';
        END IF;
        IF EXISTS(
            SELECT 1
              FROM public.accounting_journal_lines rev_fx
              JOIN public.accounting_journal_lines orig_fx
                ON orig_fx.church_id=rev_fx.church_id AND orig_fx.id=rev_fx.reversal_of_line_id
             WHERE rev_fx.church_id=v_church_id AND rev_fx.journal_id=p_journal_id
               AND orig_fx.generated_fx_from_line_id IS NOT NULL
               AND NOT EXISTS(
                   SELECT 1 FROM public.accounting_journal_lines rev_native
                    WHERE rev_native.church_id=v_church_id AND rev_native.journal_id=p_journal_id
                      AND rev_native.reversal_of_line_id=orig_fx.generated_fx_from_line_id
                      AND rev_fx.generated_fx_from_line_id=rev_native.id
               )
        ) THEN
            RAISE EXCEPTION 'Reversal realized-FX lines are not linked to their reversed foreign movement lines.' USING ERRCODE='23514';
        END IF;
    ELSE
        IF EXISTS(
            SELECT 1 FROM public.accounting_journal_lines l
             WHERE l.church_id=v_church_id AND l.journal_id=p_journal_id
               AND l.account_currency<>v_functional_currency
               AND v_multicurrency_enabled IS NOT TRUE
        ) THEN
            RAISE EXCEPTION 'Foreign-currency journal posting is disabled for this church until the frontend and deployment gate are approved.' USING ERRCODE='55000';
        END IF;

        FOR v_line IN
            SELECT l.* FROM public.accounting_journal_lines l
             WHERE l.church_id=v_church_id AND l.journal_id=p_journal_id
               AND l.account_currency<>v_functional_currency
             ORDER BY l.account_id,l.fund_id,l.line_number
        LOOP
            IF v_line.account_movement_basis NOT IN ('foreign_inflow_spot','foreign_outflow_moving_average') THEN
                RAISE EXCEPTION 'Unsupported foreign movement basis; FX valuation lines are reserved for Tranche 5.' USING ERRCODE='55000';
            END IF;
            v_scale:=public.accounting_currency_minor_unit(v_functional_currency);
            SELECT r.rate_id,r.rate_value,r.effective_date
              INTO v_rate
              FROM public.accounting_select_approved_exchange_rate(
                  v_church_id,v_line.account_currency,v_functional_currency,v_journal_date,'spot'
              ) r;
            IF NOT FOUND OR v_rate.rate_id IS DISTINCT FROM v_line.transaction_exchange_rate_id
               OR v_rate.rate_value IS DISTINCT FROM v_line.transaction_rate_to_functional
               OR v_rate.effective_date IS DISTINCT FROM v_line.transaction_rate_effective_date
               OR v_rate.effective_date>v_journal_date THEN
                RAISE EXCEPTION 'The stored transaction spot rate is no longer the latest approved effective rate. Rebuild and resubmit the journal.' USING ERRCODE='40001';
            END IF;

            IF v_line.account_movement_basis='foreign_inflow_spot' THEN
                v_native_amount:=v_line.account_debit_amount;
                IF v_native_amount<=0 OR v_line.account_credit_amount<>0
                   OR v_line.account_rate_basis<>'spot'
                   OR v_line.account_exchange_rate_id IS DISTINCT FROM v_line.transaction_exchange_rate_id
                   OR v_line.account_rate_to_functional IS DISTINCT FROM v_line.transaction_rate_to_functional
                   OR v_line.account_rate_effective_date IS DISTINCT FROM v_rate.effective_date
                   OR v_line.debit_amount IS DISTINCT FROM pg_catalog.round(v_native_amount*v_line.transaction_rate_to_functional,v_scale)
                   OR v_line.credit_amount<>0
                   OR v_line.transaction_debit_amount IS DISTINCT FROM v_native_amount
                   OR v_line.transaction_credit_amount<>0 THEN
                    RAISE EXCEPTION 'Foreign inflow functional/native/rate snapshots do not agree.' USING ERRCODE='23514';
                END IF;
                IF EXISTS(SELECT 1 FROM public.accounting_journal_lines fx WHERE fx.church_id=v_church_id
                    AND fx.journal_id=p_journal_id AND fx.generated_fx_from_line_id=v_line.id) THEN
                    RAISE EXCEPTION 'Foreign inflows cannot carry a realized FX disposal line.' USING ERRCODE='23514';
                END IF;
            ELSE
                v_native_amount:=v_line.account_credit_amount;
                IF v_native_amount<=0 OR v_line.account_debit_amount<>0
                   OR v_line.account_rate_basis<>'moving_average'
                   OR v_line.account_exchange_rate_id IS NOT NULL
                   OR v_line.account_rate_effective_date IS DISTINCT FROM v_journal_date
                   OR v_line.transaction_credit_amount IS DISTINCT FROM v_native_amount
                   OR v_line.transaction_debit_amount<>0 THEN
                    RAISE EXCEPTION 'Foreign outflow native and rate-basis snapshots do not agree.' USING ERRCODE='23514';
                END IF;
                IF v_line.account_position_native_balance_snapshot<=0
                   OR v_native_amount>v_line.account_position_native_balance_snapshot THEN
                    RAISE EXCEPTION 'Foreign outflow exceeds the prepared native carrying position.' USING ERRCODE='23514';
                END IF;
                IF v_native_amount=v_line.account_position_native_balance_snapshot THEN
                    v_expected_carrying:=v_line.account_position_functional_carrying_snapshot;
                ELSE
                    v_expected_carrying:=pg_catalog.round(
                        v_native_amount*pg_catalog.round(
                            v_line.account_position_functional_carrying_snapshot/v_line.account_position_native_balance_snapshot,12
                        ),v_scale
                    );
                END IF;
                v_spot_value:=pg_catalog.round(v_native_amount*v_line.transaction_rate_to_functional,v_scale);
                v_fx_difference:=v_spot_value-v_expected_carrying;
                IF v_line.credit_amount IS DISTINCT FROM v_expected_carrying OR v_line.debit_amount<>0
                   OR v_line.account_rate_to_functional IS DISTINCT FROM pg_catalog.round(
                        v_line.account_position_functional_carrying_snapshot/v_line.account_position_native_balance_snapshot,12
                      ) THEN
                    RAISE EXCEPTION 'Foreign outflow does not use the saved moving-average carrying value.' USING ERRCODE='23514';
                END IF;

                SELECT c.realized_gain_account_id,c.realized_loss_account_id
                  INTO v_gain_account,v_loss_account
                  FROM public.accounting_fx_account_config c
                 WHERE c.church_id=v_church_id AND c.fund_id=v_line.fund_id;
                IF v_fx_difference<>0 AND NOT FOUND THEN
                    RAISE EXCEPTION 'Fund-specific realized FX gain/loss mapping is missing.' USING ERRCODE='23514';
                END IF;
                SELECT count(*)::INTEGER INTO v_fx_count
                  FROM public.accounting_journal_lines fx
                 WHERE fx.church_id=v_church_id AND fx.journal_id=p_journal_id
                   AND fx.generated_fx_from_line_id=v_line.id;
                IF v_fx_difference>0 THEN
                    IF v_fx_count<>1 OR NOT EXISTS(
                        SELECT 1 FROM public.accounting_journal_lines fx
                         WHERE fx.church_id=v_church_id AND fx.journal_id=p_journal_id
                           AND fx.generated_fx_from_line_id=v_line.id AND fx.account_id=v_gain_account
                           AND fx.fund_id=v_line.fund_id AND fx.debit_amount=0 AND fx.credit_amount=v_fx_difference
                    ) THEN RAISE EXCEPTION 'Realized FX gain line does not match its fund mapping and calculated amount.' USING ERRCODE='23514'; END IF;
                ELSIF v_fx_difference<0 THEN
                    IF v_fx_count<>1 OR NOT EXISTS(
                        SELECT 1 FROM public.accounting_journal_lines fx
                         WHERE fx.church_id=v_church_id AND fx.journal_id=p_journal_id
                           AND fx.generated_fx_from_line_id=v_line.id AND fx.account_id=v_loss_account
                           AND fx.fund_id=v_line.fund_id AND fx.debit_amount=pg_catalog.abs(v_fx_difference) AND fx.credit_amount=0
                    ) THEN RAISE EXCEPTION 'Realized FX loss line does not match its fund mapping and calculated amount.' USING ERRCODE='23514'; END IF;
                ELSIF v_fx_count<>0 THEN
                    RAISE EXCEPTION 'A zero realized FX difference must not generate an FX line.' USING ERRCODE='23514';
                END IF;
            END IF;
        END LOOP;
        IF EXISTS(
            SELECT 1 FROM public.accounting_journal_lines fx
             WHERE fx.church_id=v_church_id AND fx.journal_id=p_journal_id
               AND fx.generated_fx_from_line_id IS NOT NULL
               AND NOT EXISTS(
                   SELECT 1 FROM public.accounting_journal_lines src
                    WHERE src.church_id=fx.church_id AND src.journal_id=fx.journal_id
                      AND src.id=fx.generated_fx_from_line_id AND src.account_currency<>v_functional_currency
               )
        ) THEN
            RAISE EXCEPTION 'A generated realized-FX line is detached from its foreign account movement.' USING ERRCODE='23514';
        END IF;
    END IF;

    -- Check the resulting position will remain finite/non-negative before the
    -- posting function mutates it. This is especially important for reversals.
    FOR v_position IN
        SELECT l.account_position_id,
               pg_catalog.max(l.account_position_version_snapshot) AS snapshot_version,
               pg_catalog.sum(l.account_debit_amount-l.account_credit_amount) AS native_delta,
               pg_catalog.sum(l.debit_amount-l.credit_amount) AS carrying_delta
          FROM public.accounting_journal_lines l
         WHERE l.church_id=v_church_id AND l.journal_id=p_journal_id
           AND l.account_position_id IS NOT NULL
         GROUP BY l.account_position_id ORDER BY l.account_position_id
    LOOP
        SELECT p.native_balance,p.functional_carrying_amount INTO v_expected_native_after,v_expected_carrying_after
          FROM public.accounting_fx_account_fund_positions p
         WHERE p.church_id=v_church_id AND p.id=v_position.account_position_id
         FOR UPDATE;
        IF NOT FOUND THEN RAISE EXCEPTION 'FX position disappeared before posting.' USING ERRCODE='40001'; END IF;
        v_expected_native_after:=v_expected_native_after+v_position.native_delta;
        v_expected_carrying_after:=v_expected_carrying_after+v_position.carrying_delta;
        IF v_expected_native_after<0 OR v_expected_carrying_after<0 THEN
            RAISE EXCEPTION 'Posting/reversal would create a negative foreign monetary position.' USING ERRCODE='23514';
        END IF;
        IF v_expected_native_after=0 AND pg_catalog.abs(v_expected_carrying_after)>0.0001 THEN
            RAISE EXCEPTION 'The foreign position would reach zero native units with a non-zero carrying balance; review the outflow/reversal before posting.' USING ERRCODE='23514';
        END IF;
    END LOOP;
END;
$function$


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
        CASE WHEN o.account_movement_basis='fx_revaluation' THEN 'fx_revaluation' ELSE 'reversal_snapshot' END,
        CASE WHEN o.account_movement_basis='fx_revaluation' THEN o.account_rate_basis ELSE 'reversal_snapshot' END,
        o.account_rate_to_functional,o.account_exchange_rate_id,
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


ALTER FUNCTION public.accounting_assert_journal_native_snapshots(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_assert_journal_native_snapshots(uuid) FROM PUBLIC, anon, authenticated, service_role;

ALTER FUNCTION public.accounting_reverse_journal(uuid,date,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_reverse_journal(uuid,date,text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_reverse_journal(uuid,date,text) TO authenticated;

COMMIT;
