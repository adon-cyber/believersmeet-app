-- ============================================================================
-- BELIEVERSMEET STAGING NATIVE MULTICURRENCY RECOVERY SNAPSHOT
-- File: 02-positions-and-valuation-reference.sql
-- Captured from Staging catalogues on 2026-12-14.
--
-- STATUS: REFERENCE ONLY. NOT AN EXECUTABLE MIGRATION.
-- This normalized DDL represents the observed final table state. It is not the
-- original migration and it does not include any original data backfill.
-- Do not run this file against Staging or Production.
--
-- Depends on 01-currency-and-fx-configuration-reference.sql and the existing
-- accounting foundation tables, including accounts, funds, periods, journals
-- and journal lines. The reciprocal accounting_journals.fx_valuation_run_id
-- FK belongs with the extension of accounting_journals in a later reference.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Internal account/fund native-currency position ledger
-- ---------------------------------------------------------------------------

CREATE TABLE public.accounting_fx_account_fund_positions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    church_id uuid NOT NULL,
    ledger_account_id uuid NOT NULL,
    fund_id uuid NOT NULL,
    currency_code text NOT NULL,
    native_balance numeric(20,4) DEFAULT 0 NOT NULL,
    functional_carrying_amount numeric(20,4) DEFAULT 0 NOT NULL,
    position_version bigint DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    updated_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT accounting_fx_account_fund_positions_pkey PRIMARY KEY (id),
    CONSTRAINT accounting_fx_positions_account_currency_fk
        FOREIGN KEY (church_id, ledger_account_id, currency_code)
        REFERENCES public.accounting_accounts(church_id, id, currency_code)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_positions_account_fund_currency_uq
        UNIQUE (church_id, ledger_account_id, fund_id, currency_code),
    CONSTRAINT accounting_fx_positions_carrying_finite_chk
        CHECK (
            functional_carrying_amount >= 0
            AND functional_carrying_amount::text NOT IN ('NaN', 'Infinity', '-Infinity')
        ),
    CONSTRAINT accounting_fx_positions_church_fk
        FOREIGN KEY (church_id) REFERENCES public.churches(id)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_positions_church_id_uq UNIQUE (church_id, id),
    CONSTRAINT accounting_fx_positions_currency_enabled_fk
        FOREIGN KEY (church_id, currency_code)
        REFERENCES public.accounting_church_currencies(church_id, currency_code)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_positions_fund_fk
        FOREIGN KEY (church_id, fund_id)
        REFERENCES public.accounting_funds(church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_positions_line_identity_uq
        UNIQUE (church_id, id, ledger_account_id, fund_id, currency_code),
    CONSTRAINT accounting_fx_positions_native_finite_chk
        CHECK (
            native_balance >= 0
            AND native_balance::text NOT IN ('NaN', 'Infinity', '-Infinity')
        ),
    CONSTRAINT accounting_fx_positions_version_chk
        CHECK (position_version >= 0)
);

CREATE INDEX accounting_fx_positions_church_fund_idx
    ON public.accounting_fx_account_fund_positions
       (church_id, fund_id, ledger_account_id);

ALTER TABLE public.accounting_fx_account_fund_positions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_fx_account_fund_positions FORCE ROW LEVEL SECURITY;

-- Intentionally no row policies and no direct table privileges for anon,
-- authenticated, or service_role in the inspected Staging state.
REVOKE ALL ON TABLE public.accounting_fx_account_fund_positions
    FROM PUBLIC, anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2. Period-end FX valuation runs
-- ---------------------------------------------------------------------------

CREATE TABLE public.accounting_fx_valuation_runs (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    church_id uuid NOT NULL,
    accounting_period_id uuid NOT NULL,
    valuation_date date NOT NULL,
    functional_currency text NOT NULL,
    status text DEFAULT 'draft'::text NOT NULL,
    revision integer NOT NULL,
    prepared_by uuid NOT NULL,
    submitted_by uuid,
    approved_by uuid,
    generated_journal_id uuid,
    reversal_journal_id uuid,
    supersedes_run_id uuid,
    superseded_by_run_id uuid,
    reason text NOT NULL,
    calculated_at timestamp with time zone,
    calculated_by uuid,
    submitted_at timestamp with time zone,
    approved_at timestamp with time zone,
    posted_at timestamp with time zone,
    cancelled_at timestamp with time zone,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    updated_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT accounting_fx_valuation_runs_approved_by_fk
        FOREIGN KEY (approved_by) REFERENCES auth.users(id) ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_valuation_runs_calculated_by_fk
        FOREIGN KEY (calculated_by) REFERENCES auth.users(id) ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_valuation_runs_church_id_uq UNIQUE (church_id, id),
    CONSTRAINT accounting_fx_valuation_runs_currency_fk
        FOREIGN KEY (church_id, functional_currency)
        REFERENCES public.accounting_church_currencies(church_id, currency_code)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_valuation_runs_generated_journal_fk
        FOREIGN KEY (church_id, generated_journal_id)
        REFERENCES public.accounting_journals(church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_valuation_runs_period_fk
        FOREIGN KEY (church_id, accounting_period_id)
        REFERENCES public.accounting_periods(church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_valuation_runs_pkey PRIMARY KEY (id),
    CONSTRAINT accounting_fx_valuation_runs_prepared_by_fk
        FOREIGN KEY (prepared_by) REFERENCES auth.users(id) ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_valuation_runs_reason_chk
        CHECK (length(btrim(reason)) BETWEEN 10 AND 500),
    CONSTRAINT accounting_fx_valuation_runs_reversal_journal_fk
        FOREIGN KEY (church_id, reversal_journal_id)
        REFERENCES public.accounting_journals(church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_valuation_runs_revision_chk
        CHECK (revision > 0),
    CONSTRAINT accounting_fx_valuation_runs_revision_uq
        UNIQUE (church_id, accounting_period_id, revision),
    CONSTRAINT accounting_fx_valuation_runs_state_timestamps_chk
        CHECK (
            (
                status NOT IN (
                    'calculated','submitted','approved','journal_created',
                    'posted','no_adjustment','reversed','superseded'
                )
                OR calculated_at IS NOT NULL
            )
            AND
            (
                status NOT IN (
                    'submitted','approved','journal_created','posted',
                    'no_adjustment','reversed','superseded'
                )
                OR (submitted_at IS NOT NULL AND submitted_by IS NOT NULL)
            )
            AND
            (
                status NOT IN (
                    'approved','journal_created','posted','no_adjustment',
                    'reversed','superseded'
                )
                OR (
                    approved_at IS NOT NULL
                    AND approved_by IS NOT NULL
                    AND approved_by <> prepared_by
                    AND approved_by <> submitted_by
                )
            )
            AND
            (
                status NOT IN ('posted','no_adjustment','reversed','superseded')
                OR posted_at IS NOT NULL
            )
            AND (status <> 'cancelled' OR cancelled_at IS NOT NULL)
            AND (status <> 'reversed' OR reversal_journal_id IS NOT NULL)
            AND (status <> 'superseded' OR superseded_by_run_id IS NOT NULL)
        ),
    CONSTRAINT accounting_fx_valuation_runs_status_chk
        CHECK (status IN (
            'draft','calculated','submitted','approved','journal_created',
            'posted','no_adjustment','reversed','superseded','cancelled'
        )),
    CONSTRAINT accounting_fx_valuation_runs_submitted_by_fk
        FOREIGN KEY (submitted_by) REFERENCES auth.users(id) ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_valuation_runs_superseded_by_fk
        FOREIGN KEY (church_id, superseded_by_run_id)
        REFERENCES public.accounting_fx_valuation_runs(church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_valuation_runs_supersedes_fk
        FOREIGN KEY (church_id, supersedes_run_id)
        REFERENCES public.accounting_fx_valuation_runs(church_id, id)
        ON DELETE RESTRICT
);

CREATE INDEX accounting_fx_valuation_runs_church_status_idx
    ON public.accounting_fx_valuation_runs (church_id, status, created_at DESC);

CREATE UNIQUE INDEX accounting_fx_valuation_runs_one_active_child_uq
    ON public.accounting_fx_valuation_runs (church_id, supersedes_run_id)
    WHERE supersedes_run_id IS NOT NULL AND status <> 'cancelled';

CREATE UNIQUE INDEX accounting_fx_valuation_runs_one_current_posted_period_uq
    ON public.accounting_fx_valuation_runs (church_id, accounting_period_id)
    WHERE status IN ('posted', 'no_adjustment');

CREATE UNIQUE INDEX accounting_fx_valuation_runs_one_inflight_period_uq
    ON public.accounting_fx_valuation_runs (church_id, accounting_period_id)
    WHERE status IN ('draft','calculated','submitted','approved','journal_created');

ALTER TABLE public.accounting_fx_valuation_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_fx_valuation_runs FORCE ROW LEVEL SECURITY;

CREATE POLICY accounting_fx_valuation_runs_financial_read
    ON public.accounting_fx_valuation_runs
    AS PERMISSIVE FOR SELECT TO authenticated
    USING (public.has_church_financial_permission(
        church_id, 'accounting.fx_valuation.read'
    ));

REVOKE ALL ON TABLE public.accounting_fx_valuation_runs
    FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_fx_valuation_runs TO authenticated;

-- ---------------------------------------------------------------------------
-- 3. Immutable valuation item snapshots
-- ---------------------------------------------------------------------------

CREATE TABLE public.accounting_fx_valuation_items (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    church_id uuid NOT NULL,
    valuation_run_id uuid NOT NULL,
    position_id uuid NOT NULL,
    position_version_snapshot bigint NOT NULL,
    ledger_account_id uuid NOT NULL,
    fund_id uuid NOT NULL,
    currency_code text NOT NULL,
    native_balance numeric(20,4) NOT NULL,
    functional_carrying_amount numeric(20,4) NOT NULL,
    unrealized_gain_account_id uuid NOT NULL,
    unrealized_loss_account_id uuid NOT NULL,
    closing_rate_id uuid NOT NULL,
    closing_rate_snapshot numeric(28,12) NOT NULL,
    closing_rate_effective_date date NOT NULL,
    target_functional_amount numeric(20,4) NOT NULL,
    adjustment_amount numeric(20,4) NOT NULL,
    generated_journal_line_id uuid,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT accounting_fx_valuation_items_amounts_chk
        CHECK (
            target_functional_amount >= 0
            AND target_functional_amount::text NOT IN ('NaN','Infinity','-Infinity')
            AND adjustment_amount::text NOT IN ('NaN','Infinity','-Infinity')
        ),
    CONSTRAINT accounting_fx_valuation_items_carrying_chk
        CHECK (
            functional_carrying_amount >= 0
            AND functional_carrying_amount::text NOT IN ('NaN','Infinity','-Infinity')
        ),
    CONSTRAINT accounting_fx_valuation_items_church_id_uq UNIQUE (church_id, id),
    CONSTRAINT accounting_fx_valuation_items_generated_line_fk
        FOREIGN KEY (church_id, generated_journal_line_id)
        REFERENCES public.accounting_journal_lines(church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_valuation_items_native_chk
        CHECK (
            native_balance > 0
            AND native_balance::text NOT IN ('NaN','Infinity','-Infinity')
        ),
    CONSTRAINT accounting_fx_valuation_items_pkey PRIMARY KEY (id),
    CONSTRAINT accounting_fx_valuation_items_position_fk
        FOREIGN KEY (church_id, position_id, ledger_account_id, fund_id, currency_code)
        REFERENCES public.accounting_fx_account_fund_positions
            (church_id, id, ledger_account_id, fund_id, currency_code)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_valuation_items_rate_chk
        CHECK (
            closing_rate_snapshot > 0
            AND closing_rate_snapshot::text NOT IN ('NaN','Infinity','-Infinity')
        ),
    CONSTRAINT accounting_fx_valuation_items_rate_fk
        FOREIGN KEY (church_id, closing_rate_id)
        REFERENCES public.accounting_exchange_rates(church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_valuation_items_revision_dimension_uq
        UNIQUE (church_id, valuation_run_id, position_id),
    CONSTRAINT accounting_fx_valuation_items_run_fk
        FOREIGN KEY (church_id, valuation_run_id)
        REFERENCES public.accounting_fx_valuation_runs(church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_valuation_items_unrealized_gain_fk
        FOREIGN KEY (church_id, unrealized_gain_account_id)
        REFERENCES public.accounting_accounts(church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_valuation_items_unrealized_loss_fk
        FOREIGN KEY (church_id, unrealized_loss_account_id)
        REFERENCES public.accounting_accounts(church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_valuation_items_version_chk
        CHECK (position_version_snapshot >= 0)
);

CREATE UNIQUE INDEX accounting_fx_valuation_items_generated_line_uq
    ON public.accounting_fx_valuation_items (church_id, generated_journal_line_id)
    WHERE generated_journal_line_id IS NOT NULL;

ALTER TABLE public.accounting_fx_valuation_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_fx_valuation_items FORCE ROW LEVEL SECURITY;

CREATE POLICY accounting_fx_valuation_items_financial_read
    ON public.accounting_fx_valuation_items
    AS PERMISSIVE FOR SELECT TO authenticated
    USING (public.has_church_financial_permission(
        church_id, 'accounting.fx_valuation.read'
    ));

REVOKE ALL ON TABLE public.accounting_fx_valuation_items
    FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_fx_valuation_items TO authenticated;

-- ---------------------------------------------------------------------------
-- 4. Observed triggers (requires helper functions from a separate snapshot)
-- ---------------------------------------------------------------------------

CREATE TRIGGER accounting_fx_positions_guard_trg
    BEFORE INSERT OR UPDATE ON public.accounting_fx_account_fund_positions
    FOR EACH ROW EXECUTE FUNCTION public.accounting_guard_fx_position();

CREATE TRIGGER accounting_fx_positions_updated_at_trg
    BEFORE UPDATE ON public.accounting_fx_account_fund_positions
    FOR EACH ROW EXECUTE FUNCTION public.accounting_set_updated_at();

CREATE TRIGGER accounting_fx_valuation_runs_mutation_guard_trg
    BEFORE DELETE OR UPDATE ON public.accounting_fx_valuation_runs
    FOR EACH ROW EXECUTE FUNCTION public.accounting_guard_fx_valuation_run_mutation();

CREATE TRIGGER accounting_fx_valuation_items_mutation_guard_trg
    BEFORE INSERT OR DELETE OR UPDATE ON public.accounting_fx_valuation_items
    FOR EACH ROW EXECUTE FUNCTION public.accounting_guard_fx_valuation_item_mutation();

-- ---------------------------------------------------------------------------
-- 5. Observed access model
-- ---------------------------------------------------------------------------
-- accounting_fx_account_fund_positions: no policies and no direct table grants.
-- accounting_fx_valuation_runs/items: authenticated SELECT only, filtered by
-- accounting.fx_valuation.read. No anon or direct write grants were observed.
