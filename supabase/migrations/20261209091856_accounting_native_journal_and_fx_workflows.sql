-- BelieversMeet Accounting: native journal and period-end FX workflows.
-- Replaces the tracked functional-currency-only journal lifecycle functions
-- with the Staging-verified native-currency-aware implementations, installs
-- period-end FX valuation workflows, corrects new-church account bootstrap,
-- and reconciles the Financial role permission catalogue to the Staging
-- role_code/permission_key set.
--
-- Install after 20261209091855 so event-ticket readiness has the currency and
-- approved-rate foundation. This migration never activates a church gate or
-- creates live accounting records.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '180s';
SET LOCAL search_path = pg_catalog, public;

DO $preflight$
BEGIN
    IF pg_catalog.to_regprocedure('public.accounting_assert_journal_native_snapshots(uuid)') IS NOT NULL
       OR pg_catalog.to_regprocedure('public.accounting_replace_journal_lines(uuid,uuid,jsonb)') IS NULL
       OR pg_catalog.to_regprocedure('public.accounting_validate_fx_valuation_snapshot(uuid)') IS NOT NULL
       OR pg_catalog.to_regclass('public.accounting_fx_valuation_runs') IS NULL
       OR pg_catalog.to_regclass('public.accounting_fx_valuation_items') IS NULL THEN
        RAISE EXCEPTION 'Native workflow preflight failed: required foundation is missing or one or more native workflow functions already exist.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.church_financial_roles r
        JOIN public.church_financial_role_permissions p ON p.role_id=r.id
        WHERE r.role_code='finance_administrator'
          AND p.permission_key='accounting.settings.manage'
    ) OR NOT EXISTS (
        SELECT 1 FROM public.church_financial_roles r
        JOIN public.church_financial_role_permissions p ON p.role_id=r.id
        WHERE r.role_code='financial_approver'
          AND p.permission_key='accounting.journals.approve'
    ) THEN
        RAISE EXCEPTION 'Native workflow preflight failed: base finance roles/permissions are missing.';
    END IF;
END;
$preflight$;

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/04e-journal-native-snapshot-validator-reference.sql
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

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/04f-native-journal-line-builder-reference.sql
CREATE OR REPLACE FUNCTION public.accounting_replace_journal_lines(p_church_id uuid, p_journal_id uuid, p_lines jsonb)
 RETURNS TABLE(total_debits numeric, total_credits numeric, line_count integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_line JSONB;
    v_account_id UUID;
    v_fund_id UUID;
    v_department_id UUID;
    v_account_currency TEXT;
    v_account_type TEXT;
    v_normal_balance TEXT;
    v_account_active BOOLEAN;
    v_direct_posting BOOLEAN;
    v_is_monetary BOOLEAN;
    v_monetary_kind TEXT;
    v_fund_active BOOLEAN;
    v_department_active BOOLEAN;
    v_functional_currency TEXT;
    v_journal_date DATE;
    v_multicurrency_enabled BOOLEAN;
    v_account_minor SMALLINT;
    v_functional_minor SMALLINT;
    v_debit NUMERIC;
    v_credit NUMERIC;
    v_native_debit NUMERIC;
    v_native_credit NUMERIC;
    v_spot_rate NUMERIC(28,12);
    v_rate_id UUID;
    v_rate_effective_date DATE;
    v_rate_source TEXT;
    v_spot_functional NUMERIC(20,4);
    v_carrying_functional NUMERIC(20,4);
    v_wac_rate NUMERIC(28,12);
    v_fx_difference NUMERIC(20,4);
    v_position_id UUID;
    v_position_version BIGINT;
    v_position_native NUMERIC(20,4);
    v_position_carrying NUMERIC(20,4);
    v_realized_gain_account UUID;
    v_realized_loss_account UUID;
    v_line_id UUID;
    v_description TEXT;
    v_transaction_reference TEXT;
    v_seen_positions TEXT[] := ARRAY[]::TEXT[];
    v_position_key TEXT;
    v_position RECORD;
    v_total_debits NUMERIC(20,4) := 0;
    v_total_credits NUMERIC(20,4) := 0;
    v_count INTEGER := 0;
BEGIN
    IF p_church_id IS NULL OR p_journal_id IS NULL
       OR pg_catalog.jsonb_typeof(p_lines) IS DISTINCT FROM 'array'
       OR pg_catalog.jsonb_array_length(p_lines) NOT BETWEEN 2 AND 500 THEN
        RAISE EXCEPTION 'A journal must contain between 2 and 500 input lines.' USING ERRCODE='22023';
    END IF;

    SELECT j.functional_currency,j.journal_date,s.native_multicurrency_journals_enabled
      INTO v_functional_currency,v_journal_date,v_multicurrency_enabled
      FROM public.accounting_journals j
      JOIN public.accounting_settings s ON s.church_id=j.church_id
     WHERE j.church_id=p_church_id AND j.id=p_journal_id AND j.status='draft'
     FOR UPDATE OF j,s;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Draft journal or initialized church settings were not found.' USING ERRCODE='P0002';
    END IF;

    v_functional_minor:=public.accounting_currency_minor_unit(v_functional_currency);
    IF v_functional_minor IS NULL THEN
        RAISE EXCEPTION 'Functional-currency precision metadata is missing.' USING ERRCODE='23514';
    END IF;

    -- First pass: validate ownership, active dimensions and the input denomination.
    -- Server-owned snapshots/rates/functional amounts are never accepted from JSON.
    FOR v_line IN SELECT value FROM pg_catalog.jsonb_array_elements(p_lines) LOOP
        v_account_id:=NULLIF(pg_catalog.btrim(v_line->>'account_id'),'')::UUID;
        v_fund_id:=NULLIF(pg_catalog.btrim(v_line->>'fund_id'),'')::UUID;
        v_department_id:=NULLIF(pg_catalog.btrim(v_line->>'department_id'),'')::UUID;
        v_description:=NULLIF(pg_catalog.btrim(COALESCE(v_line->>'description','')),'');
        IF v_account_id IS NULL OR v_fund_id IS NULL THEN
            RAISE EXCEPTION 'Each journal line requires an account and fund.' USING ERRCODE='22023';
        END IF;
        IF v_description IS NOT NULL AND pg_catalog.length(v_description)>500 THEN
            RAISE EXCEPTION 'Journal line description cannot exceed 500 characters.' USING ERRCODE='22023';
        END IF;

        SELECT a.currency_code,a.account_type,a.normal_balance,a.is_active,a.allow_direct_posting,
               a.is_monetary_account,a.monetary_account_kind
          INTO v_account_currency,v_account_type,v_normal_balance,v_account_active,v_direct_posting,
               v_is_monetary,v_monetary_kind
          FROM public.accounting_accounts a
         WHERE a.church_id=p_church_id AND a.id=v_account_id
         FOR SHARE;
        IF NOT FOUND OR v_account_active IS NOT TRUE OR v_direct_posting IS NOT TRUE THEN
            RAISE EXCEPTION 'Every journal line must use an active, direct-posting account belonging to this church.' USING ERRCODE='23514';
        END IF;
        SELECT f.is_active INTO v_fund_active FROM public.accounting_funds f
         WHERE f.church_id=p_church_id AND f.id=v_fund_id FOR SHARE;
        IF NOT FOUND OR v_fund_active IS NOT TRUE THEN
            RAISE EXCEPTION 'Every journal line must use an active fund belonging to this church.' USING ERRCODE='23514';
        END IF;
        IF v_department_id IS NOT NULL THEN
            SELECT d.is_active INTO v_department_active FROM public.accounting_departments d
             WHERE d.church_id=p_church_id AND d.id=v_department_id FOR SHARE;
            IF NOT FOUND OR v_department_active IS NOT TRUE THEN
                RAISE EXCEPTION 'Journal department must be active and belong to this church.' USING ERRCODE='23514';
            END IF;
        END IF;

        IF v_account_currency=v_functional_currency THEN
            v_debit:=COALESCE(NULLIF(pg_catalog.btrim(v_line->>'debit_amount'),'')::NUMERIC,0);
            v_credit:=COALESCE(NULLIF(pg_catalog.btrim(v_line->>'credit_amount'),'')::NUMERIC,0);
            IF v_debit<0 OR v_credit<0
               OR v_debit::TEXT IN ('NaN','Infinity','-Infinity')
               OR v_credit::TEXT IN ('NaN','Infinity','-Infinity')
               OR ((v_debit>0)=(v_credit>0)) THEN
                RAISE EXCEPTION 'Functional-currency line requires exactly one positive finite debit or credit.' USING ERRCODE='22023';
            END IF;
            v_account_minor:=public.accounting_currency_minor_unit(v_account_currency);
            IF v_account_minor IS NULL OR pg_catalog.round(v_debit,v_functional_minor)<>v_debit
               OR pg_catalog.round(v_credit,v_functional_minor)<>v_credit THEN
                RAISE EXCEPTION 'Functional journal amounts exceed the currency catalogue precision.' USING ERRCODE='22023';
            END IF;
            IF v_line ?| ARRAY['account_debit_amount','account_credit_amount','transaction_currency',
                  'transaction_debit_amount','transaction_credit_amount','transaction_rate_to_functional',
                  'transaction_exchange_rate_id','transaction_rate_effective_date'] THEN
                RAISE EXCEPTION 'Functional-account line payloads must not provide server-owned native or transaction snapshots.' USING ERRCODE='22023';
            END IF;
        ELSE
            IF v_multicurrency_enabled IS NOT TRUE THEN
                RAISE EXCEPTION 'Foreign-currency journal posting remains disabled until the accounting UI and release controls are approved.' USING ERRCODE='55000';
            END IF;
            IF v_is_monetary IS NOT TRUE OR v_monetary_kind NOT IN ('cash','bank','mobile_money')
               OR v_account_type<>'asset' OR v_normal_balance<>'debit' THEN
                RAISE EXCEPTION 'Phase 1 foreign denomination is limited to explicitly classified cash, bank and mobile-money monetary assets.' USING ERRCODE='23514';
            END IF;
            v_debit:=COALESCE(NULLIF(pg_catalog.btrim(v_line->>'debit_amount'),'')::NUMERIC,0);
            v_credit:=COALESCE(NULLIF(pg_catalog.btrim(v_line->>'credit_amount'),'')::NUMERIC,0);
            IF v_debit<>0 OR v_credit<>0 THEN
                RAISE EXCEPTION 'Foreign-account functional amounts are server-calculated; send account_debit_amount/account_credit_amount only.' USING ERRCODE='22023';
            END IF;
            v_native_debit:=COALESCE(NULLIF(pg_catalog.btrim(v_line->>'account_debit_amount'),'')::NUMERIC,0);
            v_native_credit:=COALESCE(NULLIF(pg_catalog.btrim(v_line->>'account_credit_amount'),'')::NUMERIC,0);
            IF v_native_debit<0 OR v_native_credit<0
               OR v_native_debit::TEXT IN ('NaN','Infinity','-Infinity')
               OR v_native_credit::TEXT IN ('NaN','Infinity','-Infinity')
               OR ((v_native_debit>0)=(v_native_credit>0)) THEN
                RAISE EXCEPTION 'Foreign-account line requires exactly one positive finite native debit or credit.' USING ERRCODE='22023';
            END IF;
            v_account_minor:=public.accounting_currency_minor_unit(v_account_currency);
            IF v_account_minor IS NULL OR pg_catalog.round(v_native_debit,v_account_minor)<>v_native_debit
               OR pg_catalog.round(v_native_credit,v_account_minor)<>v_native_credit THEN
                RAISE EXCEPTION 'Native journal amounts exceed the currency catalogue precision for %.',v_account_currency USING ERRCODE='22023';
            END IF;
            IF v_account_currency NOT IN (
                SELECT cc.currency_code FROM public.accounting_church_currencies cc
                 WHERE cc.church_id=p_church_id AND cc.is_enabled IS TRUE
            ) THEN
                RAISE EXCEPTION 'Foreign account currency is not enabled for this church.' USING ERRCODE='23514';
            END IF;
            v_position_key:=v_account_id::TEXT||'|'||v_fund_id::TEXT;
            IF v_position_key=ANY(v_seen_positions) THEN
                RAISE EXCEPTION 'A journal may contain only one foreign movement per account/fund position. Split sequential movements into separate journals.' USING ERRCODE='23514';
            END IF;
            v_seen_positions:=array_append(v_seen_positions,v_position_key);
        END IF;
    END LOOP;

    -- Create zero-balance position rows if needed, then lock all affected positions
    -- in deterministic account/fund order before calculating any carrying values.
    INSERT INTO public.accounting_fx_account_fund_positions(
        church_id,ledger_account_id,fund_id,currency_code,native_balance,functional_carrying_amount,position_version
    )
    SELECT p_church_id,a.id,x.fund_id,a.currency_code,0,0,0
      FROM (
          SELECT DISTINCT (e.value->>'account_id')::UUID AS account_id,
                          (e.value->>'fund_id')::UUID AS fund_id
            FROM pg_catalog.jsonb_array_elements(p_lines) e(value)
      ) x
      JOIN public.accounting_accounts a
        ON a.church_id=p_church_id AND a.id=x.account_id
     WHERE a.currency_code<>v_functional_currency
     ORDER BY a.id,x.fund_id
    ON CONFLICT(church_id,ledger_account_id,fund_id,currency_code) DO NOTHING;

    FOR v_position IN
        SELECT p.id
          FROM public.accounting_fx_account_fund_positions p
          JOIN (
              SELECT DISTINCT (e.value->>'account_id')::UUID AS account_id,
                              (e.value->>'fund_id')::UUID AS fund_id
                FROM pg_catalog.jsonb_array_elements(p_lines) e(value)
          ) x ON x.account_id=p.ledger_account_id AND x.fund_id=p.fund_id
         WHERE p.church_id=p_church_id
         ORDER BY p.id
    LOOP
        PERFORM 1 FROM public.accounting_fx_account_fund_positions p
         WHERE p.church_id=p_church_id AND p.id=v_position.id FOR UPDATE;
    END LOOP;

    DELETE FROM public.accounting_journal_lines l
     WHERE l.church_id=p_church_id AND l.journal_id=p_journal_id;

    PERFORM pg_catalog.set_config('app.accounting_allow_native_journal_write','on',TRUE);

    FOR v_line IN SELECT value FROM pg_catalog.jsonb_array_elements(p_lines) LOOP
        v_account_id:=NULLIF(pg_catalog.btrim(v_line->>'account_id'),'')::UUID;
        v_fund_id:=NULLIF(pg_catalog.btrim(v_line->>'fund_id'),'')::UUID;
        v_department_id:=NULLIF(pg_catalog.btrim(v_line->>'department_id'),'')::UUID;
        v_description:=NULLIF(pg_catalog.btrim(COALESCE(v_line->>'description','')),'');
        v_transaction_reference:=NULLIF(pg_catalog.btrim(COALESCE(v_line->>'transaction_reference','')),'');
        SELECT a.currency_code INTO v_account_currency FROM public.accounting_accounts a
         WHERE a.church_id=p_church_id AND a.id=v_account_id;

        IF v_account_currency=v_functional_currency THEN
            v_debit:=COALESCE(NULLIF(pg_catalog.btrim(v_line->>'debit_amount'),'')::NUMERIC,0);
            v_credit:=COALESCE(NULLIF(pg_catalog.btrim(v_line->>'credit_amount'),'')::NUMERIC,0);
            v_count:=v_count+1;
            INSERT INTO public.accounting_journal_lines(
                church_id,journal_id,line_number,account_id,fund_id,department_id,line_description,debit_amount,credit_amount
            ) VALUES(p_church_id,p_journal_id,v_count,v_account_id,v_fund_id,v_department_id,v_description,v_debit,v_credit);
            v_total_debits:=v_total_debits+v_debit;
            v_total_credits:=v_total_credits+v_credit;
        ELSE
            v_native_debit:=COALESCE(NULLIF(pg_catalog.btrim(v_line->>'account_debit_amount'),'')::NUMERIC,0);
            v_native_credit:=COALESCE(NULLIF(pg_catalog.btrim(v_line->>'account_credit_amount'),'')::NUMERIC,0);
            SELECT p.id,p.position_version,p.native_balance,p.functional_carrying_amount
              INTO v_position_id,v_position_version,v_position_native,v_position_carrying
              FROM public.accounting_fx_account_fund_positions p
             WHERE p.church_id=p_church_id AND p.ledger_account_id=v_account_id
               AND p.fund_id=v_fund_id AND p.currency_code=v_account_currency
             FOR UPDATE;
            IF NOT FOUND THEN RAISE EXCEPTION 'Foreign monetary account position was not initialized.' USING ERRCODE='23503'; END IF;

            IF EXISTS(
                SELECT 1
                  FROM public.accounting_journal_lines prior_line
                  JOIN public.accounting_journals prior_journal
                    ON prior_journal.church_id=prior_line.church_id AND prior_journal.id=prior_line.journal_id
                 WHERE prior_line.church_id=p_church_id
                   AND prior_line.account_position_id=v_position_id
                   AND prior_line.journal_id<>p_journal_id
                   AND prior_journal.status IN ('posted','reversed')
                   AND prior_journal.journal_date>v_journal_date
            ) THEN
                RAISE EXCEPTION 'Foreign monetary movements cannot be backdated ahead of a later posted movement for the same account/fund position.' USING ERRCODE='23514';
            END IF;

            SELECT r.rate_id,r.rate_value,r.effective_date,r.rate_source
              INTO v_rate_id,v_spot_rate,v_rate_effective_date,v_rate_source
              FROM public.accounting_select_approved_exchange_rate(
                p_church_id,v_account_currency,v_functional_currency,v_journal_date,'spot'
              ) r;
            IF NOT FOUND OR v_rate_id IS NULL OR v_spot_rate<=0 THEN
                RAISE EXCEPTION 'No approved effective spot rate exists for % to % on %.',
                    v_account_currency,v_functional_currency,v_journal_date USING ERRCODE='23514';
            END IF;

            IF v_native_debit>0 THEN
                v_debit:=pg_catalog.round(v_native_debit*v_spot_rate,v_functional_minor);
                v_credit:=0;
                v_carrying_functional:=v_debit;
                v_wac_rate:=v_spot_rate;
                v_fx_difference:=0;
                v_count:=v_count+1;
                INSERT INTO public.accounting_journal_lines(
                    church_id,journal_id,line_number,account_id,fund_id,department_id,line_description,
                    debit_amount,credit_amount,account_currency,account_debit_amount,account_credit_amount,
                    account_movement_basis,account_rate_basis,account_rate_to_functional,account_exchange_rate_id,
                    account_rate_effective_date,transaction_currency,transaction_debit_amount,transaction_credit_amount,
                    transaction_rate_to_functional,transaction_exchange_rate_id,transaction_rate_effective_date,
                    transaction_reference,account_position_id,account_position_version_snapshot,
                    account_position_native_balance_snapshot,account_position_functional_carrying_snapshot
                ) VALUES(
                    p_church_id,p_journal_id,v_count,v_account_id,v_fund_id,v_department_id,v_description,
                    v_debit,v_credit,v_account_currency,v_native_debit,0,
                    'foreign_inflow_spot','spot',v_spot_rate,v_rate_id,v_rate_effective_date,
                    v_account_currency,v_native_debit,0,v_spot_rate,v_rate_id,v_rate_effective_date,
                    v_transaction_reference,v_position_id,v_position_version,v_position_native,v_position_carrying
                ) RETURNING id INTO v_line_id;
                v_total_debits:=v_total_debits+v_debit;
            ELSE
                IF v_position_native<=0 OR v_position_carrying<=0 OR v_native_credit>v_position_native THEN
                    RAISE EXCEPTION 'Foreign monetary outflow exceeds the available account/fund native balance.' USING ERRCODE='23514';
                END IF;
                v_wac_rate:=pg_catalog.round(v_position_carrying/v_position_native,12);
                IF v_native_credit=v_position_native THEN
                    v_carrying_functional:=v_position_carrying;
                ELSE
                    v_carrying_functional:=pg_catalog.round(v_native_credit*v_wac_rate,v_functional_minor);
                END IF;
                v_spot_functional:=pg_catalog.round(v_native_credit*v_spot_rate,v_functional_minor);
                v_fx_difference:=v_spot_functional-v_carrying_functional;
                v_debit:=0;
                v_credit:=v_carrying_functional;
                v_count:=v_count+1;
                INSERT INTO public.accounting_journal_lines(
                    church_id,journal_id,line_number,account_id,fund_id,department_id,line_description,
                    debit_amount,credit_amount,account_currency,account_debit_amount,account_credit_amount,
                    account_movement_basis,account_rate_basis,account_rate_to_functional,account_exchange_rate_id,
                    account_rate_effective_date,transaction_currency,transaction_debit_amount,transaction_credit_amount,
                    transaction_rate_to_functional,transaction_exchange_rate_id,transaction_rate_effective_date,
                    transaction_reference,account_position_id,account_position_version_snapshot,
                    account_position_native_balance_snapshot,account_position_functional_carrying_snapshot
                ) VALUES(
                    p_church_id,p_journal_id,v_count,v_account_id,v_fund_id,v_department_id,v_description,
                    v_debit,v_credit,v_account_currency,0,v_native_credit,
                    'foreign_outflow_moving_average','moving_average',v_wac_rate,NULL,v_journal_date,
                    v_account_currency,0,v_native_credit,v_spot_rate,v_rate_id,v_rate_effective_date,
                    v_transaction_reference,v_position_id,v_position_version,v_position_native,v_position_carrying
                ) RETURNING id INTO v_line_id;
                v_total_credits:=v_total_credits+v_credit;

                IF v_fx_difference>0 THEN
                    SELECT c.realized_gain_account_id INTO v_realized_gain_account
                      FROM public.accounting_fx_account_config c
                     WHERE c.church_id=p_church_id AND c.fund_id=v_fund_id;
                    IF NOT FOUND THEN RAISE EXCEPTION 'Realized FX gain account mapping is missing for fund %.',v_fund_id USING ERRCODE='23514'; END IF;
                    v_count:=v_count+1;
                    INSERT INTO public.accounting_journal_lines(
                        church_id,journal_id,line_number,account_id,fund_id,department_id,line_description,
                        debit_amount,credit_amount,generated_fx_from_line_id
                    ) VALUES(
                        p_church_id,p_journal_id,v_count,v_realized_gain_account,v_fund_id,v_department_id,
                        'Realized foreign-exchange gain on account outflow',0,v_fx_difference,v_line_id
                    );
                    v_total_credits:=v_total_credits+v_fx_difference;
                ELSIF v_fx_difference<0 THEN
                    SELECT c.realized_loss_account_id INTO v_realized_loss_account
                      FROM public.accounting_fx_account_config c
                     WHERE c.church_id=p_church_id AND c.fund_id=v_fund_id;
                    IF NOT FOUND THEN RAISE EXCEPTION 'Realized FX loss account mapping is missing for fund %.',v_fund_id USING ERRCODE='23514'; END IF;
                    v_count:=v_count+1;
                    INSERT INTO public.accounting_journal_lines(
                        church_id,journal_id,line_number,account_id,fund_id,department_id,line_description,
                        debit_amount,credit_amount,generated_fx_from_line_id
                    ) VALUES(
                        p_church_id,p_journal_id,v_count,v_realized_loss_account,v_fund_id,v_department_id,
                        'Realized foreign-exchange loss on account outflow',pg_catalog.abs(v_fx_difference),0,v_line_id
                    );
                    v_total_debits:=v_total_debits+pg_catalog.abs(v_fx_difference);
                END IF;
            END IF;
        END IF;
    END LOOP;

    PERFORM pg_catalog.set_config('app.accounting_allow_native_journal_write','off',TRUE);

    IF v_count<2 OR v_total_debits<=0 OR v_total_debits<>v_total_credits THEN
        RAISE EXCEPTION 'Journal is not balanced after native conversion and generated FX lines: debits %, credits %.',
            v_total_debits,v_total_credits USING ERRCODE='23514';
    END IF;
    IF EXISTS(
        SELECT l.fund_id FROM public.accounting_journal_lines l
         WHERE l.church_id=p_church_id AND l.journal_id=p_journal_id
         GROUP BY l.fund_id
        HAVING pg_catalog.sum(l.debit_amount)<>pg_catalog.sum(l.credit_amount)
    ) THEN
        RAISE EXCEPTION 'Every fund must balance independently after realized FX lines are included.' USING ERRCODE='23514';
    END IF;

    UPDATE public.accounting_journals
       SET total_debits=v_total_debits,total_credits=v_total_credits
     WHERE church_id=p_church_id AND id=p_journal_id;
    RETURN QUERY SELECT v_total_debits,v_total_credits,v_count;
END;
$function$
;

ALTER FUNCTION public.accounting_replace_journal_lines(uuid, uuid, jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_replace_journal_lines(uuid, uuid, jsonb) FROM PUBLIC, anon, authenticated, service_role;

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/04g-journal-submit-approve-reference.sql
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

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/04h-journal-posting-reference.sql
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

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/04i-journal-reversal-reference.sql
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

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/04j-draft-journal-update-reference.sql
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

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/05c-fx-valuation-snapshot-validator-reference.sql
CREATE OR REPLACE FUNCTION public.accounting_validate_fx_valuation_snapshot(p_run_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
 v_run record; v_item record; v_position record; v_rate record;
 v_native numeric(20,4); v_carrying numeric(20,4); v_target numeric(20,4); v_adjustment numeric(20,4);
 v_scale smallint; v_item_count integer:=0;
BEGIN
 SELECT r.church_id,r.accounting_period_id,r.valuation_date,r.functional_currency,r.status,
        r.prepared_by,r.approved_by,r.generated_journal_id,p.status AS period_status,p.end_date AS period_end
   INTO v_run
   FROM public.accounting_fx_valuation_runs r
   JOIN public.accounting_periods p ON p.church_id=r.church_id AND p.id=r.accounting_period_id
  WHERE r.id=p_run_id FOR SHARE OF r,p;
 IF NOT FOUND OR v_run.status NOT IN ('calculated','submitted','approved','journal_created')
    OR v_run.period_status<>'open' OR v_run.period_end<>v_run.valuation_date THEN
   RAISE EXCEPTION 'FX valuation run must belong to an open period and remain in a calculable workflow state.' USING ERRCODE='55000';
 END IF;
 IF EXISTS (
    SELECT 1 FROM public.accounting_fx_account_fund_positions p
    JOIN public.accounting_accounts a ON a.church_id=p.church_id AND a.id=p.ledger_account_id
    WHERE p.church_id=v_run.church_id AND p.native_balance=0
      AND p.functional_carrying_amount<>0
      AND a.is_monetary_account IS TRUE AND a.monetary_account_kind IN ('cash','bank','mobile_money')
      AND a.currency_code<>v_run.functional_currency
 ) THEN
   RAISE EXCEPTION 'A foreign monetary position has zero native units but non-zero functional carrying value; investigate before valuation.' USING ERRCODE='23514';
 END IF;
 IF EXISTS (
    SELECT 1 FROM public.accounting_fx_account_fund_positions p
    JOIN public.accounting_accounts a ON a.church_id=p.church_id AND a.id=p.ledger_account_id
    WHERE p.church_id=v_run.church_id AND p.native_balance>0
      AND a.is_monetary_account IS TRUE AND a.monetary_account_kind IN ('cash','bank','mobile_money')
      AND a.currency_code<>v_run.functional_currency
      AND NOT EXISTS(SELECT 1 FROM public.accounting_fx_valuation_items i
                      WHERE i.church_id=v_run.church_id AND i.valuation_run_id=p_run_id AND i.position_id=p.id)
 ) THEN
   RAISE EXCEPTION 'A foreign monetary account/fund position appeared after calculation; cancel and recalculate the run.' USING ERRCODE='40001';
 END IF;
 FOR v_item IN
   SELECT i.* FROM public.accounting_fx_valuation_items i
    WHERE i.church_id=v_run.church_id AND i.valuation_run_id=p_run_id
    ORDER BY i.position_id
 LOOP
   v_item_count:=v_item_count+1;
   SELECT p.position_version,p.native_balance,p.functional_carrying_amount
     INTO v_position FROM public.accounting_fx_account_fund_positions p
    WHERE p.church_id=v_run.church_id AND p.id=v_item.position_id
    FOR UPDATE;
   IF NOT FOUND OR v_position.position_version IS DISTINCT FROM v_item.position_version_snapshot
      OR v_position.native_balance IS DISTINCT FROM v_item.native_balance
      OR v_position.functional_carrying_amount IS DISTINCT FROM v_item.functional_carrying_amount THEN
     RAISE EXCEPTION 'Foreign account/fund position changed after FX valuation calculation. Recalculate and obtain fresh approval.' USING ERRCODE='40001';
   END IF;
   IF EXISTS (
      SELECT 1 FROM public.accounting_journal_lines l
      JOIN public.accounting_journals j ON j.church_id=l.church_id AND j.id=l.journal_id
      WHERE l.church_id=v_run.church_id AND l.account_position_id=v_item.position_id
        AND j.status IN ('posted','reversed') AND j.journal_date>v_run.valuation_date
   ) THEN
     RAISE EXCEPTION 'A later-dated posted movement exists for an account/fund position; period-end valuation cannot safely change the current carrying position.' USING ERRCODE='23514';
   END IF;
   SELECT COALESCE(pg_catalog.sum(l.account_debit_amount-l.account_credit_amount),0),
          COALESCE(pg_catalog.sum(l.debit_amount-l.credit_amount),0)
     INTO v_native,v_carrying
     FROM public.accounting_journal_lines l
     JOIN public.accounting_journals j ON j.church_id=l.church_id AND j.id=l.journal_id
    WHERE l.church_id=v_run.church_id AND l.account_position_id=v_item.position_id
      AND j.status IN ('posted','reversed') AND j.journal_date<=v_run.valuation_date;
   IF v_native IS DISTINCT FROM v_item.native_balance OR v_carrying IS DISTINCT FROM v_item.functional_carrying_amount THEN
     RAISE EXCEPTION 'Historical posted journal totals no longer agree with the saved period-end position snapshot.' USING ERRCODE='23514';
   END IF;
   SELECT r.rate_id,r.rate_value,r.effective_date INTO v_rate
     FROM public.accounting_select_approved_exchange_rate(
       v_run.church_id,v_item.currency_code,v_run.functional_currency,v_run.valuation_date,'closing'
     ) r;
   IF NOT FOUND OR v_rate.rate_id IS DISTINCT FROM v_item.closing_rate_id
      OR v_rate.rate_value IS DISTINCT FROM v_item.closing_rate_snapshot
      OR v_rate.effective_date IS DISTINCT FROM v_item.closing_rate_effective_date
      OR v_rate.effective_date>v_run.valuation_date THEN
     RAISE EXCEPTION 'Closing rate was corrected or superseded after calculation. Cancel and recalculate the valuation.' USING ERRCODE='40001';
   END IF;
   v_scale:=public.accounting_currency_minor_unit(v_run.functional_currency);
   v_target:=pg_catalog.round(v_item.native_balance*v_item.closing_rate_snapshot,v_scale);
   v_adjustment:=v_target-v_item.functional_carrying_amount;
   IF v_target IS DISTINCT FROM v_item.target_functional_amount
      OR v_adjustment IS DISTINCT FROM v_item.adjustment_amount THEN
     RAISE EXCEPTION 'FX valuation target or adjustment no longer agrees with its saved rate/position snapshot.' USING ERRCODE='23514';
   END IF;
   IF NOT EXISTS(
       SELECT 1
         FROM public.accounting_fx_account_config c
         JOIN public.accounting_accounts g ON g.church_id=c.church_id AND g.id=c.unrealized_gain_account_id
         JOIN public.accounting_accounts l ON l.church_id=c.church_id AND l.id=c.unrealized_loss_account_id
        WHERE c.church_id=v_run.church_id AND c.fund_id=v_item.fund_id
          AND c.unrealized_gain_account_id=v_item.unrealized_gain_account_id
          AND c.unrealized_loss_account_id=v_item.unrealized_loss_account_id
          AND g.currency_code=v_run.functional_currency AND g.account_type='income'
          AND g.normal_balance='credit' AND g.is_active IS TRUE AND g.allow_direct_posting IS TRUE
          AND l.currency_code=v_run.functional_currency AND l.account_type='expense'
          AND l.normal_balance='debit' AND l.is_active IS TRUE AND l.allow_direct_posting IS TRUE
   ) THEN
     RAISE EXCEPTION 'Fund unrealized FX mapping or mapped account eligibility changed after calculation; prepare and approve a fresh valuation.' USING ERRCODE='23514';
   END IF;
 END LOOP;
 IF v_item_count=0 THEN RAISE EXCEPTION 'No non-zero foreign monetary account/fund balances were found for period-end valuation.' USING ERRCODE='23514'; END IF;
END;
$function$
;

ALTER FUNCTION public.accounting_validate_fx_valuation_snapshot(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_validate_fx_valuation_snapshot(uuid) FROM PUBLIC, anon, authenticated, service_role;

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/05a-fx-valuation-prepare-submit-approve-reference.sql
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

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/05b-fx-valuation-calculation-reference.sql
CREATE OR REPLACE FUNCTION public.accounting_calculate_fx_valuation(p_run_id uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_run record; v_pos record; v_rate record;
 v_native numeric(20,4); v_carrying numeric(20,4); v_target numeric(20,4); v_adjust numeric(20,4);
 v_scale smallint; v_count integer:=0; v_mapping record;
BEGIN
 IF v_actor IS NULL OR p_run_id IS NULL THEN RAISE EXCEPTION 'Authentication and valuation run are required.' USING ERRCODE='42501'; END IF;
 SELECT r.* INTO v_run FROM public.accounting_fx_valuation_runs r WHERE r.id=p_run_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'FX valuation run was not found.' USING ERRCODE='P0002'; END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_run.church_id::text,0));
 PERFORM public.assert_church_accounting_permission(v_run.church_id,'accounting.fx_valuation.manage');
 IF v_run.status<>'draft' OR v_run.prepared_by<>v_actor THEN RAISE EXCEPTION 'Only the run preparer may calculate a draft FX valuation.' USING ERRCODE='42501'; END IF;
 IF EXISTS(SELECT 1 FROM public.accounting_fx_valuation_items i WHERE i.church_id=v_run.church_id AND i.valuation_run_id=p_run_id) THEN
   RAISE EXCEPTION 'This valuation run already contains calculated items. Cancel it and prepare a new revision rather than overwriting snapshots.' USING ERRCODE='55000';
 END IF;
 PERFORM 1 FROM public.accounting_periods p WHERE p.church_id=v_run.church_id AND p.id=v_run.accounting_period_id
   AND p.status='open' AND p.end_date=v_run.valuation_date FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'The valuation period must remain open and valuation date must be its exact end date.' USING ERRCODE='23514'; END IF;
 v_scale:=public.accounting_currency_minor_unit(v_run.functional_currency);
 IF v_scale IS NULL THEN RAISE EXCEPTION 'Functional-currency minor-unit metadata is unavailable.' USING ERRCODE='23514'; END IF;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_item_write','on',TRUE);
 FOR v_pos IN
   SELECT p.id,p.ledger_account_id,p.fund_id,p.currency_code,p.native_balance,p.functional_carrying_amount,p.position_version
     FROM public.accounting_fx_account_fund_positions p
     JOIN public.accounting_accounts a ON a.church_id=p.church_id AND a.id=p.ledger_account_id
    WHERE p.church_id=v_run.church_id AND p.native_balance>0
      AND a.currency_code<>v_run.functional_currency
      AND a.is_monetary_account IS TRUE AND a.monetary_account_kind IN ('cash','bank','mobile_money')
    ORDER BY p.id FOR UPDATE OF p
 LOOP
   IF EXISTS(
      SELECT 1 FROM public.accounting_journal_lines l
      JOIN public.accounting_journals j ON j.church_id=l.church_id AND j.id=l.journal_id
      WHERE l.church_id=v_run.church_id AND l.account_position_id=v_pos.id
        AND j.status IN ('posted','reversed') AND j.journal_date>v_run.valuation_date
   ) THEN
     RAISE EXCEPTION 'A later-dated posted foreign movement exists; a historical FX valuation cannot safely be applied to the current position.' USING ERRCODE='23514';
   END IF;
   SELECT COALESCE(pg_catalog.sum(l.account_debit_amount-l.account_credit_amount),0),
          COALESCE(pg_catalog.sum(l.debit_amount-l.credit_amount),0)
     INTO v_native,v_carrying
     FROM public.accounting_journal_lines l
     JOIN public.accounting_journals j ON j.church_id=l.church_id AND j.id=l.journal_id
    WHERE l.church_id=v_run.church_id AND l.account_position_id=v_pos.id
      AND j.status IN ('posted','reversed') AND j.journal_date<=v_run.valuation_date;
   IF v_native IS DISTINCT FROM v_pos.native_balance OR v_carrying IS DISTINCT FROM v_pos.functional_carrying_amount THEN
     RAISE EXCEPTION 'The account/fund position does not equal the posted ledger balance through period end; investigate before valuation.' USING ERRCODE='23514';
   END IF;
   SELECT c.unrealized_gain_account_id,c.unrealized_loss_account_id INTO v_mapping
     FROM public.accounting_fx_account_config c
    WHERE c.church_id=v_run.church_id AND c.fund_id=v_pos.fund_id;
   IF NOT FOUND THEN
     RAISE EXCEPTION 'Configure realized/unrealized FX accounts for every fund with a foreign monetary balance before valuation.' USING ERRCODE='23514';
   END IF;
   SELECT r.rate_id,r.rate_value,r.effective_date INTO v_rate
     FROM public.accounting_select_approved_exchange_rate(v_run.church_id,v_pos.currency_code,v_run.functional_currency,v_run.valuation_date,'closing') r;
   IF NOT FOUND OR v_rate.rate_id IS NULL THEN
     RAISE EXCEPTION 'No approved closing rate is available for % to % on %.',v_pos.currency_code,v_run.functional_currency,v_run.valuation_date USING ERRCODE='23514';
   END IF;
   v_target:=pg_catalog.round(v_pos.native_balance*v_rate.rate_value,v_scale);
   v_adjust:=v_target-v_pos.functional_carrying_amount;
   INSERT INTO public.accounting_fx_valuation_items(
     church_id,valuation_run_id,position_id,position_version_snapshot,ledger_account_id,fund_id,currency_code,
     native_balance,functional_carrying_amount,unrealized_gain_account_id,unrealized_loss_account_id,
     closing_rate_id,closing_rate_snapshot,closing_rate_effective_date,target_functional_amount,adjustment_amount
   ) VALUES(
     v_run.church_id,p_run_id,v_pos.id,v_pos.position_version,v_pos.ledger_account_id,v_pos.fund_id,v_pos.currency_code,
     v_pos.native_balance,v_pos.functional_carrying_amount,v_mapping.unrealized_gain_account_id,v_mapping.unrealized_loss_account_id,
     v_rate.rate_id,v_rate.rate_value,v_rate.effective_date,v_target,v_adjust
   );
   v_count:=v_count+1;
 END LOOP;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_item_write','off',TRUE);
 IF v_count=0 THEN RAISE EXCEPTION 'No non-zero foreign monetary cash, bank or mobile-money positions exist for this period.' USING ERRCODE='23514'; END IF;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','on',TRUE);
 UPDATE public.accounting_fx_valuation_runs
    SET status='calculated',calculated_at=pg_catalog.clock_timestamp(),calculated_by=v_actor,updated_at=pg_catalog.clock_timestamp()
  WHERE church_id=v_run.church_id AND id=p_run_id;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','off',TRUE);
 PERFORM public.accounting_validate_fx_valuation_snapshot(p_run_id);
 INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
 VALUES(v_run.church_id,v_actor,'fx_valuation_calculated','fx_valuation_run',p_run_id,
   'Period-end FX valuation calculated using approved closing-rate and immutable position snapshots.',
   pg_catalog.jsonb_build_object('item_count',v_count,'valuation_date',v_run.valuation_date));
 RETURN v_count;
END;
$function$
;

ALTER FUNCTION public.accounting_calculate_fx_valuation(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_calculate_fx_valuation(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_calculate_fx_valuation(uuid) TO authenticated;

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/05d-fx-valuation-journal-and-terminal-actions-reference.sql
CREATE OR REPLACE FUNCTION public.accounting_cancel_fx_valuation(p_run_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_run record; v_journal record;
BEGIN
 IF v_actor IS NULL OR p_run_id IS NULL THEN RAISE EXCEPTION 'Authentication and valuation run are required.' USING ERRCODE='42501'; END IF;
 IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN RAISE EXCEPTION 'Cancellation reason must contain 10 to 500 characters.' USING ERRCODE='22023'; END IF;
 SELECT r.* INTO v_run FROM public.accounting_fx_valuation_runs r WHERE r.id=p_run_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'FX valuation run was not found.' USING ERRCODE='P0002'; END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_run.church_id::text,0));
 PERFORM public.assert_church_accounting_permission(v_run.church_id,'accounting.fx_valuation.manage');
 IF v_run.status NOT IN ('draft','calculated','submitted','approved','journal_created') THEN RAISE EXCEPTION 'Only an unposted FX valuation run can be cancelled.' USING ERRCODE='55000'; END IF;
 IF v_run.generated_journal_id IS NOT NULL THEN
   SELECT j.status INTO v_journal FROM public.accounting_journals j
    WHERE j.church_id=v_run.church_id AND j.id=v_run.generated_journal_id FOR UPDATE;
   IF NOT FOUND OR v_journal.status NOT IN ('draft','submitted','approved') THEN
     RAISE EXCEPTION 'A generated FX journal can only be cancelled before posting.' USING ERRCODE='55000';
   END IF;
   UPDATE public.accounting_journals
      SET status='voided',voided_by=v_actor,voided_at=pg_catalog.clock_timestamp(),void_reason=pg_catalog.btrim(p_reason)
    WHERE church_id=v_run.church_id AND id=v_run.generated_journal_id;
   INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
   VALUES(v_run.church_id,v_actor,'journal_voided','journal',v_run.generated_journal_id,
     'Unposted FX valuation journal voided because its parent valuation run was cancelled.',
     pg_catalog.jsonb_build_object('fx_valuation_run_id',p_run_id,'reason',pg_catalog.btrim(p_reason)));
 END IF;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','on',TRUE);
 UPDATE public.accounting_fx_valuation_runs SET status='cancelled',cancelled_at=pg_catalog.clock_timestamp(),reason=pg_catalog.left(reason||' | Cancelled: '||pg_catalog.btrim(p_reason),500),updated_at=pg_catalog.clock_timestamp()
  WHERE church_id=v_run.church_id AND id=p_run_id;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','off',TRUE);
 INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
 VALUES(v_run.church_id,v_actor,'fx_valuation_cancelled','fx_valuation_run',p_run_id,'Unposted FX valuation run cancelled.',pg_catalog.jsonb_build_object('reason',pg_catalog.btrim(p_reason),'journal_id',v_run.generated_journal_id));
END;
$function$
;

ALTER FUNCTION public.accounting_cancel_fx_valuation(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_cancel_fx_valuation(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_cancel_fx_valuation(uuid, text) TO authenticated;

-- accounting_complete_fx_valuation_no_adjustment(p_run_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_complete_fx_valuation_no_adjustment(p_run_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_run record; v_nonzero integer; v_rows integer;
BEGIN
 IF v_actor IS NULL OR p_run_id IS NULL THEN RAISE EXCEPTION 'Authentication and valuation run are required.' USING ERRCODE='42501'; END IF;
 SELECT r.* INTO v_run FROM public.accounting_fx_valuation_runs r WHERE r.id=p_run_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'FX valuation run was not found.' USING ERRCODE='P0002'; END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_run.church_id::text,0));
 PERFORM public.assert_church_accounting_permission(v_run.church_id,'accounting.fx_valuation.manage');
 IF v_run.status<>'approved' OR v_run.approved_by IS NULL OR v_run.approved_by=v_run.prepared_by THEN
   RAISE EXCEPTION 'Only an independently approved valuation can be completed without an adjustment journal.' USING ERRCODE='42501';
 END IF;
 PERFORM public.accounting_validate_fx_valuation_snapshot(p_run_id);
 SELECT count(*)::integer INTO v_nonzero FROM public.accounting_fx_valuation_items i
  WHERE i.church_id=v_run.church_id AND i.valuation_run_id=p_run_id AND i.adjustment_amount<>0;
 IF v_nonzero<>0 THEN RAISE EXCEPTION 'This valuation contains non-zero adjustments and requires a generated journal.' USING ERRCODE='23514'; END IF;
 IF v_run.supersedes_run_id IS NOT NULL THEN
   PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','on',TRUE);
   UPDATE public.accounting_fx_valuation_runs
      SET status='superseded',superseded_by_run_id=p_run_id,updated_at=pg_catalog.clock_timestamp()
    WHERE church_id=v_run.church_id AND id=v_run.supersedes_run_id AND status IN ('posted','reversed','no_adjustment');
   GET DIAGNOSTICS v_rows=ROW_COUNT;
   PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','off',TRUE);
   IF v_rows<>1 THEN RAISE EXCEPTION 'The prior valuation revision cannot be superseded.' USING ERRCODE='40001'; END IF;
   INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
   VALUES(v_run.church_id,v_actor,'fx_valuation_superseded','fx_valuation_run',v_run.supersedes_run_id,
     'A later approved no-adjustment valuation revision superseded this revision.',
     pg_catalog.jsonb_build_object('superseded_by_run_id',p_run_id));
 END IF;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','on',TRUE);
 UPDATE public.accounting_fx_valuation_runs SET status='no_adjustment',posted_at=pg_catalog.clock_timestamp(),updated_at=pg_catalog.clock_timestamp()
  WHERE church_id=v_run.church_id AND id=p_run_id;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','off',TRUE);
 INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
 VALUES(v_run.church_id,v_actor,'fx_valuation_no_adjustment','fx_valuation_run',p_run_id,
   'Approved period-end valuation completed; no functional carrying-value adjustment was required.',
   pg_catalog.jsonb_build_object('item_count',(SELECT count(*) FROM public.accounting_fx_valuation_items i WHERE i.church_id=v_run.church_id AND i.valuation_run_id=p_run_id)));
END;
$function$
;

ALTER FUNCTION public.accounting_complete_fx_valuation_no_adjustment(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_complete_fx_valuation_no_adjustment(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_complete_fx_valuation_no_adjustment(uuid) TO authenticated;

-- accounting_create_fx_valuation_journal(p_run_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
CREATE OR REPLACE FUNCTION public.accounting_create_fx_valuation_journal(p_run_id uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_run record; v_item record; v_mapping record;
 v_journal_id uuid; v_journal_number text; v_prefix text; v_next bigint; v_line integer:=0;
 v_asset_line_id uuid; v_total numeric(20,4):=0; v_expected integer:=0;
BEGIN
 IF v_actor IS NULL OR p_run_id IS NULL THEN RAISE EXCEPTION 'Authentication and valuation run are required.' USING ERRCODE='42501'; END IF;
 SELECT r.* INTO v_run FROM public.accounting_fx_valuation_runs r WHERE r.id=p_run_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'FX valuation run was not found.' USING ERRCODE='P0002'; END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_run.church_id::text,0));
 PERFORM public.assert_church_accounting_permission(v_run.church_id,'accounting.fx_valuation.manage');
 IF v_run.status<>'approved' OR v_run.approved_by IS NULL OR v_run.approved_by=v_run.prepared_by THEN
   RAISE EXCEPTION 'Only an independently approved valuation can generate a revaluation journal.' USING ERRCODE='42501';
 END IF;
 IF v_run.generated_journal_id IS NOT NULL THEN RAISE EXCEPTION 'A journal has already been generated for this valuation run.' USING ERRCODE='23505'; END IF;
 PERFORM public.accounting_validate_fx_valuation_snapshot(p_run_id);
 v_prefix:='FX-'||pg_catalog.to_char(v_run.valuation_date,'YYYY')||'-';
 SELECT pg_catalog.count(*)+1 INTO v_next FROM public.accounting_journals j
  WHERE j.church_id=v_run.church_id AND j.journal_number LIKE v_prefix||'%';
 v_journal_number:=v_prefix||pg_catalog.lpad(v_next::text,6,'0');
 SELECT pg_catalog.count(*)::integer INTO v_expected FROM public.accounting_fx_valuation_items i
  WHERE i.church_id=v_run.church_id AND i.valuation_run_id=p_run_id AND i.adjustment_amount<>0;
 IF v_expected=0 THEN RAISE EXCEPTION 'No functional carrying-value adjustment is required; do not create a zero-value journal.' USING ERRCODE='23514'; END IF;
 SELECT pg_catalog.sum(pg_catalog.abs(i.adjustment_amount)) INTO v_total
  FROM public.accounting_fx_valuation_items i WHERE i.church_id=v_run.church_id AND i.valuation_run_id=p_run_id AND i.adjustment_amount<>0;
 INSERT INTO public.accounting_journals(
   church_id,journal_number,period_id,journal_date,description,functional_currency,source_type,
   status,total_debits,total_credits,approval_required,created_by,submitted_by,submitted_at,approved_by,approved_at,fx_valuation_run_id
 ) VALUES(
   v_run.church_id,v_journal_number,v_run.accounting_period_id,v_run.valuation_date,
   pg_catalog.left('Period-end FX valuation revision '||v_run.revision||' — '||v_run.reason,500),
   v_run.functional_currency,'fx_valuation','draft',v_total,v_total,FALSE,v_run.prepared_by,
   v_run.submitted_by,v_run.submitted_at,v_run.approved_by,v_run.approved_at,p_run_id
 ) RETURNING id INTO v_journal_id;

 -- Publish run/journal linkage before asset-line insertion so the guarded
 -- line trigger can validate the approved run and item relationship.
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','on',TRUE);
 UPDATE public.accounting_fx_valuation_runs SET status='journal_created',generated_journal_id=v_journal_id,updated_at=pg_catalog.clock_timestamp()
  WHERE church_id=v_run.church_id AND id=p_run_id;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','off',TRUE);

 PERFORM pg_catalog.set_config('app.accounting_allow_native_journal_write','on',TRUE);
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_valuation_write','on',TRUE);
 FOR v_item IN
   SELECT i.* FROM public.accounting_fx_valuation_items i
    WHERE i.church_id=v_run.church_id AND i.valuation_run_id=p_run_id AND i.adjustment_amount<>0
    ORDER BY i.position_id
 LOOP
   v_line:=v_line+1;
   INSERT INTO public.accounting_journal_lines(
     church_id,journal_id,line_number,account_id,fund_id,line_description,debit_amount,credit_amount,
     account_currency,account_debit_amount,account_credit_amount,account_movement_basis,account_rate_basis,
     account_rate_to_functional,account_exchange_rate_id,account_rate_effective_date,
     account_position_id,account_position_version_snapshot,account_position_native_balance_snapshot,
     account_position_functional_carrying_snapshot,fx_valuation_item_id
   ) VALUES(
     v_run.church_id,v_journal_id,v_line,v_item.ledger_account_id,v_item.fund_id,
     'Period-end foreign-currency monetary asset revaluation',
     GREATEST(v_item.adjustment_amount,0),GREATEST(-v_item.adjustment_amount,0),
     v_item.currency_code,0,0,'fx_revaluation','closing',v_item.closing_rate_snapshot,
     v_item.closing_rate_id,v_item.closing_rate_effective_date,
     v_item.position_id,v_item.position_version_snapshot,v_item.native_balance,
     v_item.functional_carrying_amount,v_item.id
   ) RETURNING id INTO v_asset_line_id;
   v_line:=v_line+1;
   INSERT INTO public.accounting_journal_lines(
     church_id,journal_id,line_number,account_id,fund_id,line_description,debit_amount,credit_amount,generated_fx_from_line_id
   ) VALUES(
     v_run.church_id,v_journal_id,v_line,
     CASE WHEN v_item.adjustment_amount>0 THEN v_item.unrealized_gain_account_id ELSE v_item.unrealized_loss_account_id END,
     v_item.fund_id,
     CASE WHEN v_item.adjustment_amount>0 THEN 'Unrealized foreign-exchange gain' ELSE 'Unrealized foreign-exchange loss' END,
     GREATEST(-v_item.adjustment_amount,0),GREATEST(v_item.adjustment_amount,0),v_asset_line_id
   );
   PERFORM pg_catalog.set_config('app.accounting_allow_fx_item_write','on',TRUE);
   UPDATE public.accounting_fx_valuation_items SET generated_journal_line_id=v_asset_line_id
    WHERE church_id=v_run.church_id AND id=v_item.id;
   PERFORM pg_catalog.set_config('app.accounting_allow_fx_item_write','off',TRUE);
 END LOOP;
 PERFORM pg_catalog.set_config('app.accounting_allow_fx_valuation_write','off',TRUE);
 PERFORM pg_catalog.set_config('app.accounting_allow_native_journal_write','off',TRUE);
 IF v_line<>v_expected*2 THEN RAISE EXCEPTION 'Generated FX valuation journal line count is inconsistent.' USING ERRCODE='23514'; END IF;
 UPDATE public.accounting_journals SET status='approved' WHERE church_id=v_run.church_id AND id=v_journal_id;
 INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
 VALUES(v_run.church_id,v_actor,'fx_valuation_journal_created','fx_valuation_run',p_run_id,
   'Controlled revaluation journal generated from an independently approved FX valuation.',
   pg_catalog.jsonb_build_object('journal_id',v_journal_id,'journal_number',v_journal_number,'line_count',v_line,'functional_total',v_total));
 RETURN v_journal_id;
END;
$function$
;

ALTER FUNCTION public.accounting_create_fx_valuation_journal(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_create_fx_valuation_journal(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_create_fx_valuation_journal(uuid) TO authenticated;

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/15g-accounting-initialization-system-account-bootstrap-fix-candidate.sql
CREATE OR REPLACE FUNCTION public.accounting_guard_account_currency()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_functional text;
    v_setup_completed boolean;
    v_setup_bootstrap boolean := COALESCE(
        pg_catalog.current_setting('app.accounting_setup_in_progress', true), ''
    ) = 'on';
BEGIN
    SELECT s.functional_currency, (s.setup_completed_at IS NOT NULL)
      INTO v_functional, v_setup_completed
      FROM public.accounting_settings s
     WHERE s.church_id=NEW.church_id;
    IF NOT FOUND
       OR (
            v_setup_completed IS NOT TRUE
            AND NOT (v_setup_bootstrap AND NEW.is_system_account IS TRUE)
       ) THEN
        RAISE EXCEPTION 'Initialized Accounting settings are required unless the secure initializer is seeding system accounts.' USING ERRCODE='55000';
    END IF;

    IF NEW.currency_code IS NULL THEN
        NEW.currency_code:=v_functional;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_church_currencies cc
        JOIN public.accounting_currency_catalog c ON c.currency_code=cc.currency_code
        WHERE cc.church_id=NEW.church_id AND cc.currency_code=NEW.currency_code
          AND cc.is_enabled IS TRUE AND c.is_current IS TRUE AND c.is_platform_supported IS TRUE
    ) THEN
        RAISE EXCEPTION 'Account currency must be a current platform-supported currency enabled for this church.' USING ERRCODE='23514';
    END IF;

    IF NEW.currency_code IS DISTINCT FROM v_functional
       AND (NEW.is_monetary_account IS NOT TRUE
            OR NEW.account_type<>'asset'
            OR NEW.normal_balance<>'debit'
            OR NEW.allow_direct_posting IS NOT TRUE
            OR NEW.monetary_account_kind IS NULL
            OR NEW.monetary_account_kind NOT IN ('cash','bank','mobile_money')) THEN
        RAISE EXCEPTION 'Foreign denomination is permitted only on explicitly classified direct-posting cash, bank or mobile-money asset accounts.' USING ERRCODE='23514';
    END IF;

    IF NEW.is_monetary_account IS TRUE
       AND (NEW.account_type<>'asset' OR NEW.normal_balance<>'debit'
            OR NEW.allow_direct_posting IS NOT TRUE
            OR NEW.monetary_account_kind IS NULL
            OR NEW.monetary_account_kind NOT IN ('cash','bank','mobile_money')) THEN
        RAISE EXCEPTION 'A monetary account must be an active-designated, debit-normal, direct-posting cash/bank/mobile-money asset.' USING ERRCODE='23514';
    END IF;

    IF NEW.is_monetary_account IS NOT TRUE AND NEW.currency_code IS DISTINCT FROM v_functional THEN
        RAISE EXCEPTION 'Non-monetary accounts must remain in the church functional currency.' USING ERRCODE='23514';
    END IF;

    IF TG_OP='UPDATE' AND NEW.currency_code IS DISTINCT FROM OLD.currency_code
       AND EXISTS (
          SELECT 1 FROM public.accounting_journal_lines l
          WHERE l.church_id=OLD.church_id AND l.account_id=OLD.id
       ) THEN
        RAISE EXCEPTION 'An account denomination cannot change after any journal-line history exists.' USING ERRCODE='55000';
    END IF;

    RETURN NEW;
END;
$function$
;

ALTER FUNCTION public.accounting_guard_account_currency() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_account_currency() FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.initialize_church_accounting(p_church_id uuid, p_functional_currency text DEFAULT 'UGX'::text, p_timezone_name text DEFAULT 'Africa/Kampala'::text, p_fiscal_year_start_month smallint DEFAULT 1)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor_id UUID := auth.uid();
    v_currency TEXT := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_functional_currency, '')));
    v_timezone TEXT := pg_catalog.btrim(COALESCE(p_timezone_name, ''));
    v_fiscal_month SMALLINT := p_fiscal_year_start_month;
    v_local_today DATE;
    v_fiscal_year_start_year INTEGER;
    v_fiscal_year_start DATE;
    v_month_start DATE;
    v_next_month_start DATE;
    v_month_offset INTEGER;
    v_period_count INTEGER := 0;
    v_account_count INTEGER := 0;
    v_default_fund_id UUID;
    v_parent_account_id UUID;
    v_created_account_id UUID;
    v_seed RECORD;
    v_initialized_at TIMESTAMPTZ;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
    END IF;

    IF p_church_id IS NULL THEN
        RAISE EXCEPTION 'Church is required' USING ERRCODE = '22023';
    END IF;

    IF v_currency !~ '^[A-Z]{3}$' THEN
        RAISE EXCEPTION 'Functional currency must be a three-letter uppercase currency code' USING ERRCODE = '22023';
    END IF;

    IF v_timezone = ''
       OR NOT EXISTS (
            SELECT 1
            FROM pg_catalog.pg_timezone_names tz
            WHERE tz.name = v_timezone
       ) THEN
        RAISE EXCEPTION 'A valid PostgreSQL timezone name is required' USING ERRCODE = '22023';
    END IF;

    IF v_fiscal_month IS NULL OR v_fiscal_month NOT BETWEEN 1 AND 12 THEN
        RAISE EXCEPTION 'Fiscal year start month must be between 1 and 12' USING ERRCODE = '22023';
    END IF;

    -- Use the same per-church advisory lock convention as Migration 002.
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_church_id::TEXT, 0)
    );

    -- Recheck authorization after the lock and hold the actor's membership
    -- and church rows stable until this transaction commits.
    PERFORM public.assert_church_accounting_permission(
        p_church_id,
        'accounting.settings.manage'
    );

    -- Refuse any pre-existing/partial configuration. The setup is atomic:
    -- callers must not silently merge a partially configured church.
    IF EXISTS (
        SELECT 1 FROM public.accounting_settings WHERE church_id = p_church_id
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_periods WHERE church_id = p_church_id
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_departments WHERE church_id = p_church_id
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_funds WHERE church_id = p_church_id
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_accounts WHERE church_id = p_church_id
    ) THEN
        RAISE EXCEPTION 'Accounting configuration already exists or is incomplete; use the reviewed recovery process instead of reinitializing' USING ERRCODE = '23505';
    END IF;

    INSERT INTO public.accounting_settings (
        church_id,
        functional_currency,
        timezone_name,
        fiscal_year_start_month
    )
    VALUES (
        p_church_id,
        v_currency,
        v_timezone,
        v_fiscal_month
    );

    INSERT INTO public.accounting_funds (
        church_id,
        fund_code,
        fund_name,
        fund_type,
        is_default,
        is_active
    )
    VALUES (
        p_church_id,
        'UNRESTRICTED',
        'Unrestricted General Fund',
        'unrestricted',
        TRUE,
        TRUE
    )
    RETURNING id INTO v_default_fund_id;

    -- The trigger permits pre-completion inserts only while this private,
    -- transaction-local flag is active and the row is a system account.
    PERFORM pg_catalog.set_config(
        'app.accounting_setup_in_progress', 'on', TRUE
    );

    -- Starter chart of accounts. Group accounts are non-postable. Churches
    -- can add their actual bank/mobile-money subaccounts through secure RPCs.
    FOR v_seed IN
        SELECT *
        FROM (
            VALUES
                (10, '1000', 'Assets', 'asset', 'debit', NULL::TEXT, FALSE),
                (20, '1100', 'Cash and Cash Equivalents', 'asset', 'debit', '1000', FALSE),
                (30, '1110', 'Cash on Hand', 'asset', 'debit', '1100', TRUE),
                (40, '1120', 'Bank Accounts', 'asset', 'debit', '1100', FALSE),
                (50, '1130', 'Mobile Money Accounts', 'asset', 'debit', '1100', FALSE),
                (60, '1200', 'Receivables', 'asset', 'debit', '1000', FALSE),
                (70, '1210', 'Accounts Receivable', 'asset', 'debit', '1200', TRUE),

                (80, '2000', 'Liabilities', 'liability', 'credit', NULL::TEXT, FALSE),
                (90, '2100', 'Current Liabilities', 'liability', 'credit', '2000', FALSE),
                (100, '2110', 'Accounts Payable', 'liability', 'credit', '2100', TRUE),
                (110, '2120', 'Accrued Expenses Payable', 'liability', 'credit', '2100', TRUE),
                (120, '2200', 'Other Liabilities', 'liability', 'credit', '2000', FALSE),
                (130, '2210', 'Deferred Income', 'liability', 'credit', '2200', TRUE),

                (140, '3000', 'Net Assets', 'net_assets', 'credit', NULL::TEXT, FALSE),
                (150, '3100', 'Net Assets Without Donor Restrictions', 'net_assets', 'credit', '3000', TRUE),
                (160, '3200', 'Net Assets With Donor Restrictions', 'net_assets', 'credit', '3000', TRUE),
                (170, '3300', 'Board-Designated Net Assets', 'net_assets', 'credit', '3000', TRUE),

                (180, '4000', 'Income', 'income', 'credit', NULL::TEXT, FALSE),
                (190, '4100', 'Tithes', 'income', 'credit', '4000', TRUE),
                (200, '4200', 'Offerings', 'income', 'credit', '4000', TRUE),
                (210, '4300', 'Donations and Gifts', 'income', 'credit', '4000', TRUE),
                (220, '4400', 'Other Income', 'income', 'credit', '4000', TRUE),

                (230, '5000', 'Expenses', 'expense', 'debit', NULL::TEXT, FALSE),
                (240, '5100', 'Staff and Ministry Personnel Costs', 'expense', 'debit', '5000', TRUE),
                (250, '5200', 'Ministry Programmes', 'expense', 'debit', '5000', FALSE),
                (260, '5210', 'Worship and Music Ministry', 'expense', 'debit', '5200', TRUE),
                (270, '5220', 'Youth and Children Ministry', 'expense', 'debit', '5200', TRUE),
                (280, '5230', 'Missions and Outreach', 'expense', 'debit', '5200', TRUE),
                (290, '5300', 'Facilities and Operations', 'expense', 'debit', '5000', FALSE),
                (300, '5310', 'Utilities', 'expense', 'debit', '5300', TRUE),
                (310, '5320', 'Building and Maintenance', 'expense', 'debit', '5300', TRUE),
                (320, '5400', 'Administration and Office', 'expense', 'debit', '5000', TRUE),
                (330, '5500', 'Benevolence and Community Care', 'expense', 'debit', '5000', TRUE),
                (340, '5600', 'Depreciation', 'expense', 'debit', '5000', TRUE)
        ) AS seed(
            sort_order,
            account_code,
            account_name,
            account_type,
            normal_balance,
            parent_account_code,
            allow_direct_posting
        )
        ORDER BY sort_order
    LOOP
        v_parent_account_id := NULL;

        IF v_seed.parent_account_code IS NOT NULL THEN
            SELECT a.id
              INTO v_parent_account_id
              FROM public.accounting_accounts AS a
             WHERE a.church_id = p_church_id
               AND a.account_code = v_seed.parent_account_code;

            IF v_parent_account_id IS NULL THEN
                RAISE EXCEPTION 'Starter chart parent account % was not created', v_seed.parent_account_code;
            END IF;
        END IF;

        INSERT INTO public.accounting_accounts (
            church_id,
            account_code,
            account_name,
            account_type,
            normal_balance,
            parent_account_id,
            description,
            allow_direct_posting,
            is_system_account,
            is_active
        )
        VALUES (
            p_church_id,
            v_seed.account_code,
            v_seed.account_name,
            v_seed.account_type,
            v_seed.normal_balance,
            v_parent_account_id,
            'BelieversMeet standard starter chart of accounts.',
            v_seed.allow_direct_posting,
            TRUE,
            TRUE
        )
        RETURNING id INTO v_created_account_id;

        v_account_count := v_account_count + 1;
    END LOOP;

    PERFORM pg_catalog.set_config(
        'app.accounting_setup_in_progress', 'off', TRUE
    );

    -- Create the twelve monthly posting periods for the fiscal year that
    -- contains today's date in the church's configured timezone.
    v_local_today := (pg_catalog.clock_timestamp() AT TIME ZONE v_timezone)::DATE;
    v_fiscal_year_start_year := pg_catalog.date_part('year', v_local_today)::INTEGER;

    IF pg_catalog.date_part('month', v_local_today)::INTEGER < v_fiscal_month THEN
        v_fiscal_year_start_year := v_fiscal_year_start_year - 1;
    END IF;

    v_fiscal_year_start := pg_catalog.make_date(
        v_fiscal_year_start_year,
        v_fiscal_month,
        1
    );

    FOR v_month_offset IN 0..11 LOOP
        v_month_start := (
            v_fiscal_year_start
            + pg_catalog.make_interval(months => v_month_offset)
        )::DATE;

        v_next_month_start := (
            v_fiscal_year_start
            + pg_catalog.make_interval(months => v_month_offset + 1)
        )::DATE;

        INSERT INTO public.accounting_periods (
            church_id,
            period_code,
            period_name,
            period_type,
            start_date,
            end_date,
            status
        )
        VALUES (
            p_church_id,
            pg_catalog.to_char(v_month_start, 'YYYY-MM'),
            pg_catalog.to_char(v_month_start, 'FMMonth YYYY'),
            'monthly',
            v_month_start,
            v_next_month_start - 1,
            'open'
        );

        v_period_count := v_period_count + 1;
    END LOOP;

    v_initialized_at := pg_catalog.clock_timestamp();

    UPDATE public.accounting_settings
       SET setup_completed_at = v_initialized_at,
           setup_completed_by = v_actor_id
     WHERE church_id = p_church_id;

    INSERT INTO public.accounting_audit_log (
        church_id,
        actor_user_id,
        action,
        entity_type,
        entity_id,
        description,
        metadata
    )
    VALUES (
        p_church_id,
        v_actor_id,
        'initialized',
        'church_setup',
        p_church_id,
        'Church accounting environment initialized.',
        pg_catalog.jsonb_build_object(
            'functional_currency', v_currency,
            'timezone_name', v_timezone,
            'fiscal_year_start_month', v_fiscal_month,
            'fiscal_year_start', v_fiscal_year_start,
            'fiscal_year_end', (v_fiscal_year_start + pg_catalog.make_interval(months => 12))::DATE - 1,
            'default_fund_id', v_default_fund_id,
            'accounts_created', v_account_count,
            'periods_created', v_period_count
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'church_id', p_church_id,
        'initialized', TRUE,
        'initialized_at', v_initialized_at,
        'functional_currency', v_currency,
        'timezone_name', v_timezone,
        'fiscal_year_start_month', v_fiscal_month,
        'fiscal_year_start', v_fiscal_year_start,
        'fiscal_year_end', (v_fiscal_year_start + pg_catalog.make_interval(months => 12))::DATE - 1,
        'default_fund_id', v_default_fund_id,
        'accounts_created', v_account_count,
        'periods_created', v_period_count
    );
END;
$function$
;

ALTER FUNCTION public.initialize_church_accounting(uuid, text, text, smallint) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.initialize_church_accounting(uuid, text, text, smallint) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.initialize_church_accounting(uuid, text, text, smallint) TO authenticated;

-- Source: supabase/recovery/native-multicurrency-staging-snapshot/15h-role-permission-catalogue-delta-reference.sql
DELETE FROM public.church_financial_role_permissions p
USING public.church_financial_roles r
WHERE r.id=p.role_id
  AND ((r.role_code='finance_administrator' AND p.permission_key='accounting.roles.manage'));

INSERT INTO public.church_financial_role_permissions
    (role_id, permission_key, permission_description)
SELECT r.id, v.permission_key, v.permission_description
FROM public.church_financial_roles r
JOIN (
  VALUES
    ('accountant', 'accounting.currencies.read', 'View the ISO catalogue and church-enabled currencies.'),
    ('accountant', 'accounting.exchange_rates.read', 'View exchange rates and revision history.'),
    ('accountant', 'accounting.fiscal_year.prepare', 'Prepare a fiscal-year close and its draft closing journal.'),
    ('accountant', 'accounting.fiscal_year.read', 'View fiscal-year closing runs, close lines and fund net-asset mappings.'),
    ('accountant', 'accounting.fx_valuation.manage', 'Prepare, calculate, submit and generate approved FX valuation journals.'),
    ('accountant', 'accounting.fx_valuation.read', 'View period-end foreign-exchange valuation runs and item details.'),
    ('budget_manager', 'accounting.fiscal_year.read', 'View fiscal-year closing runs, close lines and fund net-asset mappings.'),
    ('finance_administrator', 'accounting.accounts.currency.manage', 'Configure native currency and cash/bank/mobile-money classification for a ledger account.'),
    ('finance_administrator', 'accounting.currencies.manage', 'Enable and disable currencies for the church.'),
    ('finance_administrator', 'accounting.currencies.read', 'View the ISO catalogue and church-enabled currencies.'),
    ('finance_administrator', 'accounting.exchange_rates.manage', 'Create and correct draft exchange rates.'),
    ('finance_administrator', 'accounting.exchange_rates.read', 'View exchange rates and revision history.'),
    ('finance_administrator', 'accounting.fiscal_year.close', 'Finalize an independently reviewed fiscal-year close.'),
    ('finance_administrator', 'accounting.fiscal_year.configure', 'Configure the net-asset account mapping for an accounting fund.'),
    ('finance_administrator', 'accounting.fiscal_year.prepare', 'Prepare a fiscal-year close and its draft closing journal.'),
    ('finance_administrator', 'accounting.fiscal_year.read', 'View fiscal-year closing runs, close lines and fund net-asset mappings.'),
    ('finance_administrator', 'accounting.fx_accounts.manage', 'Configure fund-specific realized and unrealized foreign-exchange gain/loss accounts.'),
    ('finance_administrator', 'accounting.fx_valuation.manage', 'Prepare, calculate, submit and generate approved FX valuation journals.'),
    ('finance_administrator', 'accounting.fx_valuation.read', 'View period-end foreign-exchange valuation runs and item details.'),
    ('finance_administrator', 'accounting.periods.reopen', 'Reopen an eligible closed accounting period with an audited reason.'),
    ('financial_approver', 'accounting.currencies.read', 'View the ISO catalogue and church-enabled currencies.'),
    ('financial_approver', 'accounting.exchange_rates.approve', 'Independently approve exchange rates created by another user.'),
    ('financial_approver', 'accounting.exchange_rates.read', 'View exchange rates and revision history.'),
    ('financial_approver', 'accounting.fiscal_year.read', 'View fiscal-year closing runs, close lines and fund net-asset mappings.'),
    ('financial_approver', 'accounting.fx_valuation.approve', 'Independently approve period-end foreign-exchange valuation runs.'),
    ('financial_approver', 'accounting.fx_valuation.read', 'View period-end foreign-exchange valuation runs and item details.'),
    ('financial_approver', 'accounting.periods.reopen', 'Reopen an eligible closed accounting period with an audited reason.'),
    ('financial_approver', 'accounting.reconciliation.approve', 'Independently approve submitted bank and cash reconciliations.'),
    ('financial_approver', 'accounting.reconciliation.read', 'View bank and cash reconciliations.'),
    ('financial_viewer', 'accounting.currencies.read', 'View the ISO catalogue and church-enabled currencies.'),
    ('financial_viewer', 'accounting.exchange_rates.read', 'View exchange rates and revision history.'),
    ('financial_viewer', 'accounting.fiscal_year.read', 'View fiscal-year closing runs, close lines and fund net-asset mappings.'),
    ('financial_viewer', 'accounting.fx_valuation.read', 'View period-end foreign-exchange valuation runs and item details.'),
    ('treasurer', 'accounting.currencies.read', 'View the ISO catalogue and church-enabled currencies.'),
    ('treasurer', 'accounting.exchange_rates.read', 'View exchange rates and revision history.'),
    ('treasurer', 'accounting.fiscal_year.read', 'View fiscal-year closing runs, close lines and fund net-asset mappings.'),
    ('treasurer', 'accounting.fx_valuation.manage', 'Prepare, calculate, submit and generate approved FX valuation journals.'),
    ('treasurer', 'accounting.fx_valuation.read', 'View period-end foreign-exchange valuation runs and item details.'),
    ('treasurer', 'accounting.roles.read', 'View financial role assignments.'),
    ('treasurer', 'accounting.settings.read', 'View accounting settings.')
) AS v(role_code, permission_key, permission_description)
  ON r.role_code = v.role_code
WHERE NOT EXISTS (
  SELECT 1
  FROM public.church_financial_role_permissions existing
  WHERE existing.role_id = r.id
    AND existing.permission_key = v.permission_key
);

-- Expected post-reconciliation count: 139.

COMMIT;
