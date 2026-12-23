\set ON_ERROR_STOP on
CREATE SCHEMA auth;
CREATE SCHEMA private;
DO $r$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
 IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
 IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
END $r$;
CREATE TABLE auth.users(id uuid PRIMARY KEY);
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$
 SELECT NULLIF(current_setting('request.jwt.claim.sub',true),'')::uuid
$$;
CREATE TABLE public.churches(
 id uuid PRIMARY KEY, name text NOT NULL, status text NOT NULL,
 pesapal_consumer_key text, pesapal_consumer_secret text
);
CREATE TABLE public.accounting_currency_catalog(
 currency_code text PRIMARY KEY, currency_name text NOT NULL,
 minor_unit_exponent smallint NOT NULL, iso_item_type text NOT NULL,
 is_fund boolean NOT NULL DEFAULT false, is_current boolean NOT NULL DEFAULT true,
 is_platform_supported boolean NOT NULL DEFAULT true, valid_from date, valid_to date
);
CREATE TABLE public.accounting_church_currencies(
 church_id uuid NOT NULL REFERENCES public.churches(id),
 currency_code text NOT NULL REFERENCES public.accounting_currency_catalog(currency_code),
 is_enabled boolean NOT NULL DEFAULT true, PRIMARY KEY(church_id,currency_code)
);
CREATE FUNCTION public.is_super_admin() RETURNS boolean LANGUAGE sql STABLE AS $$
 SELECT COALESCE(current_setting('app.test_super_admin',true),'false')='true'
$$;
GRANT USAGE ON SCHEMA auth, private TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION auth.uid() TO anon, authenticated, service_role;
