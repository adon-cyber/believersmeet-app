-- STAGING LIVE NATIVE JOURNAL SNAPSHOT VALIDATOR
-- Reference only; not an executable migration. Captured 2026-12-14.
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
-- Revalidates foreign native/functional/rate/position snapshots and exact
-- reversals and valuation journal items before journal approval/posting.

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
                 OR l.account_movement_basis<>'reversal_snapshot'
                 OR l.account_rate_basis<>'reversal_snapshot')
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
;

ALTER FUNCTION public.accounting_assert_journal_native_snapshots(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_assert_journal_native_snapshots(uuid) FROM PUBLIC, anon, authenticated, service_role;
