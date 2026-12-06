-- REVIEW CANDIDATE ONLY — NOT INSTALLED IN STAGING OR PRODUCTION.
-- Align event publication with the existing event_ticket_create_order() ceiling.
-- The live checkout function rejects ticket_price > 1,000,000,000. The live
-- create_event_secure() function currently does not, so the test showed a
-- Paid event above the checkout ceiling can be published but cannot be bought.
--
-- Tested on Neon disposable branch:
-- polished-bonus-16783000 / br-noisy-pine-bda3suva
-- schema event_pricing_recovery_test.
--
-- Preflight: current Staging data inspection found no paid event above the
-- current checkout ceiling; highest paid price was UGX 10,000 in the inspected
-- Staging rows. Re-run the preflight immediately before applying this proposal.

BEGIN;

DO $preflight$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM public.events
        WHERE pricing_type = 'paid'
          AND (
              ticket_price IS NULL
              OR ticket_price > 1000000000
              OR ticket_price::text IN ('NaN', 'Infinity', '-Infinity')
          )
    ) THEN
        RAISE EXCEPTION
            'Cannot add the Paid-event ticket price ceiling: existing Paid events violate the 1,000,000,000 limit or have a non-finite price.';
    END IF;
END;
$preflight$;

ALTER TABLE public.events
    ADD CONSTRAINT events_paid_ticket_price_limit_chk
    CHECK (
        pricing_type <> 'paid'
        OR (
            ticket_price IS NOT NULL
            AND ticket_price <= 1000000000
            AND ticket_price::text NOT IN ('NaN', 'Infinity', '-Infinity')
        )
    ) NOT VALID;

ALTER TABLE public.events
    VALIDATE CONSTRAINT events_paid_ticket_price_limit_chk;

CREATE OR REPLACE FUNCTION public.create_event_secure(
    p_title text,
    p_category text,
    p_event_date timestamp with time zone,
    p_location text,
    p_description text,
    p_coupon_color text,
    p_image_url text,
    p_pricing_type text,
    p_ticket_price numeric,
    p_currency_code text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_profile_id uuid;
    v_church_id uuid;
    v_event_id uuid;
    v_title text := NULLIF(pg_catalog.btrim(p_title), '');
    v_category text := NULLIF(pg_catalog.btrim(p_category), '');
    v_location text := NULLIF(pg_catalog.btrim(p_location), '');
    v_description text := NULLIF(pg_catalog.btrim(p_description), '');
    v_coupon_color text := COALESCE(NULLIF(pg_catalog.btrim(p_coupon_color), ''), '#2563eb');
    v_image_url text := NULLIF(pg_catalog.btrim(p_image_url), '');
    v_pricing_type text := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_pricing_type, '')));
    v_currency_code text := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_currency_code, '')));
    v_minor_unit_exponent smallint;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required to create an event.' USING ERRCODE = '42501';
    END IF;

    IF v_title IS NULL OR p_event_date IS NULL OR v_location IS NULL OR v_description IS NULL THEN
        RAISE EXCEPTION 'Event title, date/time, location and description are required.' USING ERRCODE = '22023';
    END IF;

    IF v_category IS NULL OR v_category NOT IN ('Fellowship', 'Bible Study', 'Singles Meetup', 'Conference', 'Outreach') THEN
        RAISE EXCEPTION 'Select a valid event category.' USING ERRCODE = '22023';
    END IF;

    IF v_coupon_color !~ '^#[0-9A-Fa-f]{6}$' THEN
        RAISE EXCEPTION 'Coupon color must be a six-digit hexadecimal color.' USING ERRCODE = '22023';
    END IF;

    IF v_image_url IS NOT NULL AND v_image_url !~ '^https?://' THEN
        RAISE EXCEPTION 'Event image URL must use HTTP or HTTPS.' USING ERRCODE = '22023';
    END IF;

    SELECT p.id, p.church_id
      INTO v_profile_id, v_church_id
      FROM public.profiles AS p
     WHERE p.id = v_actor_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) = false;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'An active, unblocked profile is required to create an event.' USING ERRCODE = '42501';
    END IF;

    IF NOT public.can_create_event(v_church_id, NULL, v_actor_id, v_profile_id) THEN
        RAISE EXCEPTION 'You are not authorised to create an event for this church.' USING ERRCODE = '42501';
    END IF;

    IF v_pricing_type NOT IN ('free', 'paid') THEN
        RAISE EXCEPTION 'Choose whether this event is Free or Paid.' USING ERRCODE = '22023';
    END IF;

    IF p_ticket_price IS NULL OR p_ticket_price::text IN ('NaN', 'Infinity', '-Infinity') THEN
        RAISE EXCEPTION 'A valid event price is required.' USING ERRCODE = '22023';
    END IF;

    IF v_currency_code !~ '^[A-Z]{3}$' THEN
        RAISE EXCEPTION 'Choose a valid event currency.' USING ERRCODE = '22023';
    END IF;

    IF v_church_id IS NOT NULL THEN
        SELECT c.minor_unit_exponent
          INTO v_minor_unit_exponent
          FROM public.accounting_church_currencies AS enabled
          JOIN public.accounting_currency_catalog AS c
            ON c.currency_code = enabled.currency_code
         WHERE enabled.church_id = v_church_id
           AND enabled.currency_code = v_currency_code
           AND enabled.is_enabled IS TRUE
           AND c.is_current IS TRUE
           AND c.is_platform_supported IS TRUE
           AND (c.valid_from IS NULL OR c.valid_from <= CURRENT_DATE)
           AND (c.valid_to IS NULL OR c.valid_to >= CURRENT_DATE)
           AND c.minor_unit_exponent BETWEEN 0 AND 6;
    ELSIF public.is_super_admin() THEN
        SELECT c.minor_unit_exponent
          INTO v_minor_unit_exponent
          FROM public.accounting_currency_catalog AS c
         WHERE c.currency_code = v_currency_code
           AND c.is_current IS TRUE
           AND c.is_platform_supported IS TRUE
           AND (c.valid_from IS NULL OR c.valid_from <= CURRENT_DATE)
           AND (c.valid_to IS NULL OR c.valid_to >= CURRENT_DATE)
           AND c.minor_unit_exponent BETWEEN 0 AND 6;
    END IF;

    IF v_minor_unit_exponent IS NULL THEN
        RAISE EXCEPTION 'Currency % is not currently enabled and supported for this event creator.', v_currency_code USING ERRCODE = '22023';
    END IF;

    IF p_ticket_price <> pg_catalog.round(p_ticket_price, v_minor_unit_exponent::integer) THEN
        RAISE EXCEPTION 'The price for currency % has too many decimal places; this currency allows %.',
            v_currency_code, v_minor_unit_exponent USING ERRCODE = '22023';
    END IF;

    IF v_pricing_type = 'paid' AND p_ticket_price > 1000000000 THEN
        RAISE EXCEPTION 'A Paid event ticket price cannot exceed the supported checkout limit of 1,000,000,000.'
            USING ERRCODE = '22023';
    END IF;

    IF v_pricing_type = 'free' AND p_ticket_price <> 0 THEN
        RAISE EXCEPTION 'A Free event must have a ticket price of zero.' USING ERRCODE = '22023';
    ELSIF v_pricing_type = 'paid' AND p_ticket_price <= 0 THEN
        RAISE EXCEPTION 'A Paid event must have a ticket price greater than zero.' USING ERRCODE = '22023';
    END IF;

    INSERT INTO public.events (
        title, description, event_date, location, church_id, created_by,
        category, image_url, host_church_id, invited_church_ids,
        coupon_color, user_id, pricing_type, ticket_price, currency_code
    ) VALUES (
        v_title, v_description, p_event_date, v_location, v_church_id, v_actor_id,
        v_category, v_image_url, NULL, ARRAY[]::uuid[],
        v_coupon_color, v_profile_id, v_pricing_type, p_ticket_price, v_currency_code
    )
    RETURNING id INTO v_event_id;

    RETURN v_event_id;
END;
$function$;

ALTER FUNCTION public.create_event_secure(
    text, text, timestamp with time zone, text, text, text, text, text, numeric, text
) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.create_event_secure(
    text, text, timestamp with time zone, text, text, text, text, text, numeric, text
) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.create_event_secure(
    text, text, timestamp with time zone, text, text, text, text, text, numeric, text
) TO authenticated;


COMMIT;
