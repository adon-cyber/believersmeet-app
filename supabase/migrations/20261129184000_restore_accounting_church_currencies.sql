-- Restore the church-enabled currency relation already present in Staging
-- but absent from the recorded migration SQL. This precedes the exchange-rate
-- table, which references (church_id, currency_code).

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
BEGIN
    IF to_regclass('public.churches') IS NULL
       OR to_regclass('auth.users') IS NULL
       OR to_regclass('public.accounting_currency_catalog') IS NULL
       OR to_regclass('public.accounting_accounts') IS NULL THEN
        RAISE EXCEPTION 'Church-currency recovery requires the church, Auth, currency-catalogue and Accounting-account foundations.';
    END IF;

    IF to_regprocedure('public.accounting_set_updated_at()') IS NULL
       OR to_regprocedure('public.has_church_financial_permission(uuid,text)') IS NULL THEN
        RAISE EXCEPTION 'Church-currency recovery requires the Accounting timestamp and financial-permission helpers.';
    END IF;

    IF to_regclass('public.accounting_church_currencies') IS NOT NULL
       OR to_regprocedure('public.accounting_guard_currency_disable_account_dependency()') IS NOT NULL THEN
        RAISE EXCEPTION 'Church-currency relation or dependency guard already exists; reconcile schema history before replaying this recovery.';
    END IF;
END;
$preflight$;

CREATE TABLE public.accounting_church_currencies (
    church_id uuid NOT NULL,
    currency_code text NOT NULL,
    is_enabled boolean NOT NULL DEFAULT true,
    enabled_by uuid,
    enabled_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    disabled_by uuid,
    disabled_at timestamptz,
    disabled_reason text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT accounting_church_currencies_pk
        PRIMARY KEY (church_id, currency_code),
    CONSTRAINT accounting_church_currencies_church_fk
        FOREIGN KEY (church_id) REFERENCES public.churches(id) ON DELETE RESTRICT,
    CONSTRAINT accounting_church_currencies_catalog_fk
        FOREIGN KEY (currency_code)
        REFERENCES public.accounting_currency_catalog(currency_code)
        ON DELETE RESTRICT,
    CONSTRAINT accounting_church_currencies_enabled_by_fk
        FOREIGN KEY (enabled_by) REFERENCES auth.users(id) ON DELETE SET NULL,
    CONSTRAINT accounting_church_currencies_disabled_by_fk
        FOREIGN KEY (disabled_by) REFERENCES auth.users(id) ON DELETE SET NULL,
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

CREATE OR REPLACE FUNCTION public.accounting_guard_currency_disable_account_dependency()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF OLD.is_enabled IS TRUE
       AND NEW.is_enabled IS FALSE
       AND EXISTS (
           SELECT 1
           FROM public.accounting_accounts AS account
           WHERE account.church_id = OLD.church_id
             AND account.currency_code = OLD.currency_code
       ) THEN
        RAISE EXCEPTION 'A church currency cannot be disabled while a ledger account uses it. Re-denominate through a controlled migration or retain the currency enabled.'
            USING ERRCODE = '55000';
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.accounting_guard_currency_disable_account_dependency() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_guard_currency_disable_account_dependency()
    FROM PUBLIC, anon, authenticated, service_role;

ALTER TABLE public.accounting_church_currencies OWNER TO postgres;
ALTER TABLE public.accounting_church_currencies ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_church_currencies FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.accounting_church_currencies
    FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.accounting_church_currencies TO authenticated;

CREATE POLICY accounting_church_currencies_financial_read
    ON public.accounting_church_currencies
    FOR SELECT
    TO authenticated
    USING (
        public.has_church_financial_permission(
            church_id,
            'accounting.currencies.read'
        )
    );

CREATE TRIGGER accounting_church_currencies_10_account_dependency_trg
    BEFORE UPDATE OF is_enabled
    ON public.accounting_church_currencies
    FOR EACH ROW
    EXECUTE FUNCTION public.accounting_guard_currency_disable_account_dependency();

CREATE TRIGGER accounting_church_currencies_updated_at_trg
    BEFORE UPDATE
    ON public.accounting_church_currencies
    FOR EACH ROW
    EXECUTE FUNCTION public.accounting_set_updated_at();

COMMENT ON TABLE public.accounting_church_currencies IS
    'Currencies enabled for use by a church, governed by the canonical ISO catalogue and church-specific Accounting permissions.';

COMMIT;
