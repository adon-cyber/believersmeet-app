\set ON_ERROR_STOP on

-- Isolated PostgreSQL 17 contract fixture. This is not a production schema dump.
DO $roles$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='anon') THEN
        CREATE ROLE anon NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='authenticated') THEN
        CREATE ROLE authenticated NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='service_role') THEN
        CREATE ROLE service_role NOLOGIN BYPASSRLS;
    END IF;
END;
$roles$;

CREATE SCHEMA private AUTHORIZATION postgres;

CREATE TABLE public.accounting_currency_catalog (
    currency_code text PRIMARY KEY,
    iso_numeric_code text NOT NULL,
    currency_name text NOT NULL,
    minor_unit_exponent smallint,
    iso_item_type text NOT NULL,
    is_current boolean NOT NULL DEFAULT true,
    is_platform_supported boolean NOT NULL DEFAULT true
);

INSERT INTO public.accounting_currency_catalog (
    currency_code, iso_numeric_code, currency_name, minor_unit_exponent,
    iso_item_type, is_current, is_platform_supported
) VALUES
    ('UGX','800','Uganda Shilling',0,'currency',true,true),
    ('USD','840','US Dollar',2,'currency',true,true),
    ('EUR','978','Euro',2,'currency',true,true),
    ('KES','404','Kenyan Shilling',2,'currency',true,true),
    ('TZS','834','Tanzanian Shilling',2,'currency',true,true),
    ('JPY','392','Yen',0,'currency',true,true),
    ('KWD','414','Kuwaiti Dinar',3,'currency',true,true);
