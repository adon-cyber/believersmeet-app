-- BelieversMeet — Super Admin subscription price catalogue controls
-- Staging-first migration. Does not set prices or enable any new currency.
--
-- Supported subscription price-catalogue currencies remain UGX, KES, TZS, USD.
-- KES/TZS/USD remain unpriced and disabled until approved values and Pesapal
-- API 3/live merchant support have been verified and recorded by a Super Admin.
-- The canonical ISO currency catalogue supplies minor-unit precision.
-- Existing subscription fee snapshots and invoice history are not rewritten.

BEGIN;

ALTER TABLE public.subscription_price_catalog
    ADD COLUMN IF NOT EXISTS provider_confirmation_reference text,
    ADD COLUMN IF NOT EXISTS provider_confirmed_at timestamptz,
    ADD COLUMN IF NOT EXISTS provider_confirmed_by uuid REFERENCES auth.users(id);

ALTER TABLE public.subscription_price_catalog
    DROP CONSTRAINT IF EXISTS subscription_price_catalog_provider_reference_length_check;
ALTER TABLE public.subscription_price_catalog
    ADD CONSTRAINT subscription_price_catalog_provider_reference_length_check
        CHECK (
            provider_confirmation_reference IS NULL
            OR char_length(provider_confirmation_reference) BETWEEN 6 AND 250
        );

ALTER TABLE public.subscription_price_catalog
    ADD CONSTRAINT subscription_price_catalog_provider_confirmation_metadata_check
        CHECK (
            (
                provider_confirmation_reference IS NULL
                AND provider_confirmed_at IS NULL
                AND provider_confirmed_by IS NULL
            )
            OR (
                provider_confirmation_reference IS NOT NULL
                AND provider_confirmed_at IS NOT NULL
                AND provider_confirmed_by IS NOT NULL
            )
        ),
    ADD CONSTRAINT subscription_price_catalog_non_ugx_provider_confirmation_check
        CHECK (
            currency = 'UGX'
            OR NOT is_enabled
            OR (
                provider_confirmation_reference IS NOT NULL
                AND provider_confirmed_at IS NOT NULL
                AND provider_confirmed_by IS NOT NULL
            )
        );

CREATE TABLE IF NOT EXISTS private.platform_settings_audit_log (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    setting_key text NOT NULL,
    setting_identifier text NOT NULL,
    changed_by uuid REFERENCES auth.users(id),
    old_values jsonb NOT NULL,
    new_values jsonb NOT NULL,
    provider_confirmation_reference text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT platform_settings_audit_log_key_check
        CHECK (setting_key ~ '^[a-z][a-z0-9_]{2,80}$'),
    CONSTRAINT platform_settings_audit_log_identifier_check
        CHECK (char_length(setting_identifier) BETWEEN 1 AND 80)
);

ALTER TABLE private.platform_settings_audit_log ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.platform_settings_audit_log
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.super_admin_list_subscription_price_catalog()
RETURNS TABLE (
    currency text,
    currency_name text,
    minor_unit_exponent smallint,
    monthly_base_fee numeric,
    monthly_additional_member_fee numeric,
    is_enabled boolean,
    provider_confirmation_reference text,
    provider_confirmed_at timestamptz,
    provider_confirmed_by uuid
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Unauthorized: Super Admin required.';
    END IF;

    RETURN QUERY
    SELECT pc.currency,
           cc.currency_name,
           cc.minor_unit_exponent,
           pc.monthly_base_fee,
           pc.monthly_additional_member_fee,
           pc.is_enabled,
           pc.provider_confirmation_reference,
           pc.provider_confirmed_at,
           pc.provider_confirmed_by
      FROM public.subscription_price_catalog AS pc
      JOIN public.accounting_currency_catalog AS cc
        ON cc.currency_code = pc.currency
       AND cc.is_current = true
       AND cc.is_platform_supported = true
     ORDER BY CASE pc.currency WHEN 'UGX' THEN 0 WHEN 'KES' THEN 1 WHEN 'TZS' THEN 2 WHEN 'USD' THEN 3 ELSE 4 END;
END;
$function$;

REVOKE ALL ON FUNCTION public.super_admin_list_subscription_price_catalog()
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.super_admin_list_subscription_price_catalog()
    TO authenticated;

CREATE OR REPLACE FUNCTION public.super_admin_set_subscription_price_catalog(
    p_currency text,
    p_monthly_base_fee numeric,
    p_monthly_additional_member_fee numeric,
    p_is_enabled boolean,
    p_provider_confirmation_reference text DEFAULT NULL
)
RETURNS TABLE (
    currency text,
    currency_name text,
    minor_unit_exponent smallint,
    monthly_base_fee numeric,
    monthly_additional_member_fee numeric,
    is_enabled boolean,
    provider_confirmation_reference text,
    provider_confirmed_at timestamptz,
    provider_confirmed_by uuid
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_currency text := pg_catalog.upper(pg_catalog.btrim(p_currency));
    v_reference text := NULLIF(pg_catalog.btrim(p_provider_confirmation_reference), '');
    v_exponent smallint;
    v_actor uuid := auth.uid();
    v_old public.subscription_price_catalog%ROWTYPE;
    v_new public.subscription_price_catalog%ROWTYPE;
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Unauthorized: Super Admin required.';
    END IF;

    IF v_currency IS NULL OR v_currency !~ '^[A-Z]{3}$' THEN
        RAISE EXCEPTION 'Choose a valid three-letter subscription currency.';
    END IF;
    IF p_monthly_base_fee IS NULL OR p_monthly_base_fee <= 0
       OR p_monthly_additional_member_fee IS NULL OR p_monthly_additional_member_fee < 0 THEN
        RAISE EXCEPTION 'Enter a positive monthly base fee and a non-negative additional-member fee.';
    END IF;
    IF p_is_enabled IS NULL THEN
        RAISE EXCEPTION 'Choose whether this subscription currency is enabled for new approvals.';
    END IF;

    SELECT pc.*
      INTO v_old
      FROM public.subscription_price_catalog AS pc
     WHERE pc.currency = v_currency
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Currency % is not part of the approved subscription price catalogue.', v_currency;
    END IF;

    SELECT cc.minor_unit_exponent
      INTO v_exponent
      FROM public.accounting_currency_catalog AS cc
     WHERE cc.currency_code = v_currency
       AND cc.is_current = true
       AND cc.is_platform_supported = true;

    IF NOT FOUND OR v_exponent IS NULL OR v_exponent < 0 OR v_exponent > 4 THEN
        RAISE EXCEPTION 'The canonical ISO minor-unit precision is unavailable for currency %.', v_currency;
    END IF;

    IF p_monthly_base_fee <> pg_catalog.round(p_monthly_base_fee, v_exponent)
       OR p_monthly_additional_member_fee <> pg_catalog.round(p_monthly_additional_member_fee, v_exponent) THEN
        RAISE EXCEPTION 'Prices for % may have no more than % decimal places.', v_currency, v_exponent;
    END IF;

    -- Non-UGX currencies cannot be enabled without an explicit, auditable
    -- confirmation reference for the platform Pesapal API 3/live merchant.
    IF p_is_enabled AND v_currency <> 'UGX'
       AND (v_reference IS NULL OR char_length(v_reference) < 6 OR char_length(v_reference) > 250) THEN
        RAISE EXCEPTION 'Record the Pesapal API 3/live merchant support confirmation before enabling %.', v_currency;
    END IF;

    IF p_is_enabled AND v_currency <> 'UGX' THEN
        UPDATE public.subscription_price_catalog AS pc
           SET monthly_base_fee = p_monthly_base_fee,
               monthly_additional_member_fee = p_monthly_additional_member_fee,
               is_enabled = true,
               provider_confirmation_reference = v_reference,
               provider_confirmed_at = pg_catalog.statement_timestamp(),
               provider_confirmed_by = v_actor,
               updated_at = pg_catalog.statement_timestamp()
         WHERE pc.currency = v_currency
         RETURNING pc.* INTO v_new;
    ELSE
        UPDATE public.subscription_price_catalog AS pc
           SET monthly_base_fee = p_monthly_base_fee,
               monthly_additional_member_fee = p_monthly_additional_member_fee,
               is_enabled = p_is_enabled,
               updated_at = pg_catalog.statement_timestamp()
         WHERE pc.currency = v_currency
         RETURNING pc.* INTO v_new;
    END IF;

    INSERT INTO private.platform_settings_audit_log (
        setting_key,
        setting_identifier,
        changed_by,
        old_values,
        new_values,
        provider_confirmation_reference
    )
    VALUES (
        'subscription_currency_price',
        v_currency,
        v_actor,
        pg_catalog.jsonb_build_object(
            'monthly_base_fee', v_old.monthly_base_fee,
            'monthly_additional_member_fee', v_old.monthly_additional_member_fee,
            'is_enabled', v_old.is_enabled,
            'provider_confirmation_reference', v_old.provider_confirmation_reference
        ),
        pg_catalog.jsonb_build_object(
            'monthly_base_fee', v_new.monthly_base_fee,
            'monthly_additional_member_fee', v_new.monthly_additional_member_fee,
            'is_enabled', v_new.is_enabled,
            'provider_confirmation_reference', v_new.provider_confirmation_reference
        ),
        CASE WHEN p_is_enabled AND v_currency <> 'UGX' THEN v_reference ELSE NULL END
    );

    RETURN QUERY
    SELECT v_new.currency,
           cc.currency_name,
           cc.minor_unit_exponent,
           v_new.monthly_base_fee,
           v_new.monthly_additional_member_fee,
           v_new.is_enabled,
           v_new.provider_confirmation_reference,
           v_new.provider_confirmed_at,
           v_new.provider_confirmed_by
      FROM public.accounting_currency_catalog AS cc
     WHERE cc.currency_code = v_new.currency
       AND cc.is_current = true
       AND cc.is_platform_supported = true;
END;
$function$;

REVOKE ALL ON FUNCTION public.super_admin_set_subscription_price_catalog(text, numeric, numeric, boolean, text)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.super_admin_set_subscription_price_catalog(text, numeric, numeric, boolean, text)
    TO authenticated;

COMMENT ON FUNCTION public.super_admin_list_subscription_price_catalog() IS
    'Super Admin-only read of approved subscription currencies, canonical ISO precision, price and provider-confirmation metadata.';
COMMENT ON FUNCTION public.super_admin_set_subscription_price_catalog(text, numeric, numeric, boolean, text) IS
    'Super Admin-only subscription price update; non-UGX enablement requires an auditable Pesapal API 3/live merchant support reference. Existing subscription price snapshots are not changed.';

COMMIT;
