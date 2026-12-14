-- BELIEVERSMEET: LIVE STAGING MULTICURRENCY SOURCE RECOVERY SNAPSHOT
-- Captured: 2026-12-14
-- Project: namosoubpvwbspuczzqj
--
-- IMPORTANT:
-- This is a forensic source-recovery snapshot, NOT an executable migration.
-- It records the definitions observed in live Staging so the missing historical
-- migration can be reconstructed and reviewed. It deliberately does not contain
-- a historical-data backfill strategy or migration-order adjustments.
-- Do NOT run this file with supabase db push or against any live database.
--
-- Existing tracked migrations include:
--   20261125100000_accounting_currency_catalogue.sql
--   20261213202455_accounting_native_multicurrency_feature_gate.sql
--   20261214113000_accounting_native_multicurrency_audit_actions.sql
-- This snapshot preserves the supporting schema and related live function
-- definitions found outside the tracked migration source.
--
-- This was generated exclusively from read-only Staging catalog queries.

SET search_path TO public, pg_catalog;

-- ============================================================================
-- A. SUPPORT TABLE DEFINITIONS (CURRENT STAGING SHAPE)
-- ============================================================================

-- Table: public.accounting_church_currencies; owner=postgres; RLS=true; FORCE RLS=true
CREATE TABLE public.accounting_church_currencies (
    "church_id" uuid NOT NULL,
    "currency_code" text NOT NULL,
    "is_enabled" boolean DEFAULT true NOT NULL,
    "enabled_by" uuid,
    "enabled_at" timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    "disabled_by" uuid,
    "disabled_at" timestamp with time zone,
    "disabled_reason" text,
    "created_at" timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT "accounting_church_currencies_catalog_fk" FOREIGN KEY (currency_code) REFERENCES accounting_currency_catalog(currency_code) ON DELETE RESTRICT,
    CONSTRAINT "accounting_church_currencies_church_fk" FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_church_currencies_disabled_by_fk" FOREIGN KEY (disabled_by) REFERENCES auth.users(id) ON DELETE SET NULL,
    CONSTRAINT "accounting_church_currencies_enabled_by_fk" FOREIGN KEY (enabled_by) REFERENCES auth.users(id) ON DELETE SET NULL,
    CONSTRAINT "accounting_church_currencies_pk" PRIMARY KEY (church_id, currency_code),
    CONSTRAINT "accounting_church_currencies_state_chk" CHECK ((((is_enabled IS TRUE) AND (disabled_by IS NULL) AND (disabled_at IS NULL) AND (disabled_reason IS NULL)) OR ((is_enabled IS FALSE) AND (disabled_at IS NOT NULL) AND ((length(btrim(COALESCE(disabled_reason, ''::text))) >= 10) AND (length(btrim(COALESCE(disabled_reason, ''::text))) <= 500)))))
);
CREATE INDEX accounting_church_currencies_enabled_idx ON public.accounting_church_currencies USING btree (church_id, currency_code) WHERE (is_enabled IS TRUE);
ALTER TABLE public.accounting_church_currencies ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_church_currencies FORCE ROW LEVEL SECURITY;

-- Table: public.accounting_exchange_rates; owner=postgres; RLS=true; FORCE RLS=true
CREATE TABLE public.accounting_exchange_rates (
    "id" uuid DEFAULT gen_random_uuid() NOT NULL,
    "church_id" uuid NOT NULL,
    "base_currency" text NOT NULL,
    "quote_currency" text NOT NULL,
    "effective_date" date NOT NULL,
    "rate_type" text NOT NULL,
    "rate_value" numeric(28,12) NOT NULL,
    "rate_source" text NOT NULL,
    "source_reference" text,
    "notes" text,
    "revision_no" integer DEFAULT 1 NOT NULL,
    "supersedes_rate_id" uuid,
    "change_reason" text,
    "status" text DEFAULT 'draft'::text NOT NULL,
    "created_by" uuid NOT NULL,
    "created_at" timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    "approved_by" uuid,
    "approved_at" timestamp with time zone,
    "updated_at" timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT "accounting_exchange_rates_approval_chk" CHECK ((((status = 'draft'::text) AND (approved_by IS NULL) AND (approved_at IS NULL)) OR ((status = 'approved'::text) AND (approved_by IS NOT NULL) AND (approved_at IS NOT NULL) AND (approved_by IS DISTINCT FROM created_by)))),
    CONSTRAINT "accounting_exchange_rates_approved_by_fk" FOREIGN KEY (approved_by) REFERENCES auth.users(id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_exchange_rates_base_enabled_fk" FOREIGN KEY (church_id, base_currency) REFERENCES accounting_church_currencies(church_id, currency_code) ON DELETE RESTRICT,
    CONSTRAINT "accounting_exchange_rates_church_fk" FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_exchange_rates_church_id_uq" UNIQUE (church_id, id),
    CONSTRAINT "accounting_exchange_rates_created_by_fk" FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_exchange_rates_notes_chk" CHECK (((notes IS NULL) OR (length(notes) <= 2000))),
    CONSTRAINT "accounting_exchange_rates_pair_chk" CHECK ((base_currency <> quote_currency)),
    CONSTRAINT "accounting_exchange_rates_parent_fk" FOREIGN KEY (church_id, supersedes_rate_id) REFERENCES accounting_exchange_rates(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_exchange_rates_pkey" PRIMARY KEY (id),
    CONSTRAINT "accounting_exchange_rates_quote_enabled_fk" FOREIGN KEY (church_id, quote_currency) REFERENCES accounting_church_currencies(church_id, currency_code) ON DELETE RESTRICT,
    CONSTRAINT "accounting_exchange_rates_reason_chk" CHECK (((change_reason IS NULL) OR ((length(btrim(change_reason)) >= 10) AND (length(btrim(change_reason)) <= 500)))),
    CONSTRAINT "accounting_exchange_rates_reference_chk" CHECK (((source_reference IS NULL) OR (length(source_reference) <= 500))),
    CONSTRAINT "accounting_exchange_rates_revision_chk" CHECK ((((supersedes_rate_id IS NULL) AND (revision_no = 1)) OR ((supersedes_rate_id IS NOT NULL) AND (revision_no > 1)))),
    CONSTRAINT "accounting_exchange_rates_revision_uq" UNIQUE (church_id, base_currency, quote_currency, effective_date, rate_type, revision_no),
    CONSTRAINT "accounting_exchange_rates_source_chk" CHECK (((length(btrim(rate_source)) >= 2) AND (length(btrim(rate_source)) <= 100))),
    CONSTRAINT "accounting_exchange_rates_status_chk" CHECK ((status = ANY (ARRAY['draft'::text, 'approved'::text]))),
    CONSTRAINT "accounting_exchange_rates_type_chk" CHECK ((rate_type = ANY (ARRAY['spot'::text, 'closing'::text, 'historical'::text]))),
    CONSTRAINT "accounting_exchange_rates_value_chk" CHECK (((rate_value > (0)::numeric) AND ((rate_value)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))))
);
CREATE INDEX accounting_exchange_rates_lookup_idx ON public.accounting_exchange_rates USING btree (church_id, base_currency, quote_currency, rate_type, effective_date DESC, revision_no DESC) WHERE (status = 'approved'::text);
CREATE UNIQUE INDEX accounting_exchange_rates_one_child_uq ON public.accounting_exchange_rates USING btree (church_id, supersedes_rate_id) WHERE (supersedes_rate_id IS NOT NULL);
CREATE UNIQUE INDEX accounting_exchange_rates_one_root_uq ON public.accounting_exchange_rates USING btree (church_id, base_currency, quote_currency, effective_date, rate_type) WHERE (supersedes_rate_id IS NULL);
ALTER TABLE public.accounting_exchange_rates ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_exchange_rates FORCE ROW LEVEL SECURITY;

-- Table: public.accounting_fx_account_config; owner=postgres; RLS=true; FORCE RLS=true
CREATE TABLE public.accounting_fx_account_config (
    "church_id" uuid NOT NULL,
    "fund_id" uuid NOT NULL,
    "realized_gain_account_id" uuid NOT NULL,
    "realized_loss_account_id" uuid NOT NULL,
    "unrealized_gain_account_id" uuid NOT NULL,
    "unrealized_loss_account_id" uuid NOT NULL,
    "configured_by" uuid NOT NULL,
    "configured_at" timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT "accounting_fx_account_config_configured_by_fk" FOREIGN KEY (configured_by) REFERENCES auth.users(id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_account_config_distinct_chk" CHECK (((realized_gain_account_id <> realized_loss_account_id) AND (realized_gain_account_id <> unrealized_gain_account_id) AND (realized_gain_account_id <> unrealized_loss_account_id) AND (realized_loss_account_id <> unrealized_gain_account_id) AND (realized_loss_account_id <> unrealized_loss_account_id) AND (unrealized_gain_account_id <> unrealized_loss_account_id))),
    CONSTRAINT "accounting_fx_account_config_fund_fk" FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_account_config_pk" PRIMARY KEY (church_id, fund_id),
    CONSTRAINT "accounting_fx_account_config_realized_gain_fk" FOREIGN KEY (church_id, realized_gain_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_account_config_realized_loss_fk" FOREIGN KEY (church_id, realized_loss_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_account_config_unrealized_gain_fk" FOREIGN KEY (church_id, unrealized_gain_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_account_config_unrealized_loss_fk" FOREIGN KEY (church_id, unrealized_loss_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT
);
ALTER TABLE public.accounting_fx_account_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_fx_account_config FORCE ROW LEVEL SECURITY;

-- Table: public.accounting_fx_account_fund_positions; owner=postgres; RLS=true; FORCE RLS=true
CREATE TABLE public.accounting_fx_account_fund_positions (
    "id" uuid DEFAULT gen_random_uuid() NOT NULL,
    "church_id" uuid NOT NULL,
    "ledger_account_id" uuid NOT NULL,
    "fund_id" uuid NOT NULL,
    "currency_code" text NOT NULL,
    "native_balance" numeric(20,4) DEFAULT 0 NOT NULL,
    "functional_carrying_amount" numeric(20,4) DEFAULT 0 NOT NULL,
    "position_version" bigint DEFAULT 0 NOT NULL,
    "created_at" timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT "accounting_fx_account_fund_positions_pkey" PRIMARY KEY (id),
    CONSTRAINT "accounting_fx_positions_account_currency_fk" FOREIGN KEY (church_id, ledger_account_id, currency_code) REFERENCES accounting_accounts(church_id, id, currency_code) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_positions_account_fund_currency_uq" UNIQUE (church_id, ledger_account_id, fund_id, currency_code),
    CONSTRAINT "accounting_fx_positions_carrying_finite_chk" CHECK (((functional_carrying_amount >= (0)::numeric) AND ((functional_carrying_amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))),
    CONSTRAINT "accounting_fx_positions_church_fk" FOREIGN KEY (church_id) REFERENCES churches(id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_positions_church_id_uq" UNIQUE (church_id, id),
    CONSTRAINT "accounting_fx_positions_currency_enabled_fk" FOREIGN KEY (church_id, currency_code) REFERENCES accounting_church_currencies(church_id, currency_code) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_positions_fund_fk" FOREIGN KEY (church_id, fund_id) REFERENCES accounting_funds(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_positions_line_identity_uq" UNIQUE (church_id, id, ledger_account_id, fund_id, currency_code),
    CONSTRAINT "accounting_fx_positions_native_finite_chk" CHECK (((native_balance >= (0)::numeric) AND ((native_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))),
    CONSTRAINT "accounting_fx_positions_version_chk" CHECK ((position_version >= 0))
);
CREATE INDEX accounting_fx_positions_church_fund_idx ON public.accounting_fx_account_fund_positions USING btree (church_id, fund_id, ledger_account_id);
ALTER TABLE public.accounting_fx_account_fund_positions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_fx_account_fund_positions FORCE ROW LEVEL SECURITY;

-- Table: public.accounting_fx_valuation_items; owner=postgres; RLS=true; FORCE RLS=true
CREATE TABLE public.accounting_fx_valuation_items (
    "id" uuid DEFAULT gen_random_uuid() NOT NULL,
    "church_id" uuid NOT NULL,
    "valuation_run_id" uuid NOT NULL,
    "position_id" uuid NOT NULL,
    "position_version_snapshot" bigint NOT NULL,
    "ledger_account_id" uuid NOT NULL,
    "fund_id" uuid NOT NULL,
    "currency_code" text NOT NULL,
    "native_balance" numeric(20,4) NOT NULL,
    "functional_carrying_amount" numeric(20,4) NOT NULL,
    "unrealized_gain_account_id" uuid NOT NULL,
    "unrealized_loss_account_id" uuid NOT NULL,
    "closing_rate_id" uuid NOT NULL,
    "closing_rate_snapshot" numeric(28,12) NOT NULL,
    "closing_rate_effective_date" date NOT NULL,
    "target_functional_amount" numeric(20,4) NOT NULL,
    "adjustment_amount" numeric(20,4) NOT NULL,
    "generated_journal_line_id" uuid,
    "created_at" timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT "accounting_fx_valuation_items_amounts_chk" CHECK (((target_functional_amount >= (0)::numeric) AND ((target_functional_amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND ((adjustment_amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))),
    CONSTRAINT "accounting_fx_valuation_items_carrying_chk" CHECK (((functional_carrying_amount >= (0)::numeric) AND ((functional_carrying_amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))),
    CONSTRAINT "accounting_fx_valuation_items_church_id_uq" UNIQUE (church_id, id),
    CONSTRAINT "accounting_fx_valuation_items_generated_line_fk" FOREIGN KEY (church_id, generated_journal_line_id) REFERENCES accounting_journal_lines(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_valuation_items_native_chk" CHECK (((native_balance > (0)::numeric) AND ((native_balance)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))),
    CONSTRAINT "accounting_fx_valuation_items_pkey" PRIMARY KEY (id),
    CONSTRAINT "accounting_fx_valuation_items_position_fk" FOREIGN KEY (church_id, position_id, ledger_account_id, fund_id, currency_code) REFERENCES accounting_fx_account_fund_positions(church_id, id, ledger_account_id, fund_id, currency_code) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_valuation_items_rate_chk" CHECK (((closing_rate_snapshot > (0)::numeric) AND ((closing_rate_snapshot)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))),
    CONSTRAINT "accounting_fx_valuation_items_rate_fk" FOREIGN KEY (church_id, closing_rate_id) REFERENCES accounting_exchange_rates(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_valuation_items_revision_dimension_uq" UNIQUE (church_id, valuation_run_id, position_id),
    CONSTRAINT "accounting_fx_valuation_items_run_fk" FOREIGN KEY (church_id, valuation_run_id) REFERENCES accounting_fx_valuation_runs(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_valuation_items_unrealized_gain_fk" FOREIGN KEY (church_id, unrealized_gain_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_valuation_items_unrealized_loss_fk" FOREIGN KEY (church_id, unrealized_loss_account_id) REFERENCES accounting_accounts(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_valuation_items_version_chk" CHECK ((position_version_snapshot >= 0))
);
CREATE UNIQUE INDEX accounting_fx_valuation_items_generated_line_uq ON public.accounting_fx_valuation_items USING btree (church_id, generated_journal_line_id) WHERE (generated_journal_line_id IS NOT NULL);
ALTER TABLE public.accounting_fx_valuation_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_fx_valuation_items FORCE ROW LEVEL SECURITY;

-- Table: public.accounting_fx_valuation_runs; owner=postgres; RLS=true; FORCE RLS=true
CREATE TABLE public.accounting_fx_valuation_runs (
    "id" uuid DEFAULT gen_random_uuid() NOT NULL,
    "church_id" uuid NOT NULL,
    "accounting_period_id" uuid NOT NULL,
    "valuation_date" date NOT NULL,
    "functional_currency" text NOT NULL,
    "status" text DEFAULT 'draft'::text NOT NULL,
    "revision" integer NOT NULL,
    "prepared_by" uuid NOT NULL,
    "submitted_by" uuid,
    "approved_by" uuid,
    "generated_journal_id" uuid,
    "reversal_journal_id" uuid,
    "supersedes_run_id" uuid,
    "superseded_by_run_id" uuid,
    "reason" text NOT NULL,
    "calculated_at" timestamp with time zone,
    "calculated_by" uuid,
    "submitted_at" timestamp with time zone,
    "approved_at" timestamp with time zone,
    "posted_at" timestamp with time zone,
    "cancelled_at" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT "accounting_fx_valuation_runs_approved_by_fk" FOREIGN KEY (approved_by) REFERENCES auth.users(id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_valuation_runs_calculated_by_fk" FOREIGN KEY (calculated_by) REFERENCES auth.users(id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_valuation_runs_church_id_uq" UNIQUE (church_id, id),
    CONSTRAINT "accounting_fx_valuation_runs_currency_fk" FOREIGN KEY (church_id, functional_currency) REFERENCES accounting_church_currencies(church_id, currency_code) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_valuation_runs_generated_journal_fk" FOREIGN KEY (church_id, generated_journal_id) REFERENCES accounting_journals(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_valuation_runs_period_fk" FOREIGN KEY (church_id, accounting_period_id) REFERENCES accounting_periods(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_valuation_runs_pkey" PRIMARY KEY (id),
    CONSTRAINT "accounting_fx_valuation_runs_prepared_by_fk" FOREIGN KEY (prepared_by) REFERENCES auth.users(id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_valuation_runs_reason_chk" CHECK (((length(btrim(reason)) >= 10) AND (length(btrim(reason)) <= 500))),
    CONSTRAINT "accounting_fx_valuation_runs_reversal_journal_fk" FOREIGN KEY (church_id, reversal_journal_id) REFERENCES accounting_journals(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_valuation_runs_revision_chk" CHECK ((revision > 0)),
    CONSTRAINT "accounting_fx_valuation_runs_revision_uq" UNIQUE (church_id, accounting_period_id, revision),
    CONSTRAINT "accounting_fx_valuation_runs_state_timestamps_chk" CHECK ((((status <> ALL (ARRAY['calculated'::text, 'submitted'::text, 'approved'::text, 'journal_created'::text, 'posted'::text, 'no_adjustment'::text, 'reversed'::text, 'superseded'::text])) OR (calculated_at IS NOT NULL)) AND ((status <> ALL (ARRAY['submitted'::text, 'approved'::text, 'journal_created'::text, 'posted'::text, 'no_adjustment'::text, 'reversed'::text, 'superseded'::text])) OR ((submitted_at IS NOT NULL) AND (submitted_by IS NOT NULL))) AND ((status <> ALL (ARRAY['approved'::text, 'journal_created'::text, 'posted'::text, 'no_adjustment'::text, 'reversed'::text, 'superseded'::text])) OR ((approved_at IS NOT NULL) AND (approved_by IS NOT NULL) AND (approved_by <> prepared_by) AND (approved_by <> submitted_by))) AND ((status <> ALL (ARRAY['posted'::text, 'no_adjustment'::text, 'reversed'::text, 'superseded'::text])) OR (posted_at IS NOT NULL)) AND ((status <> 'cancelled'::text) OR (cancelled_at IS NOT NULL)) AND ((status <> 'reversed'::text) OR (reversal_journal_id IS NOT NULL)) AND ((status <> 'superseded'::text) OR (superseded_by_run_id IS NOT NULL)))),
    CONSTRAINT "accounting_fx_valuation_runs_status_chk" CHECK ((status = ANY (ARRAY['draft'::text, 'calculated'::text, 'submitted'::text, 'approved'::text, 'journal_created'::text, 'posted'::text, 'no_adjustment'::text, 'reversed'::text, 'superseded'::text, 'cancelled'::text]))),
    CONSTRAINT "accounting_fx_valuation_runs_submitted_by_fk" FOREIGN KEY (submitted_by) REFERENCES auth.users(id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_valuation_runs_superseded_by_fk" FOREIGN KEY (church_id, superseded_by_run_id) REFERENCES accounting_fx_valuation_runs(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT "accounting_fx_valuation_runs_supersedes_fk" FOREIGN KEY (church_id, supersedes_run_id) REFERENCES accounting_fx_valuation_runs(church_id, id) ON DELETE RESTRICT
);
CREATE INDEX accounting_fx_valuation_runs_church_status_idx ON public.accounting_fx_valuation_runs USING btree (church_id, status, created_at DESC);
CREATE UNIQUE INDEX accounting_fx_valuation_runs_one_active_child_uq ON public.accounting_fx_valuation_runs USING btree (church_id, supersedes_run_id) WHERE ((supersedes_run_id IS NOT NULL) AND (status <> 'cancelled'::text));
CREATE UNIQUE INDEX accounting_fx_valuation_runs_one_current_posted_period_uq ON public.accounting_fx_valuation_runs USING btree (church_id, accounting_period_id) WHERE (status = ANY (ARRAY['posted'::text, 'no_adjustment'::text]));
CREATE UNIQUE INDEX accounting_fx_valuation_runs_one_inflight_period_uq ON public.accounting_fx_valuation_runs USING btree (church_id, accounting_period_id) WHERE (status = ANY (ARRAY['draft'::text, 'calculated'::text, 'submitted'::text, 'approved'::text, 'journal_created'::text]));
ALTER TABLE public.accounting_fx_valuation_runs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_fx_valuation_runs FORCE ROW LEVEL SECURITY;


-- ============================================================================
-- B. MULTICURRENCY COLUMNS OBSERVED ON EXISTING LEDGER TABLES
-- These are column declarations only. The recoverable migration must apply
-- suitable historical-data backfills before setting mandatory columns NOT NULL.
-- ============================================================================

-- accounting_accounts
-- ALTER TABLE public.accounting_accounts ADD COLUMN "currency_code" text NOT NULL;
-- ALTER TABLE public.accounting_accounts ADD COLUMN "is_monetary_account" boolean DEFAULT false NOT NULL;
-- ALTER TABLE public.accounting_accounts ADD COLUMN "monetary_account_kind" text;

-- accounting_journal_lines
-- ALTER TABLE public.accounting_journal_lines ADD COLUMN "account_currency" text NOT NULL;
-- ALTER TABLE public.accounting_journal_lines ADD COLUMN "account_debit_amount" numeric(20,4) NOT NULL;
-- ALTER TABLE public.accounting_journal_lines ADD COLUMN "account_credit_amount" numeric(20,4) NOT NULL;
-- ALTER TABLE public.accounting_journal_lines ADD COLUMN "account_movement_basis" text NOT NULL;
-- ALTER TABLE public.accounting_journal_lines ADD COLUMN "account_rate_basis" text NOT NULL;
-- ALTER TABLE public.accounting_journal_lines ADD COLUMN "account_rate_to_functional" numeric(28,12) NOT NULL;
-- ALTER TABLE public.accounting_journal_lines ADD COLUMN "account_exchange_rate_id" uuid;
-- ALTER TABLE public.accounting_journal_lines ADD COLUMN "account_rate_effective_date" date NOT NULL;
-- ALTER TABLE public.accounting_journal_lines ADD COLUMN "transaction_currency" text;
-- ALTER TABLE public.accounting_journal_lines ADD COLUMN "transaction_debit_amount" numeric(20,4);
-- ALTER TABLE public.accounting_journal_lines ADD COLUMN "transaction_credit_amount" numeric(20,4);
-- ALTER TABLE public.accounting_journal_lines ADD COLUMN "transaction_rate_to_functional" numeric(28,12);
-- ALTER TABLE public.accounting_journal_lines ADD COLUMN "transaction_exchange_rate_id" uuid;
-- ALTER TABLE public.accounting_journal_lines ADD COLUMN "transaction_rate_effective_date" date;
-- ALTER TABLE public.accounting_journal_lines ADD COLUMN "transaction_reference" text;
-- ALTER TABLE public.accounting_journal_lines ADD COLUMN "account_position_id" uuid;
-- ALTER TABLE public.accounting_journal_lines ADD COLUMN "account_position_version_snapshot" bigint;
-- ALTER TABLE public.accounting_journal_lines ADD COLUMN "account_position_native_balance_snapshot" numeric(20,4);
-- ALTER TABLE public.accounting_journal_lines ADD COLUMN "account_position_functional_carrying_snapshot" numeric(20,4);
-- ALTER TABLE public.accounting_journal_lines ADD COLUMN "generated_fx_from_line_id" uuid;
-- ALTER TABLE public.accounting_journal_lines ADD COLUMN "fx_valuation_item_id" uuid;

-- accounting_journals
-- ALTER TABLE public.accounting_journals ADD COLUMN "fx_valuation_run_id" uuid;

-- accounting_settings
-- ALTER TABLE public.accounting_settings ADD COLUMN "native_multicurrency_journals_enabled" boolean DEFAULT false NOT NULL;


-- ============================================================================
-- C. MULTICURRENCY CONSTRAINTS ON EXISTING LEDGER TABLES
-- ============================================================================

-- accounting_accounts: accounting_accounts_currency_enabled_fk
-- ALTER TABLE public.accounting_accounts ADD CONSTRAINT "accounting_accounts_currency_enabled_fk" FOREIGN KEY (church_id, currency_code) REFERENCES accounting_church_currencies(church_id, currency_code) ON DELETE RESTRICT;
-- accounting_accounts: accounting_accounts_currency_id_uq
-- ALTER TABLE public.accounting_accounts ADD CONSTRAINT "accounting_accounts_currency_id_uq" UNIQUE (church_id, id, currency_code);
-- accounting_accounts: accounting_accounts_monetary_asset_chk
-- ALTER TABLE public.accounting_accounts ADD CONSTRAINT "accounting_accounts_monetary_asset_chk" CHECK (((NOT is_monetary_account) OR ((account_type = 'asset'::text) AND (normal_balance = 'debit'::text) AND (allow_direct_posting IS TRUE))));
-- accounting_accounts: accounting_accounts_monetary_kind_chk
-- ALTER TABLE public.accounting_accounts ADD CONSTRAINT "accounting_accounts_monetary_kind_chk" CHECK ((((is_monetary_account IS TRUE) AND (monetary_account_kind IS NOT NULL) AND (monetary_account_kind = ANY (ARRAY['cash'::text, 'bank'::text, 'mobile_money'::text]))) OR ((is_monetary_account IS FALSE) AND (monetary_account_kind IS NULL))));
-- accounting_journal_lines: accounting_journal_lines_account_currency_fk
-- ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_account_currency_fk" FOREIGN KEY (church_id, account_id, account_currency) REFERENCES accounting_accounts(church_id, id, currency_code) ON DELETE RESTRICT;
-- accounting_journal_lines: accounting_journal_lines_account_enabled_currency_fk
-- ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_account_enabled_currency_fk" FOREIGN KEY (church_id, account_currency) REFERENCES accounting_church_currencies(church_id, currency_code) ON DELETE RESTRICT;
-- accounting_journal_lines: accounting_journal_lines_account_native_amount_chk
-- ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_account_native_amount_chk" CHECK ((((account_movement_basis = 'fx_revaluation'::text) AND (account_debit_amount = (0)::numeric) AND (account_credit_amount = (0)::numeric)) OR ((account_movement_basis <> 'fx_revaluation'::text) AND (((account_debit_amount > (0)::numeric) AND (account_credit_amount = (0)::numeric)) OR ((account_credit_amount > (0)::numeric) AND (account_debit_amount = (0)::numeric))))));
-- accounting_journal_lines: accounting_journal_lines_account_rate_basis_chk
-- ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_account_rate_basis_chk" CHECK ((account_rate_basis = ANY (ARRAY['identity'::text, 'spot'::text, 'moving_average'::text, 'closing'::text, 'reversal_snapshot'::text])));
-- accounting_journal_lines: accounting_journal_lines_account_rate_chk
-- ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_account_rate_chk" CHECK (((account_rate_to_functional > (0)::numeric) AND ((account_rate_to_functional)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));
-- accounting_journal_lines: accounting_journal_lines_account_rate_fk
-- ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_account_rate_fk" FOREIGN KEY (church_id, account_exchange_rate_id) REFERENCES accounting_exchange_rates(church_id, id) ON DELETE RESTRICT;
-- accounting_journal_lines: accounting_journal_lines_fx_valuation_item_fk
-- ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_fx_valuation_item_fk" FOREIGN KEY (church_id, fx_valuation_item_id) REFERENCES accounting_fx_valuation_items(church_id, id) ON DELETE RESTRICT;
-- accounting_journal_lines: accounting_journal_lines_position_fk
-- ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_position_fk" FOREIGN KEY (church_id, account_position_id, account_id, fund_id, account_currency) REFERENCES accounting_fx_account_fund_positions(church_id, id, ledger_account_id, fund_id, currency_code) ON DELETE RESTRICT;
-- accounting_journal_lines: accounting_journal_lines_position_snapshot_chk
-- ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_position_snapshot_chk" CHECK ((((account_position_id IS NULL) AND (account_position_version_snapshot IS NULL) AND (account_position_native_balance_snapshot IS NULL) AND (account_position_functional_carrying_snapshot IS NULL)) OR ((account_position_id IS NOT NULL) AND (account_position_version_snapshot IS NOT NULL) AND (account_position_version_snapshot >= 0) AND (account_position_native_balance_snapshot IS NOT NULL) AND (account_position_native_balance_snapshot >= (0)::numeric) AND ((account_position_native_balance_snapshot)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (account_position_functional_carrying_snapshot IS NOT NULL) AND (account_position_functional_carrying_snapshot >= (0)::numeric) AND ((account_position_functional_carrying_snapshot)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))));
-- accounting_journal_lines: accounting_journal_lines_transaction_currency_fk
-- ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_transaction_currency_fk" FOREIGN KEY (church_id, transaction_currency) REFERENCES accounting_church_currencies(church_id, currency_code) ON DELETE RESTRICT;
-- accounting_journal_lines: accounting_journal_lines_transaction_fields_chk
-- ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_transaction_fields_chk" CHECK ((((transaction_currency IS NULL) AND (transaction_debit_amount IS NULL) AND (transaction_credit_amount IS NULL) AND (transaction_rate_to_functional IS NULL) AND (transaction_exchange_rate_id IS NULL) AND (transaction_rate_effective_date IS NULL) AND (transaction_reference IS NULL)) OR ((transaction_currency IS NOT NULL) AND (transaction_debit_amount IS NOT NULL) AND (transaction_credit_amount IS NOT NULL) AND (transaction_rate_to_functional IS NOT NULL) AND (transaction_rate_effective_date IS NOT NULL) AND (transaction_rate_to_functional > (0)::numeric) AND ((transaction_rate_to_functional)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND ((transaction_debit_amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND ((transaction_credit_amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (((transaction_debit_amount > (0)::numeric) AND (transaction_credit_amount = (0)::numeric)) OR ((transaction_credit_amount > (0)::numeric) AND (transaction_debit_amount = (0)::numeric))))));
-- accounting_journal_lines: accounting_journal_lines_transaction_rate_fk
-- ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_transaction_rate_fk" FOREIGN KEY (church_id, transaction_exchange_rate_id) REFERENCES accounting_exchange_rates(church_id, id) ON DELETE RESTRICT;
-- accounting_journal_lines: accounting_journal_lines_transaction_reference_chk
-- ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_transaction_reference_chk" CHECK (((transaction_reference IS NULL) OR (length(transaction_reference) <= 500)));
-- accounting_journals: accounting_journals_currency_chk
-- ALTER TABLE public.accounting_journals ADD CONSTRAINT "accounting_journals_currency_chk" CHECK ((functional_currency = ANY (ARRAY['UGX'::text, 'USD'::text])));
-- accounting_journals: accounting_journals_fx_valuation_run_fk
-- ALTER TABLE public.accounting_journals ADD CONSTRAINT "accounting_journals_fx_valuation_run_fk" FOREIGN KEY (church_id, fx_valuation_run_id) REFERENCES accounting_fx_valuation_runs(church_id, id) ON DELETE RESTRICT;
-- accounting_journals: accounting_journals_totals_currency_precision_chk
-- ALTER TABLE public.accounting_journals ADD CONSTRAINT "accounting_journals_totals_currency_precision_chk" CHECK ((((functional_currency = 'UGX'::text) AND (total_debits = trunc(total_debits)) AND (total_credits = trunc(total_credits))) OR ((functional_currency = 'USD'::text) AND (total_debits = round(total_debits, 2)) AND (total_credits = round(total_credits, 2)))));
-- accounting_settings: accounting_settings_currency_chk
-- ALTER TABLE public.accounting_settings ADD CONSTRAINT "accounting_settings_currency_chk" CHECK ((functional_currency ~ '^[A-Z]{3}$'::text));
-- accounting_settings: accounting_settings_functional_currency_enabled_fk
-- ALTER TABLE public.accounting_settings ADD CONSTRAINT "accounting_settings_functional_currency_enabled_fk" FOREIGN KEY (church_id, functional_currency) REFERENCES accounting_church_currencies(church_id, currency_code) DEFERRABLE INITIALLY DEFERRED;
-- accounting_settings: accounting_settings_functional_currency_supported_chk
-- ALTER TABLE public.accounting_settings ADD CONSTRAINT "accounting_settings_functional_currency_supported_chk" CHECK ((functional_currency = ANY (ARRAY['UGX'::text, 'USD'::text])));
-- accounting_settings: accounting_settings_native_multicurrency_gate_chk
-- ALTER TABLE public.accounting_settings ADD CONSTRAINT "accounting_settings_native_multicurrency_gate_chk" CHECK ((native_multicurrency_journals_enabled = ANY (ARRAY[true, false])));
-- accounting_settings: accounting_settings_reporting_currency_enabled_fk
-- ALTER TABLE public.accounting_settings ADD CONSTRAINT "accounting_settings_reporting_currency_enabled_fk" FOREIGN KEY (church_id, reporting_currency) REFERENCES accounting_church_currencies(church_id, currency_code) DEFERRABLE INITIALLY DEFERRED;

-- ============================================================================
-- D. MULTICURRENCY INDEXES ON EXISTING LEDGER TABLES
-- ============================================================================

-- CREATE INDEX accounting_accounts_church_currency_idx ON public.accounting_accounts USING btree (church_id, currency_code, is_active);
-- CREATE INDEX accounting_journal_lines_native_account_idx ON public.accounting_journal_lines USING btree (church_id, account_id, fund_id, journal_id);
-- CREATE INDEX accounting_journal_lines_position_idx ON public.accounting_journal_lines USING btree (church_id, account_position_id, journal_id) WHERE (account_position_id IS NOT NULL);
-- CREATE INDEX accounting_journal_lines_transaction_currency_idx ON public.accounting_journal_lines USING btree (church_id, transaction_currency, journal_id) WHERE (transaction_currency IS NOT NULL);
-- CREATE UNIQUE INDEX accounting_journals_one_fx_valuation_journal_uq ON public.accounting_journals USING btree (church_id, fx_valuation_run_id) WHERE (fx_valuation_run_id IS NOT NULL);

-- ============================================================================
-- E. TRIGGER DEFINITIONS OBSERVED IN STAGING
-- ============================================================================

-- accounting_accounts.accounting_accounts_currency_guard_trg
CREATE TRIGGER accounting_accounts_currency_guard_trg BEFORE INSERT OR UPDATE OF currency_code, is_monetary_account, monetary_account_kind, account_type, normal_balance, allow_direct_posting ON accounting_accounts FOR EACH ROW EXECUTE FUNCTION accounting_guard_account_currency();
-- accounting_accounts.accounting_accounts_set_updated_at
CREATE TRIGGER accounting_accounts_set_updated_at BEFORE UPDATE ON accounting_accounts FOR EACH ROW EXECUTE FUNCTION accounting_set_updated_at();
-- accounting_church_currencies.accounting_church_currencies_10_account_dependency_trg
CREATE TRIGGER accounting_church_currencies_10_account_dependency_trg BEFORE UPDATE OF is_enabled ON accounting_church_currencies FOR EACH ROW EXECUTE FUNCTION accounting_guard_currency_disable_account_dependency();
-- accounting_church_currencies.accounting_church_currencies_updated_at_trg
CREATE TRIGGER accounting_church_currencies_updated_at_trg BEFORE UPDATE ON accounting_church_currencies FOR EACH ROW EXECUTE FUNCTION accounting_set_updated_at();
-- accounting_exchange_rates.accounting_exchange_rates_mutation_guard_trg
CREATE TRIGGER accounting_exchange_rates_mutation_guard_trg BEFORE INSERT OR DELETE OR UPDATE ON accounting_exchange_rates FOR EACH ROW EXECUTE FUNCTION accounting_guard_exchange_rate_mutation();
-- accounting_exchange_rates.accounting_exchange_rates_updated_at_trg
CREATE TRIGGER accounting_exchange_rates_updated_at_trg BEFORE UPDATE ON accounting_exchange_rates FOR EACH ROW EXECUTE FUNCTION accounting_set_updated_at();
-- accounting_fx_account_config.accounting_fx_account_config_guard_trg
CREATE TRIGGER accounting_fx_account_config_guard_trg BEFORE INSERT OR UPDATE ON accounting_fx_account_config FOR EACH ROW EXECUTE FUNCTION accounting_guard_fx_account_config();
-- accounting_fx_account_fund_positions.accounting_fx_positions_guard_trg
CREATE TRIGGER accounting_fx_positions_guard_trg BEFORE INSERT OR UPDATE ON accounting_fx_account_fund_positions FOR EACH ROW EXECUTE FUNCTION accounting_guard_fx_position();
-- accounting_fx_account_fund_positions.accounting_fx_positions_updated_at_trg
CREATE TRIGGER accounting_fx_positions_updated_at_trg BEFORE UPDATE ON accounting_fx_account_fund_positions FOR EACH ROW EXECUTE FUNCTION accounting_set_updated_at();
-- accounting_fx_valuation_items.accounting_fx_valuation_items_mutation_guard_trg
CREATE TRIGGER accounting_fx_valuation_items_mutation_guard_trg BEFORE INSERT OR DELETE OR UPDATE ON accounting_fx_valuation_items FOR EACH ROW EXECUTE FUNCTION accounting_guard_fx_valuation_item_mutation();
-- accounting_fx_valuation_runs.accounting_fx_valuation_runs_mutation_guard_trg
CREATE TRIGGER accounting_fx_valuation_runs_mutation_guard_trg BEFORE DELETE OR UPDATE ON accounting_fx_valuation_runs FOR EACH ROW EXECUTE FUNCTION accounting_guard_fx_valuation_run_mutation();
-- accounting_journal_lines.accounting_journal_lines_10_native_compat_trg
CREATE TRIGGER accounting_journal_lines_10_native_compat_trg BEFORE INSERT ON accounting_journal_lines FOR EACH ROW EXECUTE FUNCTION accounting_guard_journal_line_functional_compat();
-- accounting_journal_lines.accounting_journal_lines_20_native_precision_trg
CREATE TRIGGER accounting_journal_lines_20_native_precision_trg BEFORE INSERT OR UPDATE ON accounting_journal_lines FOR EACH ROW EXECUTE FUNCTION accounting_validate_journal_line_native_precision();
-- accounting_journal_lines.accounting_journal_lines_guard_mutation
CREATE TRIGGER accounting_journal_lines_guard_mutation BEFORE INSERT OR DELETE OR UPDATE ON accounting_journal_lines FOR EACH ROW EXECUTE FUNCTION accounting_guard_journal_line_mutation();
-- accounting_journal_lines.accounting_journal_lines_no_truncate
CREATE TRIGGER accounting_journal_lines_no_truncate BEFORE TRUNCATE ON accounting_journal_lines FOR EACH STATEMENT EXECUTE FUNCTION accounting_prevent_ledger_truncate();
-- accounting_journals.accounting_event_ticket_receipt_posted_trg
CREATE TRIGGER accounting_event_ticket_receipt_posted_trg AFTER UPDATE OF status ON accounting_journals FOR EACH ROW WHEN (new.status = 'posted'::text) EXECUTE FUNCTION accounting_event_ticket_receipt_posted_trigger();
-- accounting_journals.accounting_journals_fx_valuation_status_sync_trg
CREATE TRIGGER accounting_journals_fx_valuation_status_sync_trg AFTER UPDATE OF status ON accounting_journals FOR EACH ROW EXECUTE FUNCTION accounting_sync_fx_valuation_journal_status();
-- accounting_journals.accounting_journals_immutable_states
CREATE TRIGGER accounting_journals_immutable_states BEFORE DELETE OR UPDATE ON accounting_journals FOR EACH ROW EXECUTE FUNCTION accounting_prevent_posted_journal_mutation();
-- accounting_journals.accounting_journals_no_truncate
CREATE TRIGGER accounting_journals_no_truncate BEFORE TRUNCATE ON accounting_journals FOR EACH STATEMENT EXECUTE FUNCTION accounting_prevent_ledger_truncate();
-- accounting_journals.accounting_journals_updated_at
CREATE TRIGGER accounting_journals_updated_at BEFORE UPDATE ON accounting_journals FOR EACH ROW EXECUTE FUNCTION accounting_set_updated_at();
-- accounting_settings.accounting_budget_guard_settings_change
CREATE TRIGGER accounting_budget_guard_settings_change BEFORE UPDATE OF functional_currency, fiscal_year_start_month ON accounting_settings FOR EACH ROW EXECUTE FUNCTION accounting_budget_guard_settings_change();
-- accounting_settings.accounting_settings_currency_guard
CREATE TRIGGER accounting_settings_currency_guard BEFORE INSERT OR UPDATE ON accounting_settings FOR EACH ROW EXECUTE FUNCTION accounting_guard_functional_currency_settings();
-- accounting_settings.accounting_settings_guard_enabled_currency_trg
CREATE TRIGGER accounting_settings_guard_enabled_currency_trg BEFORE UPDATE OF functional_currency, reporting_currency ON accounting_settings FOR EACH ROW EXECUTE FUNCTION accounting_guard_enabled_currency_settings();
-- accounting_settings.accounting_settings_seed_functional_currency_trg
CREATE TRIGGER accounting_settings_seed_functional_currency_trg AFTER INSERT ON accounting_settings FOR EACH ROW EXECUTE FUNCTION accounting_seed_initial_functional_currency();
-- accounting_settings.accounting_settings_set_updated_at
CREATE TRIGGER accounting_settings_set_updated_at BEFORE UPDATE ON accounting_settings FOR EACH ROW EXECUTE FUNCTION accounting_set_updated_at();

-- ============================================================================
-- F. RLS POLICIES OBSERVED IN STAGING
-- ============================================================================

CREATE POLICY "accounting_accounts_financial_read" ON public.accounting_accounts AS PERMISSIVE FOR SELECT TO "authenticated" USING (has_church_financial_permission(church_id, 'accounting.accounts.read'::text));
CREATE POLICY "accounting_church_currencies_financial_read" ON public.accounting_church_currencies AS PERMISSIVE FOR SELECT TO "authenticated" USING (has_church_financial_permission(church_id, 'accounting.currencies.read'::text));
CREATE POLICY "accounting_exchange_rates_financial_read" ON public.accounting_exchange_rates AS PERMISSIVE FOR SELECT TO "authenticated" USING (has_church_financial_permission(church_id, 'accounting.exchange_rates.read'::text));
CREATE POLICY "accounting_fx_account_config_financial_read" ON public.accounting_fx_account_config AS PERMISSIVE FOR SELECT TO "authenticated" USING (has_church_financial_permission(church_id, 'accounting.fx_accounts.manage'::text));
CREATE POLICY "accounting_fx_valuation_items_financial_read" ON public.accounting_fx_valuation_items AS PERMISSIVE FOR SELECT TO "authenticated" USING (has_church_financial_permission(church_id, 'accounting.fx_valuation.read'::text));
CREATE POLICY "accounting_fx_valuation_runs_financial_read" ON public.accounting_fx_valuation_runs AS PERMISSIVE FOR SELECT TO "authenticated" USING (has_church_financial_permission(church_id, 'accounting.fx_valuation.read'::text));
CREATE POLICY "accounting_journal_lines_financial_read" ON public.accounting_journal_lines AS PERMISSIVE FOR SELECT TO "authenticated" USING ((EXISTS ( SELECT 1
   FROM accounting_journals j
  WHERE ((j.church_id = accounting_journal_lines.church_id) AND (j.id = accounting_journal_lines.journal_id) AND has_church_financial_permission(j.church_id, 'accounting.journals.read'::text)))));
CREATE POLICY "accounting_journals_financial_read" ON public.accounting_journals AS PERMISSIVE FOR SELECT TO "authenticated" USING (has_church_financial_permission(church_id, 'accounting.journals.read'::text));
CREATE POLICY "accounting_settings_financial_read" ON public.accounting_settings AS PERMISSIVE FOR SELECT TO "authenticated" USING (has_church_financial_permission(church_id, 'accounting.settings.read'::text));

-- ============================================================================
-- G. LIVE FUNCTION DEFINITIONS (PG_GET_FUNCTIONDEF)
-- ============================================================================

-- Function accounting_approve_exchange_rate(p_rate_id uuid); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_approve_exchange_rate(p_rate_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_church uuid; v_rate public.accounting_exchange_rates%ROWTYPE;
BEGIN
    SELECT er.church_id INTO v_church FROM public.accounting_exchange_rates er WHERE er.id=p_rate_id;
    IF NOT FOUND OR v_actor IS NULL THEN RAISE EXCEPTION 'Exchange rate or authenticated actor was not found.' USING ERRCODE='42501'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.exchange_rates.approve');
    SELECT er.* INTO v_rate FROM public.accounting_exchange_rates er
     WHERE er.church_id=v_church AND er.id=p_rate_id FOR UPDATE;
    IF NOT FOUND OR v_rate.status<>'draft' THEN RAISE EXCEPTION 'Only a draft exchange rate can be approved.' USING ERRCODE='55000'; END IF;
    IF v_rate.created_by=v_actor THEN RAISE EXCEPTION 'The creator cannot approve their own exchange rate.' USING ERRCODE='42501'; END IF;
    IF (SELECT count(*) FROM public.accounting_church_currencies cc
        WHERE cc.church_id=v_church AND cc.currency_code IN (v_rate.base_currency,v_rate.quote_currency)
          AND cc.is_enabled IS TRUE)<>2 THEN
        RAISE EXCEPTION 'Both currencies must remain enabled at approval time.' USING ERRCODE='23514';
    END IF;
    IF v_rate.supersedes_rate_id IS NOT NULL AND NOT EXISTS(
        SELECT 1 FROM public.accounting_exchange_rates parent
        WHERE parent.church_id=v_church AND parent.id=v_rate.supersedes_rate_id
          AND parent.status='approved'
    ) THEN RAISE EXCEPTION 'The approved parent correction record is missing.' USING ERRCODE='23514'; END IF;

    UPDATE public.accounting_exchange_rates
       SET status='approved',approved_by=v_actor,approved_at=pg_catalog.clock_timestamp()
     WHERE church_id=v_church AND id=p_rate_id;
    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES(
        v_church,v_actor,'exchange_rate_approved','exchange_rate',p_rate_id,
        'Exchange rate independently approved.',
        pg_catalog.jsonb_build_object('base_currency',v_rate.base_currency,
          'quote_currency',v_rate.quote_currency,'effective_date',v_rate.effective_date,
          'rate_type',v_rate.rate_type,'rate_value',v_rate.rate_value,
          'revision_no',v_rate.revision_no,'supersedes_rate_id',v_rate.supersedes_rate_id)
    );
END;
$function$

ALTER FUNCTION public.accounting_approve_exchange_rate(p_rate_id uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_approve_exchange_rate(p_rate_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_approve_exchange_rate(p_rate_id uuid) TO authenticated;

-- Function accounting_approve_fx_valuation(p_run_id uuid); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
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

ALTER FUNCTION public.accounting_approve_fx_valuation(p_run_id uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_approve_fx_valuation(p_run_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_approve_fx_valuation(p_run_id uuid) TO authenticated;

-- Function accounting_calculate_fx_valuation(p_run_id uuid); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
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

ALTER FUNCTION public.accounting_calculate_fx_valuation(p_run_id uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_calculate_fx_valuation(p_run_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_calculate_fx_valuation(p_run_id uuid) TO authenticated;

-- Function accounting_cancel_fx_valuation(p_run_id uuid, p_reason text); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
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

ALTER FUNCTION public.accounting_cancel_fx_valuation(p_run_id uuid, p_reason text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_cancel_fx_valuation(p_run_id uuid, p_reason text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_cancel_fx_valuation(p_run_id uuid, p_reason text) TO authenticated;

-- Function accounting_complete_fx_valuation_no_adjustment(p_run_id uuid); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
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

ALTER FUNCTION public.accounting_complete_fx_valuation_no_adjustment(p_run_id uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_complete_fx_valuation_no_adjustment(p_run_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_complete_fx_valuation_no_adjustment(p_run_id uuid) TO authenticated;

-- Function accounting_configure_monetary_account(p_church_id uuid, p_account_id uuid, p_currency_code text, p_monetary_kind text, p_reason text); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_configure_monetary_account(p_church_id uuid, p_account_id uuid, p_currency_code text, p_monetary_kind text, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_currency text:=pg_catalog.upper(pg_catalog.btrim(p_currency_code));
        v_kind text:=pg_catalog.lower(pg_catalog.btrim(p_monetary_kind));
        v_functional text; v_old_currency text; v_old_kind text; v_old_monetary boolean;
        v_account_type text; v_normal_balance text; v_direct boolean; v_active boolean;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL OR p_account_id IS NULL THEN
        RAISE EXCEPTION 'Authentication, church and account are required.' USING ERRCODE='42501';
    END IF;
    IF v_currency IS NULL OR v_kind IS NULL OR v_kind NOT IN ('cash','bank','mobile_money') THEN
        RAISE EXCEPTION 'Select a supported currency and account kind: cash, bank or mobile_money.' USING ERRCODE='22023';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'A reason of 10 to 500 characters is required.' USING ERRCODE='22023';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::text,0));
    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.accounts.currency.manage');

    SELECT s.functional_currency INTO v_functional
      FROM public.accounting_settings s
     WHERE s.church_id=p_church_id AND s.setup_completed_at IS NOT NULL FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Church accounting is not initialized.' USING ERRCODE='55000'; END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_church_currencies cc
        JOIN public.accounting_currency_catalog c ON c.currency_code=cc.currency_code
        WHERE cc.church_id=p_church_id AND cc.currency_code=v_currency
          AND cc.is_enabled IS TRUE AND c.is_current IS TRUE AND c.is_platform_supported IS TRUE
    ) THEN
        RAISE EXCEPTION 'Account currency must be enabled and platform-supported for this church.' USING ERRCODE='23514';
    END IF;

    SELECT a.currency_code,a.monetary_account_kind,a.is_monetary_account,
           a.account_type,a.normal_balance,a.allow_direct_posting,a.is_active
      INTO v_old_currency,v_old_kind,v_old_monetary,v_account_type,v_normal_balance,v_direct,v_active
      FROM public.accounting_accounts a
     WHERE a.church_id=p_church_id AND a.id=p_account_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Ledger account was not found in this church.' USING ERRCODE='P0002'; END IF;
    IF v_active IS NOT TRUE OR v_account_type<>'asset' OR v_normal_balance<>'debit' OR v_direct IS NOT TRUE THEN
        RAISE EXCEPTION 'Only an active, direct-posting, debit-normal asset account can be configured as cash/bank/mobile money.' USING ERRCODE='23514';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.accounting_journal_lines l
        WHERE l.church_id=p_church_id AND l.account_id=p_account_id
    ) AND v_currency IS DISTINCT FROM v_old_currency THEN
        RAISE EXCEPTION 'An account denomination cannot change after journal-line history exists. Create a new ledger subaccount instead.' USING ERRCODE='55000';
    END IF;

    UPDATE public.accounting_accounts
       SET currency_code=v_currency,is_monetary_account=TRUE,monetary_account_kind=v_kind
     WHERE church_id=p_church_id AND id=p_account_id;

    IF v_old_currency IS DISTINCT FROM v_currency OR v_old_monetary IS DISTINCT FROM TRUE
       OR v_old_kind IS DISTINCT FROM v_kind THEN
        INSERT INTO public.accounting_audit_log(
            church_id,actor_user_id,action,entity_type,entity_id,description,metadata
        ) VALUES(
            p_church_id,v_actor,'monetary_account_configured','account',p_account_id,
            'Ledger account configured as a monetary cash/bank/mobile-money account. Reason: '||pg_catalog.btrim(p_reason),
            pg_catalog.jsonb_build_object('old_currency',v_old_currency,'new_currency',v_currency,
              'old_is_monetary_account',v_old_monetary,'new_is_monetary_account',TRUE,
              'old_monetary_account_kind',v_old_kind,'new_monetary_account_kind',v_kind,
              'functional_currency',v_functional,'reason',pg_catalog.btrim(p_reason))
        );
    END IF;
END;
$function$

ALTER FUNCTION public.accounting_configure_monetary_account(p_church_id uuid, p_account_id uuid, p_currency_code text, p_monetary_kind text, p_reason text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_configure_monetary_account(p_church_id uuid, p_account_id uuid, p_currency_code text, p_monetary_kind text, p_reason text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_configure_monetary_account(p_church_id uuid, p_account_id uuid, p_currency_code text, p_monetary_kind text, p_reason text) TO authenticated;

-- Function accounting_correct_exchange_rate(p_rate_id uuid, p_corrected_rate numeric, p_rate_source text, p_source_reference text, p_reason text, p_notes text); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_correct_exchange_rate(p_rate_id uuid, p_corrected_rate numeric, p_rate_source text, p_source_reference text, p_reason text, p_notes text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_church uuid; v_parent public.accounting_exchange_rates%ROWTYPE; v_id uuid;
BEGIN
    SELECT er.church_id INTO v_church FROM public.accounting_exchange_rates er WHERE er.id=p_rate_id;
    IF NOT FOUND OR v_actor IS NULL THEN RAISE EXCEPTION 'Exchange rate or authenticated actor was not found.' USING ERRCODE='42501'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.exchange_rates.manage');
    SELECT er.* INTO v_parent FROM public.accounting_exchange_rates er
     WHERE er.church_id=v_church AND er.id=p_rate_id FOR UPDATE;
    IF NOT FOUND OR v_parent.status<>'approved' THEN
        RAISE EXCEPTION 'Only an approved exchange rate can be corrected.' USING ERRCODE='55000';
    END IF;
    IF EXISTS(SELECT 1 FROM public.accounting_exchange_rates child
              WHERE child.church_id=v_parent.church_id AND child.supersedes_rate_id=v_parent.id) THEN
        RAISE EXCEPTION 'This revision already has a correction; continue from the latest revision.' USING ERRCODE='23505';
    END IF;
    IF p_corrected_rate IS NULL OR p_corrected_rate<=0
       OR p_corrected_rate::text IN ('NaN','Infinity','-Infinity')
       OR p_corrected_rate<>pg_catalog.round(p_corrected_rate,12) THEN
        RAISE EXCEPTION 'Corrected rate must be positive, finite and no more than 12 decimal places.' USING ERRCODE='22023';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_rate_source,''))) NOT BETWEEN 2 AND 100
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500
       OR (p_source_reference IS NOT NULL AND pg_catalog.length(p_source_reference)>500)
       OR (p_notes IS NOT NULL AND pg_catalog.length(p_notes)>2000) THEN
        RAISE EXCEPTION 'Correction source, reason, reference or notes are invalid.' USING ERRCODE='22023';
    END IF;

    INSERT INTO public.accounting_exchange_rates(
        church_id,base_currency,quote_currency,effective_date,rate_type,rate_value,
        rate_source,source_reference,notes,revision_no,supersedes_rate_id,
        change_reason,status,created_by
    ) VALUES(
        v_parent.church_id,v_parent.base_currency,v_parent.quote_currency,
        v_parent.effective_date,v_parent.rate_type,p_corrected_rate,
        pg_catalog.btrim(p_rate_source),NULLIF(pg_catalog.btrim(p_source_reference),''),
        NULLIF(pg_catalog.btrim(p_notes),''),v_parent.revision_no+1,v_parent.id,
        pg_catalog.btrim(p_reason),'draft',v_actor
    ) RETURNING id INTO v_id;

    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES(
        v_parent.church_id,v_actor,'exchange_rate_corrected','exchange_rate',v_id,
        'A draft correction was appended; the approved parent remains immutable.',
        pg_catalog.jsonb_build_object('parent_rate_id',v_parent.id,
          'revision_no',v_parent.revision_no+1,'reason',pg_catalog.btrim(p_reason),
          'prior_rate',v_parent.rate_value,'corrected_rate',p_corrected_rate)
    );
    RETURN v_id;
END;
$function$

ALTER FUNCTION public.accounting_correct_exchange_rate(p_rate_id uuid, p_corrected_rate numeric, p_rate_source text, p_source_reference text, p_reason text, p_notes text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_correct_exchange_rate(p_rate_id uuid, p_corrected_rate numeric, p_rate_source text, p_source_reference text, p_reason text, p_notes text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_correct_exchange_rate(p_rate_id uuid, p_corrected_rate numeric, p_rate_source text, p_source_reference text, p_reason text, p_notes text) TO authenticated;

-- Function accounting_create_exchange_rate(p_church_id uuid, p_base_currency text, p_quote_currency text, p_effective_date date, p_rate_type text, p_rate numeric, p_rate_source text, p_source_reference text, p_notes text); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_create_exchange_rate(p_church_id uuid, p_base_currency text, p_quote_currency text, p_effective_date date, p_rate_type text, p_rate numeric, p_rate_source text, p_source_reference text, p_notes text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_base text:=pg_catalog.upper(pg_catalog.btrim(p_base_currency));
        v_quote text:=pg_catalog.upper(pg_catalog.btrim(p_quote_currency)); v_id uuid;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL OR p_effective_date IS NULL THEN
        RAISE EXCEPTION 'Authentication, church and effective date are required.' USING ERRCODE='22023';
    END IF;
    IF v_base IS NULL OR v_quote IS NULL OR v_base=v_quote THEN
        RAISE EXCEPTION 'Distinct base and quote currencies are required.' USING ERRCODE='22023';
    END IF;
    IF p_rate IS NULL OR p_rate<=0 OR p_rate::text IN ('NaN','Infinity','-Infinity') OR p_rate<>pg_catalog.round(p_rate,12) THEN
        RAISE EXCEPTION 'Rate must be positive, finite and no more than 12 decimal places.' USING ERRCODE='22023';
    END IF;
    IF p_rate_type IS NULL OR p_rate_type NOT IN ('spot','closing','historical') THEN
        RAISE EXCEPTION 'Rate type must be spot, closing or historical.' USING ERRCODE='22023';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_rate_source,''))) NOT BETWEEN 2 AND 100
       OR (p_source_reference IS NOT NULL AND pg_catalog.length(p_source_reference)>500)
       OR (p_notes IS NOT NULL AND pg_catalog.length(p_notes)>2000) THEN
        RAISE EXCEPTION 'Rate source, reference or notes are invalid.' USING ERRCODE='22023';
    END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::text,0));
    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.exchange_rates.manage');

    IF (SELECT count(*) FROM public.accounting_church_currencies cc
        WHERE cc.church_id=p_church_id AND cc.currency_code IN (v_base,v_quote)
          AND cc.is_enabled IS TRUE)<>2 THEN
        RAISE EXCEPTION 'Both base and quote currencies must be enabled for this church.' USING ERRCODE='23514';
    END IF;

    INSERT INTO public.accounting_exchange_rates(
        church_id,base_currency,quote_currency,effective_date,rate_type,rate_value,
        rate_source,source_reference,notes,revision_no,status,created_by
    ) VALUES(
        p_church_id,v_base,v_quote,p_effective_date,p_rate_type,p_rate,
        pg_catalog.btrim(p_rate_source),NULLIF(pg_catalog.btrim(p_source_reference),''),
        NULLIF(pg_catalog.btrim(p_notes),''),1,'draft',v_actor
    ) RETURNING id INTO v_id;

    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES(
        p_church_id,v_actor,'exchange_rate_created','exchange_rate',v_id,
        'Draft exchange rate created.',
        pg_catalog.jsonb_build_object('base_currency',v_base,'quote_currency',v_quote,
          'effective_date',p_effective_date,'rate_type',p_rate_type,'rate_value',p_rate,
          'rate_source',pg_catalog.btrim(p_rate_source))
    );
    RETURN v_id;
END;
$function$

ALTER FUNCTION public.accounting_create_exchange_rate(p_church_id uuid, p_base_currency text, p_quote_currency text, p_effective_date date, p_rate_type text, p_rate numeric, p_rate_source text, p_source_reference text, p_notes text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_create_exchange_rate(p_church_id uuid, p_base_currency text, p_quote_currency text, p_effective_date date, p_rate_type text, p_rate numeric, p_rate_source text, p_source_reference text, p_notes text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_create_exchange_rate(p_church_id uuid, p_base_currency text, p_quote_currency text, p_effective_date date, p_rate_type text, p_rate numeric, p_rate_source text, p_source_reference text, p_notes text) TO authenticated;

-- Function accounting_create_fx_valuation_journal(p_run_id uuid); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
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

ALTER FUNCTION public.accounting_create_fx_valuation_journal(p_run_id uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_create_fx_valuation_journal(p_run_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_create_fx_valuation_journal(p_run_id uuid) TO authenticated;

-- Function accounting_disable_church_currency(p_church_id uuid, p_currency_code text, p_reason text); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_disable_church_currency(p_church_id uuid, p_currency_code text, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_code text:=pg_catalog.upper(pg_catalog.btrim(p_currency_code));
        v_functional text; v_reporting text;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and church are required.' USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'A reason of 10 to 500 characters is required.' USING ERRCODE='22023';
    END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::text,0));
    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.currencies.manage');

    SELECT s.functional_currency,s.reporting_currency INTO v_functional,v_reporting
      FROM public.accounting_settings s WHERE s.church_id=p_church_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Church accounting has not been initialized.' USING ERRCODE='55000'; END IF;
    IF v_code=v_functional OR v_code=v_reporting THEN
        RAISE EXCEPTION 'A church functional or reporting currency cannot be disabled.' USING ERRCODE='55000';
    END IF;
    IF EXISTS(
        SELECT 1 FROM public.accounting_exchange_rates er
        WHERE er.church_id=p_church_id
          AND (er.base_currency=v_code OR er.quote_currency=v_code)
    ) THEN
        RAISE EXCEPTION 'Currency has exchange-rate history; retain it enabled until dependent accounting history is migrated.'
            USING ERRCODE='55000';
    END IF;

    UPDATE public.accounting_church_currencies cc
       SET is_enabled=FALSE,disabled_by=v_actor,disabled_at=pg_catalog.clock_timestamp(),
           disabled_reason=pg_catalog.btrim(p_reason)
     WHERE cc.church_id=p_church_id AND cc.currency_code=v_code AND cc.is_enabled IS TRUE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Currency is not currently enabled for this church.' USING ERRCODE='55000'; END IF;

    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES(
        p_church_id,v_actor,'currency_disabled','church_currency',NULL,
        'Church currency disabled: '||v_code||'. Reason: '||pg_catalog.btrim(p_reason),
        pg_catalog.jsonb_build_object('currency_code',v_code,'reason',pg_catalog.btrim(p_reason))
    );
END;
$function$

ALTER FUNCTION public.accounting_disable_church_currency(p_church_id uuid, p_currency_code text, p_reason text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_disable_church_currency(p_church_id uuid, p_currency_code text, p_reason text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_disable_church_currency(p_church_id uuid, p_currency_code text, p_reason text) TO authenticated;

-- Function accounting_enable_church_currency(p_church_id uuid, p_currency_code text, p_reason text); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_enable_church_currency(p_church_id uuid, p_currency_code text, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_code text:=pg_catalog.upper(pg_catalog.btrim(p_currency_code));
        v_enabled boolean;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and church are required.' USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'A reason of 10 to 500 characters is required.' USING ERRCODE='22023';
    END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::text,0));
    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.currencies.manage');

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_currency_catalog c
        WHERE c.currency_code=v_code AND c.is_current IS TRUE AND c.is_platform_supported IS TRUE
    ) THEN
        RAISE EXCEPTION 'Currency % is not a current platform-supported accounting currency.',v_code
            USING ERRCODE='22023';
    END IF;

    SELECT cc.is_enabled INTO v_enabled
      FROM public.accounting_church_currencies cc
     WHERE cc.church_id=p_church_id AND cc.currency_code=v_code
     FOR UPDATE;
    IF FOUND AND v_enabled IS TRUE THEN RETURN; END IF;

    IF FOUND THEN
        UPDATE public.accounting_church_currencies
           SET is_enabled=TRUE,enabled_by=v_actor,enabled_at=pg_catalog.clock_timestamp(),
               disabled_by=NULL,disabled_at=NULL,disabled_reason=NULL
         WHERE church_id=p_church_id AND currency_code=v_code;
    ELSE
        INSERT INTO public.accounting_church_currencies(
            church_id,currency_code,is_enabled,enabled_by,enabled_at
        ) VALUES(p_church_id,v_code,TRUE,v_actor,pg_catalog.clock_timestamp());
    END IF;

    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES(
        p_church_id,v_actor,'currency_enabled','church_currency',NULL,
        'Church currency enabled: '||v_code||'. Reason: '||pg_catalog.btrim(p_reason),
        pg_catalog.jsonb_build_object('currency_code',v_code,'reason',pg_catalog.btrim(p_reason))
    );
END;
$function$

ALTER FUNCTION public.accounting_enable_church_currency(p_church_id uuid, p_currency_code text, p_reason text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_enable_church_currency(p_church_id uuid, p_currency_code text, p_reason text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_enable_church_currency(p_church_id uuid, p_currency_code text, p_reason text) TO authenticated;

-- Function accounting_get_native_multicurrency_readiness(p_church_id uuid); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_get_native_multicurrency_readiness(p_church_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_functional_currency text;
    v_enabled boolean;
    v_latest_open_period_end date;
    v_foreign_currencies text[] := ARRAY[]::text[];
    v_missing_monetary_currencies text[] := ARRAY[]::text[];
    v_missing_closing_rate_currencies text[] := ARRAY[]::text[];
    v_funds_without_fx_mapping jsonb := '[]'::jsonb;
    v_active_fund_count integer := 0;
    v_configured_fund_count integer := 0;
    v_foreign_monetary_account_count integer := 0;
    v_open_position_count integer := 0;
    v_unsettled_valuation_count integer := 0;
    v_blockers jsonb := '[]'::jsonb;
    v_disable_blockers jsonb := '[]'::jsonb;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and church context are required.'
            USING ERRCODE = '42501';
    END IF;

    PERFORM public.assert_church_accounting_permission(
        p_church_id,
        'accounting.settings.manage'
    );

    SELECT s.functional_currency, s.native_multicurrency_journals_enabled
      INTO v_functional_currency, v_enabled
      FROM public.accounting_settings AS s
     WHERE s.church_id = p_church_id
       AND s.setup_completed_at IS NOT NULL;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Church accounting must be initialized first.'
            USING ERRCODE = '55000';
    END IF;

    SELECT pg_catalog.max(period.end_date)
      INTO v_latest_open_period_end
      FROM public.accounting_periods AS period
     WHERE period.church_id = p_church_id
       AND period.status = 'open';

    SELECT COALESCE(pg_catalog.array_agg(currency.currency_code ORDER BY currency.currency_code), ARRAY[]::text[])
      INTO v_foreign_currencies
      FROM public.accounting_church_currencies AS currency
     WHERE currency.church_id = p_church_id
       AND currency.is_enabled IS TRUE
       AND currency.currency_code <> v_functional_currency;

    SELECT COALESCE(pg_catalog.array_agg(required.currency_code ORDER BY required.currency_code), ARRAY[]::text[])
      INTO v_missing_monetary_currencies
      FROM pg_catalog.unnest(v_foreign_currencies) AS required(currency_code)
     WHERE NOT EXISTS (
         SELECT 1
           FROM public.accounting_accounts AS account
          WHERE account.church_id = p_church_id
            AND account.currency_code = required.currency_code
            AND account.is_active IS TRUE
            AND account.is_monetary_account IS TRUE
            AND account.account_type = 'asset'
            AND account.normal_balance = 'debit'
            AND account.allow_direct_posting IS TRUE
            AND account.monetary_account_kind IN ('cash','bank','mobile_money')
     );

    SELECT COALESCE(pg_catalog.count(*)::integer, 0)
      INTO v_foreign_monetary_account_count
      FROM public.accounting_accounts AS account
     WHERE account.church_id = p_church_id
       AND account.currency_code = ANY(v_foreign_currencies)
       AND account.is_active IS TRUE
       AND account.is_monetary_account IS TRUE
       AND account.account_type = 'asset'
       AND account.normal_balance = 'debit'
       AND account.allow_direct_posting IS TRUE
       AND account.monetary_account_kind IN ('cash','bank','mobile_money');

    SELECT COALESCE(pg_catalog.array_agg(required.currency_code ORDER BY required.currency_code), ARRAY[]::text[])
      INTO v_missing_closing_rate_currencies
      FROM pg_catalog.unnest(v_foreign_currencies) AS required(currency_code)
     WHERE v_latest_open_period_end IS NULL
        OR NOT EXISTS (
            SELECT 1
              FROM public.accounting_exchange_rates AS rate
             WHERE rate.church_id = p_church_id
               AND rate.base_currency = required.currency_code
               AND rate.quote_currency = v_functional_currency
               AND rate.rate_type = 'closing'
               AND rate.status = 'approved'
               AND rate.approved_at IS NOT NULL
               AND rate.approved_by IS NOT NULL
               AND rate.effective_date <= v_latest_open_period_end
               AND NOT EXISTS (
                   SELECT 1
                     FROM public.accounting_exchange_rates AS newer
                    WHERE newer.church_id = rate.church_id
                      AND newer.base_currency = rate.base_currency
                      AND newer.quote_currency = rate.quote_currency
                      AND newer.effective_date = rate.effective_date
                      AND newer.rate_type = rate.rate_type
                      AND newer.revision_no > rate.revision_no
               )
        );

    SELECT pg_catalog.count(*)::integer
      INTO v_active_fund_count
      FROM public.accounting_funds AS fund
     WHERE fund.church_id = p_church_id
       AND fund.is_active IS TRUE;

    SELECT pg_catalog.count(*)::integer
      INTO v_configured_fund_count
      FROM public.accounting_funds AS fund
      JOIN public.accounting_fx_account_config AS config
        ON config.church_id = fund.church_id
       AND config.fund_id = fund.id
      JOIN public.accounting_accounts AS realized_gain
        ON realized_gain.church_id = config.church_id
       AND realized_gain.id = config.realized_gain_account_id
      JOIN public.accounting_accounts AS realized_loss
        ON realized_loss.church_id = config.church_id
       AND realized_loss.id = config.realized_loss_account_id
      JOIN public.accounting_accounts AS unrealized_gain
        ON unrealized_gain.church_id = config.church_id
       AND unrealized_gain.id = config.unrealized_gain_account_id
      JOIN public.accounting_accounts AS unrealized_loss
        ON unrealized_loss.church_id = config.church_id
       AND unrealized_loss.id = config.unrealized_loss_account_id
     WHERE fund.church_id = p_church_id
       AND fund.is_active IS TRUE
       AND realized_gain.is_active IS TRUE
       AND realized_gain.allow_direct_posting IS TRUE
       AND realized_gain.account_type = 'income'
       AND realized_gain.normal_balance = 'credit'
       AND realized_gain.currency_code = v_functional_currency
       AND realized_loss.is_active IS TRUE
       AND realized_loss.allow_direct_posting IS TRUE
       AND realized_loss.account_type = 'expense'
       AND realized_loss.normal_balance = 'debit'
       AND realized_loss.currency_code = v_functional_currency
       AND unrealized_gain.is_active IS TRUE
       AND unrealized_gain.allow_direct_posting IS TRUE
       AND unrealized_gain.account_type = 'income'
       AND unrealized_gain.normal_balance = 'credit'
       AND unrealized_gain.currency_code = v_functional_currency
       AND unrealized_loss.is_active IS TRUE
       AND unrealized_loss.allow_direct_posting IS TRUE
       AND unrealized_loss.account_type = 'expense'
       AND unrealized_loss.normal_balance = 'debit'
       AND unrealized_loss.currency_code = v_functional_currency;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object('fund_id', missing.fund_id, 'fund_code', missing.fund_code, 'fund_name', missing.fund_name)
            ORDER BY missing.fund_code
        ),
        '[]'::jsonb
    )
      INTO v_funds_without_fx_mapping
      FROM (
          SELECT fund.id AS fund_id, fund.fund_code, fund.fund_name
            FROM public.accounting_funds AS fund
           WHERE fund.church_id = p_church_id
             AND fund.is_active IS TRUE
             AND NOT EXISTS (
                 SELECT 1
                   FROM public.accounting_fx_account_config AS config
                   JOIN public.accounting_accounts AS realized_gain
                     ON realized_gain.church_id = config.church_id
                    AND realized_gain.id = config.realized_gain_account_id
                   JOIN public.accounting_accounts AS realized_loss
                     ON realized_loss.church_id = config.church_id
                    AND realized_loss.id = config.realized_loss_account_id
                   JOIN public.accounting_accounts AS unrealized_gain
                     ON unrealized_gain.church_id = config.church_id
                    AND unrealized_gain.id = config.unrealized_gain_account_id
                   JOIN public.accounting_accounts AS unrealized_loss
                     ON unrealized_loss.church_id = config.church_id
                    AND unrealized_loss.id = config.unrealized_loss_account_id
                  WHERE config.church_id = fund.church_id
                    AND config.fund_id = fund.id
                    AND realized_gain.is_active IS TRUE
                    AND realized_gain.allow_direct_posting IS TRUE
                    AND realized_gain.account_type = 'income'
                    AND realized_gain.normal_balance = 'credit'
                    AND realized_gain.currency_code = v_functional_currency
                    AND realized_loss.is_active IS TRUE
                    AND realized_loss.allow_direct_posting IS TRUE
                    AND realized_loss.account_type = 'expense'
                    AND realized_loss.normal_balance = 'debit'
                    AND realized_loss.currency_code = v_functional_currency
                    AND unrealized_gain.is_active IS TRUE
                    AND unrealized_gain.allow_direct_posting IS TRUE
                    AND unrealized_gain.account_type = 'income'
                    AND unrealized_gain.normal_balance = 'credit'
                    AND unrealized_gain.currency_code = v_functional_currency
                    AND unrealized_loss.is_active IS TRUE
                    AND unrealized_loss.allow_direct_posting IS TRUE
                    AND unrealized_loss.account_type = 'expense'
                    AND unrealized_loss.normal_balance = 'debit'
                    AND unrealized_loss.currency_code = v_functional_currency
             )
      ) AS missing;

    SELECT pg_catalog.count(*)::integer
      INTO v_open_position_count
      FROM public.accounting_fx_account_fund_positions AS position
     WHERE position.church_id = p_church_id
       AND (
           position.native_balance <> 0
           OR position.functional_carrying_amount <> 0
       );

    SELECT pg_catalog.count(*)::integer
      INTO v_unsettled_valuation_count
      FROM public.accounting_fx_valuation_runs AS run
     WHERE run.church_id = p_church_id
       AND run.status IN ('draft','calculated','submitted','approved','journal_created');

    IF pg_catalog.cardinality(v_foreign_currencies) = 0 THEN
        v_blockers := v_blockers || pg_catalog.jsonb_build_array(
            'Enable at least one foreign currency before activating native-currency journals.'
        );
    END IF;
    IF pg_catalog.cardinality(v_missing_monetary_currencies) > 0 THEN
        v_blockers := v_blockers || pg_catalog.jsonb_build_array(
            'Configure an active, direct-posting monetary asset account for each foreign currency.'
        );
    END IF;
    IF v_latest_open_period_end IS NULL THEN
        v_blockers := v_blockers || pg_catalog.jsonb_build_array(
            'At least one open accounting period is required to determine the closing-rate horizon.'
        );
    END IF;
    IF pg_catalog.cardinality(v_missing_closing_rate_currencies) > 0 THEN
        v_blockers := v_blockers || pg_catalog.jsonb_build_array(
            'Add independently approved closing exchange rates from every enabled foreign currency to the functional currency.'
        );
    END IF;
    IF v_active_fund_count = 0 THEN
        v_blockers := v_blockers || pg_catalog.jsonb_build_array(
            'Create at least one active accounting fund before enabling FX valuation.'
        );
    ELSIF v_configured_fund_count <> v_active_fund_count THEN
        v_blockers := v_blockers || pg_catalog.jsonb_build_array(
            'Configure valid realized and unrealized gain/loss accounts for every active fund.'
        );
    END IF;

    IF v_open_position_count > 0 THEN
        v_disable_blockers := v_disable_blockers || pg_catalog.jsonb_build_array(
            'Settle or clear every non-zero foreign-currency position before disabling native multicurrency.'
        );
    END IF;
    IF v_unsettled_valuation_count > 0 THEN
        v_disable_blockers := v_disable_blockers || pg_catalog.jsonb_build_array(
            'Complete, cancel or reverse all unfinished FX valuation runs before disabling native multicurrency.'
        );
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'enabled', v_enabled,
        'functional_currency', v_functional_currency,
        'enabled_foreign_currencies', to_jsonb(v_foreign_currencies),
        'latest_open_period_end', v_latest_open_period_end,
        'foreign_monetary_account_count', v_foreign_monetary_account_count,
        'missing_monetary_account_currencies', to_jsonb(v_missing_monetary_currencies),
        'missing_closing_rate_currencies', to_jsonb(v_missing_closing_rate_currencies),
        'active_fund_count', v_active_fund_count,
        'configured_fx_fund_count', v_configured_fund_count,
        'funds_without_valid_fx_mapping', v_funds_without_fx_mapping,
        'nonzero_fx_position_count', v_open_position_count,
        'unsettled_fx_valuation_count', v_unsettled_valuation_count,
        'can_enable', pg_catalog.jsonb_array_length(v_blockers) = 0,
        'enable_blockers', v_blockers,
        'can_disable', pg_catalog.jsonb_array_length(v_disable_blockers) = 0,
        'disable_blockers', v_disable_blockers
    );
END;
$function$

ALTER FUNCTION public.accounting_get_native_multicurrency_readiness(p_church_id uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_get_native_multicurrency_readiness(p_church_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_get_native_multicurrency_readiness(p_church_id uuid) TO authenticated;

-- Function accounting_guard_account_currency(); owner=postgres; anon_execute=false; authenticated_execute=false; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_guard_account_currency()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_functional text;
BEGIN
    SELECT s.functional_currency INTO v_functional
      FROM public.accounting_settings s
     WHERE s.church_id=NEW.church_id AND s.setup_completed_at IS NOT NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Initialized Accounting settings are required for an account denomination.' USING ERRCODE='55000';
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

ALTER FUNCTION public.accounting_guard_account_currency() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_account_currency() FROM PUBLIC, anon, authenticated, service_role;

-- Function accounting_guard_currency_disable_account_dependency(); owner=postgres; anon_execute=false; authenticated_execute=false; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_guard_currency_disable_account_dependency()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF OLD.is_enabled IS TRUE AND NEW.is_enabled IS FALSE
       AND EXISTS (
          SELECT 1 FROM public.accounting_accounts a
          WHERE a.church_id=OLD.church_id AND a.currency_code=OLD.currency_code
       ) THEN
        RAISE EXCEPTION 'A church currency cannot be disabled while a ledger account uses it. Re-denominate through a controlled migration or retain the currency enabled.'
            USING ERRCODE='55000';
    END IF;
    RETURN NEW;
END;
$function$

ALTER FUNCTION public.accounting_guard_currency_disable_account_dependency() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_currency_disable_account_dependency() FROM PUBLIC, anon, authenticated, service_role;

-- Function accounting_guard_enabled_currency_settings(); owner=postgres; anon_execute=false; authenticated_execute=false; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_guard_enabled_currency_settings()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF NEW.functional_currency IS DISTINCT FROM OLD.functional_currency
       AND NOT EXISTS (
          SELECT 1 FROM public.accounting_church_currencies cc
          WHERE cc.church_id=NEW.church_id
            AND cc.currency_code=NEW.functional_currency
            AND cc.is_enabled IS TRUE
       ) THEN
        RAISE EXCEPTION 'A functional currency must already be enabled for this church.'
            USING ERRCODE='23514';
    END IF;

    IF NEW.reporting_currency IS NOT NULL
       AND NOT EXISTS (
          SELECT 1 FROM public.accounting_church_currencies cc
          WHERE cc.church_id=NEW.church_id
            AND cc.currency_code=NEW.reporting_currency
            AND cc.is_enabled IS TRUE
       ) THEN
        RAISE EXCEPTION 'A reporting currency must be enabled for this church.'
            USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$function$

ALTER FUNCTION public.accounting_guard_enabled_currency_settings() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_enabled_currency_settings() FROM PUBLIC, anon, authenticated, service_role;

-- Function accounting_guard_exchange_rate_mutation(); owner=postgres; anon_execute=false; authenticated_execute=false; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_guard_exchange_rate_mutation()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_parent public.accounting_exchange_rates%ROWTYPE;
        v_base_enabled boolean;
        v_quote_enabled boolean;
BEGIN
    IF TG_OP='DELETE' THEN
        RAISE EXCEPTION 'Exchange-rate history cannot be deleted; corrections are append-only.'
            USING ERRCODE='55000';
    END IF;

    IF TG_OP='INSERT' THEN
        SELECT cc.is_enabled INTO v_base_enabled
          FROM public.accounting_church_currencies cc
         WHERE cc.church_id=NEW.church_id AND cc.currency_code=NEW.base_currency;
        SELECT cc.is_enabled INTO v_quote_enabled
          FROM public.accounting_church_currencies cc
         WHERE cc.church_id=NEW.church_id AND cc.currency_code=NEW.quote_currency;
        IF v_base_enabled IS DISTINCT FROM TRUE OR v_quote_enabled IS DISTINCT FROM TRUE THEN
            RAISE EXCEPTION 'Both exchange-rate currencies must be enabled for the church.'
                USING ERRCODE='23514';
        END IF;

        IF NEW.supersedes_rate_id IS NULL THEN
            IF NEW.revision_no<>1 THEN
                RAISE EXCEPTION 'A root exchange rate must start at revision 1.' USING ERRCODE='23514';
            END IF;
        ELSE
            SELECT r.* INTO v_parent
              FROM public.accounting_exchange_rates r
             WHERE r.church_id=NEW.church_id AND r.id=NEW.supersedes_rate_id
             FOR UPDATE;
            IF NOT FOUND OR v_parent.status<>'approved'
               OR v_parent.base_currency IS DISTINCT FROM NEW.base_currency
               OR v_parent.quote_currency IS DISTINCT FROM NEW.quote_currency
               OR v_parent.effective_date IS DISTINCT FROM NEW.effective_date
               OR v_parent.rate_type IS DISTINCT FROM NEW.rate_type
               OR NEW.revision_no<>v_parent.revision_no+1 THEN
                RAISE EXCEPTION 'Correction must be the next revision of an approved rate with the same church, pair, date and type.'
                    USING ERRCODE='23514';
            END IF;
            IF EXISTS (SELECT 1 FROM public.accounting_exchange_rates child
                       WHERE child.church_id=NEW.church_id
                         AND child.supersedes_rate_id=NEW.supersedes_rate_id) THEN
                RAISE EXCEPTION 'This exchange-rate revision already has a child correction.'
                    USING ERRCODE='23505';
            END IF;
        END IF;
        RETURN NEW;
    END IF;

    -- Draft rows may be amended only through the creator-controlled RPC.
    IF OLD.status<>'draft' THEN
        RAISE EXCEPTION 'Approved exchange-rate rows are immutable.' USING ERRCODE='55000';
    END IF;
    IF NEW.id IS DISTINCT FROM OLD.id
       OR NEW.church_id IS DISTINCT FROM OLD.church_id
       OR NEW.base_currency IS DISTINCT FROM OLD.base_currency
       OR NEW.quote_currency IS DISTINCT FROM OLD.quote_currency
       OR NEW.effective_date IS DISTINCT FROM OLD.effective_date
       OR NEW.rate_type IS DISTINCT FROM OLD.rate_type
       OR NEW.revision_no IS DISTINCT FROM OLD.revision_no
       OR NEW.supersedes_rate_id IS DISTINCT FROM OLD.supersedes_rate_id
       OR NEW.created_by IS DISTINCT FROM OLD.created_by
       OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
        RAISE EXCEPTION 'Exchange-rate identity and revision lineage cannot be changed.' USING ERRCODE='55000';
    END IF;

    IF NEW.status='approved' THEN
        IF NEW.rate_value IS DISTINCT FROM OLD.rate_value
           OR NEW.rate_source IS DISTINCT FROM OLD.rate_source
           OR NEW.source_reference IS DISTINCT FROM OLD.source_reference
           OR NEW.notes IS DISTINCT FROM OLD.notes
           OR NEW.change_reason IS DISTINCT FROM OLD.change_reason
           OR NEW.approved_by IS NULL OR NEW.approved_at IS NULL
           OR NEW.approved_by IS NOT DISTINCT FROM NEW.created_by THEN
            RAISE EXCEPTION 'Approval may only change status and approval actor/time; approved rate values are immutable.'
                USING ERRCODE='23514';
        END IF;
    ELSIF NEW.status='draft' THEN
        IF NEW.approved_by IS NOT NULL OR NEW.approved_at IS NOT NULL THEN
            RAISE EXCEPTION 'Draft rates cannot contain approval metadata.' USING ERRCODE='23514';
        END IF;
    ELSE
        RAISE EXCEPTION 'Unsupported exchange-rate status transition.' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$function$

ALTER FUNCTION public.accounting_guard_exchange_rate_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_exchange_rate_mutation() FROM PUBLIC, anon, authenticated, service_role;

-- Function accounting_guard_fx_account_config(); owner=postgres; anon_execute=false; authenticated_execute=false; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_guard_fx_account_config()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_functional text; v_fund_active boolean;
BEGIN
    SELECT s.functional_currency INTO v_functional
      FROM public.accounting_settings s
     WHERE s.church_id=NEW.church_id AND s.setup_completed_at IS NOT NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Initialized church Accounting settings are required for FX account mapping.' USING ERRCODE='55000';
    END IF;
    PERFORM 1 FROM public.accounting_accounts a
     WHERE a.church_id=NEW.church_id
       AND a.id IN (NEW.realized_gain_account_id,NEW.realized_loss_account_id,
                    NEW.unrealized_gain_account_id,NEW.unrealized_loss_account_id)
     ORDER BY a.id FOR SHARE;
    SELECT f.is_active INTO v_fund_active
      FROM public.accounting_funds f
     WHERE f.church_id=NEW.church_id AND f.id=NEW.fund_id;
    IF NOT FOUND OR v_fund_active IS NOT TRUE THEN
        RAISE EXCEPTION 'FX account mapping requires an active fund belonging to this church.' USING ERRCODE='23514';
    END IF;
    IF EXISTS (
       SELECT 1 FROM public.accounting_accounts a
       WHERE a.church_id=NEW.church_id
         AND a.id IN (NEW.realized_gain_account_id,NEW.unrealized_gain_account_id)
         AND (a.account_type<>'income' OR a.normal_balance<>'credit'
           OR a.is_active IS NOT TRUE OR a.allow_direct_posting IS NOT TRUE
           OR a.currency_code IS DISTINCT FROM v_functional OR a.is_monetary_account IS TRUE)
    ) OR (
       SELECT count(*) FROM public.accounting_accounts a
       WHERE a.church_id=NEW.church_id
         AND a.id IN (NEW.realized_gain_account_id,NEW.unrealized_gain_account_id)
    )<>2 THEN
       RAISE EXCEPTION 'Realized and unrealized FX gains must map to distinct active, direct-posting, functional-currency income accounts in the same church.' USING ERRCODE='23514';
    END IF;
    IF EXISTS (
       SELECT 1 FROM public.accounting_accounts a
       WHERE a.church_id=NEW.church_id
         AND a.id IN (NEW.realized_loss_account_id,NEW.unrealized_loss_account_id)
         AND (a.account_type<>'expense' OR a.normal_balance<>'debit'
           OR a.is_active IS NOT TRUE OR a.allow_direct_posting IS NOT TRUE
           OR a.currency_code IS DISTINCT FROM v_functional OR a.is_monetary_account IS TRUE)
    ) OR (
       SELECT count(*) FROM public.accounting_accounts a
       WHERE a.church_id=NEW.church_id
         AND a.id IN (NEW.realized_loss_account_id,NEW.unrealized_loss_account_id)
    )<>2 THEN
       RAISE EXCEPTION 'Realized and unrealized FX losses must map to distinct active, direct-posting, functional-currency expense accounts in the same church.' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$function$

ALTER FUNCTION public.accounting_guard_fx_account_config() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_fx_account_config() FROM PUBLIC, anon, authenticated, service_role;

-- Function accounting_guard_fx_position(); owner=postgres; anon_execute=false; authenticated_execute=false; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_guard_fx_position()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_functional text; v_monetary boolean; v_kind text; v_account_currency text;
BEGIN
    SELECT s.functional_currency INTO v_functional
      FROM public.accounting_settings s
     WHERE s.church_id=NEW.church_id AND s.setup_completed_at IS NOT NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'Initialized Accounting settings are required for an FX position.' USING ERRCODE='55000'; END IF;
    SELECT a.is_monetary_account,a.monetary_account_kind,a.currency_code
      INTO v_monetary,v_kind,v_account_currency
      FROM public.accounting_accounts a
     WHERE a.church_id=NEW.church_id AND a.id=NEW.ledger_account_id;
    IF NOT FOUND OR v_monetary IS NOT TRUE
       OR v_kind NOT IN ('cash','bank','mobile_money')
       OR v_account_currency IS DISTINCT FROM NEW.currency_code
       OR NEW.currency_code IS NOT DISTINCT FROM v_functional THEN
       RAISE EXCEPTION 'FX positions require a foreign-currency cash/bank/mobile-money GL account; transaction posting RPCs validate active status except controlled historical reversals.' USING ERRCODE='23514';
    END IF;
    IF NOT EXISTS (
       SELECT 1 FROM public.accounting_church_currencies cc
       JOIN public.accounting_currency_catalog c ON c.currency_code=cc.currency_code
       WHERE cc.church_id=NEW.church_id AND cc.currency_code=NEW.currency_code
         AND cc.is_enabled IS TRUE AND c.is_current IS TRUE AND c.is_platform_supported IS TRUE
    ) THEN
       RAISE EXCEPTION 'FX position currency must remain enabled and supported for the church.' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$function$

ALTER FUNCTION public.accounting_guard_fx_position() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_fx_position() FROM PUBLIC, anon, authenticated, service_role;

-- Function accounting_guard_fx_valuation_item_mutation(); owner=postgres; anon_execute=false; authenticated_execute=false; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_guard_fx_valuation_item_mutation()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_status text;
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'FX valuation item history cannot be deleted.' USING ERRCODE='55000'; END IF;
 SELECT r.status INTO v_status FROM public.accounting_fx_valuation_runs r
  WHERE r.church_id=COALESCE(NEW.church_id,OLD.church_id)
    AND r.id=COALESCE(NEW.valuation_run_id,OLD.valuation_run_id) FOR SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'FX valuation run for item was not found.' USING ERRCODE='23503'; END IF;
 IF COALESCE(current_setting('app.accounting_allow_fx_item_write',TRUE),'off')<>'on'
    OR (TG_OP='INSERT' AND v_status NOT IN ('draft','calculated'))
    OR (TG_OP='UPDATE' AND v_status NOT IN ('approved','journal_created')) THEN
   RAISE EXCEPTION 'FX valuation item changes are restricted to controlled calculation/journal-generation RPCs.' USING ERRCODE='42501';
 END IF;
 RETURN NEW;
END;
$function$

ALTER FUNCTION public.accounting_guard_fx_valuation_item_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_fx_valuation_item_mutation() FROM PUBLIC, anon, authenticated, service_role;

-- Function accounting_guard_fx_valuation_run_mutation(); owner=postgres; anon_execute=false; authenticated_execute=false; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_guard_fx_valuation_run_mutation()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'FX valuation run history cannot be deleted.' USING ERRCODE='55000'; END IF;
 IF COALESCE(current_setting('app.accounting_allow_fx_run_transition',TRUE),'off')<>'on' THEN
   RAISE EXCEPTION 'FX valuation run changes are allowed only through controlled lifecycle RPCs.' USING ERRCODE='42501';
 END IF;
 RETURN NEW;
END;
$function$

ALTER FUNCTION public.accounting_guard_fx_valuation_run_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_fx_valuation_run_mutation() FROM PUBLIC, anon, authenticated, service_role;

-- Function accounting_prepare_fx_valuation(p_church_id uuid, p_period_id uuid, p_reason text); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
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

ALTER FUNCTION public.accounting_prepare_fx_valuation(p_church_id uuid, p_period_id uuid, p_reason text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_prepare_fx_valuation(p_church_id uuid, p_period_id uuid, p_reason text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_prepare_fx_valuation(p_church_id uuid, p_period_id uuid, p_reason text) TO authenticated;

-- Function accounting_seed_initial_functional_currency(); owner=postgres; anon_execute=false; authenticated_execute=false; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_seed_initial_functional_currency()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_currency_catalog c
        WHERE c.currency_code=NEW.functional_currency
          AND c.is_current IS TRUE AND c.is_platform_supported IS TRUE
    ) THEN
        RAISE EXCEPTION 'Initial functional currency is not a current supported accounting currency.'
            USING ERRCODE='22023';
    END IF;

    INSERT INTO public.accounting_church_currencies(
        church_id,currency_code,is_enabled,enabled_by,enabled_at
    ) VALUES (
        NEW.church_id,NEW.functional_currency,TRUE,auth.uid(),pg_catalog.clock_timestamp()
    ) ON CONFLICT (church_id,currency_code) DO NOTHING;
    RETURN NEW;
END;
$function$

ALTER FUNCTION public.accounting_seed_initial_functional_currency() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_seed_initial_functional_currency() FROM PUBLIC, anon, authenticated, service_role;

-- Function accounting_select_approved_exchange_rate(p_church_id uuid, p_base_currency text, p_quote_currency text, p_effective_on date, p_rate_type text); owner=postgres; anon_execute=false; authenticated_execute=false; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_select_approved_exchange_rate(p_church_id uuid, p_base_currency text, p_quote_currency text, p_effective_on date, p_rate_type text)
 RETURNS TABLE(rate_id uuid, rate_value numeric, effective_date date, revision_no integer, rate_source text, approved_at timestamp with time zone)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT er.id,er.rate_value,er.effective_date,er.revision_no,er.rate_source,er.approved_at
      FROM public.accounting_exchange_rates er
      JOIN public.accounting_church_currencies b
        ON b.church_id=er.church_id AND b.currency_code=er.base_currency AND b.is_enabled IS TRUE
      JOIN public.accounting_church_currencies q
        ON q.church_id=er.church_id AND q.currency_code=er.quote_currency AND q.is_enabled IS TRUE
     WHERE er.church_id=p_church_id
       AND er.base_currency=pg_catalog.upper(pg_catalog.btrim(p_base_currency))
       AND er.quote_currency=pg_catalog.upper(pg_catalog.btrim(p_quote_currency))
       AND er.effective_date<=p_effective_on
       AND er.rate_type=p_rate_type
       AND er.status='approved'
       AND NOT EXISTS(
           SELECT 1 FROM public.accounting_exchange_rates child
           WHERE child.church_id=er.church_id
             AND child.supersedes_rate_id=er.id
             AND child.status='approved'
       )
     ORDER BY er.effective_date DESC,er.revision_no DESC,er.approved_at DESC
     LIMIT 1;
$function$

ALTER FUNCTION public.accounting_select_approved_exchange_rate(p_church_id uuid, p_base_currency text, p_quote_currency text, p_effective_on date, p_rate_type text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_select_approved_exchange_rate(p_church_id uuid, p_base_currency text, p_quote_currency text, p_effective_on date, p_rate_type text) FROM PUBLIC, anon, authenticated, service_role;

-- Function accounting_set_native_multicurrency_journals_enabled(p_church_id uuid, p_enabled boolean, p_reason text); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_set_native_multicurrency_journals_enabled(p_church_id uuid, p_enabled boolean, p_reason text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_previous_enabled boolean;
    v_readiness jsonb;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL OR p_enabled IS NULL THEN
        RAISE EXCEPTION 'Authentication, church and a feature-gate state are required.'
            USING ERRCODE = '22023';
    END IF;

    IF p_reason IS NULL OR pg_catalog.length(pg_catalog.btrim(p_reason)) < 10
       OR pg_catalog.length(pg_catalog.btrim(p_reason)) > 500 THEN
        RAISE EXCEPTION 'Enter an activation/deactivation reason of 10 to 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_church_id::text, 0)
    );

    PERFORM public.assert_church_accounting_permission(
        p_church_id,
        'accounting.settings.manage'
    );

    SELECT s.native_multicurrency_journals_enabled
      INTO v_previous_enabled
      FROM public.accounting_settings AS s
     WHERE s.church_id = p_church_id
       AND s.setup_completed_at IS NOT NULL
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Church accounting must be initialized first.'
            USING ERRCODE = '55000';
    END IF;

    IF v_previous_enabled = p_enabled THEN
        RAISE EXCEPTION 'Native multicurrency is already %.',
            CASE WHEN p_enabled THEN 'enabled' ELSE 'disabled' END
            USING ERRCODE = '55000';
    END IF;

    v_readiness := public.accounting_get_native_multicurrency_readiness(p_church_id);

    IF p_enabled AND COALESCE((v_readiness->>'can_enable')::boolean, false) IS NOT TRUE THEN
        RAISE EXCEPTION 'Native multicurrency cannot be enabled yet. Complete the prerequisites shown in Accounting readiness.'
            USING ERRCODE = '55000',
                  DETAIL = COALESCE(v_readiness->'enable_blockers', '[]'::jsonb)::text;
    END IF;

    IF NOT p_enabled AND COALESCE((v_readiness->>'can_disable')::boolean, false) IS NOT TRUE THEN
        RAISE EXCEPTION 'Native multicurrency cannot be disabled while foreign-currency balances or unfinished valuations remain.'
            USING ERRCODE = '55000',
                  DETAIL = COALESCE(v_readiness->'disable_blockers', '[]'::jsonb)::text;
    END IF;

    UPDATE public.accounting_settings
       SET native_multicurrency_journals_enabled = p_enabled
     WHERE church_id = p_church_id;

    INSERT INTO public.accounting_audit_log (
        church_id, actor_user_id, action, entity_type, entity_id, description, metadata
    )
    VALUES (
        p_church_id,
        v_actor,
        CASE WHEN p_enabled THEN 'native_multicurrency_journals_enabled' ELSE 'native_multicurrency_journals_disabled' END,
        'accounting_settings',
        p_church_id,
        CASE WHEN p_enabled THEN 'Native multicurrency journals feature gate enabled.' ELSE 'Native multicurrency journals feature gate disabled.' END,
        pg_catalog.jsonb_build_object(
            'previous_enabled', v_previous_enabled,
            'enabled', p_enabled,
            'reason', pg_catalog.btrim(p_reason),
            'readiness', v_readiness
        )
    );

    RETURN p_enabled;
END;
$function$

ALTER FUNCTION public.accounting_set_native_multicurrency_journals_enabled(p_church_id uuid, p_enabled boolean, p_reason text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_set_native_multicurrency_journals_enabled(p_church_id uuid, p_enabled boolean, p_reason text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_set_native_multicurrency_journals_enabled(p_church_id uuid, p_enabled boolean, p_reason text) TO authenticated;

-- Function accounting_submit_fx_valuation(p_run_id uuid); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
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

ALTER FUNCTION public.accounting_submit_fx_valuation(p_run_id uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_submit_fx_valuation(p_run_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_submit_fx_valuation(p_run_id uuid) TO authenticated;

-- Function accounting_sync_fx_valuation_journal_status(); owner=postgres; anon_execute=false; authenticated_execute=false; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_sync_fx_valuation_journal_status()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_run record; v_reversal_id uuid; v_rows integer;
BEGIN
 IF NEW.fx_valuation_run_id IS NULL OR NEW.status IS NOT DISTINCT FROM OLD.status THEN RETURN NEW; END IF;
 SELECT r.* INTO v_run FROM public.accounting_fx_valuation_runs r
  WHERE r.church_id=NEW.church_id AND r.id=NEW.fx_valuation_run_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'FX valuation run linked to journal was not found.' USING ERRCODE='23503'; END IF;
 IF OLD.status IN ('draft','submitted','approved') AND NEW.status='posted' THEN
   IF v_run.status<>'journal_created' OR v_run.generated_journal_id IS DISTINCT FROM NEW.id THEN
     RAISE EXCEPTION 'Only the generated journal for a journal-created valuation run can post.' USING ERRCODE='23514';
   END IF;
   IF v_run.supersedes_run_id IS NOT NULL THEN
     PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','on',TRUE);
     UPDATE public.accounting_fx_valuation_runs
        SET status='superseded',superseded_by_run_id=v_run.id,updated_at=pg_catalog.clock_timestamp()
      WHERE church_id=NEW.church_id AND id=v_run.supersedes_run_id AND status IN ('posted','reversed','no_adjustment');
     GET DIAGNOSTICS v_rows=ROW_COUNT;
     PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','off',TRUE);
     IF v_rows<>1 THEN RAISE EXCEPTION 'The prior posted valuation revision is no longer eligible for supersession.' USING ERRCODE='40001'; END IF;
     INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
     VALUES(NEW.church_id,NEW.posted_by,'fx_valuation_superseded','fx_valuation_run',v_run.supersedes_run_id,
       'A later posted period-end valuation revision superseded this revision without deleting its journal history.',
       pg_catalog.jsonb_build_object('superseded_by_run_id',v_run.id,'new_journal_id',NEW.id));
   END IF;
   PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','on',TRUE);
   UPDATE public.accounting_fx_valuation_runs SET status='posted',posted_at=NEW.posted_at,updated_at=pg_catalog.clock_timestamp()
    WHERE church_id=NEW.church_id AND id=v_run.id;
   PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','off',TRUE);
   INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
   VALUES(NEW.church_id,NEW.posted_by,'fx_valuation_posted','fx_valuation_run',v_run.id,
     'Period-end FX valuation journal posted and foreign account/fund carrying positions updated.',
     pg_catalog.jsonb_build_object('journal_id',NEW.id,'posted_at',NEW.posted_at,'revision',v_run.revision));
 ELSIF OLD.status='posted' AND NEW.status='reversed' THEN
   SELECT j.id INTO v_reversal_id FROM public.accounting_journals j
    WHERE j.church_id=NEW.church_id AND j.reversal_of_journal_id=NEW.id AND j.status='posted' LIMIT 1;
   IF v_reversal_id IS NULL THEN RAISE EXCEPTION 'FX valuation journal cannot be marked reversed before its reversal journal posts.' USING ERRCODE='23514'; END IF;
   PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','on',TRUE);
   UPDATE public.accounting_fx_valuation_runs SET status='reversed',reversal_journal_id=v_reversal_id,updated_at=pg_catalog.clock_timestamp()
    WHERE church_id=NEW.church_id AND id=v_run.id AND status='posted';
   GET DIAGNOSTICS v_rows=ROW_COUNT;
   PERFORM pg_catalog.set_config('app.accounting_allow_fx_run_transition','off',TRUE);
   IF v_rows<>1 THEN RAISE EXCEPTION 'FX valuation run state changed before its reversal was finalized.' USING ERRCODE='40001'; END IF;
   INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
   VALUES(NEW.church_id,NEW.reversed_by,'fx_valuation_reversed','fx_valuation_run',v_run.id,
     'Posted period-end FX valuation was reversed through its exact-snapshot reversal journal.',
     pg_catalog.jsonb_build_object('original_journal_id',NEW.id,'reversal_journal_id',v_reversal_id));
 END IF;
 RETURN NEW;
END;
$function$

ALTER FUNCTION public.accounting_sync_fx_valuation_journal_status() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_sync_fx_valuation_journal_status() FROM PUBLIC, anon, authenticated, service_role;

-- Function accounting_update_draft_exchange_rate(p_rate_id uuid, p_rate numeric, p_rate_source text, p_source_reference text, p_notes text); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_update_draft_exchange_rate(p_rate_id uuid, p_rate numeric, p_rate_source text, p_source_reference text, p_notes text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_church uuid; v_old public.accounting_exchange_rates%ROWTYPE;
BEGIN
    SELECT er.church_id INTO v_church FROM public.accounting_exchange_rates er WHERE er.id=p_rate_id;
    IF NOT FOUND OR v_actor IS NULL THEN RAISE EXCEPTION 'Exchange rate or authenticated actor was not found.' USING ERRCODE='42501'; END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_church::text,0));
    PERFORM public.assert_church_accounting_permission(v_church,'accounting.exchange_rates.manage');
    IF p_rate IS NULL OR p_rate<=0 OR p_rate::text IN ('NaN','Infinity','-Infinity') OR p_rate<>pg_catalog.round(p_rate,12) THEN
        RAISE EXCEPTION 'Rate must be positive, finite and no more than 12 decimal places.' USING ERRCODE='22023';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_rate_source,''))) NOT BETWEEN 2 AND 100
       OR (p_source_reference IS NOT NULL AND pg_catalog.length(p_source_reference)>500)
       OR (p_notes IS NOT NULL AND pg_catalog.length(p_notes)>2000) THEN
        RAISE EXCEPTION 'Rate source, reference or notes are invalid.' USING ERRCODE='22023';
    END IF;
    SELECT er.* INTO v_old FROM public.accounting_exchange_rates er
     WHERE er.church_id=v_church AND er.id=p_rate_id AND er.status='draft'
       AND er.created_by=v_actor FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Only the creator may amend their own draft rate.' USING ERRCODE='42501'; END IF;
    UPDATE public.accounting_exchange_rates
       SET rate_value=p_rate,rate_source=pg_catalog.btrim(p_rate_source),
           source_reference=NULLIF(pg_catalog.btrim(p_source_reference),''),
           notes=NULLIF(pg_catalog.btrim(p_notes),'')
     WHERE church_id=v_church AND id=p_rate_id;
    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES(
        v_church,v_actor,'exchange_rate_updated','exchange_rate',p_rate_id,
        'Draft exchange rate amended by its creator.',
        pg_catalog.jsonb_build_object(
          'old_rate',v_old.rate_value,'new_rate',p_rate,
          'old_rate_source',v_old.rate_source,'new_rate_source',pg_catalog.btrim(p_rate_source),
          'old_source_reference',v_old.source_reference,
          'new_source_reference',NULLIF(pg_catalog.btrim(p_source_reference),''),
          'old_notes',v_old.notes,'new_notes',NULLIF(pg_catalog.btrim(p_notes),'')
        )
    );
END;
$function$

ALTER FUNCTION public.accounting_update_draft_exchange_rate(p_rate_id uuid, p_rate numeric, p_rate_source text, p_source_reference text, p_notes text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_update_draft_exchange_rate(p_rate_id uuid, p_rate numeric, p_rate_source text, p_source_reference text, p_notes text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_update_draft_exchange_rate(p_rate_id uuid, p_rate numeric, p_rate_source text, p_source_reference text, p_notes text) TO authenticated;

-- Function accounting_upsert_fx_account_config(p_church_id uuid, p_fund_id uuid, p_realized_gain_account_id uuid, p_realized_loss_account_id uuid, p_unrealized_gain_account_id uuid, p_unrealized_loss_account_id uuid, p_reason text); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_upsert_fx_account_config(p_church_id uuid, p_fund_id uuid, p_realized_gain_account_id uuid, p_realized_loss_account_id uuid, p_unrealized_gain_account_id uuid, p_unrealized_loss_account_id uuid, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_old jsonb; v_new jsonb;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL OR p_fund_id IS NULL THEN
       RAISE EXCEPTION 'Authentication, church and fund are required.' USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
       RAISE EXCEPTION 'A mapping reason of 10 to 500 characters is required.' USING ERRCODE='22023';
    END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::text,0));
    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.fx_accounts.manage');

    SELECT pg_catalog.jsonb_build_object(
      'realized_gain_account_id',c.realized_gain_account_id,
      'realized_loss_account_id',c.realized_loss_account_id,
      'unrealized_gain_account_id',c.unrealized_gain_account_id,
      'unrealized_loss_account_id',c.unrealized_loss_account_id
    ) INTO v_old
    FROM public.accounting_fx_account_config c
    WHERE c.church_id=p_church_id AND c.fund_id=p_fund_id
    FOR UPDATE;

    INSERT INTO public.accounting_fx_account_config(
      church_id,fund_id,realized_gain_account_id,realized_loss_account_id,
      unrealized_gain_account_id,unrealized_loss_account_id,configured_by
    ) VALUES(
      p_church_id,p_fund_id,p_realized_gain_account_id,p_realized_loss_account_id,
      p_unrealized_gain_account_id,p_unrealized_loss_account_id,v_actor
    )
    ON CONFLICT(church_id,fund_id) DO UPDATE SET
      realized_gain_account_id=EXCLUDED.realized_gain_account_id,
      realized_loss_account_id=EXCLUDED.realized_loss_account_id,
      unrealized_gain_account_id=EXCLUDED.unrealized_gain_account_id,
      unrealized_loss_account_id=EXCLUDED.unrealized_loss_account_id,
      configured_by=EXCLUDED.configured_by,
      configured_at=pg_catalog.clock_timestamp(),
      updated_at=pg_catalog.clock_timestamp()
    WHERE (accounting_fx_account_config.realized_gain_account_id,
           accounting_fx_account_config.realized_loss_account_id,
           accounting_fx_account_config.unrealized_gain_account_id,
           accounting_fx_account_config.unrealized_loss_account_id)
       IS DISTINCT FROM
          (EXCLUDED.realized_gain_account_id,EXCLUDED.realized_loss_account_id,
           EXCLUDED.unrealized_gain_account_id,EXCLUDED.unrealized_loss_account_id);

    v_new:=pg_catalog.jsonb_build_object(
      'realized_gain_account_id',p_realized_gain_account_id,
      'realized_loss_account_id',p_realized_loss_account_id,
      'unrealized_gain_account_id',p_unrealized_gain_account_id,
      'unrealized_loss_account_id',p_unrealized_loss_account_id
    );
    IF v_old IS DISTINCT FROM v_new THEN
      INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
      ) VALUES(
        p_church_id,v_actor,'fx_account_mapping_updated','fx_account_config',p_fund_id,
        'Fund-specific FX gain/loss account mapping updated. Reason: '||pg_catalog.btrim(p_reason),
        pg_catalog.jsonb_build_object('fund_id',p_fund_id,'old_mapping',v_old,
          'new_mapping',v_new,'reason',pg_catalog.btrim(p_reason))
      );
    END IF;
END;
$function$

ALTER FUNCTION public.accounting_upsert_fx_account_config(p_church_id uuid, p_fund_id uuid, p_realized_gain_account_id uuid, p_realized_loss_account_id uuid, p_unrealized_gain_account_id uuid, p_unrealized_loss_account_id uuid, p_reason text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_upsert_fx_account_config(p_church_id uuid, p_fund_id uuid, p_realized_gain_account_id uuid, p_realized_loss_account_id uuid, p_unrealized_gain_account_id uuid, p_unrealized_loss_account_id uuid, p_reason text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_upsert_fx_account_config(p_church_id uuid, p_fund_id uuid, p_realized_gain_account_id uuid, p_realized_loss_account_id uuid, p_unrealized_gain_account_id uuid, p_unrealized_loss_account_id uuid, p_reason text) TO authenticated;

-- Function accounting_validate_fx_valuation_snapshot(p_run_id uuid); owner=postgres; anon_execute=false; authenticated_execute=false; service_role_execute=false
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

ALTER FUNCTION public.accounting_validate_fx_valuation_snapshot(p_run_id uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_validate_fx_valuation_snapshot(p_run_id uuid) FROM PUBLIC, anon, authenticated, service_role;

-- Function accounting_approve_reconciliation_v2(p_reconciliation_id uuid); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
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

ALTER FUNCTION public.accounting_approve_reconciliation_v2(p_reconciliation_id uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_approve_reconciliation_v2(p_reconciliation_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_approve_reconciliation_v2(p_reconciliation_id uuid) TO authenticated;

-- Function accounting_assert_journal_native_snapshots(p_journal_id uuid); owner=postgres; anon_execute=false; authenticated_execute=false; service_role_execute=false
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

ALTER FUNCTION public.accounting_assert_journal_native_snapshots(p_journal_id uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_assert_journal_native_snapshots(p_journal_id uuid) FROM PUBLIC, anon, authenticated, service_role;

-- Function accounting_assert_period_close_ready(p_church_id uuid, p_period_id uuid, p_period_start date, p_period_end date, p_functional_currency text, p_timezone_name text, p_excluded_journal_id uuid); owner=postgres; anon_execute=false; authenticated_execute=false; service_role_execute=false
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

ALTER FUNCTION public.accounting_assert_period_close_ready(p_church_id uuid, p_period_id uuid, p_period_start date, p_period_end date, p_functional_currency text, p_timezone_name text, p_excluded_journal_id uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_assert_period_close_ready(p_church_id uuid, p_period_id uuid, p_period_start date, p_period_end date, p_functional_currency text, p_timezone_name text, p_excluded_journal_id uuid) FROM PUBLIC, anon, authenticated, service_role;

-- Function accounting_create_reconciliation_account_v2(p_church_id uuid, p_ledger_account_id uuid, p_account_kind text, p_display_name text, p_institution_name text, p_account_identifier_last4 text, p_currency text); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_create_reconciliation_account_v2(p_church_id uuid, p_ledger_account_id uuid, p_account_kind text, p_display_name text, p_institution_name text, p_account_identifier_last4 text, p_currency text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid(); v_functional text; v_currency text; v_kind text;
    v_is_monetary boolean; v_active boolean; v_direct boolean; v_type text; v_normal text;
    v_account_code text; v_new_id uuid;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL OR p_ledger_account_id IS NULL THEN
      RAISE EXCEPTION 'Authentication, church, and ledger account are required' USING ERRCODE='42501';
    END IF;
    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.reconciliation.manage');
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_ledger_account_id::text,0));

    SELECT s.functional_currency INTO v_functional
      FROM public.accounting_settings s
     WHERE s.church_id=p_church_id AND s.setup_completed_at IS NOT NULL FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Church Accounting setup is incomplete.' USING ERRCODE='55000'; END IF;

    SELECT a.currency_code,a.monetary_account_kind,a.is_monetary_account,a.is_active,
           a.allow_direct_posting,a.account_type,a.normal_balance,a.account_code
      INTO v_currency,v_kind,v_is_monetary,v_active,v_direct,v_type,v_normal,v_account_code
      FROM public.accounting_accounts a
     WHERE a.church_id=p_church_id AND a.id=p_ledger_account_id FOR SHARE;
    IF NOT FOUND OR v_active IS NOT TRUE OR v_direct IS NOT TRUE
       OR v_type<>'asset' OR v_normal<>'debit' OR v_kind IS DISTINCT FROM p_account_kind
       OR v_is_monetary IS NOT TRUE THEN
      RAISE EXCEPTION 'Select an active, direct-posting monetary asset account of the same bank/cash/mobile-money kind.' USING ERRCODE='23514';
    END IF;
    IF p_account_kind IS NULL OR p_account_kind NOT IN ('bank','cash','mobile_money')
       OR p_currency IS DISTINCT FROM v_currency THEN
      RAISE EXCEPTION 'The reconciliation kind/currency must match the ledger account native denomination (%).',v_currency USING ERRCODE='23514';
    END IF;
    IF (p_account_kind='cash' AND COALESCE(v_account_code,'') NOT LIKE '111%')
       OR (p_account_kind='bank' AND COALESCE(v_account_code,'') NOT LIKE '112%')
       OR (p_account_kind='mobile_money' AND COALESCE(v_account_code,'') NOT LIKE '113%') THEN
      RAISE EXCEPTION 'The ledger account code must follow the chart mapping: 111x cash, 112x bank, or 113x mobile money.' USING ERRCODE='23514';
    END IF;
    PERFORM public.accounting_currency_minor_unit(v_currency);
    IF NOT EXISTS (SELECT 1 FROM public.accounting_church_currencies cc
                   WHERE cc.church_id=p_church_id AND cc.currency_code=v_currency AND cc.is_enabled IS TRUE) THEN
      RAISE EXCEPTION 'The native account currency is not enabled for this church.' USING ERRCODE='23514';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_display_name,''))) NOT BETWEEN 1 AND 120
       OR (p_institution_name IS NOT NULL AND pg_catalog.length(pg_catalog.btrim(p_institution_name))>120) THEN
      RAISE EXCEPTION 'Display name or institution name has invalid length.' USING ERRCODE='22023';
    END IF;
    IF p_account_kind='bank' AND
       (NULLIF(pg_catalog.btrim(COALESCE(p_institution_name,'')),'') IS NULL
        OR p_account_identifier_last4 IS NULL OR p_account_identifier_last4 !~ '^[0-9]{4}$') THEN
      RAISE EXCEPTION 'Bank accounts require an institution name and the final four digits only.' USING ERRCODE='22023';
    END IF;
    IF p_account_kind<>'bank' AND p_account_identifier_last4 IS NOT NULL
       AND p_account_identifier_last4 !~ '^[0-9]{4}$' THEN
      RAISE EXCEPTION 'Account identifier must contain the final four digits only.' USING ERRCODE='22023';
    END IF;
    IF EXISTS (SELECT 1 FROM public.accounting_reconciliation_accounts ra
               WHERE ra.church_id=p_church_id AND ra.ledger_account_id=p_ledger_account_id) THEN
      RAISE EXCEPTION 'This ledger account is already registered for reconciliation.' USING ERRCODE='23505';
    END IF;

    INSERT INTO public.accounting_reconciliation_accounts(
      church_id,ledger_account_id,account_kind,display_name,institution_name,
      account_identifier_last4,currency,created_by
    ) VALUES (
      p_church_id,p_ledger_account_id,p_account_kind,pg_catalog.btrim(p_display_name),
      NULLIF(pg_catalog.btrim(COALESCE(p_institution_name,'')),''),
      NULLIF(p_account_identifier_last4,''),v_currency,v_actor
    ) RETURNING id INTO v_new_id;

    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(p_church_id,v_actor,'reconciliation_account_created','reconciliation_account',v_new_id,
      'Native-currency monetary ledger account registered for reconciliation.',
      pg_catalog.jsonb_build_object('ledger_account_id',p_ledger_account_id,'account_kind',p_account_kind,
        'currency',v_currency,'functional_currency',v_functional,'display_name',pg_catalog.btrim(p_display_name)));
    RETURN v_new_id;
END;
$function$

ALTER FUNCTION public.accounting_create_reconciliation_account_v2(p_church_id uuid, p_ledger_account_id uuid, p_account_kind text, p_display_name text, p_institution_name text, p_account_identifier_last4 text, p_currency text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_create_reconciliation_account_v2(p_church_id uuid, p_ledger_account_id uuid, p_account_kind text, p_display_name text, p_institution_name text, p_account_identifier_last4 text, p_currency text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_create_reconciliation_account_v2(p_church_id uuid, p_ledger_account_id uuid, p_account_kind text, p_display_name text, p_institution_name text, p_account_identifier_last4 text, p_currency text) TO authenticated;

-- Function accounting_guard_journal_line_functional_compat(); owner=postgres; anon_execute=false; authenticated_execute=false; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_guard_journal_line_functional_compat()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_account_currency TEXT;
    v_functional_currency TEXT;
    v_journal_date DATE;
    v_is_monetary BOOLEAN;
    v_kind TEXT;
BEGIN
    SELECT a.currency_code,a.is_monetary_account,a.monetary_account_kind,
           j.functional_currency,j.journal_date
      INTO v_account_currency,v_is_monetary,v_kind,v_functional_currency,v_journal_date
      FROM public.accounting_accounts a
      JOIN public.accounting_journals j ON j.church_id=a.church_id
     WHERE a.church_id=NEW.church_id AND a.id=NEW.account_id AND j.id=NEW.journal_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Journal line account or journal does not belong to the supplied church.' USING ERRCODE='23503';
    END IF;


    -- Period-end revaluation is a controlled zero-native-movement exception.
    -- A journal line may use it only when created by the approved FX valuation
    -- journal RPC and linked to the exact immutable valuation item.
    IF v_account_currency<>v_functional_currency
       AND NEW.account_movement_basis='fx_revaluation' THEN
        IF COALESCE(current_setting('app.accounting_allow_fx_valuation_write',TRUE),'off')<>'on'
           OR NEW.fx_valuation_item_id IS NULL
           OR NEW.account_currency IS DISTINCT FROM v_account_currency
           OR NEW.account_debit_amount<>0 OR NEW.account_credit_amount<>0
           OR NEW.account_rate_basis<>'closing'
           OR NEW.account_rate_to_functional IS NULL OR NEW.account_rate_to_functional<=0
           OR NEW.account_exchange_rate_id IS NULL
           OR NEW.account_rate_effective_date IS NULL OR NEW.account_rate_effective_date>v_journal_date
           OR NEW.transaction_currency IS NOT NULL
           OR NEW.transaction_debit_amount IS NOT NULL OR NEW.transaction_credit_amount IS NOT NULL
           OR NEW.transaction_rate_to_functional IS NOT NULL
           OR NEW.transaction_exchange_rate_id IS NOT NULL
           OR NEW.transaction_rate_effective_date IS NOT NULL
           OR NEW.transaction_reference IS NOT NULL
           OR NEW.account_position_id IS NULL
           OR NEW.account_position_version_snapshot IS NULL
           OR NEW.account_position_native_balance_snapshot IS NULL
           OR NEW.account_position_functional_carrying_snapshot IS NULL THEN
            RAISE EXCEPTION 'FX revaluation lines require the privileged valuation writer, zero native movement, closing-rate snapshot and linked position/item.' USING ERRCODE='23514';
        END IF;
        IF NOT EXISTS (
            SELECT 1
              FROM public.accounting_fx_valuation_items i
              JOIN public.accounting_fx_valuation_runs r
                ON r.church_id=i.church_id AND r.id=i.valuation_run_id
             WHERE i.church_id=NEW.church_id AND i.id=NEW.fx_valuation_item_id
               AND r.generated_journal_id=NEW.journal_id
               AND r.status='journal_created'
               AND i.ledger_account_id=NEW.account_id AND i.fund_id=NEW.fund_id
               AND i.currency_code=NEW.account_currency
               AND i.position_id=NEW.account_position_id
               AND i.position_version_snapshot=NEW.account_position_version_snapshot
               AND i.native_balance=NEW.account_position_native_balance_snapshot
               AND i.functional_carrying_amount=NEW.account_position_functional_carrying_snapshot
               AND i.closing_rate_id=NEW.account_exchange_rate_id
               AND i.closing_rate_snapshot=NEW.account_rate_to_functional
               AND i.closing_rate_effective_date=NEW.account_rate_effective_date
               AND ((i.adjustment_amount>0 AND NEW.debit_amount=i.adjustment_amount AND NEW.credit_amount=0)
                 OR (i.adjustment_amount<0 AND NEW.credit_amount=pg_catalog.abs(i.adjustment_amount) AND NEW.debit_amount=0))
        ) THEN
            RAISE EXCEPTION 'FX revaluation line does not match its approved valuation item.' USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;

    -- Reversals of FX revaluation lines preserve their zero-native snapshot.
    IF v_account_currency<>v_functional_currency
       AND NEW.account_movement_basis='reversal_snapshot'
       AND NEW.reversal_of_line_id IS NOT NULL
       AND EXISTS (
            SELECT 1 FROM public.accounting_journal_lines original_line
             WHERE original_line.church_id=NEW.church_id
               AND original_line.id=NEW.reversal_of_line_id
               AND original_line.journal_id<>NEW.journal_id
               AND original_line.account_movement_basis='fx_revaluation'
       ) THEN
        IF NEW.account_debit_amount<>0 OR NEW.account_credit_amount<>0
           OR NEW.account_rate_basis<>'reversal_snapshot'
           OR NEW.account_position_id IS NULL
           OR NEW.account_position_version_snapshot IS NULL
           OR NEW.transaction_currency IS NOT NULL
           OR NEW.transaction_debit_amount IS NOT NULL OR NEW.transaction_credit_amount IS NOT NULL
           OR NEW.transaction_rate_to_functional IS NOT NULL
           OR NEW.transaction_exchange_rate_id IS NOT NULL
           OR NEW.transaction_rate_effective_date IS NOT NULL THEN
            RAISE EXCEPTION 'FX revaluation reversal must preserve the zero-native historical snapshot.' USING ERRCODE='23514';
        END IF;
        RETURN NEW;
    END IF;

    IF v_account_currency=v_functional_currency THEN
        IF NEW.account_movement_basis='reversal_snapshot' THEN
            IF NEW.account_currency IS DISTINCT FROM v_functional_currency
               OR NEW.account_debit_amount IS DISTINCT FROM NEW.debit_amount
               OR NEW.account_credit_amount IS DISTINCT FROM NEW.credit_amount
               OR NEW.account_rate_basis<>'reversal_snapshot'
               OR NEW.account_rate_to_functional IS DISTINCT FROM 1::NUMERIC
               OR NEW.account_exchange_rate_id IS NOT NULL THEN
                RAISE EXCEPTION 'Functional-currency reversal lines must preserve the exact identity snapshot.' USING ERRCODE='23514';
            END IF;
            RETURN NEW;
        END IF;
        IF NEW.transaction_currency IS NOT NULL OR NEW.transaction_debit_amount IS NOT NULL
           OR NEW.transaction_credit_amount IS NOT NULL OR NEW.transaction_rate_to_functional IS NOT NULL
           OR NEW.transaction_exchange_rate_id IS NOT NULL OR NEW.transaction_rate_effective_date IS NOT NULL THEN
            RAISE EXCEPTION 'Functional-currency account lines do not accept a separate transaction-currency payload in this phase.' USING ERRCODE='55000';
        END IF;
        NEW.account_currency:=v_functional_currency;
        NEW.account_debit_amount:=NEW.debit_amount;
        NEW.account_credit_amount:=NEW.credit_amount;
        NEW.account_movement_basis:='functional_identity';
        NEW.account_rate_basis:='identity';
        NEW.account_rate_to_functional:=1;
        NEW.account_exchange_rate_id:=NULL;
        NEW.account_rate_effective_date:=v_journal_date;
        RETURN NEW;
    END IF;

    IF COALESCE(current_setting('app.accounting_allow_native_journal_write',TRUE),'off')<>'on' THEN
        RAISE EXCEPTION 'Foreign-denominated journal-line writes are restricted to the controlled journal workflow.' USING ERRCODE='55000';
    END IF;
    IF v_is_monetary IS NOT TRUE OR v_kind NOT IN ('cash','bank','mobile_money')
       OR NEW.account_currency IS DISTINCT FROM v_account_currency
       OR NEW.account_movement_basis NOT IN ('foreign_inflow_spot','foreign_outflow_moving_average','reversal_snapshot')
       OR NEW.account_rate_basis NOT IN ('spot','moving_average','reversal_snapshot')
       OR NEW.account_position_id IS NULL OR NEW.account_position_version_snapshot IS NULL
       OR NEW.account_position_native_balance_snapshot IS NULL
       OR NEW.account_position_functional_carrying_snapshot IS NULL
       OR NEW.account_rate_to_functional IS NULL OR NEW.account_rate_to_functional<=0
       OR NEW.transaction_currency IS DISTINCT FROM v_account_currency
       OR NEW.transaction_rate_to_functional IS NULL OR NEW.transaction_rate_to_functional<=0
       OR NEW.transaction_exchange_rate_id IS NULL OR NEW.transaction_rate_effective_date IS NULL THEN
        RAISE EXCEPTION 'Foreign journal lines require a supported monetary asset and complete server-generated rate/position snapshots.' USING ERRCODE='23514';
    END IF;
    IF NEW.account_movement_basis='foreign_inflow_spot'
       AND (NEW.account_debit_amount<=0 OR NEW.account_credit_amount<>0 OR NEW.account_rate_basis<>'spot'
            OR NEW.account_exchange_rate_id IS NULL)
       OR NEW.account_movement_basis='foreign_outflow_moving_average'
       AND (NEW.account_credit_amount<=0 OR NEW.account_debit_amount<>0 OR NEW.account_rate_basis<>'moving_average'
            OR NEW.account_exchange_rate_id IS NOT NULL)
       OR NEW.account_movement_basis='reversal_snapshot'
       AND NEW.account_rate_basis<>'reversal_snapshot' THEN
        RAISE EXCEPTION 'Foreign native movement side and rate basis do not agree.' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$function$

ALTER FUNCTION public.accounting_guard_journal_line_functional_compat() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_journal_line_functional_compat() FROM PUBLIC, anon, authenticated, service_role;

-- Function accounting_guard_journal_line_mutation(); owner=postgres; anon_execute=false; authenticated_execute=false; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_guard_journal_line_mutation()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
    v_old_status TEXT;
    v_new_status TEXT;
    v_currency TEXT;
    v_scale INTEGER;
BEGIN
    IF TG_OP IN ('UPDATE', 'DELETE') THEN
        SELECT j.status INTO v_old_status
          FROM public.accounting_journals j
         WHERE j.church_id = OLD.church_id
           AND j.id = OLD.journal_id
         FOR SHARE;

        IF NOT FOUND OR v_old_status <> 'draft' THEN
            RAISE EXCEPTION 'Journal lines cannot be removed or moved from a non-draft journal';
        END IF;
    END IF;

    IF TG_OP IN ('INSERT', 'UPDATE') THEN
        SELECT j.status, j.functional_currency
          INTO v_new_status, v_currency
          FROM public.accounting_journals j
         WHERE j.church_id = NEW.church_id
           AND j.id = NEW.journal_id
         FOR SHARE;

        IF NOT FOUND OR v_new_status <> 'draft' THEN
            RAISE EXCEPTION 'Journal lines may only be inserted or changed while the destination journal is a draft';
        END IF;

        v_scale := CASE v_currency WHEN 'UGX' THEN 0 WHEN 'USD' THEN 2 ELSE NULL END;
        IF v_scale IS NULL
           OR pg_catalog.round(NEW.debit_amount, v_scale) <> NEW.debit_amount
           OR pg_catalog.round(NEW.credit_amount, v_scale) <> NEW.credit_amount THEN
            RAISE EXCEPTION 'Journal line amounts exceed the supported precision for currency %', v_currency;
        END IF;
    END IF;

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    RETURN NEW;
END;
$function$

ALTER FUNCTION public.accounting_guard_journal_line_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_journal_line_mutation() FROM PUBLIC, anon, authenticated, service_role;

-- Function accounting_import_reconciliation_statement_v2(p_church_id uuid, p_reconciliation_account_id uuid, p_statement_type text, p_statement_number text, p_statement_start_date date, p_statement_end_date date, p_opening_balance numeric, p_closing_balance numeric, p_currency text, p_import_file_name text, p_import_sha256 text, p_cash_count_details jsonb, p_lines jsonb); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_import_reconciliation_statement_v2(p_church_id uuid, p_reconciliation_account_id uuid, p_statement_type text, p_statement_number text, p_statement_start_date date, p_statement_end_date date, p_opening_balance numeric, p_closing_balance numeric, p_currency text, p_import_file_name text, p_import_sha256 text, p_cash_count_details jsonb, p_lines jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid:=auth.uid(); v_kind text; v_currency text; v_active boolean;
    v_minor smallint; v_statement_id uuid; v_item jsonb; v_line_no integer;
    v_tx_date date; v_value_date date; v_direction text; v_description text;
    v_reference text; v_amount numeric; v_running numeric; v_source_key text;
    v_is_opening boolean; v_opening_count integer:=0; v_line_count integer:=0;
    v_statement_change numeric:=0; v_counted_total numeric:=0;
    v_denom numeric; v_qty numeric; v_prior_end date; v_prior_close numeric;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL OR p_reconciliation_account_id IS NULL THEN
      RAISE EXCEPTION 'Authentication, church, and reconciliation account are required.' USING ERRCODE='42501';
    END IF;
    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.reconciliation.manage');
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::text,0));
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_reconciliation_account_id::text,0));
    SELECT ra.account_kind,ra.currency,ra.is_active
      INTO v_kind,v_currency,v_active
      FROM public.accounting_reconciliation_accounts ra
     WHERE ra.church_id=p_church_id AND ra.id=p_reconciliation_account_id FOR UPDATE;
    IF NOT FOUND OR v_active IS NOT TRUE THEN
      RAISE EXCEPTION 'Active reconciliation account was not found.' USING ERRCODE='P0002';
    END IF;
    IF p_currency IS DISTINCT FROM v_currency THEN
      RAISE EXCEPTION 'Statement currency must equal registered native account currency (%).',v_currency USING ERRCODE='23514';
    END IF;
    v_minor:=public.accounting_currency_minor_unit(v_currency);
    IF NOT EXISTS (SELECT 1 FROM public.accounting_church_currencies cc
                   WHERE cc.church_id=p_church_id AND cc.currency_code=v_currency AND cc.is_enabled IS TRUE) THEN
      RAISE EXCEPTION 'The reconciliation account currency is no longer enabled for this church.' USING ERRCODE='23514';
    END IF;
    IF p_statement_type IS NULL OR p_statement_type NOT IN ('bank_statement','mobile_money_statement','cash_count')
       OR (v_kind='bank' AND p_statement_type<>'bank_statement')
       OR (v_kind='mobile_money' AND p_statement_type<>'mobile_money_statement')
       OR (v_kind='cash' AND p_statement_type<>'cash_count') THEN
      RAISE EXCEPTION 'Statement type does not match the registered account kind.' USING ERRCODE='23514';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_statement_number,''))) NOT BETWEEN 1 AND 120
       OR p_statement_start_date IS NULL OR p_statement_end_date IS NULL
       OR p_statement_end_date<p_statement_start_date THEN
      RAISE EXCEPTION 'A statement number and valid date range are required.' USING ERRCODE='22023';
    END IF;
    IF p_opening_balance IS NULL OR p_closing_balance IS NULL
       OR p_opening_balance::text IN ('NaN','Infinity','-Infinity')
       OR p_closing_balance::text IN ('NaN','Infinity','-Infinity')
       OR pg_catalog.round(p_opening_balance,v_minor)<>p_opening_balance
       OR pg_catalog.round(p_closing_balance,v_minor)<>p_closing_balance THEN
      RAISE EXCEPTION 'Opening and closing balances must be finite and respect % minor-unit precision.',v_currency USING ERRCODE='22023';
    END IF;
    IF p_statement_type='cash_count' AND p_closing_balance<0 THEN
      RAISE EXCEPTION 'Physical cash count cannot be negative.' USING ERRCODE='22023';
    END IF;
    IF p_import_file_name IS NOT NULL AND pg_catalog.length(p_import_file_name)>255 THEN
      RAISE EXCEPTION 'Import file name cannot exceed 255 characters.' USING ERRCODE='22023';
    END IF;
    IF p_import_sha256 IS NOT NULL AND p_import_sha256 !~ '^[0-9a-fA-F]{64}$' THEN
      RAISE EXCEPTION 'Import SHA-256 must contain exactly 64 hexadecimal characters.' USING ERRCODE='22023';
    END IF;
    IF p_lines IS NULL OR pg_catalog.jsonb_typeof(p_lines)<>'array' THEN
      RAISE EXCEPTION 'Statement lines must be supplied as a JSON array.' USING ERRCODE='22023';
    END IF;

    IF EXISTS (SELECT 1 FROM public.accounting_reconciliation_statements s
               WHERE s.church_id=p_church_id AND s.reconciliation_account_id=p_reconciliation_account_id
                 AND s.status<>'voided'
                 AND s.statement_start_date<=p_statement_end_date
                 AND p_statement_start_date<=s.statement_end_date) THEN
      RAISE EXCEPTION 'Statement date window overlaps a non-voided statement for this account.' USING ERRCODE='23P01';
    END IF;
    IF EXISTS (SELECT 1 FROM public.accounting_reconciliation_statements s
               WHERE s.church_id=p_church_id AND s.reconciliation_account_id=p_reconciliation_account_id
                 AND s.status='imported')
       OR EXISTS (SELECT 1 FROM public.accounting_reconciliations r
                  WHERE r.church_id=p_church_id AND r.reconciliation_account_id=p_reconciliation_account_id
                    AND r.status IN ('draft','submitted','returned','approved')) THEN
      RAISE EXCEPTION 'Complete/cancel the current workflow or void the previous import before importing another statement.' USING ERRCODE='55000';
    END IF;

    SELECT s.statement_end_date,s.closing_balance INTO v_prior_end,v_prior_close
      FROM public.accounting_reconciliations r
      JOIN public.accounting_reconciliation_statements s
        ON s.church_id=r.church_id AND s.id=r.statement_id
     WHERE r.church_id=p_church_id AND r.reconciliation_account_id=p_reconciliation_account_id
       AND r.status='completed'
     ORDER BY s.statement_end_date DESC LIMIT 1;

    IF p_statement_type='cash_count' THEN
      IF p_cash_count_details IS NULL OR pg_catalog.jsonb_typeof(p_cash_count_details)<>'object'
         OR pg_catalog.jsonb_typeof(p_cash_count_details->'items')<>'array'
         OR pg_catalog.jsonb_array_length(p_cash_count_details->'items')<1
         OR pg_catalog.jsonb_array_length(p_lines)<>0
         OR p_statement_start_date<>p_statement_end_date THEN
        RAISE EXCEPTION 'Cash count requires one date, denomination items, and an empty statement-line array.' USING ERRCODE='22023';
      END IF;
      FOR v_item IN SELECT e.value FROM pg_catalog.jsonb_array_elements(p_cash_count_details->'items') e(value) LOOP
        IF pg_catalog.jsonb_typeof(v_item)<>'object'
           OR pg_catalog.jsonb_typeof(v_item->'denomination')<>'number'
           OR pg_catalog.jsonb_typeof(v_item->'quantity')<>'number' THEN
          RAISE EXCEPTION 'Each cash-count item requires numeric denomination and quantity.' USING ERRCODE='22023';
        END IF;
        v_denom:=(v_item->>'denomination')::numeric;
        v_qty:=(v_item->>'quantity')::numeric;
        IF v_denom<=0 OR v_qty<0 OR v_qty<>pg_catalog.trunc(v_qty)
           OR pg_catalog.round(v_denom,v_minor)<>v_denom THEN
          RAISE EXCEPTION 'Cash denomination precision or quantity is invalid for %.',v_currency USING ERRCODE='22023';
        END IF;
        v_counted_total:=v_counted_total+(v_denom*v_qty);
      END LOOP;
      IF pg_catalog.round(v_counted_total,v_minor)<>p_closing_balance THEN
        RAISE EXCEPTION 'Cash denomination total (%) does not equal closing count (%).',v_counted_total,p_closing_balance USING ERRCODE='23514';
      END IF;
    ELSE
      FOR v_item IN SELECT e.value FROM pg_catalog.jsonb_array_elements(p_lines) e(value) LOOP
        IF pg_catalog.jsonb_typeof(v_item)<>'object'
           OR pg_catalog.jsonb_typeof(v_item->'line_number')<>'number'
           OR pg_catalog.jsonb_typeof(v_item->'transaction_date')<>'string'
           OR pg_catalog.jsonb_typeof(v_item->'direction')<>'string'
           OR pg_catalog.jsonb_typeof(v_item->'description')<>'string'
           OR pg_catalog.jsonb_typeof(v_item->'amount')<>'number' THEN
          RAISE EXCEPTION 'Each statement line requires number/date/direction/description/amount fields.' USING ERRCODE='22023';
        END IF;
        IF (v_item->>'line_number')::numeric<>pg_catalog.trunc((v_item->>'line_number')::numeric) THEN
          RAISE EXCEPTION 'Statement line number must be a whole number.' USING ERRCODE='22023';
        END IF;
        v_line_no:=(v_item->>'line_number')::integer;
        v_tx_date:=(v_item->>'transaction_date')::date;
        v_value_date:=NULLIF(v_item->>'value_date','')::date;
        v_direction:=v_item->>'direction';
        v_description:=v_item->>'description';
        v_reference:=v_item->>'reference';
        v_amount:=(v_item->>'amount')::numeric;
        v_running:=NULLIF(v_item->>'running_balance','')::numeric;
        v_source_key:=NULLIF(v_item->>'source_line_key','');
        v_is_opening:=COALESCE((v_item->>'is_opening_balance')::boolean,FALSE);
        IF v_line_no<=0 OR v_tx_date IS NULL OR v_direction NOT IN ('debit','credit')
           OR pg_catalog.length(pg_catalog.btrim(COALESCE(v_description,''))) NOT BETWEEN 1 AND 500
           OR v_amount<=0 OR v_amount::text IN ('NaN','Infinity','-Infinity')
           OR pg_catalog.round(v_amount,v_minor)<>v_amount
           OR (v_running IS NOT NULL AND (v_running::text IN ('NaN','Infinity','-Infinity') OR pg_catalog.round(v_running,v_minor)<>v_running))
           OR (v_reference IS NOT NULL AND pg_catalog.length(v_reference)>160)
           OR (v_source_key IS NOT NULL AND pg_catalog.length(v_source_key) NOT BETWEEN 1 AND 160)
           OR (v_is_opening IS NOT TRUE AND (v_tx_date<p_statement_start_date OR v_tx_date>p_statement_end_date)) THEN
          RAISE EXCEPTION 'Statement line % contains invalid date, amount, precision, direction, or descriptive fields.',v_line_no USING ERRCODE='22023';
        END IF;
        IF v_is_opening THEN
          IF v_tx_date<>p_statement_start_date-1 OR v_amount<>pg_catalog.abs(p_opening_balance)
             OR (p_opening_balance>0 AND v_direction<>'credit')
             OR (p_opening_balance<0 AND v_direction<>'debit') OR p_opening_balance=0 THEN
            RAISE EXCEPTION 'Opening-balance line must represent the signed opening balance one day before the statement period.' USING ERRCODE='23514';
          END IF;
          v_opening_count:=v_opening_count+1;
        ELSE
          v_statement_change:=v_statement_change+CASE WHEN v_direction='credit' THEN v_amount ELSE -v_amount END;
        END IF;
        v_line_count:=v_line_count+1;
      END LOOP;
      IF v_opening_count>1 THEN RAISE EXCEPTION 'A statement can contain only one opening-balance line.' USING ERRCODE='23514'; END IF;
      IF v_prior_end IS NOT NULL THEN
        IF p_statement_start_date<>v_prior_end+1 OR p_opening_balance<>v_prior_close OR v_opening_count<>0 THEN
          RAISE EXCEPTION 'The next statement must start immediately after the latest completed statement and carry forward its closing balance.' USING ERRCODE='23514';
        END IF;
      ELSIF p_opening_balance<>0 AND v_opening_count<>1 THEN
        RAISE EXCEPTION 'The first non-zero opening balance requires one opening-balance line.' USING ERRCODE='23514';
      ELSIF p_opening_balance=0 AND v_opening_count<>0 THEN
        RAISE EXCEPTION 'A zero opening balance must not have an opening-balance line.' USING ERRCODE='23514';
      END IF;
      IF pg_catalog.round(p_opening_balance+v_statement_change,v_minor)<>p_closing_balance THEN
        RAISE EXCEPTION 'Statement lines do not reconcile to the supplied closing balance.' USING ERRCODE='23514';
      END IF;
    END IF;

    INSERT INTO public.accounting_reconciliation_statements(
      church_id,reconciliation_account_id,statement_type,statement_number,
      statement_start_date,statement_end_date,opening_balance,closing_balance,currency,
      import_file_name,import_sha256,cash_count_details,status,imported_by
    ) VALUES(
      p_church_id,p_reconciliation_account_id,p_statement_type,pg_catalog.btrim(p_statement_number),
      p_statement_start_date,p_statement_end_date,p_opening_balance,p_closing_balance,v_currency,
      p_import_file_name,pg_catalog.lower(p_import_sha256),p_cash_count_details,'imported',v_actor
    ) RETURNING id INTO v_statement_id;

    IF p_statement_type<>'cash_count' THEN
      FOR v_item IN SELECT e.value FROM pg_catalog.jsonb_array_elements(p_lines) e(value) LOOP
        INSERT INTO public.accounting_reconciliation_statement_lines(
          church_id,statement_id,line_number,transaction_date,value_date,direction,
          description,reference,amount,running_balance,source_line_key,is_opening_balance
        ) VALUES(
          p_church_id,v_statement_id,(v_item->>'line_number')::integer,
          (v_item->>'transaction_date')::date,NULLIF(v_item->>'value_date','')::date,
          v_item->>'direction',pg_catalog.btrim(v_item->>'description'),NULLIF(v_item->>'reference',''),
          (v_item->>'amount')::numeric,NULLIF(v_item->>'running_balance','')::numeric,
          NULLIF(v_item->>'source_line_key',''),COALESCE((v_item->>'is_opening_balance')::boolean,FALSE)
        );
      END LOOP;
    END IF;

    INSERT INTO public.accounting_audit_log(church_id,actor_user_id,action,entity_type,entity_id,description,metadata)
    VALUES(p_church_id,v_actor,'reconciliation_statement_imported','reconciliation_statement',v_statement_id,
      'Native-currency bank, mobile-money, or cash-count statement imported.',
      pg_catalog.jsonb_build_object('reconciliation_account_id',p_reconciliation_account_id,
        'statement_type',p_statement_type,'statement_number',pg_catalog.btrim(p_statement_number),
        'start_date',p_statement_start_date,'end_date',p_statement_end_date,'currency',v_currency,
        'functional_currency',(SELECT s.functional_currency FROM public.accounting_settings s WHERE s.church_id=p_church_id),
        'line_count',v_line_count,'opening_balance_native',p_opening_balance,'closing_balance_native',p_closing_balance));
    RETURN v_statement_id;
END;
$function$

ALTER FUNCTION public.accounting_import_reconciliation_statement_v2(p_church_id uuid, p_reconciliation_account_id uuid, p_statement_type text, p_statement_number text, p_statement_start_date date, p_statement_end_date date, p_opening_balance numeric, p_closing_balance numeric, p_currency text, p_import_file_name text, p_import_sha256 text, p_cash_count_details jsonb, p_lines jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_import_reconciliation_statement_v2(p_church_id uuid, p_reconciliation_account_id uuid, p_statement_type text, p_statement_number text, p_statement_start_date date, p_statement_end_date date, p_opening_balance numeric, p_closing_balance numeric, p_currency text, p_import_file_name text, p_import_sha256 text, p_cash_count_details jsonb, p_lines jsonb) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_import_reconciliation_statement_v2(p_church_id uuid, p_reconciliation_account_id uuid, p_statement_type text, p_statement_number text, p_statement_start_date date, p_statement_end_date date, p_opening_balance numeric, p_closing_balance numeric, p_currency text, p_import_file_name text, p_import_sha256 text, p_cash_count_details jsonb, p_lines jsonb) TO authenticated;

-- Function accounting_list_reconciliation_candidate_lines_v2(p_reconciliation_id uuid, p_limit integer, p_offset integer); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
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

ALTER FUNCTION public.accounting_list_reconciliation_candidate_lines_v2(p_reconciliation_id uuid, p_limit integer, p_offset integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_list_reconciliation_candidate_lines_v2(p_reconciliation_id uuid, p_limit integer, p_offset integer) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_list_reconciliation_candidate_lines_v2(p_reconciliation_id uuid, p_limit integer, p_offset integer) TO authenticated;

-- Function accounting_match_reconciliation_line_v2(p_reconciliation_id uuid, p_statement_line_id uuid, p_journal_line_id uuid, p_matched_amount numeric); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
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

ALTER FUNCTION public.accounting_match_reconciliation_line_v2(p_reconciliation_id uuid, p_statement_line_id uuid, p_journal_line_id uuid, p_matched_amount numeric) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_match_reconciliation_line_v2(p_reconciliation_id uuid, p_statement_line_id uuid, p_journal_line_id uuid, p_matched_amount numeric) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_match_reconciliation_line_v2(p_reconciliation_id uuid, p_statement_line_id uuid, p_journal_line_id uuid, p_matched_amount numeric) TO authenticated;

-- Function accounting_post_journal(p_journal_id uuid); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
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

ALTER FUNCTION public.accounting_post_journal(p_journal_id uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_post_journal(p_journal_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_post_journal(p_journal_id uuid) TO authenticated;

-- Function accounting_prepare_fiscal_year_close(p_church_id uuid, p_fiscal_year_start date, p_reason text); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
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

ALTER FUNCTION public.accounting_prepare_fiscal_year_close(p_church_id uuid, p_fiscal_year_start date, p_reason text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_prepare_fiscal_year_close(p_church_id uuid, p_fiscal_year_start date, p_reason text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_prepare_fiscal_year_close(p_church_id uuid, p_fiscal_year_start date, p_reason text) TO authenticated;

-- Function accounting_replace_journal_lines(p_church_id uuid, p_journal_id uuid, p_lines jsonb); owner=postgres; anon_execute=false; authenticated_execute=false; service_role_execute=false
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

ALTER FUNCTION public.accounting_replace_journal_lines(p_church_id uuid, p_journal_id uuid, p_lines jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_replace_journal_lines(p_church_id uuid, p_journal_id uuid, p_lines jsonb) FROM PUBLIC, anon, authenticated, service_role;

-- Function accounting_reverse_journal(p_journal_id uuid, p_reversal_date date, p_reason text); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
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

ALTER FUNCTION public.accounting_reverse_journal(p_journal_id uuid, p_reversal_date date, p_reason text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_reverse_journal(p_journal_id uuid, p_reversal_date date, p_reason text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_reverse_journal(p_journal_id uuid, p_reversal_date date, p_reason text) TO authenticated;

-- Function accounting_submit_reconciliation_v2(p_reconciliation_id uuid); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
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

ALTER FUNCTION public.accounting_submit_reconciliation_v2(p_reconciliation_id uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_submit_reconciliation_v2(p_reconciliation_id uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_submit_reconciliation_v2(p_reconciliation_id uuid) TO authenticated;

-- Function accounting_update_reporting_currency(p_church_id uuid, p_reporting_currency text, p_reason text); owner=postgres; anon_execute=false; authenticated_execute=true; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_update_reporting_currency(p_church_id uuid, p_reporting_currency text, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_code text:=NULLIF(pg_catalog.upper(pg_catalog.btrim(p_reporting_currency)),'');
        v_old text;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and church are required.' USING ERRCODE='42501';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'A reason of 10 to 500 characters is required.' USING ERRCODE='22023';
    END IF;
    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_church_id::text,0));
    PERFORM public.assert_church_accounting_permission(p_church_id,'accounting.settings.manage');
    IF v_code IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.accounting_church_currencies cc
        JOIN public.accounting_currency_catalog c ON c.currency_code=cc.currency_code
        WHERE cc.church_id=p_church_id AND cc.currency_code=v_code
          AND cc.is_enabled IS TRUE AND c.is_current IS TRUE
          AND c.is_platform_supported IS TRUE
    ) THEN
        RAISE EXCEPTION 'Reporting currency must be enabled and platform-supported for this church.' USING ERRCODE='23514';
    END IF;
    SELECT s.reporting_currency INTO v_old
      FROM public.accounting_settings s WHERE s.church_id=p_church_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Church accounting has not been initialized.' USING ERRCODE='55000'; END IF;
    IF v_old IS NOT DISTINCT FROM v_code THEN RETURN; END IF;

    UPDATE public.accounting_settings SET reporting_currency=v_code WHERE church_id=p_church_id;
    INSERT INTO public.accounting_audit_log(
        church_id,actor_user_id,action,entity_type,entity_id,description,metadata
    ) VALUES(
        p_church_id,v_actor,'reporting_currency_updated','accounting_settings',NULL,
        'Reporting currency updated. Reason: '||pg_catalog.btrim(p_reason),
        pg_catalog.jsonb_build_object('old_reporting_currency',v_old,
          'new_reporting_currency',v_code,'reason',pg_catalog.btrim(p_reason))
    );
END;
$function$

ALTER FUNCTION public.accounting_update_reporting_currency(p_church_id uuid, p_reporting_currency text, p_reason text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_update_reporting_currency(p_church_id uuid, p_reporting_currency text, p_reason text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_update_reporting_currency(p_church_id uuid, p_reporting_currency text, p_reason text) TO authenticated;

-- Function accounting_validate_journal_line_native_precision(); owner=postgres; anon_execute=false; authenticated_execute=false; service_role_execute=false
CREATE OR REPLACE FUNCTION public.accounting_validate_journal_line_native_precision()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_account_scale smallint; v_transaction_scale smallint;
BEGIN
    v_account_scale:=public.accounting_currency_minor_unit(NEW.account_currency);
    IF v_account_scale IS NULL
       OR pg_catalog.round(NEW.account_debit_amount,v_account_scale)<>NEW.account_debit_amount
       OR pg_catalog.round(NEW.account_credit_amount,v_account_scale)<>NEW.account_credit_amount THEN
        RAISE EXCEPTION 'Native journal-line amounts exceed the precision for account currency %.',NEW.account_currency USING ERRCODE='22023';
    END IF;
    IF NEW.account_rate_to_functional<=0
       OR NEW.account_rate_to_functional::text IN ('NaN','Infinity','-Infinity') THEN
        RAISE EXCEPTION 'Account conversion rate must be positive and finite.' USING ERRCODE='22023';
    END IF;
    IF NEW.transaction_currency IS NOT NULL THEN
        v_transaction_scale:=public.accounting_currency_minor_unit(NEW.transaction_currency);
        IF v_transaction_scale IS NULL
           OR pg_catalog.round(NEW.transaction_debit_amount,v_transaction_scale)<>NEW.transaction_debit_amount
           OR pg_catalog.round(NEW.transaction_credit_amount,v_transaction_scale)<>NEW.transaction_credit_amount THEN
            RAISE EXCEPTION 'Source-transaction amounts exceed the precision for currency %.',NEW.transaction_currency USING ERRCODE='22023';
        END IF;
    END IF;
    RETURN NEW;
END;
$function$

ALTER FUNCTION public.accounting_validate_journal_line_native_precision() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_validate_journal_line_native_precision() FROM PUBLIC, anon, authenticated, service_role;


-- END OF LIVE STAGING SOURCE SNAPSHOT
