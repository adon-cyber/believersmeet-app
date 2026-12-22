-- Supplement the disposable event guest/manual fixture with the small
-- Accounting and per-church Pesapal currency catalogues required by the
-- event-ticket currency capability migration. Never use against a live database.

ALTER TABLE public.churches
    ADD COLUMN pesapal_consumer_key text,
    ADD COLUMN pesapal_consumer_secret text;

CREATE TABLE public.accounting_currency_catalog (
    currency_code text PRIMARY KEY,
    currency_name text NOT NULL,
    minor_unit_exponent smallint NOT NULL,
    iso_item_type text NOT NULL,
    is_fund boolean NOT NULL DEFAULT false,
    is_current boolean NOT NULL DEFAULT true,
    is_platform_supported boolean NOT NULL DEFAULT true,
    valid_from date,
    valid_to date
);

CREATE TABLE public.accounting_church_currencies (
    church_id uuid NOT NULL REFERENCES public.churches(id),
    currency_code text NOT NULL REFERENCES public.accounting_currency_catalog(currency_code),
    is_enabled boolean NOT NULL DEFAULT true,
    PRIMARY KEY (church_id, currency_code)
);

-- In production this helper checks the allowlisted private platform-admins table.
-- The GUC stub keeps this database contract isolated and deterministic.
CREATE OR REPLACE FUNCTION public.is_super_admin()
RETURNS boolean
LANGUAGE sql
STABLE
AS $function$
    SELECT COALESCE(pg_catalog.current_setting('app.test_super_admin', true), 'false') = 'true';
$function$;
