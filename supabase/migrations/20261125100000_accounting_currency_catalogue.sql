/*
BELIEVERSMEET — MULTI-CURRENCY PHASE 1 / CURRENCY CATALOGUE
Draft 2.3 — implementation tranche 1 (catalogue only)
Target: STAGING only. Never apply to Production without separate authorization.
Status: Canonical operational migration for a fresh BelieversMeet database installation.

Purpose:
- Establish one canonical ISO 4217 List One catalogue and import provenance.
- Keep locale/display symbols separate from ISO data.
- Make the 155 supported ordinary currencies available as reference data.
- Keep 23 non-accounting currency/fund/unit rows for reference, but not posting.

This tranche does NOT enable foreign-currency posting, alter church functional
currencies, modify existing journals, budgets, reconciliation data, payment
providers, or enable church currencies. Those follow in later coordinated
migration tranches after their RPC and UI dependencies are complete.

The source seed is the supplied SIX List One snapshot published 2026-09-17.
Numeric ISO codes are stored as TEXT to preserve leading zeroes. N.A. minor
units are NULL. Product eligibility is separated from ISO classification.

SAFETY: This migration installs the Tranche 1 reference catalogue and import
provenance atomically. Do not run against Staging where these objects and data
already exist; reconcile migration history separately.
*/

BEGIN;

DO $preflight$
BEGIN
    IF to_regclass('public.accounting_currency_catalog') IS NOT NULL
       OR to_regclass('public.accounting_currency_catalog_imports') IS NOT NULL
       OR to_regclass('public.accounting_currency_display') IS NOT NULL THEN
        RAISE EXCEPTION 'Draft 2.3 catalogue objects already exist. Reconcile current schema before applying this tranche.';
    END IF;
END;
$preflight$;

CREATE TABLE public.accounting_currency_catalog_imports (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    source_authority text NOT NULL,
    source_url text NOT NULL,
    source_list text NOT NULL,
    source_published_on date NOT NULL,
    retrieved_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    source_sha256 text NOT NULL,
    source_row_count integer NOT NULL,
    current_code_count integer NOT NULL,
    platform_supported_count integer NOT NULL,
    excluded_code_count integer NOT NULL,
    imported_by uuid REFERENCES auth.users(id) ON DELETE RESTRICT,
    review_status text NOT NULL DEFAULT 'pending',
    notes text,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT accounting_currency_catalog_imports_source_list_chk
        CHECK (source_list IN ('list_one','list_three')),
    CONSTRAINT accounting_currency_catalog_imports_hash_chk
        CHECK (source_sha256 ~ '^[0-9a-f]{64}$'),
    CONSTRAINT accounting_currency_catalog_imports_counts_chk
        CHECK (source_row_count > 0 AND current_code_count >= 0
           AND platform_supported_count >= 0 AND excluded_code_count >= 0
           AND platform_supported_count + excluded_code_count = current_code_count),
    CONSTRAINT accounting_currency_catalog_imports_status_chk
        CHECK (review_status IN ('pending','source_verified','approved','rejected')),
    CONSTRAINT accounting_currency_catalog_imports_source_uq
        UNIQUE(source_list, source_published_on, source_sha256)
);

CREATE TABLE public.accounting_currency_catalog (
    currency_code text PRIMARY KEY,
    iso_numeric_code text NOT NULL,
    currency_name text NOT NULL,
    minor_unit_exponent smallint,
    iso_item_type text NOT NULL,
    is_fund boolean NOT NULL DEFAULT false,
    is_current boolean NOT NULL DEFAULT true,
    valid_from date,
    valid_to date,
    is_platform_supported boolean NOT NULL DEFAULT false,
    source_list text NOT NULL,
    source_published_on date NOT NULL,
    source_snapshot_sha256 text NOT NULL,
    source_import_id uuid NOT NULL,
    imported_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT accounting_currency_catalog_code_chk
        CHECK (currency_code ~ '^[A-Z]{3}$'),
    CONSTRAINT accounting_currency_catalog_numeric_chk
        CHECK (iso_numeric_code ~ '^[0-9]{3}$'),
    CONSTRAINT accounting_currency_catalog_minor_chk
        CHECK (minor_unit_exponent IS NULL OR minor_unit_exponent BETWEEN 0 AND 9),
    CONSTRAINT accounting_currency_catalog_type_chk
        CHECK (iso_item_type IN ('currency','fund','precious_metal','bond_market_unit',
            'special_drawing_right','special_purpose_unit','testing','no_currency')),
    CONSTRAINT accounting_currency_catalog_fund_chk
        CHECK (is_fund = (iso_item_type = 'fund')),
    CONSTRAINT accounting_currency_catalog_supported_chk
        CHECK (NOT is_platform_supported OR
            (is_current IS TRUE AND iso_item_type = 'currency'
             AND is_fund IS FALSE AND minor_unit_exponent IS NOT NULL
             AND minor_unit_exponent BETWEEN 0 AND 4)),
    CONSTRAINT accounting_currency_catalog_validity_chk
        CHECK (valid_from IS NULL OR valid_to IS NULL OR valid_to >= valid_from),
    CONSTRAINT accounting_currency_catalog_list_chk
        CHECK (source_list IN ('list_one','list_three')),
    CONSTRAINT accounting_currency_catalog_source_hash_chk
        CHECK (source_snapshot_sha256 ~ '^[0-9a-f]{64}$'),
    CONSTRAINT accounting_currency_catalog_name_chk
        CHECK (length(btrim(currency_name)) BETWEEN 1 AND 120),
    CONSTRAINT accounting_currency_catalog_import_fk
        FOREIGN KEY (source_import_id)
        REFERENCES public.accounting_currency_catalog_imports(id) ON DELETE RESTRICT,
    CONSTRAINT accounting_currency_catalog_numeric_uq UNIQUE (iso_numeric_code)
);

CREATE TABLE public.accounting_currency_display (
    currency_code text NOT NULL,
    locale_tag text NOT NULL,
    display_symbol text NOT NULL,
    display_name text,
    metadata_source text NOT NULL,
    updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY(currency_code, locale_tag),
    CONSTRAINT accounting_currency_display_currency_fk
        FOREIGN KEY(currency_code)
        REFERENCES public.accounting_currency_catalog(currency_code) ON DELETE RESTRICT,
    CONSTRAINT accounting_currency_display_locale_chk
        CHECK (length(btrim(locale_tag)) BETWEEN 2 AND 35),
    CONSTRAINT accounting_currency_display_symbol_chk
        CHECK (length(btrim(display_symbol)) BETWEEN 1 AND 16)
);

ALTER TABLE public.accounting_currency_catalog_imports OWNER TO postgres;
ALTER TABLE public.accounting_currency_catalog OWNER TO postgres;
ALTER TABLE public.accounting_currency_display OWNER TO postgres;

-- One source snapshot; currency_type, fund and eligibility flags are product
-- classifications and are not presented as fields defined by ISO itself.
WITH import_row AS (
    INSERT INTO public.accounting_currency_catalog_imports (
        source_authority, source_url, source_list, source_published_on,
        source_sha256, source_row_count, current_code_count,
        platform_supported_count, excluded_code_count,
        review_status, notes
    ) VALUES (
        'SIX — ISO 4217 Maintenance Agency',
        'https://www.six-group.com/dam/download/financial-information/data-center/iso-currrency/lists/list-one.xml',
        'list_one', DATE '2026-09-17',
        '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff', 178, 178, 155, 23,
        'source_verified',
        'Normalized unique alphabetic-code snapshot supplied with BelieversMeet Draft 2.2. Display symbols are kept separately and are not attributed to SIX.'
    ) RETURNING id
),
seed(currency_code,iso_numeric_code,currency_name,minor_unit_exponent,iso_item_type,
     is_fund,is_current,is_platform_supported,source_published_on,source_snapshot_sha256) AS (
  VALUES
    ('AED', '784', 'UAE Dirham', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('AFN', '971', 'Afghani', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('ALL', '008', 'Lek', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('AMD', '051', 'Armenian Dram', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('AOA', '973', 'Kwanza', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('ARS', '032', 'Argentine Peso', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('AUD', '036', 'Australian Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('AWG', '533', 'Aruban Florin', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('AZN', '944', 'Azerbaijan Manat', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('BAM', '977', 'Convertible Mark', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('BBD', '052', 'Barbados Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('BDT', '050', 'Taka', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('BHD', '048', 'Bahraini Dinar', 3, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('BIF', '108', 'Burundi Franc', 0, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('BMD', '060', 'Bermudian Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('BND', '096', 'Brunei Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('BOB', '068', 'Boliviano', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('BOV', '984', 'Mvdol', 2, 'fund', TRUE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('BRL', '986', 'Brazilian Real', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('BSD', '044', 'Bahamian Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('BTN', '064', 'Ngultrum', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('BWP', '072', 'Pula', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('BYN', '933', 'Belarusian Ruble', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('BZD', '084', 'Belize Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('CAD', '124', 'Canadian Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('CDF', '976', 'Congolese Franc', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('CHE', '947', 'WIR Euro', 2, 'fund', TRUE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('CHF', '756', 'Swiss Franc', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('CHW', '948', 'WIR Franc', 2, 'fund', TRUE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('CLF', '990', 'Unidad de Fomento', 4, 'fund', TRUE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('CLP', '152', 'Chilean Peso', 0, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('CNY', '156', 'Yuan Renminbi', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('COP', '170', 'Colombian Peso', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('COU', '970', 'Unidad de Valor Real', 2, 'fund', TRUE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('CRC', '188', 'Costa Rican Colon', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('CUP', '192', 'Cuban Peso', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('CVE', '132', 'Cabo Verde Escudo', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('CZK', '203', 'Czech Koruna', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('DJF', '262', 'Djibouti Franc', 0, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('DKK', '208', 'Danish Krone', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('DOP', '214', 'Dominican Peso', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('DZD', '012', 'Algerian Dinar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('EGP', '818', 'Egyptian Pound', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('ERN', '232', 'Nakfa', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('ETB', '230', 'Ethiopian Birr', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('EUR', '978', 'Euro', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('FJD', '242', 'Fiji Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('FKP', '238', 'Falkland Islands Pound', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('GBP', '826', 'Pound Sterling', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('GEL', '981', 'Lari', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('GHS', '936', 'Ghana Cedi', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('GIP', '292', 'Gibraltar Pound', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('GMD', '270', 'Dalasi', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('GNF', '324', 'Guinean Franc', 0, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('GTQ', '320', 'Quetzal', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('GYD', '328', 'Guyana Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('HKD', '344', 'Hong Kong Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('HNL', '340', 'Lempira', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('HTG', '332', 'Gourde', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('HUF', '348', 'Forint', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('IDR', '360', 'Rupiah', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('ILS', '376', 'New Israeli Sheqel', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('INR', '356', 'Indian Rupee', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('IQD', '368', 'Iraqi Dinar', 3, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('IRR', '364', 'Iranian Rial', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('ISK', '352', 'Iceland Krona', 0, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('JMD', '388', 'Jamaican Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('JOD', '400', 'Jordanian Dinar', 3, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('JPY', '392', 'Yen', 0, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('KES', '404', 'Kenyan Shilling', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('KGS', '417', 'Som', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('KHR', '116', 'Riel', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('KMF', '174', 'Comorian Franc', 0, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('KPW', '408', 'North Korean Won', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('KRW', '410', 'Won', 0, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('KWD', '414', 'Kuwaiti Dinar', 3, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('KYD', '136', 'Cayman Islands Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('KZT', '398', 'Tenge', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('LAK', '418', 'Lao Kip', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('LBP', '422', 'Lebanese Pound', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('LKR', '144', 'Sri Lanka Rupee', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('LRD', '430', 'Liberian Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('LSL', '426', 'Loti', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('LYD', '434', 'Libyan Dinar', 3, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('MAD', '504', 'Moroccan Dirham', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('MDL', '498', 'Moldovan Leu', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('MGA', '969', 'Malagasy Ariary', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('MKD', '807', 'Denar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('MMK', '104', 'Kyat', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('MNT', '496', 'Tugrik', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('MOP', '446', 'Pataca', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('MRU', '929', 'Ouguiya', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('MUR', '480', 'Mauritius Rupee', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('MVR', '462', 'Rufiyaa', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('MWK', '454', 'Malawi Kwacha', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('MXN', '484', 'Mexican Peso', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('MXV', '979', 'Mexican Unidad de Inversion (UDI)', 2, 'fund', TRUE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('MYR', '458', 'Malaysian Ringgit', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('MZN', '943', 'Mozambique Metical', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('NAD', '516', 'Namibia Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('NGN', '566', 'Naira', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('NIO', '558', 'Cordoba Oro', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('NOK', '578', 'Norwegian Krone', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('NPR', '524', 'Nepalese Rupee', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('NZD', '554', 'New Zealand Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('OMR', '512', 'Rial Omani', 3, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('PAB', '590', 'Balboa', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('PEN', '604', 'Sol', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('PGK', '598', 'Kina', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('PHP', '608', 'Philippine Peso', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('PKR', '586', 'Pakistan Rupee', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('PLN', '985', 'Zloty', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('PYG', '600', 'Guarani', 0, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('QAR', '634', 'Qatari Rial', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('RON', '946', 'Romanian Leu', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('RSD', '941', 'Serbian Dinar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('RUB', '643', 'Russian Ruble', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('RWF', '646', 'Rwanda Franc', 0, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('SAR', '682', 'Saudi Riyal', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('SBD', '090', 'Solomon Islands Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('SCR', '690', 'Seychelles Rupee', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('SDG', '938', 'Sudanese Pound', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('SEK', '752', 'Swedish Krona', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('SGD', '702', 'Singapore Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('SHP', '654', 'Saint Helena Pound', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('SLE', '925', 'Leone', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('SOS', '706', 'Somali Shilling', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('SRD', '968', 'Surinam Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('SSP', '728', 'South Sudanese Pound', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('STN', '930', 'Dobra', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('SVC', '222', 'El Salvador Colon', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('SYP', '760', 'Syrian Pound', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('SZL', '748', 'Lilangeni', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('THB', '764', 'Baht', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('TJS', '972', 'Somoni', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('TMT', '934', 'Turkmenistan New Manat', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('TND', '788', 'Tunisian Dinar', 3, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('TOP', '776', 'Pa’anga', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('TRY', '949', 'Turkish Lira', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('TTD', '780', 'Trinidad and Tobago Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('TWD', '901', 'New Taiwan Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('TZS', '834', 'Tanzanian Shilling', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('UAH', '980', 'Hryvnia', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('UGX', '800', 'Uganda Shilling', 0, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('USD', '840', 'US Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('USN', '997', 'US Dollar (Next day)', 2, 'fund', TRUE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('UYI', '940', 'Uruguay Peso en Unidades Indexadas (UI)', 0, 'fund', TRUE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('UYU', '858', 'Peso Uruguayo', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('UYW', '927', 'Unidad Previsional', 4, 'fund', TRUE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('UZS', '860', 'Uzbekistan Sum', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('VED', '926', 'Bolívar Soberano', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('VES', '928', 'Bolívar Soberano', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('VND', '704', 'Dong', 0, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('VUV', '548', 'Vatu', 0, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('WST', '882', 'Tala', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('XAD', '396', 'Arab Accounting Dinar', 2, 'fund', TRUE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('XAF', '950', 'CFA Franc BEAC', 0, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('XAG', '961', 'Silver', NULL, 'precious_metal', FALSE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('XAU', '959', 'Gold', NULL, 'precious_metal', FALSE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('XBA', '955', 'Bond Markets Unit European Composite Unit (EURCO)', NULL, 'bond_market_unit', FALSE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('XBB', '956', 'Bond Markets Unit European Monetary Unit (E.M.U.-6)', NULL, 'bond_market_unit', FALSE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('XBC', '957', 'Bond Markets Unit European Unit of Account 9 (E.U.A.-9)', NULL, 'bond_market_unit', FALSE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('XBD', '958', 'Bond Markets Unit European Unit of Account 17 (E.U.A.-17)', NULL, 'bond_market_unit', FALSE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('XCD', '951', 'East Caribbean Dollar', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('XCG', '532', 'Caribbean Guilder', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('XDR', '960', 'SDR (Special Drawing Right)', NULL, 'special_drawing_right', FALSE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('XOF', '952', 'CFA Franc BCEAO', 0, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('XPD', '964', 'Palladium', NULL, 'precious_metal', FALSE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('XPF', '953', 'CFP Franc', 0, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('XPT', '962', 'Platinum', NULL, 'precious_metal', FALSE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('XSU', '994', 'Sucre', NULL, 'special_purpose_unit', FALSE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('XTS', '963', 'Codes specifically reserved for testing purposes', NULL, 'testing', FALSE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('XUA', '965', 'ADB Unit of Account', NULL, 'special_purpose_unit', FALSE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('XXX', '999', 'The codes assigned for transactions where no currency is involved', NULL, 'no_currency', FALSE, TRUE, FALSE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('YER', '886', 'Yemeni Rial', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('ZAR', '710', 'Rand', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('ZMW', '967', 'Zambian Kwacha', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff'),
    ('ZWG', '924', 'Zimbabwe Gold', 2, 'currency', FALSE, TRUE, TRUE, '2026-09-17', '33139b438657d1cee116ba737807ea71d19d6de4b90f799a09c56f0cc6a1b0ff')
)
INSERT INTO public.accounting_currency_catalog (
    currency_code,iso_numeric_code,currency_name,minor_unit_exponent,iso_item_type,
    is_fund,is_current,is_platform_supported,source_list,source_published_on,
    source_snapshot_sha256,source_import_id
)
SELECT s.currency_code,s.iso_numeric_code,s.currency_name,s.minor_unit_exponent,s.iso_item_type,
       s.is_fund,s.is_current,s.is_platform_supported,'list_one',s.source_published_on::DATE,
       s.source_snapshot_sha256,i.id
  FROM seed s CROSS JOIN import_row i;

-- Carry forward the eight existing BelieversMeet UI symbols as curated legacy
-- display metadata. They are not claimed to be canonical ISO-provided symbols.
INSERT INTO public.accounting_currency_display
    (currency_code,locale_tag,display_symbol,metadata_source)
VALUES
    ('EUR','und','€','BelieversMeet legacy UI configuration'),
    ('GBP','und','£','BelieversMeet legacy UI configuration'),
    ('JPY','und','¥','BelieversMeet legacy UI configuration'),
    ('KES','und','KSh','BelieversMeet legacy UI configuration'),
    ('KWD','und','د.ك','BelieversMeet legacy UI configuration'),
    ('TZS','und','TSh','BelieversMeet legacy UI configuration'),
    ('UGX','und','USh','BelieversMeet legacy UI configuration'),
    ('USD','und','$','BelieversMeet legacy UI configuration');

ALTER TABLE public.accounting_currency_catalog_imports ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_currency_catalog_imports FORCE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_currency_catalog ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_currency_catalog FORCE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_currency_display ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounting_currency_display FORCE ROW LEVEL SECURITY;

REVOKE ALL ON public.accounting_currency_catalog_imports FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.accounting_currency_catalog FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.accounting_currency_display FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.accounting_currency_catalog TO authenticated;
GRANT SELECT ON public.accounting_currency_display TO authenticated;

CREATE POLICY accounting_currency_catalog_supported_read
    ON public.accounting_currency_catalog
    FOR SELECT TO authenticated
    USING (is_current IS TRUE AND is_platform_supported IS TRUE);

CREATE POLICY accounting_currency_display_read
    ON public.accounting_currency_display
    FOR SELECT TO authenticated
    USING (EXISTS (
        SELECT 1 FROM public.accounting_currency_catalog c
         WHERE c.currency_code = accounting_currency_display.currency_code
           AND c.is_current IS TRUE AND c.is_platform_supported IS TRUE
    ));

CREATE OR REPLACE FUNCTION public.accounting_currency_minor_unit(p_currency_code text)
RETURNS smallint
LANGUAGE plpgsql
STABLE
SET search_path TO ''
AS $function$
DECLARE v_minor smallint;
BEGIN
    SELECT c.minor_unit_exponent INTO v_minor
      FROM public.accounting_currency_catalog c
     WHERE c.currency_code = pg_catalog.upper(pg_catalog.btrim(p_currency_code))
       AND c.is_current IS TRUE
       AND c.is_platform_supported IS TRUE;
    IF NOT FOUND OR v_minor IS NULL THEN
        RAISE EXCEPTION 'Currency % is not a current platform-supported accounting currency.', p_currency_code
            USING ERRCODE = '22023';
    END IF;
    RETURN v_minor;
END;
$function$;
ALTER FUNCTION public.accounting_currency_minor_unit(text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_currency_minor_unit(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.accounting_currency_minor_unit(text) TO authenticated;

COMMENT ON TABLE public.accounting_currency_catalog IS
    'ISO 4217 reference catalogue. ISO classification and BelieversMeet platform support are stored separately; numeric codes retain leading zeroes.';
COMMENT ON TABLE public.accounting_currency_catalog_imports IS
    'Immutable provenance for imported SIX List One/List Three source snapshots.';
COMMENT ON TABLE public.accounting_currency_display IS
    'Curated locale/display metadata. Symbols are not represented as canonical fields from ISO 4217.';
COMMENT ON COLUMN public.accounting_currency_catalog.minor_unit_exponent IS
    'ISO minor-unit exponent. NULL represents the source value N.A.; it is not zero.';
COMMENT ON COLUMN public.accounting_currency_catalog.is_platform_supported IS
    'BelieversMeet product policy. TRUE only for currently supported ordinary currency rows; does not imply any payment-provider capability.';

DO $catalogue_verify$
DECLARE v_total integer; v_supported integer; v_excluded integer; v_bad integer;
BEGIN
    SELECT count(*),count(*) FILTER (WHERE is_platform_supported IS TRUE),
           count(*) FILTER (WHERE is_platform_supported IS FALSE),
           count(*) FILTER (WHERE is_platform_supported IS TRUE AND
               (iso_item_type <> 'currency' OR is_fund OR minor_unit_exponent IS NULL
                OR minor_unit_exponent NOT BETWEEN 0 AND 4 OR NOT is_current))
      INTO v_total,v_supported,v_excluded,v_bad
      FROM public.accounting_currency_catalog;
    IF v_total <> 178 OR v_supported <> 155 OR v_excluded <> 23 OR v_bad <> 0 THEN
        RAISE EXCEPTION 'Catalogue verification failed. total %, supported %, excluded %, invalid supported %',
            v_total,v_supported,v_excluded,v_bad;
    END IF;
    IF EXISTS (SELECT 1 FROM public.accounting_currency_catalog WHERE iso_numeric_code !~ '^[0-9]{3}$') THEN
        RAISE EXCEPTION 'At least one ISO numeric code lost its three-character representation.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.accounting_currency_catalog WHERE currency_code='ALL' AND iso_numeric_code='008') THEN
        RAISE EXCEPTION 'Leading-zero numeric code 008 was not preserved.';
    END IF;
    IF (SELECT minor_unit_exponent FROM public.accounting_currency_catalog WHERE currency_code='XXX') IS NOT NULL THEN
        RAISE EXCEPTION 'N.A. minor unit must remain NULL.';
    END IF;
END;
$catalogue_verify$;

-- Review evidence: the source table contains 178 unique codes, of which 155
-- are ordinary current currencies eligible under this phase's precision cap.
-- Foreign-currency posting remains disabled by the existing journal workflow.
COMMIT; -- Persist the canonical Tranche 1 currency catalogue.
