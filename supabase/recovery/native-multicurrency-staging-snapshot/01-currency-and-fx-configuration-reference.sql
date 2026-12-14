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
-- 5. Live owner/grant note
-- ---------------------------------------------------------------------------
-- The observed table owner is not asserted here. The live privilege inspection
-- showed authenticated SELECT only on these three tables; anon and
-- service_role had no direct table privileges, and no direct INSERT/UPDATE/
-- DELETE grants existed. The REVOKE/GRANT statements above encode that
-- observed table-level access model. RLS remains the row-level authorization.
