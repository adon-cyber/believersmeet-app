-- Restore the accounting exchange-rate table present in Staging but absent
-- from the recorded migration chain. This migration precedes the event-ticket
-- deferred-revenue snapshot FK that references accounting_exchange_rates.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
BEGIN
    IF to_regclass('public.accounting_accounts') IS NULL
       OR to_regclass('public.accounting_church_currencies') IS NULL
       OR to_regclass('public.accounting_departments') IS NULL
       OR to_regclass('public.churches') IS NULL
       OR to_regclass('auth.users') IS NULL THEN
        RAISE EXCEPTION 'Exchange-rate recovery requires the church, accounting-account, department, currency and Auth foundations.';
    END IF;

    IF to_regprocedure('public.accounting_set_updated_at()') IS NULL
       OR to_regprocedure('public.has_church_financial_permission(uuid,text)') IS NULL THEN
        RAISE EXCEPTION 'Exchange-rate recovery requires the accounting timestamp and financial-read permission helpers.';
    END IF;

    IF to_regclass('public.accounting_exchange_rates') IS NOT NULL
       OR to_regprocedure('public.accounting_guard_exchange_rate_mutation()') IS NOT NULL THEN
        RAISE EXCEPTION 'Exchange-rate table or mutation guard already exists; inspect schema history before replaying this recovery.';
    END IF;
END;
$preflight$;

CREATE TABLE public.accounting_exchange_rates (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    base_currency text NOT NULL,
    quote_currency text NOT NULL,
    effective_date date NOT NULL,
    rate_type text NOT NULL,
    rate_value numeric(28,12) NOT NULL,
    rate_source text NOT NULL,
    source_reference text,
    notes text,
    revision_no integer NOT NULL DEFAULT 1,
    supersedes_rate_id uuid,
    change_reason text,
    status text NOT NULL DEFAULT 'draft',
    created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    approved_by uuid REFERENCES auth.users(id) ON DELETE RESTRICT,
    approved_at timestamptz,
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT accounting_exchange_rates_church_id_uq
        UNIQUE (church_id, id),
    CONSTRAINT accounting_exchange_rates_approved_by_fk
        FOREIGN KEY (approved_by) REFERENCES auth.users(id) ON DELETE RESTRICT,
    CONSTRAINT accounting_exchange_rates_base_enabled_fk
        FOREIGN KEY (church_id, base_currency)
        REFERENCES public.accounting_church_currencies(church_id, currency_code)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_exchange_rates_quote_enabled_fk
        FOREIGN KEY (church_id, quote_currency)
        REFERENCES public.accounting_church_currencies(church_id, currency_code)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_exchange_rates_created_by_fk
        FOREIGN KEY (created_by) REFERENCES auth.users(id) ON DELETE RESTRICT,
    CONSTRAINT accounting_exchange_rates_parent_fk
        FOREIGN KEY (church_id, supersedes_rate_id)
        REFERENCES public.accounting_exchange_rates(church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_exchange_rates_notes_chk
        CHECK (notes IS NULL OR length(notes) <= 2000),
    CONSTRAINT accounting_exchange_rates_pair_chk
        CHECK (base_currency <> quote_currency),
    CONSTRAINT accounting_exchange_rates_reason_chk
        CHECK (
            change_reason IS NULL
            OR (
                length(btrim(change_reason)) >= 10
                AND length(btrim(change_reason)) <= 500
            )
        ),
    CONSTRAINT accounting_exchange_rates_reference_chk
        CHECK (source_reference IS NULL OR length(source_reference) <= 500),
    CONSTRAINT accounting_exchange_rates_revision_chk
        CHECK (
            (supersedes_rate_id IS NULL AND revision_no = 1)
            OR (supersedes_rate_id IS NOT NULL AND revision_no > 1)
        ),
    CONSTRAINT accounting_exchange_rates_revision_uq
        UNIQUE (church_id, base_currency, quote_currency, effective_date, rate_type, revision_no),
    CONSTRAINT accounting_exchange_rates_source_chk
        CHECK (length(btrim(rate_source)) >= 2 AND length(btrim(rate_source)) <= 100),
    CONSTRAINT accounting_exchange_rates_status_chk
        CHECK (status IN ('draft', 'approved')),
    CONSTRAINT accounting_exchange_rates_type_chk
        CHECK (rate_type IN ('spot', 'closing', 'historical')),
    CONSTRAINT accounting_exchange_rates_value_chk
        CHECK (
            rate_value > 0
            AND rate_value::text NOT IN ('NaN', 'Infinity', '-Infinity')
        ),
    CONSTRAINT accounting_exchange_rates_approval_chk
        CHECK (
            (
                status = 'draft'
                AND approved_by IS NULL
                AND approved_at IS NULL
            )
            OR (
                status = 'approved'
                AND approved_by IS NOT NULL
                AND approved_at IS NOT NULL
                AND approved_by IS DISTINCT FROM created_by
            )
        )
);

CREATE INDEX accounting_exchange_rates_lookup_idx
    ON public.accounting_exchange_rates (
        church_id, base_currency, quote_currency, rate_type,
        effective_date DESC, revision_no DESC
    )
    WHERE status = 'approved';

CREATE UNIQUE INDEX accounting_exchange_rates_one_child_uq
    ON public.accounting_exchange_rates (church_id, supersedes_rate_id)
    WHERE supersedes_rate_id IS NOT NULL;

CREATE UNIQUE INDEX accounting_exchange_rates_one_root_uq
    ON public.accounting_exchange_rates (
        church_id, base_currency, quote_currency, effective_date, rate_type
    )
    WHERE supersedes_rate_id IS NULL;

CREATE OR REPLACE FUNCTION public.accounting_guard_exchange_rate_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_parent public.accounting_exchange_rates%ROWTYPE;
    v_base_enabled boolean;
    v_quote_enabled boolean;
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'Exchange-rate history cannot be deleted; corrections are append-only.'
            USING ERRCODE = '55000';
    END IF;

    IF TG_OP = 'INSERT' THEN
        SELECT cc.is_enabled
          INTO v_base_enabled
          FROM public.accounting_church_currencies AS cc
         WHERE cc.church_id = NEW.church_id
           AND cc.currency_code = NEW.base_currency;

        SELECT cc.is_enabled
          INTO v_quote_enabled
          FROM public.accounting_church_currencies AS cc
         WHERE cc.church_id = NEW.church_id
           AND cc.currency_code = NEW.quote_currency;

        IF v_base_enabled IS DISTINCT FROM TRUE
           OR v_quote_enabled IS DISTINCT FROM TRUE THEN
            RAISE EXCEPTION 'Both exchange-rate currencies must be enabled for the church.'
                USING ERRCODE = '23514';
        END IF;

        IF NEW.supersedes_rate_id IS NULL THEN
            IF NEW.revision_no <> 1 THEN
                RAISE EXCEPTION 'A root exchange rate must start at revision 1.'
                    USING ERRCODE = '23514';
            END IF;
        ELSE
            SELECT r.*
              INTO v_parent
              FROM public.accounting_exchange_rates AS r
             WHERE r.church_id = NEW.church_id
               AND r.id = NEW.supersedes_rate_id
             FOR UPDATE;

            IF NOT FOUND
               OR v_parent.status <> 'approved'
               OR v_parent.base_currency IS DISTINCT FROM NEW.base_currency
               OR v_parent.quote_currency IS DISTINCT FROM NEW.quote_currency
               OR v_parent.effective_date IS DISTINCT FROM NEW.effective_date
               OR v_parent.rate_type IS DISTINCT FROM NEW.rate_type
               OR NEW.revision_no <> v_parent.revision_no + 1 THEN
                RAISE EXCEPTION 'Correction must be the next revision of an approved rate with the same church, pair, date and type.'
                    USING ERRCODE = '23514';
            END IF;

            IF EXISTS (
                SELECT 1
                FROM public.accounting_exchange_rates AS child
                WHERE child.church_id = NEW.church_id
                  AND child.supersedes_rate_id = NEW.supersedes_rate_id
            ) THEN
                RAISE EXCEPTION 'This exchange-rate revision already has a child correction.'
                    USING ERRCODE = '23505';
            END IF;
        END IF;

        RETURN NEW;
    END IF;

    -- Draft rows may be amended only through the creator-controlled RPC.
    IF OLD.status <> 'draft' THEN
        RAISE EXCEPTION 'Approved exchange-rate rows are immutable.'
            USING ERRCODE = '55000';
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
        RAISE EXCEPTION 'Exchange-rate identity and revision lineage cannot be changed.'
            USING ERRCODE = '55000';
    END IF;

    IF NEW.status = 'approved' THEN
        IF NEW.rate_value IS DISTINCT FROM OLD.rate_value
           OR NEW.rate_source IS DISTINCT FROM OLD.rate_source
           OR NEW.source_reference IS DISTINCT FROM OLD.source_reference
           OR NEW.notes IS DISTINCT FROM OLD.notes
           OR NEW.change_reason IS DISTINCT FROM OLD.change_reason
           OR NEW.approved_by IS NULL
           OR NEW.approved_at IS NULL
           OR NEW.approved_by IS NOT DISTINCT FROM NEW.created_by THEN
            RAISE EXCEPTION 'Approval may only change status and approval actor/time; approved rate values are immutable.'
                USING ERRCODE = '23514';
        END IF;
    ELSIF NEW.status = 'draft' THEN
        IF NEW.approved_by IS NOT NULL OR NEW.approved_at IS NOT NULL THEN
            RAISE EXCEPTION 'Draft rates cannot contain approval metadata.'
                USING ERRCODE = '23514';
        END IF;
    ELSE
        RAISE EXCEPTION 'Unsupported exchange-rate status transition.'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.accounting_guard_exchange_rate_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_exchange_rate_mutation()
    FROM PUBLIC, anon, authenticated, service_role;

ALTER TABLE public.accounting_exchange_rates OWNER TO postgres;
ALTER TABLE public.accounting_exchange_rates ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_exchange_rates FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.accounting_exchange_rates
    FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_exchange_rates TO authenticated;

CREATE POLICY accounting_exchange_rates_financial_read
    ON public.accounting_exchange_rates
    FOR SELECT
    TO authenticated
    USING (
        public.has_church_financial_permission(
            church_id,
            'accounting.exchange_rates.read'
        )
    );

CREATE TRIGGER accounting_exchange_rates_mutation_guard_trg
    BEFORE INSERT OR DELETE OR UPDATE
    ON public.accounting_exchange_rates
    FOR EACH ROW
    EXECUTE FUNCTION public.accounting_guard_exchange_rate_mutation();

CREATE TRIGGER accounting_exchange_rates_updated_at_trg
    BEFORE UPDATE
    ON public.accounting_exchange_rates
    FOR EACH ROW
    EXECUTE FUNCTION public.accounting_set_updated_at();

COMMENT ON TABLE public.accounting_exchange_rates IS
    'Church-scoped exchange rates with independent approval and append-only revision history.';

COMMIT;
