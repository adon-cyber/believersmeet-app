-- BelieversMeet — strict subscription country/currency enforcement
-- The website already offers only UG -> UGX, KE -> KES and TZ -> TZS.
-- This migration makes that rule authoritative in Postgres for every write path.
-- Legacy rows without a country code remain valid only when billed in UGX.

BEGIN;

DO $preflight$
DECLARE
    v_invalid_rows bigint;
BEGIN
    IF current_user IS DISTINCT FROM 'postgres' THEN
        RAISE EXCEPTION 'Refusing subscription country/currency migration: expected postgres owner.';
    END IF;

    IF to_regclass('public.churches') IS NULL
       OR to_regnamespace('private') IS NULL THEN
        RAISE EXCEPTION 'Refusing subscription country/currency migration: required churches table or private schema is missing.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM pg_catalog.pg_constraint AS c
         WHERE c.conrelid = 'public.churches'::regclass
           AND c.conname = 'churches_country_currency_match_check'
           AND c.contype = 'c'
    ) THEN
        RAISE EXCEPTION 'Refusing subscription country/currency migration: expected baseline country/currency constraint is missing.';
    END IF;

    SELECT pg_catalog.count(*)
      INTO v_invalid_rows
      FROM public.churches AS c
     WHERE c.billing_currency IS NULL
        OR (
            CASE
                WHEN c.country_code IS NULL THEN c.billing_currency = 'UGX'
                WHEN c.country_code = 'UG' THEN c.billing_currency = 'UGX'
                WHEN c.country_code = 'KE' THEN c.billing_currency = 'KES'
                WHEN c.country_code = 'TZ' THEN c.billing_currency = 'TZS'
                ELSE false
            END
        ) IS NOT TRUE;

    IF v_invalid_rows > 0 THEN
        RAISE EXCEPTION
            'Refusing subscription country/currency migration: % existing church record(s) need manual review before the stricter country mapping can be applied.',
            v_invalid_rows;
    END IF;
END;
$preflight$;

-- The old constraint permitted every other two-letter country to use USD.
-- USD remains a catalogue price point, but it is not currently mapped to any
-- country. A new market must receive its own explicit country/currency rollout.
ALTER TABLE public.churches
    DROP CONSTRAINT churches_country_currency_match_check;

ALTER TABLE public.churches
    ADD CONSTRAINT churches_country_currency_match_check
    CHECK (
        billing_currency IS NOT NULL
        AND (
            CASE
                WHEN country_code IS NULL THEN billing_currency = 'UGX'
                WHEN country_code = 'UG' THEN billing_currency = 'UGX'
                WHEN country_code = 'KE' THEN billing_currency = 'KES'
                WHEN country_code = 'TZ' THEN billing_currency = 'TZS'
                ELSE false
            END
        ) IS TRUE
    ) NOT VALID;

ALTER TABLE public.churches
    VALIDATE CONSTRAINT churches_country_currency_match_check;

-- Keep a friendly, server-side error for normal application calls. This
-- SECURITY INVOKER trigger reads only NEW values and does not bypass RLS.
CREATE OR REPLACE FUNCTION private.enforce_church_subscription_country_currency()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO ''
AS $function$
DECLARE
    v_country_code text;
    v_currency text;
    v_expected_currency text;
BEGIN
    IF NEW.country_code IS NULL THEN
        v_country_code := NULL;
    ELSE
        v_country_code := pg_catalog.upper(pg_catalog.btrim(NEW.country_code));
        IF v_country_code !~ '^[A-Z]{2}$' THEN
            RAISE EXCEPTION 'Enter a valid two-letter church country code.'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    v_currency := pg_catalog.upper(pg_catalog.btrim(COALESCE(NEW.billing_currency, '')));

    v_expected_currency := CASE
        WHEN v_country_code IS NULL THEN 'UGX'
        WHEN v_country_code = 'UG' THEN 'UGX'
        WHEN v_country_code = 'KE' THEN 'KES'
        WHEN v_country_code = 'TZ' THEN 'TZS'
        ELSE NULL
    END;

    IF v_expected_currency IS NULL THEN
        RAISE EXCEPTION
            'Subscription billing is not configured for country %. BelieversMeet must approve that country and currency before registration.',
            v_country_code
            USING ERRCODE = '23514';
    END IF;

    IF v_currency IS DISTINCT FROM v_expected_currency THEN
        RAISE EXCEPTION
            'The selected subscription currency (%) does not match country %. Expected %.',
            COALESCE(v_currency, '(not selected)'),
            COALESCE(v_country_code, '(legacy country not recorded)'),
            v_expected_currency
            USING ERRCODE = '23514';
    END IF;

    NEW.country_code := v_country_code;
    NEW.billing_currency := v_currency;
    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.enforce_church_subscription_country_currency() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.enforce_church_subscription_country_currency()
    FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS enforce_church_subscription_country_currency
    ON public.churches;

CREATE TRIGGER enforce_church_subscription_country_currency
    BEFORE INSERT OR UPDATE OF country_code, billing_currency
    ON public.churches
    FOR EACH ROW
    EXECUTE FUNCTION private.enforce_church_subscription_country_currency();

COMMENT ON CONSTRAINT churches_country_currency_match_check ON public.churches IS
    'Only configured country/currency pairs are permitted: UG/UGX, KE/KES and TZ/TZS. A null legacy country is allowed only with UGX; all other markets require a separate approved mapping.';
COMMENT ON FUNCTION private.enforce_church_subscription_country_currency() IS
    'Validates and normalizes church subscription country/currency values before every insert or update. Only UG/UGX, KE/KES and TZ/TZS are currently configured; legacy null-country rows may retain UGX only.';

COMMIT;
