-- BelieversMeet Accounting: native multicurrency schema and ledger foundation.
-- Installs the native denomination/rate/position/valuation objects required by
-- event-ticket checkout and the native journal workflow.
-- Historical backfill rules: existing accounts inherit only the owning
-- church's functional currency; native history is 1:1 identity unless the row
-- is a reversal, which must resolve to one exact inverse source line.
-- No transaction currency, exchange rate or opening FX position is invented.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '180s';
SET LOCAL search_path = pg_catalog, public;

DO $preflight$
BEGIN
    IF pg_catalog.to_regclass('public.accounting_church_currencies') IS NOT NULL
       OR pg_catalog.to_regclass('public.accounting_exchange_rates') IS NOT NULL
       OR pg_catalog.to_regclass('public.accounting_fx_account_config') IS NOT NULL
       OR pg_catalog.to_regclass('public.accounting_fx_account_fund_positions') IS NOT NULL
       OR pg_catalog.to_regclass('public.accounting_fx_valuation_runs') IS NOT NULL
       OR pg_catalog.to_regclass('public.accounting_fx_valuation_items') IS NOT NULL
       OR pg_catalog.to_regprocedure('public.accounting_enable_church_currency(uuid,text)') IS NOT NULL
       OR pg_catalog.to_regprocedure('public.accounting_select_approved_exchange_rate(uuid,text,text,date,text)') IS NOT NULL THEN
        RAISE EXCEPTION 'Native multicurrency preflight failed: supporting objects already exist; inspect source and migration history.';
    END IF;
    IF pg_catalog.to_regclass('public.accounting_event_ticket_mappings') IS NULL
       OR pg_catalog.to_regclass('public.accounting_currency_catalog') IS NULL
       OR pg_catalog.to_regprocedure('public.accounting_currency_minor_unit(text)') IS NULL
       OR pg_catalog.to_regprocedure('public.accounting_set_updated_at()') IS NULL THEN
        RAISE EXCEPTION 'Native multicurrency preflight failed: recovered support tables or tracked currency catalogue are missing.';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.accounting_settings s
        LEFT JOIN public.accounting_currency_catalog c
          ON c.currency_code=s.functional_currency
         AND c.is_current IS TRUE AND c.is_platform_supported IS TRUE
        WHERE c.currency_code IS NULL
    ) THEN
        RAISE EXCEPTION 'Native multicurrency preflight failed: a church functional currency is not current and platform-supported in the ISO catalogue.';
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.accounting_accounts a
        LEFT JOIN public.accounting_settings s ON s.church_id=a.church_id
        WHERE s.church_id IS NULL
    ) THEN
        RAISE EXCEPTION 'Native multicurrency preflight failed: a ledger account has no Accounting settings row.';
    END IF;
END;
$preflight$;

-- Church-enabled currencies, exchange-rate revision history and fund FX maps.
-- ============================================================================
-- BELIEVERSMEET STAGING NATIVE MULTICURRENCY RECOVERY SNAPSHOT
-- File: 01-currency-and-fx-configuration-reference.sql
-- Captured from Staging catalogues on 2026-12-14.
--
-- STATUS: REFERENCE ONLY. NOT AN EXECUTABLE MIGRATION.
-- This is the observed final table/index/RLS/policy/trigger state. It is not
-- the original migration, and it does not include the original data backfill.
-- Do not run this file against Staging or Production.
--
-- Prerequisites in the tracked baseline:
--   public.accounting_currency_catalog
--   public.churches
--   public.accounting_accounts (including UNIQUE (church_id,id))
--   public.accounting_funds (including UNIQUE (church_id,id))
--   public.accounting_set_updated_at()
--   public.has_church_financial_permission(...)
--
-- Trigger helper definitions belong in a separate reference file and must be
-- installed before the CREATE TRIGGER statements below in any future migration.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Church-enabled accounting currencies
-- ---------------------------------------------------------------------------

CREATE TABLE public.accounting_church_currencies (
    church_id uuid NOT NULL,
    currency_code text NOT NULL,
    is_enabled boolean DEFAULT true NOT NULL,
    enabled_by uuid,
    enabled_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    disabled_by uuid,
    disabled_at timestamp with time zone,
    disabled_reason text,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    updated_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT accounting_church_currencies_catalog_fk
        FOREIGN KEY (currency_code)
        REFERENCES public.accounting_currency_catalog(currency_code)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_church_currencies_church_fk
        FOREIGN KEY (church_id) REFERENCES public.churches(id)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_church_currencies_disabled_by_fk
        FOREIGN KEY (disabled_by) REFERENCES auth.users(id)
        ON DELETE SET NULL,
    CONSTRAINT accounting_church_currencies_enabled_by_fk
        FOREIGN KEY (enabled_by) REFERENCES auth.users(id)
        ON DELETE SET NULL,
    CONSTRAINT accounting_church_currencies_pk
        PRIMARY KEY (church_id, currency_code),
    CONSTRAINT accounting_church_currencies_state_chk
        CHECK (
            (
                is_enabled IS TRUE
                AND disabled_by IS NULL
                AND disabled_at IS NULL
                AND disabled_reason IS NULL
            )
            OR
            (
                is_enabled IS FALSE
                AND disabled_at IS NOT NULL
                AND length(btrim(COALESCE(disabled_reason, ''))) BETWEEN 10 AND 500
            )
        )
);

CREATE INDEX accounting_church_currencies_enabled_idx
    ON public.accounting_church_currencies (church_id, currency_code)
    WHERE is_enabled IS TRUE;

ALTER TABLE public.accounting_church_currencies ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.accounting_church_currencies FORCE ROW LEVEL SECURITY;

CREATE POLICY accounting_church_currencies_financial_read
    ON public.accounting_church_currencies
    AS PERMISSIVE FOR SELECT TO authenticated
    USING (public.has_church_financial_permission(
        church_id, 'accounting.currencies.read'
    ));

REVOKE ALL ON TABLE public.accounting_church_currencies
    FROM PUBLIC, anon, authenticated, service_role;

GRANT SELECT ON TABLE public.accounting_church_currencies TO authenticated;

-- ---------------------------------------------------------------------------
-- 2. Append-only exchange-rate history and revision lineage
-- ---------------------------------------------------------------------------

CREATE TABLE public.accounting_exchange_rates (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    church_id uuid NOT NULL,
    base_currency text NOT NULL,
    quote_currency text NOT NULL,
    effective_date date NOT NULL,
    rate_type text NOT NULL,
    rate_value numeric(28,12) NOT NULL,
    rate_source text NOT NULL,
    source_reference text,
    notes text,
    revision_no integer DEFAULT 1 NOT NULL,
    supersedes_rate_id uuid,
    change_reason text,
    status text DEFAULT 'draft'::text NOT NULL,
    created_by uuid NOT NULL,
    created_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    approved_by uuid,
    approved_at timestamp with time zone,
    updated_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT accounting_exchange_rates_approval_chk
        CHECK (
            (status = 'draft' AND approved_by IS NULL AND approved_at IS NULL)
            OR
            (status = 'approved' AND approved_by IS NOT NULL
             AND approved_at IS NOT NULL AND approved_by IS DISTINCT FROM created_by)
        ),
    CONSTRAINT accounting_exchange_rates_approved_by_fk
        FOREIGN KEY (approved_by) REFERENCES auth.users(id) ON DELETE RESTRICT,
    CONSTRAINT accounting_exchange_rates_base_enabled_fk
        FOREIGN KEY (church_id, base_currency)
        REFERENCES public.accounting_church_currencies(church_id, currency_code)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_exchange_rates_church_fk
        FOREIGN KEY (church_id) REFERENCES public.churches(id)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_exchange_rates_church_id_uq UNIQUE (church_id, id),
    CONSTRAINT accounting_exchange_rates_created_by_fk
        FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE RESTRICT,
    CONSTRAINT accounting_exchange_rates_notes_chk
        CHECK (notes IS NULL OR length(notes) <= 2000),
    CONSTRAINT accounting_exchange_rates_pair_chk
        CHECK (base_currency <> quote_currency),
    CONSTRAINT accounting_exchange_rates_parent_fk
        FOREIGN KEY (church_id, supersedes_rate_id)
        REFERENCES public.accounting_exchange_rates(church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_exchange_rates_pkey PRIMARY KEY (id),
    CONSTRAINT accounting_exchange_rates_quote_enabled_fk
        FOREIGN KEY (church_id, quote_currency)
        REFERENCES public.accounting_church_currencies(church_id, currency_code)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_exchange_rates_reason_chk
        CHECK (change_reason IS NULL OR length(btrim(change_reason)) BETWEEN 10 AND 500),
    CONSTRAINT accounting_exchange_rates_reference_chk
        CHECK (source_reference IS NULL OR length(source_reference) <= 500),
    CONSTRAINT accounting_exchange_rates_revision_chk
        CHECK (
            (supersedes_rate_id IS NULL AND revision_no = 1)
            OR
            (supersedes_rate_id IS NOT NULL AND revision_no > 1)
        ),
    CONSTRAINT accounting_exchange_rates_revision_uq
        UNIQUE (church_id, base_currency, quote_currency, effective_date, rate_type, revision_no),
    CONSTRAINT accounting_exchange_rates_source_chk
        CHECK (length(btrim(rate_source)) BETWEEN 2 AND 100),
    CONSTRAINT accounting_exchange_rates_status_chk
        CHECK (status IN ('draft', 'approved')),
    CONSTRAINT accounting_exchange_rates_type_chk
        CHECK (rate_type IN ('spot', 'closing', 'historical')),
    CONSTRAINT accounting_exchange_rates_value_chk
        CHECK (
            rate_value > 0
            AND rate_value::text NOT IN ('NaN', 'Infinity', '-Infinity')
        )
);

CREATE INDEX accounting_exchange_rates_lookup_idx
    ON public.accounting_exchange_rates
       (church_id, base_currency, quote_currency, rate_type,
        effective_date DESC, revision_no DESC)
    WHERE status = 'approved';

CREATE UNIQUE INDEX accounting_exchange_rates_one_child_uq
    ON public.accounting_exchange_rates (church_id, supersedes_rate_id)
    WHERE supersedes_rate_id IS NOT NULL;

CREATE UNIQUE INDEX accounting_exchange_rates_one_root_uq
    ON public.accounting_exchange_rates
       (church_id, base_currency, quote_currency, effective_date, rate_type)
    WHERE supersedes_rate_id IS NULL;

ALTER TABLE public.accounting_exchange_rates ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.accounting_exchange_rates FORCE ROW LEVEL SECURITY;

CREATE POLICY accounting_exchange_rates_financial_read
    ON public.accounting_exchange_rates
    AS PERMISSIVE FOR SELECT TO authenticated
    USING (public.has_church_financial_permission(
        church_id, 'accounting.exchange_rates.read'
    ));

REVOKE ALL ON TABLE public.accounting_exchange_rates
    FROM PUBLIC, anon, authenticated, service_role;

GRANT SELECT ON TABLE public.accounting_exchange_rates TO authenticated;

-- ---------------------------------------------------------------------------
-- 3. Fund-specific realized and unrealized FX gain/loss account mappings
-- ---------------------------------------------------------------------------

CREATE TABLE public.accounting_fx_account_config (
    church_id uuid NOT NULL,
    fund_id uuid NOT NULL,
    realized_gain_account_id uuid NOT NULL,
    realized_loss_account_id uuid NOT NULL,
    unrealized_gain_account_id uuid NOT NULL,
    unrealized_loss_account_id uuid NOT NULL,
    configured_by uuid NOT NULL,
    configured_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    updated_at timestamp with time zone DEFAULT clock_timestamp() NOT NULL,
    CONSTRAINT accounting_fx_account_config_configured_by_fk
        FOREIGN KEY (configured_by) REFERENCES auth.users(id) ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_account_config_distinct_chk
        CHECK (
            realized_gain_account_id <> realized_loss_account_id
            AND realized_gain_account_id <> unrealized_gain_account_id
            AND realized_gain_account_id <> unrealized_loss_account_id
            AND realized_loss_account_id <> unrealized_gain_account_id
            AND realized_loss_account_id <> unrealized_loss_account_id
            AND unrealized_gain_account_id <> unrealized_loss_account_id
        ),
    CONSTRAINT accounting_fx_account_config_fund_fk
        FOREIGN KEY (church_id, fund_id)
        REFERENCES public.accounting_funds(church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_account_config_pk PRIMARY KEY (church_id, fund_id),
    CONSTRAINT accounting_fx_account_config_realized_gain_fk
        FOREIGN KEY (church_id, realized_gain_account_id)
        REFERENCES public.accounting_accounts(church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_account_config_realized_loss_fk
        FOREIGN KEY (church_id, realized_loss_account_id)
        REFERENCES public.accounting_accounts(church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_account_config_unrealized_gain_fk
        FOREIGN KEY (church_id, unrealized_gain_account_id)
        REFERENCES public.accounting_accounts(church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_fx_account_config_unrealized_loss_fk
        FOREIGN KEY (church_id, unrealized_loss_account_id)
        REFERENCES public.accounting_accounts(church_id, id)
        ON DELETE RESTRICT
);

ALTER TABLE public.accounting_fx_account_config ENABLE ROW LEVEL SECURITY;

ALTER TABLE public.accounting_fx_account_config FORCE ROW LEVEL SECURITY;

CREATE POLICY accounting_fx_account_config_financial_read
    ON public.accounting_fx_account_config
    AS PERMISSIVE FOR SELECT TO authenticated
    USING (public.has_church_financial_permission(
        church_id, 'accounting.fx_accounts.manage'
    ));

REVOKE ALL ON TABLE public.accounting_fx_account_config
    FROM PUBLIC, anon, authenticated, service_role;

GRANT SELECT ON TABLE public.accounting_fx_account_config TO authenticated;

-- ---------------------------------------------------------------------------
-- 5. Live owner/grant note
-- ---------------------------------------------------------------------------
-- The observed table owner is not asserted here. The live privilege inspection
-- showed authenticated SELECT only on these three tables; anon and
-- service_role had no direct table privileges, and no direct INSERT/UPDATE/
-- DELETE grants existed. The REVOKE/GRANT statements above encode that
-- observed table-level access model. RLS remains the row-level authorization.

-- Denomination and journal-line native snapshot extensions with validated
-- backfill of existing account and journal history.
-- Seed enabled functional currencies before adding currency FKs.
INSERT INTO public.accounting_church_currencies
    (church_id,currency_code,is_enabled,enabled_at)
SELECT s.church_id,s.functional_currency,TRUE,pg_catalog.clock_timestamp()
FROM public.accounting_settings s
WHERE NOT EXISTS (
  SELECT 1 FROM public.accounting_church_currencies cc
  WHERE cc.church_id=s.church_id AND cc.currency_code=s.functional_currency
)
ON CONFLICT (church_id,currency_code) DO NOTHING;

ALTER TABLE public.accounting_settings
  ADD COLUMN reporting_currency text,
  ADD COLUMN native_multicurrency_journals_enabled boolean DEFAULT false NOT NULL;

ALTER TABLE public.accounting_accounts
  ADD COLUMN currency_code text,
  ADD COLUMN is_monetary_account boolean DEFAULT false NOT NULL,
  ADD COLUMN monetary_account_kind text;

UPDATE public.accounting_accounts a
SET currency_code=s.functional_currency
FROM public.accounting_settings s
WHERE s.church_id=a.church_id AND a.currency_code IS NULL;

DO $account_backfill_check$
BEGIN
  IF EXISTS (SELECT 1 FROM public.accounting_accounts WHERE currency_code IS NULL) THEN
    RAISE EXCEPTION 'Native multicurrency backfill aborted: one or more accounts could not be assigned their church functional currency.';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.accounting_accounts a
    JOIN public.accounting_settings s ON s.church_id=a.church_id
    WHERE a.currency_code IS DISTINCT FROM s.functional_currency
  ) THEN
    RAISE EXCEPTION 'Native multicurrency backfill aborted: existing accounts differ from their church functional currency; manual reconstruction is required.';
  END IF;
END;
$account_backfill_check$;

ALTER TABLE public.accounting_accounts ALTER COLUMN currency_code SET NOT NULL;
ALTER TABLE public.accounting_accounts
  ADD CONSTRAINT accounting_accounts_currency_id_uq UNIQUE (church_id,id,currency_code);

-- These support-table relationships depend on the native account currency key
-- and exchange-rate table, which are introduced in this migration.
ALTER TABLE public.accounting_event_ticket_accounting_snapshots
  ADD CONSTRAINT accounting_event_ticket_snapshots_exchange_rate_fk
  FOREIGN KEY (church_id, exchange_rate_id)
  REFERENCES public.accounting_exchange_rates(church_id,id) ON DELETE RESTRICT;

ALTER TABLE public.accounting_reconciliation_accounts
  ADD CONSTRAINT accounting_reconciliation_accounts_ledger_currency_fk
  FOREIGN KEY (church_id, ledger_account_id, currency)
  REFERENCES public.accounting_accounts(church_id,id,currency_code) ON DELETE RESTRICT;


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

-- Reversals are mapped to the unique exact inverse line from their source
-- journal. Missing or ambiguous matches abort the migration rather than guess.
CREATE TEMP TABLE _bm_native_reversal_backfill_map ON COMMIT DROP AS
SELECT reversal_line.id AS reversal_line_id,
       pg_catalog.count(original_line.id)::integer AS match_count,
       (pg_catalog.array_agg(original_line.id ORDER BY original_line.id))[1] AS original_line_id
FROM public.accounting_journal_lines reversal_line
JOIN public.accounting_journals reversal_journal
  ON reversal_journal.church_id=reversal_line.church_id
 AND reversal_journal.id=reversal_line.journal_id
LEFT JOIN public.accounting_journal_lines original_line
  ON original_line.church_id=reversal_line.church_id
 AND original_line.journal_id=reversal_journal.reversal_of_journal_id
 AND original_line.account_id=reversal_line.account_id
 AND original_line.fund_id IS NOT DISTINCT FROM reversal_line.fund_id
 AND original_line.department_id IS NOT DISTINCT FROM reversal_line.department_id
 AND original_line.debit_amount=reversal_line.credit_amount
 AND original_line.credit_amount=reversal_line.debit_amount
WHERE reversal_journal.reversal_of_journal_id IS NOT NULL
GROUP BY reversal_line.id;

DO $reversal_backfill_check$
BEGIN
  IF EXISTS (SELECT 1 FROM _bm_native_reversal_backfill_map WHERE match_count<>1 OR original_line_id IS NULL) THEN
    RAISE EXCEPTION 'Native multicurrency backfill aborted: historical reversal-line lineage is missing or ambiguous.';
  END IF;
END;
$reversal_backfill_check$;

UPDATE public.accounting_journal_lines line
SET account_currency=backfill.currency_code,
    account_debit_amount=backfill.debit_amount,
    account_credit_amount=backfill.credit_amount,
    account_movement_basis=backfill.movement_basis,
    account_rate_basis=backfill.rate_basis,
    account_rate_to_functional=1,
    account_rate_effective_date=backfill.rate_effective_date,
    reversal_of_line_id=backfill.original_line_id
FROM (
  SELECT l.id AS line_id,
         a.currency_code,
         l.debit_amount,
         l.credit_amount,
         CASE WHEN j.reversal_of_journal_id IS NULL THEN 'functional_identity' ELSE 'reversal_snapshot' END AS movement_basis,
         CASE WHEN j.reversal_of_journal_id IS NULL THEN 'identity' ELSE 'reversal_snapshot' END AS rate_basis,
         COALESCE(source_journal.journal_date,j.journal_date) AS rate_effective_date,
         reversal_map.original_line_id
  FROM public.accounting_journal_lines l
  JOIN public.accounting_accounts a
    ON a.church_id=l.church_id AND a.id=l.account_id
  JOIN public.accounting_journals j
    ON j.church_id=l.church_id AND j.id=l.journal_id
  JOIN public.accounting_settings s ON s.church_id=l.church_id
  LEFT JOIN _bm_native_reversal_backfill_map reversal_map
    ON reversal_map.reversal_line_id=l.id
  LEFT JOIN public.accounting_journals source_journal
    ON source_journal.church_id=j.church_id AND source_journal.id=j.reversal_of_journal_id
  WHERE a.currency_code=s.functional_currency
) AS backfill
WHERE line.id=backfill.line_id;

DO $native_snapshot_backfill_check$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.accounting_journal_lines l
    WHERE l.account_currency IS NULL OR l.account_debit_amount IS NULL
       OR l.account_credit_amount IS NULL OR l.account_movement_basis IS NULL
       OR l.account_rate_basis IS NULL OR l.account_rate_to_functional IS NULL
       OR l.account_rate_effective_date IS NULL
  ) THEN
    RAISE EXCEPTION 'Native multicurrency backfill aborted: journal-line snapshot coverage is incomplete.';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.accounting_journal_lines l
    JOIN public.accounting_accounts a ON a.church_id=l.church_id AND a.id=l.account_id
    WHERE l.account_currency IS DISTINCT FROM a.currency_code
       OR l.account_debit_amount IS DISTINCT FROM l.debit_amount
       OR l.account_credit_amount IS DISTINCT FROM l.credit_amount
  ) THEN
    RAISE EXCEPTION 'Native multicurrency backfill aborted: legacy native amounts or denominations do not match source ledger values.';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.accounting_journal_lines l
    JOIN public.accounting_journals j ON j.church_id=l.church_id AND j.id=l.journal_id
    WHERE j.reversal_of_journal_id IS NOT NULL AND l.reversal_of_line_id IS NULL
  ) THEN
    RAISE EXCEPTION 'Native multicurrency backfill aborted: a reversal snapshot lacks its original line reference.';
  END IF;
END;
$native_snapshot_backfill_check$;

ALTER TABLE public.accounting_journal_lines
  ALTER COLUMN account_currency SET NOT NULL,
  ALTER COLUMN account_debit_amount SET NOT NULL,
  ALTER COLUMN account_credit_amount SET NOT NULL,
  ALTER COLUMN account_movement_basis SET NOT NULL,
  ALTER COLUMN account_rate_basis SET NOT NULL,
  ALTER COLUMN account_rate_to_functional SET NOT NULL,
  ALTER COLUMN account_rate_effective_date SET NOT NULL;

ALTER TABLE public.accounting_journals ADD COLUMN fx_valuation_run_id uuid;

-- FX positions and period-end valuation storage; requires the account currency
-- composite key established above.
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
-- 5. Observed access model
-- ---------------------------------------------------------------------------
-- accounting_fx_account_fund_positions: no policies and no direct table grants.
-- accounting_fx_valuation_runs/items: authenticated SELECT only, filtered by
-- accounting.fx_valuation.read. No anon or direct write grants were observed.

-- Additional current Staging constraints, indexes and the event-ticket/FX
-- journal source-type allow-list. Triggers are installed after the helpers.
-- Live Staging delta for four existing Accounting ledger tables.
-- Captured 2026-12-14. REFERENCE ONLY; not an executable migration.
-- Adds missing multicurrency constraints/indexes/triggers and replaces the
-- old journal source_type check with the Staging event-ticket/FX-aware check.
-- Columns are handled separately in the backfill/extension migration.

ALTER TABLE public.accounting_journals DROP CONSTRAINT accounting_journals_source_type_chk;

ALTER TABLE public.accounting_accounts ADD CONSTRAINT "accounting_accounts_currency_enabled_fk" FOREIGN KEY (church_id, currency_code) REFERENCES accounting_church_currencies(church_id, currency_code) ON DELETE RESTRICT;

ALTER TABLE public.accounting_accounts ADD CONSTRAINT "accounting_accounts_monetary_asset_chk" CHECK (((NOT is_monetary_account) OR ((account_type = 'asset'::text) AND (normal_balance = 'debit'::text) AND (allow_direct_posting IS TRUE))));

ALTER TABLE public.accounting_accounts ADD CONSTRAINT "accounting_accounts_monetary_kind_chk" CHECK ((((is_monetary_account IS TRUE) AND (monetary_account_kind IS NOT NULL) AND (monetary_account_kind = ANY (ARRAY['cash'::text, 'bank'::text, 'mobile_money'::text]))) OR ((is_monetary_account IS FALSE) AND (monetary_account_kind IS NULL))));

CREATE INDEX accounting_accounts_church_currency_idx ON public.accounting_accounts USING btree (church_id, currency_code, is_active);

ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_account_currency_fk" FOREIGN KEY (church_id, account_id, account_currency) REFERENCES accounting_accounts(church_id, id, currency_code) ON DELETE RESTRICT;

ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_account_enabled_currency_fk" FOREIGN KEY (church_id, account_currency) REFERENCES accounting_church_currencies(church_id, currency_code) ON DELETE RESTRICT;

ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_account_movement_basis_chk" CHECK ((account_movement_basis = ANY (ARRAY['functional_identity'::text, 'foreign_inflow_spot'::text, 'foreign_outflow_moving_average'::text, 'fx_revaluation'::text, 'reversal_snapshot'::text])));

ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_account_native_amount_chk" CHECK ((((account_movement_basis = 'fx_revaluation'::text) AND (account_debit_amount = (0)::numeric) AND (account_credit_amount = (0)::numeric)) OR ((account_movement_basis <> 'fx_revaluation'::text) AND (((account_debit_amount > (0)::numeric) AND (account_credit_amount = (0)::numeric)) OR ((account_credit_amount > (0)::numeric) AND (account_debit_amount = (0)::numeric))))));

ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_account_rate_basis_chk" CHECK ((account_rate_basis = ANY (ARRAY['identity'::text, 'spot'::text, 'moving_average'::text, 'closing'::text, 'reversal_snapshot'::text])));

ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_account_rate_chk" CHECK (((account_rate_to_functional > (0)::numeric) AND ((account_rate_to_functional)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text]))));

ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_account_rate_fk" FOREIGN KEY (church_id, account_exchange_rate_id) REFERENCES accounting_exchange_rates(church_id, id) ON DELETE RESTRICT;

ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_fx_valuation_item_fk" FOREIGN KEY (church_id, fx_valuation_item_id) REFERENCES accounting_fx_valuation_items(church_id, id) ON DELETE RESTRICT;

ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_one_reversal_per_original_line_uq" UNIQUE (church_id, journal_id, reversal_of_line_id);

ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_position_fk" FOREIGN KEY (church_id, account_position_id, account_id, fund_id, account_currency) REFERENCES accounting_fx_account_fund_positions(church_id, id, ledger_account_id, fund_id, currency_code) ON DELETE RESTRICT;

ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_position_snapshot_chk" CHECK ((((account_position_id IS NULL) AND (account_position_version_snapshot IS NULL) AND (account_position_native_balance_snapshot IS NULL) AND (account_position_functional_carrying_snapshot IS NULL)) OR ((account_position_id IS NOT NULL) AND (account_position_version_snapshot IS NOT NULL) AND (account_position_version_snapshot >= 0) AND (account_position_native_balance_snapshot IS NOT NULL) AND (account_position_native_balance_snapshot >= (0)::numeric) AND ((account_position_native_balance_snapshot)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (account_position_functional_carrying_snapshot IS NOT NULL) AND (account_position_functional_carrying_snapshot >= (0)::numeric) AND ((account_position_functional_carrying_snapshot)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])))));

ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_reversal_of_line_fk" FOREIGN KEY (church_id, reversal_of_line_id) REFERENCES accounting_journal_lines(church_id, id) ON DELETE RESTRICT;

ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_transaction_currency_fk" FOREIGN KEY (church_id, transaction_currency) REFERENCES accounting_church_currencies(church_id, currency_code) ON DELETE RESTRICT;

ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_transaction_fields_chk" CHECK ((((transaction_currency IS NULL) AND (transaction_debit_amount IS NULL) AND (transaction_credit_amount IS NULL) AND (transaction_rate_to_functional IS NULL) AND (transaction_exchange_rate_id IS NULL) AND (transaction_rate_effective_date IS NULL) AND (transaction_reference IS NULL)) OR ((transaction_currency IS NOT NULL) AND (transaction_debit_amount IS NOT NULL) AND (transaction_credit_amount IS NOT NULL) AND (transaction_rate_to_functional IS NOT NULL) AND (transaction_rate_effective_date IS NOT NULL) AND (transaction_rate_to_functional > (0)::numeric) AND ((transaction_rate_to_functional)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND ((transaction_debit_amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND ((transaction_credit_amount)::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])) AND (((transaction_debit_amount > (0)::numeric) AND (transaction_credit_amount = (0)::numeric)) OR ((transaction_credit_amount > (0)::numeric) AND (transaction_debit_amount = (0)::numeric))))));

ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_transaction_rate_fk" FOREIGN KEY (church_id, transaction_exchange_rate_id) REFERENCES accounting_exchange_rates(church_id, id) ON DELETE RESTRICT;

ALTER TABLE public.accounting_journal_lines ADD CONSTRAINT "accounting_journal_lines_transaction_reference_chk" CHECK (((transaction_reference IS NULL) OR (length(transaction_reference) <= 500)));

CREATE INDEX accounting_journal_lines_native_account_idx ON public.accounting_journal_lines USING btree (church_id, account_id, fund_id, journal_id);

CREATE INDEX accounting_journal_lines_position_idx ON public.accounting_journal_lines USING btree (church_id, account_position_id, journal_id) WHERE (account_position_id IS NOT NULL);

CREATE INDEX accounting_journal_lines_reversal_line_idx ON public.accounting_journal_lines USING btree (church_id, reversal_of_line_id) WHERE (reversal_of_line_id IS NOT NULL);

CREATE INDEX accounting_journal_lines_transaction_currency_idx ON public.accounting_journal_lines USING btree (church_id, transaction_currency, journal_id) WHERE (transaction_currency IS NOT NULL);

ALTER TABLE public.accounting_journals ADD CONSTRAINT "accounting_journals_event_ticket_source_type_chk" CHECK ((source_type = ANY (ARRAY['manual'::text, 'pesapal_payment'::text, 'pesapal_reversal'::text, 'manual_reversal'::text, 'fx_valuation'::text, 'event_ticket_payment'::text, 'event_ticket_revenue'::text])));

ALTER TABLE public.accounting_journals ADD CONSTRAINT "accounting_journals_fx_valuation_run_fk" FOREIGN KEY (church_id, fx_valuation_run_id) REFERENCES accounting_fx_valuation_runs(church_id, id) ON DELETE RESTRICT;

CREATE UNIQUE INDEX accounting_journals_one_fx_valuation_journal_uq ON public.accounting_journals USING btree (church_id, fx_valuation_run_id) WHERE (fx_valuation_run_id IS NOT NULL);

ALTER TABLE public.accounting_settings ADD CONSTRAINT "accounting_settings_functional_currency_enabled_fk" FOREIGN KEY (church_id, functional_currency) REFERENCES accounting_church_currencies(church_id, currency_code) DEFERRABLE INITIALLY DEFERRED;

ALTER TABLE public.accounting_settings ADD CONSTRAINT "accounting_settings_native_multicurrency_gate_chk" CHECK ((native_multicurrency_journals_enabled = ANY (ARRAY[true, false])));

ALTER TABLE public.accounting_settings ADD CONSTRAINT "accounting_settings_reporting_currency_enabled_fk" FOREIGN KEY (church_id, reporting_currency) REFERENCES accounting_church_currencies(church_id, currency_code) DEFERRABLE INITIALLY DEFERRED;

-- Exact helper/RPC definitions and ACLs captured from the Staging source.
-- STAGING LIVE CURRENCY/FX ACCOUNT GUARD FUNCTION SNAPSHOT
-- Reference only; not an executable migration. Captured 2026-12-14.
-- The functions in this file are internal trigger/guard helpers.

-- accounting_guard_account_currency()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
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
;

ALTER FUNCTION public.accounting_guard_account_currency() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_account_currency() FROM PUBLIC, anon, authenticated, service_role;

-- accounting_guard_currency_disable_account_dependency()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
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
;

ALTER FUNCTION public.accounting_guard_currency_disable_account_dependency() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_currency_disable_account_dependency() FROM PUBLIC, anon, authenticated, service_role;

-- accounting_guard_enabled_currency_settings()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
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
;

ALTER FUNCTION public.accounting_guard_enabled_currency_settings() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_enabled_currency_settings() FROM PUBLIC, anon, authenticated, service_role;

-- accounting_guard_fx_position()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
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
;

ALTER FUNCTION public.accounting_guard_fx_position() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_fx_position() FROM PUBLIC, anon, authenticated, service_role;

-- accounting_seed_initial_functional_currency()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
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
;

ALTER FUNCTION public.accounting_seed_initial_functional_currency() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_seed_initial_functional_currency() FROM PUBLIC, anon, authenticated, service_role;


-- STAGING LIVE EXCHANGE-RATE AND FX MAPPING FUNCTION SNAPSHOT
-- Reference only; not an executable migration. Captured 2026-12-14.
-- Includes authenticated RPCs and internal guard/selector functions.

-- accounting_approve_exchange_rate(p_rate_id uuid)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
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
;

ALTER FUNCTION public.accounting_approve_exchange_rate(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_approve_exchange_rate(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_approve_exchange_rate(uuid) TO authenticated;

-- accounting_correct_exchange_rate(p_rate_id uuid, p_corrected_rate numeric, p_rate_source text, p_source_reference text, p_reason text, p_notes text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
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
;

ALTER FUNCTION public.accounting_correct_exchange_rate(uuid, numeric, text, text, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_correct_exchange_rate(uuid, numeric, text, text, text, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_correct_exchange_rate(uuid, numeric, text, text, text, text) TO authenticated;

-- accounting_create_exchange_rate(p_church_id uuid, p_base_currency text, p_quote_currency text, p_effective_date date, p_rate_type text, p_rate numeric, p_rate_source text, p_source_reference text, p_notes text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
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
;

ALTER FUNCTION public.accounting_create_exchange_rate(uuid, text, text, date, text, numeric, text, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_create_exchange_rate(uuid, text, text, date, text, numeric, text, text, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_create_exchange_rate(uuid, text, text, date, text, numeric, text, text, text) TO authenticated;

-- accounting_guard_exchange_rate_mutation()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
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
;

ALTER FUNCTION public.accounting_guard_exchange_rate_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_exchange_rate_mutation() FROM PUBLIC, anon, authenticated, service_role;

-- accounting_guard_fx_account_config()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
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
;

ALTER FUNCTION public.accounting_guard_fx_account_config() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_fx_account_config() FROM PUBLIC, anon, authenticated, service_role;

-- accounting_select_approved_exchange_rate(p_church_id uuid, p_base_currency text, p_quote_currency text, p_effective_on date, p_rate_type text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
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
;

ALTER FUNCTION public.accounting_select_approved_exchange_rate(uuid, text, text, date, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_select_approved_exchange_rate(uuid, text, text, date, text) FROM PUBLIC, anon, authenticated, service_role;

-- accounting_update_draft_exchange_rate(p_rate_id uuid, p_rate numeric, p_rate_source text, p_source_reference text, p_notes text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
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
;

ALTER FUNCTION public.accounting_update_draft_exchange_rate(uuid, numeric, text, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_update_draft_exchange_rate(uuid, numeric, text, text, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_update_draft_exchange_rate(uuid, numeric, text, text, text) TO authenticated;


-- STAGING LIVE JOURNAL/FX GUARD FUNCTIONS SNAPSHOT
-- Reference only; not an executable migration. Captured 2026-12-14.
-- Exact live definitions and observed ownership/EXECUTE grants.
-- Internal write guards must not be directly executable by API roles.

-- accounting_guard_fx_valuation_item_mutation()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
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
;

ALTER FUNCTION public.accounting_guard_fx_valuation_item_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_fx_valuation_item_mutation() FROM PUBLIC, anon, authenticated, service_role;

-- accounting_guard_fx_valuation_run_mutation()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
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
;

ALTER FUNCTION public.accounting_guard_fx_valuation_run_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_fx_valuation_run_mutation() FROM PUBLIC, anon, authenticated, service_role;

-- accounting_guard_journal_line_functional_compat()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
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
;

ALTER FUNCTION public.accounting_guard_journal_line_functional_compat() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_journal_line_functional_compat() FROM PUBLIC, anon, authenticated, service_role;

-- accounting_sync_fx_valuation_journal_status()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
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
;

ALTER FUNCTION public.accounting_sync_fx_valuation_journal_status() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_sync_fx_valuation_journal_status() FROM PUBLIC, anon, authenticated, service_role;

-- accounting_validate_journal_line_native_precision()
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false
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
;

ALTER FUNCTION public.accounting_validate_journal_line_native_precision() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_validate_journal_line_native_precision() FROM PUBLIC, anon, authenticated, service_role;


-- STAGING LIVE CURRENCY AND MONETARY ACCOUNT RPC SNAPSHOT
-- Reference only; not an executable migration. Captured 2026-12-14.

-- accounting_configure_monetary_account(p_church_id uuid, p_account_id uuid, p_currency_code text, p_monetary_kind text, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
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
;

ALTER FUNCTION public.accounting_configure_monetary_account(uuid, uuid, text, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_configure_monetary_account(uuid, uuid, text, text, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_configure_monetary_account(uuid, uuid, text, text, text) TO authenticated;

-- accounting_disable_church_currency(p_church_id uuid, p_currency_code text, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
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
;

ALTER FUNCTION public.accounting_disable_church_currency(uuid, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_disable_church_currency(uuid, text, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_disable_church_currency(uuid, text, text) TO authenticated;

-- accounting_enable_church_currency(p_church_id uuid, p_currency_code text, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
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
;

ALTER FUNCTION public.accounting_enable_church_currency(uuid, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_enable_church_currency(uuid, text, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_enable_church_currency(uuid, text, text) TO authenticated;

-- accounting_upsert_fx_account_config(p_church_id uuid, p_fund_id uuid, p_realized_gain_account_id uuid, p_realized_loss_account_id uuid, p_unrealized_gain_account_id uuid, p_unrealized_loss_account_id uuid, p_reason text)
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false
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
;

ALTER FUNCTION public.accounting_upsert_fx_account_config(uuid, uuid, uuid, uuid, uuid, uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_upsert_fx_account_config(uuid, uuid, uuid, uuid, uuid, uuid, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_upsert_fx_account_config(uuid, uuid, uuid, uuid, uuid, uuid, text) TO authenticated;


-- Event-ticket receipt trigger function.
-- Live Staging event-ticket receipt trigger function.
-- Captured 2026-12-14. REFERENCE ONLY; not an executable migration.
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false

CREATE OR REPLACE FUNCTION public.accounting_event_ticket_receipt_posted_trigger()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_transaction_id UUID;
BEGIN
    IF NEW.status = 'posted'
       AND OLD.status IS DISTINCT FROM NEW.status
       AND NEW.source_type = 'event_ticket_payment'
       AND NEW.source_event_id IS NOT NULL THEN
        SELECT e.source_transaction_id INTO v_transaction_id
          FROM public.accounting_source_events e
         WHERE e.church_id = NEW.church_id AND e.id = NEW.source_event_id
           AND e.event_type = 'ticket_payment_completed';
        IF v_transaction_id IS NOT NULL THEN
            BEGIN
                PERFORM public.accounting_event_ticket_try_recognize_order(v_transaction_id);
            EXCEPTION WHEN OTHERS THEN
                RAISE WARNING 'Event-ticket revenue recognition retry failed for transaction %: %',
                    v_transaction_id, SQLERRM;
            END;
        END IF;
    END IF;
    RETURN NEW;
END;
$function$
;

ALTER FUNCTION public.accounting_event_ticket_receipt_posted_trigger() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_event_ticket_receipt_posted_trigger() FROM PUBLIC, anon, authenticated, service_role;


-- Triggers for currency, FX positions/valuations and native ledger validation.
-- ---------------------------------------------------------------------------
-- 4. Observed triggers (requires guard functions from the function snapshot)
-- ---------------------------------------------------------------------------

CREATE TRIGGER accounting_church_currencies_10_account_dependency_trg
    BEFORE UPDATE OF is_enabled ON public.accounting_church_currencies
    FOR EACH ROW EXECUTE FUNCTION public.accounting_guard_currency_disable_account_dependency();

CREATE TRIGGER accounting_church_currencies_updated_at_trg
    BEFORE UPDATE ON public.accounting_church_currencies
    FOR EACH ROW EXECUTE FUNCTION public.accounting_set_updated_at();

CREATE TRIGGER accounting_exchange_rates_mutation_guard_trg
    BEFORE INSERT OR DELETE OR UPDATE ON public.accounting_exchange_rates
    FOR EACH ROW EXECUTE FUNCTION public.accounting_guard_exchange_rate_mutation();

CREATE TRIGGER accounting_exchange_rates_updated_at_trg
    BEFORE UPDATE ON public.accounting_exchange_rates
    FOR EACH ROW EXECUTE FUNCTION public.accounting_set_updated_at();

CREATE TRIGGER accounting_fx_account_config_guard_trg
    BEFORE INSERT OR UPDATE ON public.accounting_fx_account_config
    FOR EACH ROW EXECUTE FUNCTION public.accounting_guard_fx_account_config();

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

CREATE TRIGGER accounting_accounts_currency_guard_trg BEFORE INSERT OR UPDATE OF currency_code, is_monetary_account, monetary_account_kind, account_type, normal_balance, allow_direct_posting ON accounting_accounts FOR EACH ROW EXECUTE FUNCTION accounting_guard_account_currency();

CREATE TRIGGER accounting_journal_lines_10_native_compat_trg BEFORE INSERT ON accounting_journal_lines FOR EACH ROW EXECUTE FUNCTION accounting_guard_journal_line_functional_compat();

CREATE TRIGGER accounting_journal_lines_20_native_precision_trg BEFORE INSERT OR UPDATE ON accounting_journal_lines FOR EACH ROW EXECUTE FUNCTION accounting_validate_journal_line_native_precision();

CREATE TRIGGER accounting_event_ticket_receipt_posted_trg AFTER UPDATE OF status ON accounting_journals FOR EACH ROW WHEN (new.status = 'posted'::text) EXECUTE FUNCTION accounting_event_ticket_receipt_posted_trigger();

CREATE TRIGGER accounting_journals_fx_valuation_status_sync_trg AFTER UPDATE OF status ON accounting_journals FOR EACH ROW EXECUTE FUNCTION accounting_sync_fx_valuation_journal_status();

CREATE TRIGGER accounting_settings_guard_enabled_currency_trg BEFORE UPDATE OF functional_currency, reporting_currency ON accounting_settings FOR EACH ROW EXECUTE FUNCTION accounting_guard_enabled_currency_settings();

CREATE TRIGGER accounting_settings_seed_functional_currency_trg AFTER INSERT ON accounting_settings FOR EACH ROW EXECUTE FUNCTION accounting_seed_initial_functional_currency();

COMMIT;
