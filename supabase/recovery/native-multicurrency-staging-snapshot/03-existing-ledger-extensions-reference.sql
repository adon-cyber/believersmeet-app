-- ============================================================================
-- BELIEVERSMEET STAGING NATIVE MULTICURRENCY RECOVERY SNAPSHOT
-- File: 03-existing-ledger-table-extensions-reference.sql
-- Captured from Staging catalogues on 2026-12-14.
--
-- STATUS: REFERENCE ONLY. NOT AN EXECUTABLE MIGRATION.
-- This is a PARTIAL multicurrency-extension sketch for four tables owned by
-- the existing Accounting foundation. It is not a complete CREATE/ALTER dump
-- of their final Staging state. It does NOT include every pre-existing base
-- constraint, index, policy, table grant, RLS setting or non-FX trigger.
-- Those live baseline/security details are recorded separately in
-- 09-existing-accounting-security-and-catalog-diff.md and remain owned by the
-- tracked Accounting foundation migrations.
--
-- This file also intentionally does not supply historical data-backfill
-- statements. Do not run it against Staging or Production, or treat it as a
-- migration-ready delta without a full catalogue comparison.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. accounting_settings
-- ---------------------------------------------------------------------------

-- Observed final additional columns:
--   reporting_currency text NULL
--   native_multicurrency_journals_enabled boolean DEFAULT false NOT NULL

ALTER TABLE public.accounting_settings
    ADD COLUMN reporting_currency text,
    ADD COLUMN native_multicurrency_journals_enabled boolean DEFAULT false NOT NULL;

ALTER TABLE public.accounting_settings
    ADD CONSTRAINT accounting_settings_functional_currency_enabled_fk
        FOREIGN KEY (church_id, functional_currency)
        REFERENCES public.accounting_church_currencies(church_id, currency_code)
        DEFERRABLE INITIALLY DEFERRED,
    ADD CONSTRAINT accounting_settings_reporting_currency_enabled_fk
        FOREIGN KEY (church_id, reporting_currency)
        REFERENCES public.accounting_church_currencies(church_id, currency_code)
        DEFERRABLE INITIALLY DEFERRED,
    ADD CONSTRAINT accounting_settings_native_multicurrency_gate_chk
        CHECK (native_multicurrency_journals_enabled IN (true, false));

-- Observed triggers. The guard/helper definitions are in the function
-- reference package and must be installed before these triggers.
CREATE TRIGGER accounting_settings_guard_enabled_currency_trg
    BEFORE UPDATE OF functional_currency, reporting_currency
    ON public.accounting_settings
    FOR EACH ROW EXECUTE FUNCTION public.accounting_guard_enabled_currency_settings();

CREATE TRIGGER accounting_settings_seed_functional_currency_trg
    AFTER INSERT ON public.accounting_settings
    FOR EACH ROW EXECUTE FUNCTION public.accounting_seed_initial_functional_currency();

-- ---------------------------------------------------------------------------
-- 2. accounting_accounts
-- ---------------------------------------------------------------------------

-- Observed final additional columns:
--   currency_code text NOT NULL
--   is_monetary_account boolean DEFAULT false NOT NULL
--   monetary_account_kind text NULL
--
-- REQUIRED BEFORE INSTALLING NOT NULL:
-- Backfill currency_code from the owning church's initialized functional
-- currency. The original migration's exact backfill statement was not found
-- in repository history and must be independently validated before execution.

ALTER TABLE public.accounting_accounts
    ADD COLUMN currency_code text,
    ADD COLUMN is_monetary_account boolean DEFAULT false NOT NULL,
    ADD COLUMN monetary_account_kind text;

-- Placeholder is intentionally not supplied for currency_code: do not
-- backfill a live/clean database from an assumed single currency.

ALTER TABLE public.accounting_accounts
    ADD CONSTRAINT accounting_accounts_currency_enabled_fk
        FOREIGN KEY (church_id, currency_code)
        REFERENCES public.accounting_church_currencies(church_id, currency_code)
        ON DELETE RESTRICT,
    ADD CONSTRAINT accounting_accounts_currency_id_uq
        UNIQUE (church_id, id, currency_code),
    ADD CONSTRAINT accounting_accounts_monetary_asset_chk
        CHECK (
            NOT is_monetary_account
            OR (
                account_type = 'asset'
                AND normal_balance = 'debit'
                AND allow_direct_posting IS TRUE
            )
        ),
    ADD CONSTRAINT accounting_accounts_monetary_kind_chk
        CHECK (
            (
                is_monetary_account IS TRUE
                AND monetary_account_kind IS NOT NULL
                AND monetary_account_kind IN ('cash','bank','mobile_money')
            )
            OR
            (
                is_monetary_account IS FALSE
                AND monetary_account_kind IS NULL
            )
        );

CREATE INDEX accounting_accounts_church_currency_idx
    ON public.accounting_accounts (church_id, currency_code, is_active);

CREATE TRIGGER accounting_accounts_currency_guard_trg
    BEFORE INSERT OR UPDATE OF
        currency_code, is_monetary_account, monetary_account_kind,
        account_type, normal_balance, allow_direct_posting
    ON public.accounting_accounts
    FOR EACH ROW EXECUTE FUNCTION public.accounting_guard_account_currency();

-- ---------------------------------------------------------------------------
-- 3. accounting_journal_lines
-- ---------------------------------------------------------------------------

-- Observed final additional columns. The original backfill for historic
-- journal lines is not available in Git history. Do not add these NOT NULL
-- columns to a populated ledger until the functional-identity and historical
-- transaction snapshot backfill has been reconstructed and tested.

ALTER TABLE public.accounting_journal_lines
    ADD COLUMN account_currency text,
    ADD COLUMN account_debit_amount numeric(20,4),
    ADD COLUMN account_credit_amount numeric(20,4),
    ADD COLUMN account_movement_basis text,
    ADD COLUMN account_rate_basis text,
    ADD COLUMN account_rate_to_functional numeric(28,12),
    ADD COLUMN account_exchange_rate_id uuid,
    ADD COLUMN account_rate_effective_date date,
    ADD COLUMN transaction_currency text,
    ADD COLUMN transaction_debit_amount numeric(20,4),
    ADD COLUMN transaction_credit_amount numeric(20,4),
    ADD COLUMN transaction_rate_to_functional numeric(28,12),
    ADD COLUMN transaction_exchange_rate_id uuid,
    ADD COLUMN transaction_rate_effective_date date,
    ADD COLUMN transaction_reference text,
    ADD COLUMN account_position_id uuid,
    ADD COLUMN account_position_version_snapshot bigint,
    ADD COLUMN account_position_native_balance_snapshot numeric(20,4),
    ADD COLUMN account_position_functional_carrying_snapshot numeric(20,4),
    ADD COLUMN generated_fx_from_line_id uuid,
    ADD COLUMN reversal_of_line_id uuid,
    ADD COLUMN fx_valuation_item_id uuid;

ALTER TABLE public.accounting_journal_lines
    ADD CONSTRAINT accounting_journal_lines_account_currency_fk
        FOREIGN KEY (church_id, account_id, account_currency)
        REFERENCES public.accounting_accounts(church_id, id, currency_code)
        ON DELETE RESTRICT,
    ADD CONSTRAINT accounting_journal_lines_account_enabled_currency_fk
        FOREIGN KEY (church_id, account_currency)
        REFERENCES public.accounting_church_currencies(church_id, currency_code)
        ON DELETE RESTRICT,
    ADD CONSTRAINT accounting_journal_lines_account_native_amount_chk
        CHECK (
            (
                account_movement_basis = 'fx_revaluation'
                AND account_debit_amount = 0
                AND account_credit_amount = 0
            )
            OR
            (
                account_movement_basis <> 'fx_revaluation'
                AND (
                    (account_debit_amount > 0 AND account_credit_amount = 0)
                    OR
                    (account_credit_amount > 0 AND account_debit_amount = 0)
                )
            )
        ),
    ADD CONSTRAINT accounting_journal_lines_account_rate_fk
        FOREIGN KEY (church_id, account_exchange_rate_id)
        REFERENCES public.accounting_exchange_rates(church_id, id)
        ON DELETE RESTRICT,
    ADD CONSTRAINT accounting_journal_lines_fx_valuation_item_fk
        FOREIGN KEY (church_id, fx_valuation_item_id)
        REFERENCES public.accounting_fx_valuation_items(church_id, id)
        ON DELETE RESTRICT,
    ADD CONSTRAINT accounting_journal_lines_position_fk
        FOREIGN KEY (
            church_id, account_position_id, account_id, fund_id, account_currency
        )
        REFERENCES public.accounting_fx_account_fund_positions(
            church_id, id, ledger_account_id, fund_id, currency_code
        )
        ON DELETE RESTRICT,
    ADD CONSTRAINT accounting_journal_lines_position_snapshot_chk
        CHECK (
            (
                account_position_id IS NULL
                AND account_position_version_snapshot IS NULL
                AND account_position_native_balance_snapshot IS NULL
                AND account_position_functional_carrying_snapshot IS NULL
            )
            OR
            (
                account_position_id IS NOT NULL
                AND account_position_version_snapshot IS NOT NULL
                AND account_position_version_snapshot >= 0
                AND account_position_native_balance_snapshot IS NOT NULL
                AND account_position_native_balance_snapshot >= 0
                AND account_position_native_balance_snapshot::text
                    NOT IN ('NaN','Infinity','-Infinity')
                AND account_position_functional_carrying_snapshot IS NOT NULL
                AND account_position_functional_carrying_snapshot >= 0
                AND account_position_functional_carrying_snapshot::text
                    NOT IN ('NaN','Infinity','-Infinity')
            )
        ),
    ADD CONSTRAINT accounting_journal_lines_transaction_currency_fk
        FOREIGN KEY (church_id, transaction_currency)
        REFERENCES public.accounting_church_currencies(church_id, currency_code)
        ON DELETE RESTRICT,
    ADD CONSTRAINT accounting_journal_lines_transaction_fields_chk
        CHECK (
            (
                transaction_currency IS NULL
                AND transaction_debit_amount IS NULL
                AND transaction_credit_amount IS NULL
                AND transaction_rate_to_functional IS NULL
                AND transaction_exchange_rate_id IS NULL
                AND transaction_rate_effective_date IS NULL
                AND transaction_reference IS NULL
            )
            OR
            (
                transaction_currency IS NOT NULL
                AND transaction_debit_amount IS NOT NULL
                AND transaction_credit_amount IS NOT NULL
                AND transaction_rate_to_functional IS NOT NULL
                AND transaction_rate_effective_date IS NOT NULL
                AND transaction_rate_to_functional > 0
                AND transaction_rate_to_functional::text
                    NOT IN ('NaN','Infinity','-Infinity')
                AND transaction_debit_amount::text
                    NOT IN ('NaN','Infinity','-Infinity')
                AND transaction_credit_amount::text
                    NOT IN ('NaN','Infinity','-Infinity')
                AND (
                    (transaction_debit_amount > 0 AND transaction_credit_amount = 0)
                    OR
                    (transaction_credit_amount > 0 AND transaction_debit_amount = 0)
                )
            )
        ),
    ADD CONSTRAINT accounting_journal_lines_transaction_rate_fk
        FOREIGN KEY (church_id, transaction_exchange_rate_id)
        REFERENCES public.accounting_exchange_rates(church_id, id)
        ON DELETE RESTRICT;

CREATE INDEX accounting_journal_lines_native_account_idx
    ON public.accounting_journal_lines (church_id, account_id, fund_id, journal_id);

CREATE UNIQUE INDEX accounting_journal_lines_one_reversal_per_original_line_uq
    ON public.accounting_journal_lines (church_id, journal_id, reversal_of_line_id);

CREATE INDEX accounting_journal_lines_position_idx
    ON public.accounting_journal_lines (church_id, account_position_id, journal_id)
    WHERE account_position_id IS NOT NULL;

CREATE INDEX accounting_journal_lines_transaction_currency_idx
    ON public.accounting_journal_lines (church_id, transaction_currency, journal_id)
    WHERE transaction_currency IS NOT NULL;

CREATE TRIGGER accounting_journal_lines_10_native_compat_trg
    BEFORE INSERT ON public.accounting_journal_lines
    FOR EACH ROW EXECUTE FUNCTION public.accounting_guard_journal_line_functional_compat();

CREATE TRIGGER accounting_journal_lines_20_native_precision_trg
    BEFORE INSERT OR UPDATE ON public.accounting_journal_lines
    FOR EACH ROW EXECUTE FUNCTION public.accounting_validate_journal_line_native_precision();

-- ---------------------------------------------------------------------------
-- 4. accounting_journals
-- ---------------------------------------------------------------------------

-- Observed final additional column:
--   fx_valuation_run_id uuid NULL
-- The reciprocal FK requires accounting_fx_valuation_runs to exist first.

ALTER TABLE public.accounting_journals
    ADD COLUMN fx_valuation_run_id uuid;

ALTER TABLE public.accounting_journals
    ADD CONSTRAINT accounting_journals_fx_valuation_run_fk
        FOREIGN KEY (church_id, fx_valuation_run_id)
        REFERENCES public.accounting_fx_valuation_runs(church_id, id)
        ON DELETE RESTRICT;

CREATE UNIQUE INDEX accounting_journals_one_fx_valuation_journal_uq
    ON public.accounting_journals (church_id, fx_valuation_run_id)
    WHERE fx_valuation_run_id IS NOT NULL;

CREATE TRIGGER accounting_journals_fx_valuation_status_sync_trg
    AFTER UPDATE OF status ON public.accounting_journals
    FOR EACH ROW EXECUTE FUNCTION public.accounting_sync_fx_valuation_journal_status();

-- ---------------------------------------------------------------------------
-- 5. Backfill and migration-order blockers (must be resolved before executable
--    migration authoring)
-- ---------------------------------------------------------------------------
-- A. accounting_accounts.currency_code:
--    derive from each church's initialized functional currency after seeding
--    accounting_church_currencies; ensure every account row receives a value.
--
-- B. accounting_journal_lines:
--    functional-account lines need identity native snapshots; historical
--    foreign-account lines (if any) require exact source-currency, native
--    amount, rate and effective-date reconstruction. Do not assume all historic
--    rows are functional-currency rows without checking the source data.
--
-- C. FX position rows must not be manufactured from a guessed opening
--    position. They must reconcile to posted journal-line history.
--
-- D. Journal source_type check constraints in the live state also include
--    event-ticket values and 'fx_valuation'. Reconcile with the existing
--    event-ticket migration before changing the source constraint.
--
-- E. Run all constraints and trigger creation only after their referenced
--    tables, helper functions, functions and supporting keys are in place.


-- ---------------------------------------------------------------------------
-- 6. Observed existing accounting_journals source-type constraint
-- ---------------------------------------------------------------------------
-- The live Staging constraint named accounting_journals_event_ticket_source_type_chk
-- currently permits all of the following values. This constraint is shared
-- with the event-ticket workflow and must be compared with the tracked
-- event-ticket migration before it is recreated or altered in an executable
-- migration. Do not drop/re-add it without reviewing that dependency.
--
-- CHECK (source_type IN (
--   'manual',
--   'pesapal_payment',
--   'pesapal_reversal',
--   'manual_reversal',
--   'fx_valuation',
--   'event_ticket_payment',
--   'event_ticket_revenue'
-- ))
--
-- Other existing final checks remain:
--   accounting_journals_currency_chk: functional_currency IN ('UGX','USD')
--   accounting_journals_totals_currency_precision_chk: UGX zero decimals,
--     USD two decimals.
