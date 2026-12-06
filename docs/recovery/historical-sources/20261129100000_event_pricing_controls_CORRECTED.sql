-- BelieversMeet Staging only: explicit event pricing and safe registration rules.
-- Corrected full migration. Review and verify the Staging project before execution.
-- NOT EXECUTED by ChatGPT.
--
-- Adds event-level pricing, exposes pricing through get_visible_events(),
-- installs the missing secure event-creation RPC, and prevents unpaid paid-event
-- registration/coupon issuance. Existing events become legacy_unpriced; existing
-- registration rows are not rewritten.

BEGIN;

-- ---------------------------------------------------------------------------
-- 1. Strict preflight: Staging must match the inspected schema/function state.
-- ---------------------------------------------------------------------------
DO $preflight$
DECLARE
    v_postgres_oid oid;
    v_signature regprocedure;
    v_owner oid;
    v_secdef boolean;
    v_config text[];
BEGIN
    SELECT oid INTO v_postgres_oid FROM pg_catalog.pg_roles WHERE rolname = 'postgres';
    IF current_user <> 'postgres' OR v_postgres_oid IS NULL THEN
        RAISE EXCEPTION 'Preflight failed: run this migration in the Staging SQL Editor as postgres.';
    END IF;

    IF pg_catalog.to_regclass('public.events') IS NULL
       OR pg_catalog.to_regclass('public.event_registrations') IS NULL
       OR pg_catalog.to_regclass('public.profiles') IS NULL
       OR pg_catalog.to_regclass('public.accounting_currency_catalog') IS NULL
       OR pg_catalog.to_regclass('public.accounting_church_currencies') IS NULL
       OR pg_catalog.to_regclass('public.accounting_settings') IS NULL THEN
        RAISE EXCEPTION 'Preflight failed: one or more inspected Staging tables are missing.';
    END IF;

    IF pg_catalog.to_regprocedure('public.create_event_secure(text,text,timestamp with time zone,text,text,text,text)') IS NOT NULL
       OR pg_catalog.to_regprocedure('public.create_event_secure(text,text,timestamp with time zone,text,text,text,text,text,numeric,text)') IS NOT NULL
       OR pg_catalog.to_regclass('public.events') IS NULL
       OR EXISTS (
           SELECT 1 FROM information_schema.columns
           WHERE table_schema = 'public' AND table_name = 'events'
             AND column_name IN ('pricing_type', 'ticket_price', 'currency_code')
       ) THEN
        RAISE EXCEPTION 'Preflight failed: secure event creation or one or more pricing columns already exist. Inspect before applying.';
    END IF;

    IF pg_catalog.to_regprocedure('public.get_event_pricing_options()') IS NOT NULL THEN
        RAISE EXCEPTION 'Preflight failed: get_event_pricing_options() already exists.';
    END IF;

    FOREACH v_signature IN ARRAY ARRAY[
        'public.can_create_event(uuid,uuid,uuid,uuid)'::regprocedure,
        'public.can_view_event(uuid)'::regprocedure,
        'public.register_for_event(uuid)'::regprocedure,
        'public.get_visible_events()'::regprocedure,
        'public.get_managed_events(uuid)'::regprocedure,
        'public.issue_event_coupon(uuid,text,text,text,numeric,boolean,text)'::regprocedure,
        'public.search_event_coupons(text)'::regprocedure,
        'public.is_current_user_active()'::regprocedure,
        'public.cancel_event_registration(uuid)'::regprocedure,
        'public.remove_event_registration(uuid)'::regprocedure
    ] LOOP
        SELECT proowner, prosecdef, proconfig
          INTO v_owner, v_secdef, v_config
          FROM pg_catalog.pg_proc
         WHERE oid = v_signature::oid;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Preflight failed: required function % is missing.', v_signature;
        END IF;
        IF v_owner <> v_postgres_oid OR v_secdef IS DISTINCT FROM true
           OR v_config IS DISTINCT FROM ARRAY['search_path=""']::text[] THEN
            RAISE EXCEPTION 'Preflight failed: function % owner/security/search_path differs from inspected Staging state.', v_signature;
        END IF;
    END LOOP;

    IF pg_catalog.to_regprocedure('public.can_manage_event(uuid)') IS NULL THEN
        RAISE EXCEPTION 'Preflight failed: can_manage_event(uuid) is missing.';
    END IF;

    IF NOT has_function_privilege('authenticated', 'public.can_create_event(uuid,uuid,uuid,uuid)'::regprocedure, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.can_view_event(uuid)'::regprocedure, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.register_for_event(uuid)'::regprocedure, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.get_visible_events()'::regprocedure, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.get_managed_events(uuid)'::regprocedure, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.issue_event_coupon(uuid,text,text,text,numeric,boolean,text)'::regprocedure, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.search_event_coupons(text)'::regprocedure, 'EXECUTE') THEN
        RAISE EXCEPTION 'Preflight failed: expected authenticated EXECUTE privileges are missing.';
    END IF;

    IF has_function_privilege('anon', 'public.register_for_event(uuid)'::regprocedure, 'EXECUTE')
       OR has_function_privilege('anon', 'public.issue_event_coupon(uuid,text,text,text,numeric,boolean,text)'::regprocedure, 'EXECUTE')
       OR has_function_privilege('anon', 'public.search_event_coupons(text)'::regprocedure, 'EXECUTE')
       OR has_function_privilege('service_role', 'public.get_visible_events()'::regprocedure, 'EXECUTE')
       OR has_function_privilege('service_role', 'public.get_managed_events(uuid)'::regprocedure, 'EXECUTE') THEN
        RAISE EXCEPTION 'Preflight failed: inspected anonymous/service_role function ACLs differ.';
    END IF;

    IF NOT has_function_privilege('anon', 'public.get_visible_events()'::regprocedure, 'EXECUTE')
       OR has_function_privilege('anon', 'public.get_managed_events(uuid)'::regprocedure, 'EXECUTE') THEN
        RAISE EXCEPTION 'Preflight failed: event-list RPC ACLs differ from inspected Staging state.';
    END IF;

    IF has_function_privilege('anon', 'public.cancel_event_registration(uuid)'::regprocedure, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.cancel_event_registration(uuid)'::regprocedure, 'EXECUTE')
       OR has_function_privilege('service_role', 'public.cancel_event_registration(uuid)'::regprocedure, 'EXECUTE')
       OR has_function_privilege('anon', 'public.remove_event_registration(uuid)'::regprocedure, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.remove_event_registration(uuid)'::regprocedure, 'EXECUTE')
       OR has_function_privilege('service_role', 'public.remove_event_registration(uuid)'::regprocedure, 'EXECUTE') THEN
        RAISE EXCEPTION 'Preflight failed: event-registration deletion RPC grants differ from the inspected Staging state.';
    END IF;

    -- DROP/CREATE is needed because get_visible_events() changes its TABLE
    -- return type. Stop if a database object depends on its current signature.
    IF EXISTS (
        SELECT 1
          FROM pg_catalog.pg_depend d
         WHERE d.refclassid = 'pg_catalog.pg_proc'::regclass
           AND d.refobjid = 'public.get_visible_events()'::regprocedure::oid
           AND d.deptype NOT IN ('i', 'e')
    ) THEN
        RAISE EXCEPTION 'Preflight failed: database objects depend on get_visible_events(); inspect dependencies before changing its return shape.';
    END IF;

    -- Validate every column referenced by the migration before any DDL starts.
    IF EXISTS (
        SELECT 1
        FROM (VALUES
          ('profiles', 'id'), ('profiles', 'church_id'), ('profiles', 'status'),
          ('profiles', 'is_blocked'), ('profiles', 'is_approved'), ('profiles', 'role'),
          ('profiles', 'full_name'), ('profiles', 'email'),
          ('events', 'id'), ('events', 'title'), ('events', 'description'),
          ('events', 'event_date'), ('events', 'location'), ('events', 'bible_link'),
          ('events', 'church_id'), ('events', 'created_by'), ('events', 'category'),
          ('events', 'image_url'), ('events', 'host_church_id'),
          ('events', 'invited_church_ids'), ('events', 'coupon_color'), ('events', 'user_id'),
          ('event_registrations', 'id'), ('event_registrations', 'event_id'),
          ('event_registrations', 'profile_id'), ('event_registrations', 'registered_at'),
          ('event_registrations', 'amount_paid'), ('event_registrations', 'coupon_number'),
          ('event_registrations', 'is_free'), ('event_registrations', 'attendee_name'),
          ('event_registrations', 'attendee_email'), ('event_registrations', 'photo_url'),
          ('event_registrations', 'user_id'),
          ('accounting_currency_catalog', 'currency_code'),
          ('accounting_currency_catalog', 'currency_name'),
          ('accounting_currency_catalog', 'minor_unit_exponent'),
          ('accounting_currency_catalog', 'is_current'),
          ('accounting_currency_catalog', 'is_platform_supported'),
          ('accounting_currency_catalog', 'valid_from'),
          ('accounting_currency_catalog', 'valid_to'),
          ('accounting_church_currencies', 'church_id'),
          ('accounting_church_currencies', 'currency_code'),
          ('accounting_church_currencies', 'is_enabled'),
          ('accounting_settings', 'church_id'),
          ('accounting_settings', 'functional_currency')
        ) AS required(table_name, column_name)
        LEFT JOIN information_schema.columns AS actual
          ON actual.table_schema = 'public'
         AND actual.table_name = required.table_name
         AND actual.column_name = required.column_name
        WHERE actual.column_name IS NULL
    ) THEN
        RAISE EXCEPTION 'Preflight failed: one or more columns required by event pricing are missing. Run the read-only preflight file and inspect the missing-column rows.';
    END IF;

    -- -----------------------------------------------------------------------
    -- Verify get_managed_events(uuid) returns SETOF public.events.
    -- Compare against the composite row-type OID, not the table relation OID.
    -- -----------------------------------------------------------------------
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_proc AS p
        WHERE p.oid = pg_catalog.to_regprocedure(
            'public.get_managed_events(uuid)'
        )::oid
          AND p.proretset IS TRUE
          AND p.prorettype =
              pg_catalog.to_regtype('public.events')::oid
    ) THEN
        RAISE EXCEPTION
            'Preflight failed: get_managed_events(uuid) no longer returns SETOF public.events.';
    END IF;

    -- -----------------------------------------------------------------------
    -- Direct table access must remain RPC-mediated.
    -- Stop if either table has RLS disabled or authenticated has any
    -- direct CRUD privilege on either protected table.
    -- -----------------------------------------------------------------------
    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_class AS c
        JOIN pg_catalog.pg_namespace AS n
          ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relname IN (
              'events',
              'event_registrations'
          )
          AND (
              c.relrowsecurity IS NOT TRUE
              OR has_table_privilege(
                  'authenticated', c.oid, 'SELECT'
              )
              OR has_table_privilege(
                  'authenticated', c.oid, 'INSERT'
              )
              OR has_table_privilege(
                  'authenticated', c.oid, 'UPDATE'
              )
              OR has_table_privilege(
                  'authenticated', c.oid, 'DELETE'
              )
          )
    ) THEN
        RAISE EXCEPTION
            'Preflight failed: events/event_registrations RLS or authenticated table privileges differ from the inspected least-privilege state.';
    END IF;

END;
$preflight$;

-- ---------------------------------------------------------------------------
-- 2. Event-level pricing. Old events are intentionally NOT assumed to be free.
-- ---------------------------------------------------------------------------
ALTER TABLE public.events
    ADD COLUMN pricing_type text,
    ADD COLUMN ticket_price numeric,
    ADD COLUMN currency_code text;

-- Backfill only the events that already exist at migration time. Deliberately
-- do not leave a DEFAULT behind: future inserts must provide Free/Paid pricing.
UPDATE public.events
   SET pricing_type = 'legacy_unpriced'
 WHERE pricing_type IS NULL;

ALTER TABLE public.events
    ALTER COLUMN pricing_type SET NOT NULL;

ALTER TABLE public.events
    ADD CONSTRAINT events_pricing_type_chk
        CHECK (pricing_type IN ('legacy_unpriced', 'free', 'paid')),
    ADD CONSTRAINT events_pricing_state_chk
        CHECK (
            (pricing_type = 'legacy_unpriced' AND ticket_price IS NULL AND currency_code IS NULL)
            OR
            (pricing_type = 'free' AND ticket_price IS NOT NULL AND ticket_price = 0
                AND currency_code IS NOT NULL AND currency_code ~ '^[A-Z]{3}$')
            OR
            (pricing_type = 'paid' AND ticket_price IS NOT NULL AND ticket_price > 0
                AND currency_code IS NOT NULL AND currency_code ~ '^[A-Z]{3}$')
        );

COMMENT ON COLUMN public.events.pricing_type IS 'Event admission classification: legacy_unpriced for pre-feature events, free, or paid.';
COMMENT ON COLUMN public.events.ticket_price IS 'Event admission price in currency_code; zero for free events; positive for paid events; NULL for legacy_unpriced events.';
COMMENT ON COLUMN public.events.currency_code IS 'ISO 4217 currency code for event ticket_price, validated against platform and church currency enablement at creation.';

-- ---------------------------------------------------------------------------
-- 3. Authorized price-currency options for the current event creator.
--    Church users see only enabled currencies for their church. A platform
--    Super Admin without a church may use platform-supported current currencies.
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.get_event_pricing_options()
RETURNS TABLE (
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
REVOKE ALL ON FUNCTION public.get_event_pricing_options() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_event_pricing_options() TO authenticated;
COMMENT ON FUNCTION public.get_event_pricing_options() IS 'Returns only current, platform-supported event pricing currencies enabled for the authenticated church, or platform-supported currencies for an unassigned Super Admin.';

-- ---------------------------------------------------------------------------
-- 4. Install the missing secure event creation RPC with required pricing.
--    Ownership is still derived from the authenticated profile; clients cannot
--    supply church_id, host_church_id, created_by, user_id or invitations.
-- ---------------------------------------------------------------------------
CREATE FUNCTION public.create_event_secure(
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
) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_event_secure(
    text, text, timestamp with time zone, text, text, text, text, text, numeric, text
) TO authenticated;
COMMENT ON FUNCTION public.create_event_secure(
    text, text, timestamp with time zone, text, text, text, text, text, numeric, text
) IS 'Creates a church event with mandatory Free/Paid pricing and an enabled ISO 4217 currency; church ownership is derived from the authenticated profile.';

-- ---------------------------------------------------------------------------
-- 5. Expose pricing on the public/authorized event list. The old return shape
--    has no DB dependencies (confirmed by the Staging dependency inspection).
-- ---------------------------------------------------------------------------
DROP FUNCTION public.get_visible_events();

CREATE FUNCTION public.get_visible_events()
RETURNS TABLE (
    id uuid,
    title text,
    description text,
    event_date timestamp with time zone,
    location text,
    bible_link text,
    category text,
    image_url text,
    church_id uuid,
    host_church_id uuid,
    coupon_color text,
    pricing_type text,
    ticket_price numeric,
    currency_code text
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        e.id, e.title, e.description, e.event_date,
        e.location, e.bible_link, e.category, e.image_url,
        e.church_id, e.host_church_id, e.coupon_color,
        e.pricing_type, e.ticket_price, e.currency_code
    FROM public.events AS e
    WHERE public.can_view_event(e.id)
    ORDER BY e.event_date ASC;
$function$;

ALTER FUNCTION public.get_visible_events() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_visible_events() FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_visible_events() TO anon, authenticated;
COMMENT ON FUNCTION public.get_visible_events() IS 'Returns events visible to the caller, including explicit event pricing fields.';

-- ---------------------------------------------------------------------------
-- 6. Registration is free-only until a provider-verified paid-ticket checkout
--    exists. Legacy events must be explicitly repriced before registration.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.register_for_event(p_event_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_name text;
    v_email text;
    v_registration_id uuid;
    v_pricing_type text;
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_current_user_active() THEN
        RAISE EXCEPTION 'An active, unblocked account is required to register.' USING ERRCODE = '42501';
    END IF;

    IF p_event_id IS NULL THEN
        RAISE EXCEPTION 'An event is required.' USING ERRCODE = '22023';
    END IF;

    SELECT e.pricing_type
      INTO v_pricing_type
      FROM public.events AS e
     WHERE e.id = p_event_id
       AND public.can_view_event(e.id)
     FOR SHARE OF e;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'You are not authorised to register for this event.' USING ERRCODE = '42501';
    END IF;

    IF v_pricing_type = 'legacy_unpriced' THEN
        RAISE EXCEPTION 'This event has not been assigned a price yet. Contact the event organiser.' USING ERRCODE = '55000';
    ELSIF v_pricing_type = 'paid' THEN
        RAISE EXCEPTION 'This is a paid event. Registration is unavailable until verified ticket checkout is enabled.' USING ERRCODE = '55000';
    ELSIF v_pricing_type IS DISTINCT FROM 'free' THEN
        RAISE EXCEPTION 'This event has an invalid pricing configuration. Contact the event organiser.' USING ERRCODE = '55000';
    END IF;

    SELECT p.full_name, COALESCE(p.email, auth.jwt() ->> 'email')
      INTO v_name, v_email
      FROM public.profiles AS p
     WHERE p.id = auth.uid();

    INSERT INTO public.event_registrations (
        event_id, profile_id, user_id, attendee_name, attendee_email,
        amount_paid, is_free
    ) VALUES (
        p_event_id, auth.uid(), auth.uid(), v_name, v_email, 0, true
    )
    RETURNING id INTO v_registration_id;

    RETURN v_registration_id;
END;
$function$;

ALTER FUNCTION public.register_for_event(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.register_for_event(uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.register_for_event(uuid) TO authenticated;

-- ---------------------------------------------------------------------------
-- 7. Coupon issuance: retain attendee/account checks, but only issue an
--    immediate coupon for an explicitly free event. Never trust client-sent
--    amount_paid as proof of a paid-event payment.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.issue_event_coupon(
    p_event_id uuid,
    p_attendee_email text,
    p_attendee_name text,
    p_coupon_number text,
    p_amount_paid numeric,
    p_is_free boolean,
    p_photo_url text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_profile_id uuid;
    v_profile_name text;
    v_profile_email text;
    v_registration_id uuid;
    v_match_count integer;
    v_pricing_type text;
    v_amount numeric;
BEGIN
    IF NOT public.can_manage_event(p_event_id) THEN
        RAISE EXCEPTION 'You are not authorised to issue coupons for this event.' USING ERRCODE = '42501';
    END IF;

    SELECT e.pricing_type
      INTO v_pricing_type
      FROM public.events AS e
     WHERE e.id = p_event_id
     FOR SHARE OF e;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Event not found.' USING ERRCODE = 'P0002';
    END IF;

    IF v_pricing_type = 'legacy_unpriced' THEN
        RAISE EXCEPTION 'This event must be assigned Free or Paid pricing before coupons can be issued.' USING ERRCODE = '55000';
    ELSIF v_pricing_type = 'paid' THEN
        RAISE EXCEPTION 'Paid-event coupons can only be issued after verified payment. Paid-ticket checkout is not yet enabled.' USING ERRCODE = '55000';
    ELSIF v_pricing_type IS DISTINCT FROM 'free' THEN
        RAISE EXCEPTION 'This event has an invalid pricing configuration.' USING ERRCODE = '55000';
    END IF;

    IF COALESCE(p_is_free, false) IS NOT TRUE
       OR COALESCE(p_amount_paid, 0) <> 0 THEN
        RAISE EXCEPTION 'Coupons for a Free event must be marked free with an amount paid of zero.' USING ERRCODE = '22023';
    END IF;

    IF NULLIF(BTRIM(p_attendee_email), '') IS NULL
       OR NULLIF(BTRIM(p_coupon_number), '') IS NULL THEN
        RAISE EXCEPTION 'Attendee email and coupon number are required.';
    END IF;

    v_amount := 0;

    SELECT COUNT(*) INTO v_match_count
    FROM public.profiles AS p
    WHERE lower(BTRIM(p.email)) = lower(BTRIM(p_attendee_email))
      AND p.status = 'active'
      AND p.is_approved IS TRUE
      AND COALESCE(p.is_blocked, false) = false;

    IF v_match_count <> 1 THEN
        RAISE EXCEPTION 'The attendee email must match exactly one approved active account.';
    END IF;

    SELECT p.id, p.full_name, p.email
      INTO v_profile_id, v_profile_name, v_profile_email
      FROM public.profiles AS p
     WHERE lower(BTRIM(p.email)) = lower(BTRIM(p_attendee_email))
       AND p.status = 'active'
       AND p.is_approved IS TRUE
       AND COALESCE(p.is_blocked, false) = false;

    IF EXISTS (
        SELECT 1 FROM public.event_registrations AS r
        WHERE r.event_id = p_event_id
          AND upper(r.coupon_number) = upper(BTRIM(p_coupon_number))
          AND r.profile_id <> v_profile_id
    ) THEN
        RAISE EXCEPTION 'This coupon number is already used for another attendee.';
    END IF;

    UPDATE public.event_registrations AS r
       SET user_id = v_profile_id,
           attendee_name = COALESCE(NULLIF(BTRIM(p_attendee_name), ''), v_profile_name, 'Member'),
           attendee_email = v_profile_email,
           coupon_number = BTRIM(p_coupon_number),
           amount_paid = v_amount,
           is_free = true,
           photo_url = COALESCE(NULLIF(p_photo_url, ''), r.photo_url)
     WHERE r.event_id = p_event_id
       AND r.profile_id = v_profile_id
    RETURNING r.id INTO v_registration_id;

    IF v_registration_id IS NULL THEN
        INSERT INTO public.event_registrations (
            event_id, profile_id, user_id, attendee_name, attendee_email,
            coupon_number, amount_paid, is_free, photo_url
        ) VALUES (
            p_event_id, v_profile_id, v_profile_id,
            COALESCE(NULLIF(BTRIM(p_attendee_name), ''), v_profile_name, 'Member'),
            v_profile_email, BTRIM(p_coupon_number), v_amount, true, p_photo_url
        )
        RETURNING id INTO v_registration_id;
    END IF;

    RETURN v_registration_id;
END;
$function$;

ALTER FUNCTION public.issue_event_coupon(uuid,text,text,text,numeric,boolean,text) OWNER TO postgres;
-- CREATE OR REPLACE preserves the pre-existing ACL. The inspected output
-- confirmed anon=false/authenticated=true; service_role was not queried, so
-- this migration deliberately does not change its existing privilege.

-- ---------------------------------------------------------------------------
-- 8. Preserve the coupon-search return type; enrich nested event JSON with
--    event-level pricing so coupon renderers can show the correct currency.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.search_event_coupons(p_search text DEFAULT NULL::text)
RETURNS TABLE (
    id uuid,
    event_id uuid,
    profile_id uuid,
    registered_at timestamp with time zone,
    amount_paid numeric,
    coupon_number text,
    is_free boolean,
    attendee_name text,
    attendee_email text,
    photo_url text,
    user_id uuid,
    events jsonb
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        r.id, r.event_id, r.profile_id, r.registered_at,
        r.amount_paid, r.coupon_number, r.is_free,
        r.attendee_name, r.attendee_email, r.photo_url, r.user_id,
        pg_catalog.jsonb_build_object(
            'id', e.id,
            'title', e.title,
            'event_date', e.event_date,
            'location', e.location,
            'coupon_color', e.coupon_color,
            'pricing_type', e.pricing_type,
            'ticket_price', e.ticket_price,
            'currency_code', e.currency_code
        )
    FROM public.event_registrations AS r
    JOIN public.events AS e ON e.id = r.event_id
    WHERE (
        (r.profile_id = auth.uid() AND public.is_current_user_active())
        OR public.can_manage_event(r.event_id)
    )
      AND (
          NULLIF(BTRIM(p_search), '') IS NULL
          OR r.attendee_email ILIKE '%' || BTRIM(p_search) || '%'
          OR r.coupon_number ILIKE '%' || BTRIM(p_search) || '%'
      )
    ORDER BY r.registered_at DESC;
$function$;

ALTER FUNCTION public.search_event_coupons(text) OWNER TO postgres;
-- CREATE OR REPLACE preserves the pre-existing ACL. The inspected output
-- confirmed anon=false/authenticated=true; service_role was not queried, so
-- this migration deliberately does not change its existing privilege.

-- ---------------------------------------------------------------------------
-- 9. Registration deletion safeguards. Both RPCs remain available to their
--    existing authenticated callers, but only explicitly FREE event rows may
--    be deleted. Paid/legacy rows are retained until payment/refund/history
--    workflows are implemented. Lock the event before the registration row
--    to keep lock ordering consistent with register_for_event().
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.cancel_event_registration(p_event_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_pricing_type text;
    v_deleted integer;
BEGIN
    IF auth.uid() IS NULL OR NOT public.is_current_user_active() THEN
        RAISE EXCEPTION 'An active signed-in account is required.'
            USING ERRCODE = '42501';
    END IF;

    IF p_event_id IS NULL THEN
        RAISE EXCEPTION 'An event is required.' USING ERRCODE = '22023';
    END IF;

    SELECT e.pricing_type
      INTO v_pricing_type
      FROM public.events AS e
     WHERE e.id = p_event_id
     FOR SHARE OF e;

    IF NOT FOUND THEN
        RETURN false;
    END IF;

    IF v_pricing_type IS DISTINCT FROM 'free' THEN
        RAISE EXCEPTION 'Registrations for paid or not-yet-priced events cannot be cancelled through this action.'
            USING ERRCODE = '55000';
    END IF;

    DELETE FROM public.event_registrations AS r
     WHERE r.event_id = p_event_id
       AND r.profile_id = auth.uid();

    GET DIAGNOSTICS v_deleted = ROW_COUNT;
    RETURN v_deleted > 0;
END;
$function$;
ALTER FUNCTION public.cancel_event_registration(uuid) OWNER TO postgres;
-- CREATE OR REPLACE preserves the inspected ACL: anon=false,
-- authenticated=true, service_role=false.

CREATE OR REPLACE FUNCTION public.remove_event_registration(p_registration_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_event_id uuid;
    v_pricing_type text;
    v_locked_registration_id uuid;
    v_deleted integer;
BEGIN
    IF p_registration_id IS NULL THEN
        RAISE EXCEPTION 'You are not authorised to remove this registration.'
            USING ERRCODE = '42501';
    END IF;

    -- First discover the event without taking a registration-row lock. Lock
    -- order is event, then registration, matching cancellation/registration.
    SELECT r.event_id
      INTO v_event_id
      FROM public.event_registrations AS r
     WHERE r.id = p_registration_id;

    IF v_event_id IS NULL OR NOT public.can_manage_event(v_event_id) THEN
        RAISE EXCEPTION 'You are not authorised to remove this registration.'
            USING ERRCODE = '42501';
    END IF;

    SELECT e.pricing_type
      INTO v_pricing_type
      FROM public.events AS e
     WHERE e.id = v_event_id
     FOR SHARE OF e;

    IF NOT FOUND OR NOT public.can_manage_event(v_event_id) THEN
        RAISE EXCEPTION 'You are not authorised to remove this registration.'
            USING ERRCODE = '42501';
    END IF;

    IF v_pricing_type IS DISTINCT FROM 'free' THEN
        RAISE EXCEPTION 'Registrations for paid or not-yet-priced events cannot be removed.'
            USING ERRCODE = '55000';
    END IF;

    SELECT r.id
      INTO v_locked_registration_id
      FROM public.event_registrations AS r
     WHERE r.id = p_registration_id
       AND r.event_id = v_event_id
     FOR UPDATE OF r;

    IF NOT FOUND THEN
        RETURN false;
    END IF;

    DELETE FROM public.event_registrations AS r
     WHERE r.id = v_locked_registration_id
       AND r.event_id = v_event_id;

    GET DIAGNOSTICS v_deleted = ROW_COUNT;
    RETURN v_deleted > 0;
END;
$function$;
ALTER FUNCTION public.remove_event_registration(uuid) OWNER TO postgres;
-- CREATE OR REPLACE preserves the inspected ACL: anon=false,
-- authenticated=true, service_role=false.

-- ---------------------------------------------------------------------------
-- 10. Postflight assertions: ownership, SECURITY DEFINER, empty search_path,
--     and precise execute grants. No table privileges/RLS policies are altered.
-- ---------------------------------------------------------------------------
DO $postflight$
DECLARE
    v_postgres_oid oid;
BEGIN
    SELECT oid INTO v_postgres_oid FROM pg_catalog.pg_roles WHERE rolname = 'postgres';

    IF NOT has_function_privilege('authenticated', 'public.create_event_secure(text,text,timestamp with time zone,text,text,text,text,text,numeric,text)'::regprocedure, 'EXECUTE')
       OR has_function_privilege('anon', 'public.create_event_secure(text,text,timestamp with time zone,text,text,text,text,text,numeric,text)'::regprocedure, 'EXECUTE')
       OR has_function_privilege('service_role', 'public.create_event_secure(text,text,timestamp with time zone,text,text,text,text,text,numeric,text)'::regprocedure, 'EXECUTE') THEN
        RAISE EXCEPTION 'Postflight failed: create_event_secure() grants are not exact.';
    END IF;

    IF NOT has_function_privilege('authenticated', 'public.get_event_pricing_options()'::regprocedure, 'EXECUTE')
       OR has_function_privilege('anon', 'public.get_event_pricing_options()'::regprocedure, 'EXECUTE') THEN
        RAISE EXCEPTION 'Postflight failed: get_event_pricing_options() grants are not exact.';
    END IF;

    IF NOT has_function_privilege('anon', 'public.get_visible_events()'::regprocedure, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.get_visible_events()'::regprocedure, 'EXECUTE')
       OR has_function_privilege('service_role', 'public.get_visible_events()'::regprocedure, 'EXECUTE') THEN
        RAISE EXCEPTION 'Postflight failed: get_visible_events() grants are not exact.';
    END IF;

    IF has_function_privilege('anon', 'public.register_for_event(uuid)'::regprocedure, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.register_for_event(uuid)'::regprocedure, 'EXECUTE')
       OR has_function_privilege('service_role', 'public.register_for_event(uuid)'::regprocedure, 'EXECUTE') THEN
        RAISE EXCEPTION 'Postflight failed: register_for_event() grants are not exact.';
    END IF;

    IF has_function_privilege('anon', 'public.issue_event_coupon(uuid,text,text,text,numeric,boolean,text)'::regprocedure, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.issue_event_coupon(uuid,text,text,text,numeric,boolean,text)'::regprocedure, 'EXECUTE') THEN
        RAISE EXCEPTION 'Postflight failed: issue_event_coupon() anonymous/authenticated grants differ from inspected Staging state.';
    END IF;

    IF NOT has_function_privilege('authenticated', 'public.search_event_coupons(text)'::regprocedure, 'EXECUTE')
       OR has_function_privilege('anon', 'public.search_event_coupons(text)'::regprocedure, 'EXECUTE') THEN
        RAISE EXCEPTION 'Postflight failed: search_event_coupons() anonymous/authenticated grants differ from inspected Staging state.';
    END IF;

    IF has_function_privilege('anon', 'public.cancel_event_registration(uuid)'::regprocedure, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.cancel_event_registration(uuid)'::regprocedure, 'EXECUTE')
       OR has_function_privilege('service_role', 'public.cancel_event_registration(uuid)'::regprocedure, 'EXECUTE')
       OR has_function_privilege('anon', 'public.remove_event_registration(uuid)'::regprocedure, 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.remove_event_registration(uuid)'::regprocedure, 'EXECUTE')
       OR has_function_privilege('service_role', 'public.remove_event_registration(uuid)'::regprocedure, 'EXECUTE') THEN
        RAISE EXCEPTION 'Postflight failed: event-registration deletion RPC grants changed.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_proc p
        JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public'
          AND p.proname IN ('create_event_secure', 'get_event_pricing_options', 'get_visible_events', 'register_for_event', 'issue_event_coupon', 'search_event_coupons', 'cancel_event_registration', 'remove_event_registration')
          AND (p.proowner <> v_postgres_oid OR p.prosecdef IS DISTINCT FROM true OR p.proconfig IS DISTINCT FROM ARRAY['search_path=""']::text[])
    ) THEN
        RAISE EXCEPTION 'Postflight failed: one or more changed functions have unexpected owner/security/search_path.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.events
        WHERE pricing_type IN ('legacy_unpriced', 'free', 'paid')
    ) AND EXISTS (SELECT 1 FROM public.events) THEN
        RAISE EXCEPTION 'Postflight failed: event pricing classification could not be read.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'events'
          AND column_name = 'pricing_type' AND column_default IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'Postflight failed: pricing_type must not have a default; future event inserts must state pricing explicitly.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_class AS c
        JOIN pg_catalog.pg_namespace AS n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relname IN ('events', 'event_registrations')
          AND (
              c.relrowsecurity IS NOT TRUE
              OR has_table_privilege('authenticated', c.oid, 'SELECT')
              OR has_table_privilege('authenticated', c.oid, 'INSERT')
              OR has_table_privilege('authenticated', c.oid, 'UPDATE')
              OR has_table_privilege('authenticated', c.oid, 'DELETE')
          )
    ) THEN
        RAISE EXCEPTION 'Postflight failed: event tables no longer match the inspected RLS/least-privilege state.';
    END IF;
END;
$postflight$;

COMMIT;

-- Verification output (read-only): expect all changed functions owned by
-- postgres, SECURITY DEFINER, search_path="" and the grants documented above.
SELECT
    p.oid::regprocedure AS function_signature,
    pg_catalog.pg_get_userbyid(p.proowner) AS function_owner,
    p.prosecdef AS security_definer,
    p.proconfig AS function_configuration,
    has_function_privilege('anon', p.oid, 'EXECUTE') AS anon_execute,
    has_function_privilege('authenticated', p.oid, 'EXECUTE') AS authenticated_execute,
    has_function_privilege('service_role', p.oid, 'EXECUTE') AS service_role_execute
FROM pg_catalog.pg_proc p
JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN (
      'create_event_secure', 'get_event_pricing_options', 'get_visible_events',
      'register_for_event', 'issue_event_coupon', 'search_event_coupons',
      'cancel_event_registration', 'remove_event_registration'
  )
ORDER BY p.proname, p.oid::regprocedure::text;

SELECT pricing_type, count(*) AS event_count
FROM public.events
GROUP BY pricing_type
ORDER BY pricing_type;