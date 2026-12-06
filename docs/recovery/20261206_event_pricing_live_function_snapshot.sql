-- FORENSIC LIVE-STAGING SNAPSHOT — NOT A MIGRATION.
-- Captured from Supabase project BelieversMeet-Staging (namosoubpvwbspuczzqj)
-- on 2026-12-06 using pg_get_functiondef / catalog ACLs.
--
-- DO NOT APPLY THIS FILE DIRECTLY TO STAGING OR PRODUCTION.
-- It does not create the events pricing columns, constraints, event_ticket_orders
-- table, indexes, trigger, or prerequisite accounting/currency functions.
-- It is retained for source recovery and comparison only.
--
-- The live event_ticket_create_order(uuid) body is in the tracked migration:
-- supabase/migrations/20261130231700_event_ticket_checkout_rpc_returns_title.sql
-- Its live ACL is recorded at the bottom of this file.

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


CREATE OR REPLACE FUNCTION public.get_event_pricing_options()
RETURNS TABLE(
    currency_code text,
    currency_name text,
    minor_unit_exponent smallint,
    is_functional_currency boolean
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        c.currency_code,
        c.currency_name,
        c.minor_unit_exponent,
        COALESCE(s.functional_currency = c.currency_code, false) AS is_functional_currency
    FROM public.profiles AS actor
    JOIN public.accounting_church_currencies AS enabled
      ON enabled.church_id = actor.church_id
     AND enabled.is_enabled IS TRUE
    JOIN public.accounting_currency_catalog AS c
      ON c.currency_code = enabled.currency_code
    LEFT JOIN public.accounting_settings AS s
      ON s.church_id = actor.church_id
    WHERE actor.id = auth.uid()
      AND actor.status = 'active'
      AND COALESCE(actor.is_blocked, false) = false
      AND actor.church_id IS NOT NULL
      AND public.can_create_event(actor.church_id, NULL, auth.uid(), actor.id)
      AND c.is_current IS TRUE
      AND c.is_platform_supported IS TRUE
      AND (c.valid_from IS NULL OR c.valid_from <= CURRENT_DATE)
      AND (c.valid_to IS NULL OR c.valid_to >= CURRENT_DATE)
      AND c.minor_unit_exponent BETWEEN 0 AND 6

    UNION ALL

    SELECT
        c.currency_code,
        c.currency_name,
        c.minor_unit_exponent,
        false AS is_functional_currency
    FROM public.profiles AS actor
    CROSS JOIN public.accounting_currency_catalog AS c
    WHERE actor.id = auth.uid()
      AND actor.status = 'active'
      AND COALESCE(actor.is_blocked, false) = false
      AND actor.church_id IS NULL
      AND public.is_super_admin()
      AND c.is_current IS TRUE
      AND c.is_platform_supported IS TRUE
      AND (c.valid_from IS NULL OR c.valid_from <= CURRENT_DATE)
      AND (c.valid_to IS NULL OR c.valid_to >= CURRENT_DATE)
      AND c.minor_unit_exponent BETWEEN 0 AND 6
    ORDER BY is_functional_currency DESC, currency_code ASC;
$function$;

ALTER FUNCTION public.get_event_pricing_options() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_event_pricing_options() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_event_pricing_options() TO authenticated;


CREATE OR REPLACE FUNCTION public.guard_event_ticket_order()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_event_church_id UUID;
    v_host_church_id UUID;
    v_pricing_type TEXT;
    v_ticket_price NUMERIC;
    v_event_currency TEXT;
    v_currency_minor_unit SMALLINT;

    v_transaction_church_id UUID;
    v_transaction_user_id UUID;
    v_transaction_reference TEXT;
    v_transaction_amount NUMERIC;
    v_transaction_currency TEXT;
    v_transaction_type TEXT;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF NEW.id IS DISTINCT FROM OLD.id
           OR NEW.church_id IS DISTINCT FROM OLD.church_id
           OR NEW.event_id IS DISTINCT FROM OLD.event_id
           OR NEW.buyer_user_id IS DISTINCT FROM OLD.buyer_user_id
           OR NEW.merchant_reference IS DISTINCT FROM OLD.merchant_reference
           OR NEW.amount IS DISTINCT FROM OLD.amount
           OR NEW.currency_code IS DISTINCT FROM OLD.currency_code
           OR NEW.currency_minor_unit_exponent IS DISTINCT FROM OLD.currency_minor_unit_exponent
           OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
            RAISE EXCEPTION 'Event-ticket order identity and price snapshots are immutable.'
                USING ERRCODE = '55000';
        END IF;

        IF OLD.transaction_id IS NOT NULL
           AND NEW.transaction_id IS DISTINCT FROM OLD.transaction_id THEN
            RAISE EXCEPTION 'An event-ticket order transaction link cannot be replaced.'
                USING ERRCODE = '55000';
        END IF;
    ELSE
        SELECT e.church_id, e.host_church_id, e.pricing_type, e.ticket_price, e.currency_code
          INTO v_event_church_id, v_host_church_id, v_pricing_type, v_ticket_price, v_event_currency
          FROM public.events e
         WHERE e.id = NEW.event_id
         FOR KEY SHARE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'The event for this ticket order does not exist.' USING ERRCODE = '23503';
        END IF;

        IF v_event_church_id IS NULL OR NEW.church_id IS DISTINCT FROM v_event_church_id THEN
            RAISE EXCEPTION 'Ticket revenue must belong to the event''s configured church.' USING ERRCODE = '23514';
        END IF;

        IF v_host_church_id IS NOT NULL AND v_host_church_id IS DISTINCT FROM v_event_church_id THEN
            RAISE EXCEPTION 'Ticket checkout is disabled when the event host and revenue-recipient church differ.'
                USING ERRCODE = '23514';
        END IF;

        IF v_pricing_type IS DISTINCT FROM 'paid'
           OR v_ticket_price IS NULL OR v_ticket_price <= 0 THEN
            RAISE EXCEPTION 'Only positively priced paid events can have ticket orders.' USING ERRCODE = '23514';
        END IF;

        IF v_event_currency IS NULL OR v_event_currency !~ '^[A-Z]{3}$' THEN
            RAISE EXCEPTION 'The event ticket currency is missing or invalid.' USING ERRCODE = '22023';
        END IF;

        v_currency_minor_unit := public.accounting_currency_minor_unit(v_event_currency);
        IF NOT EXISTS (
            SELECT 1 FROM public.accounting_church_currencies cc
             WHERE cc.church_id = v_event_church_id
               AND cc.currency_code = v_event_currency
               AND cc.is_enabled IS TRUE
        ) THEN
            RAISE EXCEPTION 'The event currency is not enabled for the receiving church.' USING ERRCODE = '22023';
        END IF;

        IF NEW.currency_minor_unit_exponent IS DISTINCT FROM v_currency_minor_unit
           OR v_ticket_price <> pg_catalog.round(v_ticket_price, v_currency_minor_unit) THEN
            RAISE EXCEPTION 'Ticket order precision must match the current platform-supported ISO currency precision.'
                USING ERRCODE = '23514';
        END IF;

        IF NEW.amount IS DISTINCT FROM v_ticket_price
           OR NEW.currency_code IS DISTINCT FROM v_event_currency THEN
            RAISE EXCEPTION 'Ticket order amount and currency must match the event price snapshot.'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    -- A transaction may be attached at creation or linked once after it is created.
    IF NEW.transaction_id IS NOT NULL
       AND (TG_OP = 'INSERT' OR NEW.transaction_id IS DISTINCT FROM OLD.transaction_id) THEN
        SELECT t.church_id, t.user_id, t.merchant_reference, t.amount, t.currency, t.payment_type
          INTO v_transaction_church_id, v_transaction_user_id, v_transaction_reference,
               v_transaction_amount, v_transaction_currency, v_transaction_type
          FROM public.transactions t
         WHERE t.id = NEW.transaction_id
         FOR KEY SHARE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'The linked payment transaction does not exist.' USING ERRCODE = '23503';
        END IF;

        IF v_transaction_church_id IS DISTINCT FROM NEW.church_id
           OR v_transaction_user_id IS DISTINCT FROM NEW.buyer_user_id
           OR v_transaction_reference IS DISTINCT FROM NEW.merchant_reference
           OR v_transaction_amount IS DISTINCT FROM NEW.amount
           OR pg_catalog.upper(v_transaction_currency) IS DISTINCT FROM NEW.currency_code
           OR v_transaction_type IS DISTINCT FROM 'event_ticket' THEN
            RAISE EXCEPTION 'The linked transaction does not match this event-ticket order.'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    NEW.updated_at := pg_catalog.clock_timestamp();
    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.guard_event_ticket_order() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.guard_event_ticket_order() FROM PUBLIC, anon, authenticated;

-- This function body is preserved in the tracked migration cited above.
-- These statements record its live Staging execute ACL observed in pg_proc.proacl.
REVOKE ALL ON FUNCTION public.event_ticket_create_order(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.event_ticket_create_order(uuid) TO authenticated;
