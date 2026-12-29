-- Event admission QR schedule: end times and expiry are governed by Kampala / EAT.
-- Draft candidate only. Validate against disposable PostgreSQL 17 and Staging before rollout.
-- Existing events are preserved; event_end_time remains nullable for legacy events.

BEGIN;

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Event EAT schedule migration must be installed by postgres.';
    END IF;
    IF to_regclass('public.events') IS NULL
       OR to_regclass('public.event_ticket_orders') IS NULL
       OR to_regclass('public.event_registrations') IS NULL
       OR to_regclass('public.church_directory') IS NULL
       OR to_regclass('private.event_drafts') IS NULL
       OR to_regclass('private.event_checkins') IS NULL THEN
        RAISE EXCEPTION 'Event EAT schedule prerequisites are missing.';
    END IF;
    IF to_regprocedure('public.create_event_with_capacity_secure(text,text,timestamp with time zone,text,text,text,text,text,numeric,text,integer)') IS NULL
       OR to_regprocedure('public.save_event_draft_with_capacity_secure(uuid,jsonb)') IS NULL
       OR to_regprocedure('public.publish_event_draft_with_capacity_secure(uuid)') IS NULL THEN
        RAISE EXCEPTION 'Expected secure event capacity RPCs are missing; inspect Staging before applying.';
    END IF;
END;
$preflight$;

ALTER TABLE public.events
    ADD COLUMN IF NOT EXISTS event_end_time time without time zone;

DO $schedule_constraint$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_constraint
         WHERE conrelid = 'public.events'::regclass
           AND conname = 'events_end_time_after_start_eat_chk'
    ) THEN
        ALTER TABLE public.events
            ADD CONSTRAINT events_end_time_after_start_eat_chk
            CHECK (
                event_end_time IS NULL
                OR event_end_time > (event_date AT TIME ZONE 'Africa/Kampala')::time
            );
    END IF;
END;
$schedule_constraint$;

COMMENT ON COLUMN public.events.event_end_time IS
    'Local end time on the same Kampala calendar date as event_date. Displayed globally as East Africa Time (UTC+03:00). NULL is retained for legacy events.';

-- Explicit overload used by the updated Events page. The existing 11-argument
-- function remains available to older deployed clients; the new page supplies
-- the required twelfth argument and this overload adds the same validated time.
CREATE FUNCTION public.create_event_with_capacity_secure(
    p_title text,
    p_category text,
    p_event_date timestamptz,
    p_location text,
    p_description text,
    p_coupon_color text,
    p_image_url text,
    p_pricing_type text,
    p_ticket_price numeric,
    p_currency_code text,
    p_capacity integer,
    p_event_end_time time without time zone
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_event_id uuid;
BEGIN
    IF p_event_date IS NULL OR p_event_end_time IS NULL THEN
        RAISE EXCEPTION 'Event start date/time and end time in EAT are required.'
            USING ERRCODE = '22023';
    END IF;
    IF p_event_end_time <= (p_event_date AT TIME ZONE 'Africa/Kampala')::time THEN
        RAISE EXCEPTION 'Event end time must be later than its start time on the same Kampala calendar date.'
            USING ERRCODE = '22023';
    END IF;

    v_event_id := public.create_event_with_capacity_secure(
        p_title,
        p_category,
        p_event_date,
        p_location,
        p_description,
        p_coupon_color,
        p_image_url,
        p_pricing_type,
        p_ticket_price,
        p_currency_code,
        p_capacity
    );

    UPDATE public.events
       SET event_end_time = p_event_end_time
     WHERE id = v_event_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The event was created but its schedule could not be saved; the transaction has been rolled back.'
            USING ERRCODE = 'P0002';
    END IF;
    RETURN v_event_id;
END;
$function$;

ALTER FUNCTION public.create_event_with_capacity_secure(
    text, text, timestamptz, text, text, text, text, text, numeric, text, integer, time without time zone
) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.create_event_with_capacity_secure(
    text, text, timestamptz, text, text, text, text, text, numeric, text, integer, time without time zone
) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_event_with_capacity_secure(
    text, text, timestamptz, text, text, text, text, text, numeric, text, integer, time without time zone
) TO authenticated;

COMMENT ON FUNCTION public.create_event_with_capacity_secure(
    text, text, timestamptz, text, text, text, text, text, numeric, text, integer, time without time zone
) IS 'Creates an event with the existing protected capacity workflow and an explicit EAT end time later than its start time.';

-- Preserve the existing secure draft ownership checks and allowlist validation.
-- The core secure draft function intentionally does not accept arbitrary keys;
-- this wrapper adds only capacity and the separately validated event end time.
CREATE OR REPLACE FUNCTION public.save_event_draft_with_capacity_secure(
    p_draft_id uuid,
    p_payload jsonb
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_capacity integer;
    v_draft_id uuid;
    v_end_time_text text;
    v_end_time time without time zone;
    v_start_time timestamptz;
BEGIN
    IF p_payload IS NULL OR pg_catalog.jsonb_typeof(p_payload) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION 'Event draft data must be a JSON object.'
            USING ERRCODE = '22023';
    END IF;

    v_capacity := private.parse_event_capacity(p_payload->>'capacity');
    v_end_time_text := NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'event_end_time', '')), '');
    IF v_end_time_text IS NOT NULL THEN
        BEGIN
            v_end_time := v_end_time_text::time without time zone;
        EXCEPTION
            WHEN invalid_datetime_format OR datetime_field_overflow THEN
                RAISE EXCEPTION 'Enter a valid event end time in EAT.'
                    USING ERRCODE = '22023';
        END;
        BEGIN
            v_start_time := NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'event_date', '')), '')::timestamptz;
        EXCEPTION
            WHEN invalid_datetime_format OR datetime_field_overflow THEN
                RAISE EXCEPTION 'Enter a valid event start date and time in EAT.'
                    USING ERRCODE = '22023';
        END;
        IF v_start_time IS NOT NULL
           AND v_end_time <= (v_start_time AT TIME ZONE 'Africa/Kampala')::time THEN
            RAISE EXCEPTION 'Event end time must be later than its start time on the same Kampala calendar date.'
                USING ERRCODE = '22023';
        END IF;
    END IF;

    v_draft_id := public.save_event_draft_secure(p_draft_id, p_payload);

    UPDATE private.event_drafts AS draft
       SET payload = draft.payload
            || pg_catalog.jsonb_build_object('capacity', v_capacity)
            || pg_catalog.jsonb_build_object('event_end_time', v_end_time),
           updated_at = pg_catalog.clock_timestamp()
     WHERE draft.id = v_draft_id
       AND draft.created_by = auth.uid();

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The event draft could not be updated with its validated schedule.'
            USING ERRCODE = '42501';
    END IF;

    RETURN v_draft_id;
END;
$function$;

ALTER FUNCTION public.save_event_draft_with_capacity_secure(uuid,jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.save_event_draft_with_capacity_secure(uuid,jsonb)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.save_event_draft_with_capacity_secure(uuid,jsonb)
    TO authenticated;

-- New drafts must have a valid end time before publication. The base secure
-- publish RPC continues to own church/role checks and all content validation.
CREATE OR REPLACE FUNCTION public.publish_event_draft_with_capacity_secure(p_draft_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_payload jsonb;
    v_capacity integer;
    v_end_time time without time zone;
    v_start_time timestamptz;
    v_event_id uuid;
BEGIN
    SELECT draft.payload
      INTO v_payload
      FROM private.event_drafts AS draft
     WHERE draft.id = p_draft_id
       AND draft.created_by = auth.uid()
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The event draft was not found.'
            USING ERRCODE = 'P0002';
    END IF;

    v_capacity := private.parse_event_capacity(v_payload->>'capacity');
    BEGIN
        v_end_time := NULLIF(pg_catalog.btrim(COALESCE(v_payload->>'event_end_time', '')), '')::time without time zone;
        v_start_time := NULLIF(pg_catalog.btrim(COALESCE(v_payload->>'event_date', '')), '')::timestamptz;
    EXCEPTION
        WHEN invalid_datetime_format OR datetime_field_overflow THEN
            RAISE EXCEPTION 'Enter a valid EAT event start and end time before publishing.'
                USING ERRCODE = '22023';
    END;

    IF v_end_time IS NULL OR v_start_time IS NULL THEN
        RAISE EXCEPTION 'Add an event start date/time and an end time in EAT before publishing.'
            USING ERRCODE = '22023';
    END IF;
    IF v_end_time <= (v_start_time AT TIME ZONE 'Africa/Kampala')::time THEN
        RAISE EXCEPTION 'Event end time must be later than its start time on the same Kampala calendar date.'
            USING ERRCODE = '22023';
    END IF;

    v_event_id := public.publish_event_draft_secure(p_draft_id);

    UPDATE public.events
       SET capacity = v_capacity,
           event_end_time = v_end_time
     WHERE id = v_event_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The published event schedule could not be saved; the transaction has been rolled back.'
            USING ERRCODE = 'P0002';
    END IF;
    RETURN v_event_id;
END;
$function$;

ALTER FUNCTION public.publish_event_draft_with_capacity_secure(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.publish_event_draft_with_capacity_secure(uuid)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.publish_event_draft_with_capacity_secure(uuid)
    TO authenticated;

-- Coupon search already restricts results to the member's own registrations or
-- events they manage. Add only public event/church display fields to its event JSON.
CREATE OR REPLACE FUNCTION public.search_event_coupons(p_search text DEFAULT NULL::text)
RETURNS TABLE(
    id uuid,
    event_id uuid,
    profile_id uuid,
    registered_at timestamptz,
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
        registration.id,
        registration.event_id,
        registration.profile_id,
        registration.registered_at,
        registration.amount_paid,
        registration.coupon_number,
        registration.is_free,
        registration.attendee_name,
        registration.attendee_email,
        registration.photo_url,
        registration.user_id,
        pg_catalog.jsonb_build_object(
            'id', event_row.id,
            'title', event_row.title,
            'event_date', event_row.event_date,
            'event_end_time', event_row.event_end_time,
            'location', event_row.location,
            'coupon_color', event_row.coupon_color,
            'pricing_type', event_row.pricing_type,
            'ticket_price', event_row.ticket_price,
            'currency_code', event_row.currency_code,
            'church_id', COALESCE(event_row.church_id, event_row.host_church_id),
            'church_name', church_row.name,
            'church_logo_url', church_row.logo_url
        )
    FROM public.event_registrations AS registration
    JOIN public.events AS event_row ON event_row.id = registration.event_id
    LEFT JOIN public.church_directory AS church_row
      ON church_row.id = COALESCE(event_row.church_id, event_row.host_church_id)
    WHERE (
        (registration.profile_id = (SELECT auth.uid()) AND public.is_current_user_active())
        OR public.can_manage_event(registration.event_id)
    )
      AND (
          NULLIF(pg_catalog.btrim(p_search), '') IS NULL
          OR registration.attendee_name ILIKE '%' || pg_catalog.btrim(p_search) || '%'
          OR registration.attendee_email ILIKE '%' || pg_catalog.btrim(p_search) || '%'
          OR registration.coupon_number ILIKE '%' || pg_catalog.btrim(p_search) || '%'
          OR registration.id::text ILIKE '%' || pg_catalog.btrim(p_search) || '%'
          OR ('BM-TKT-' || pg_catalog.upper(registration.id::text))
                ILIKE '%' || pg_catalog.upper(pg_catalog.btrim(p_search)) || '%'
      )
    ORDER BY registration.registered_at DESC;
$function$;

ALTER FUNCTION public.search_event_coupons(text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.search_event_coupons(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.search_event_coupons(text) TO authenticated;

-- Read-only buyer-scoped event metadata for the signed-in member's own paid orders.
-- The RPC intentionally returns no order, payment, attendee or other-member data.
CREATE OR REPLACE FUNCTION public.get_my_event_ticket_event_details(p_event_ids uuid[])
RETURNS TABLE(
    id uuid,
    title text,
    event_date timestamptz,
    event_end_time time without time zone,
    location text,
    coupon_color text,
    pricing_type text,
    ticket_price numeric,
    currency_code text,
    church_id uuid,
    church_name text,
    church_logo_url text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF (SELECT auth.uid()) IS NULL THEN
        RAISE EXCEPTION 'Sign in to view your event ticket details.'
            USING ERRCODE = '42501';
    END IF;

    IF COALESCE(pg_catalog.cardinality(p_event_ids), 0) > 100 THEN
        RAISE EXCEPTION 'Request no more than 100 event details at a time.'
            USING ERRCODE = '22023';
    END IF;

    RETURN QUERY
    SELECT
        event_row.id,
        event_row.title,
        event_row.event_date,
        event_row.event_end_time,
        event_row.location,
        event_row.coupon_color,
        event_row.pricing_type,
        event_row.ticket_price,
        event_row.currency_code,
        COALESCE(event_row.church_id, event_row.host_church_id),
        church_row.name,
        church_row.logo_url
    FROM public.events AS event_row
    LEFT JOIN public.church_directory AS church_row
      ON church_row.id = COALESCE(event_row.church_id, event_row.host_church_id)
    WHERE event_row.id = ANY(COALESCE(p_event_ids, ARRAY[]::uuid[]))
      AND EXISTS (
          SELECT 1
          FROM public.event_ticket_orders AS ticket_order
          WHERE ticket_order.event_id = event_row.id
            AND ticket_order.buyer_user_id = (SELECT auth.uid())
      )
    ORDER BY event_row.event_date, event_row.id;
END;
$function$;

ALTER FUNCTION public.get_my_event_ticket_event_details(uuid[]) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_my_event_ticket_event_details(uuid[])
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.get_my_event_ticket_event_details(uuid[])
    TO authenticated;

-- Use the Kampala calendar day consistently for registration closure.
CREATE OR REPLACE FUNCTION public.check_event_active_before_registration()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $function$
DECLARE
    v_event_date timestamptz;
    v_deadline timestamptz;
BEGIN
    IF TG_OP = 'UPDATE'
       AND OLD.event_id IS NOT DISTINCT FROM NEW.event_id THEN
        RETURN NEW;
    END IF;

    SELECT event_row.event_date
      INTO v_event_date
      FROM public.events AS event_row
     WHERE event_row.id = NEW.event_id;

    IF NOT FOUND THEN
        RETURN NEW;
    END IF;

    v_deadline := (
        (((v_event_date AT TIME ZONE 'Africa/Kampala')::date + 1)::timestamp)
        AT TIME ZONE 'Africa/Kampala'
    );

    IF pg_catalog.clock_timestamp() >= v_deadline THEN
        RAISE EXCEPTION 'Registration closed: this event has ended in East Africa Time.'
            USING ERRCODE = '22023';
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.check_event_active_before_registration() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.check_event_active_before_registration() FROM PUBLIC;

-- Final server-side expiry guard: a QR/coupon cannot be checked in at or after
-- midnight following the event date in Kampala, even if the browser clock differs.
CREATE OR REPLACE FUNCTION private.enforce_event_checkin_eat_expiry()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_event_date timestamptz;
    v_deadline timestamptz;
BEGIN
    SELECT event_row.event_date
      INTO v_event_date
      FROM public.events AS event_row
     WHERE event_row.id = NEW.event_id;

    IF NOT FOUND OR v_event_date IS NULL THEN
        RAISE EXCEPTION 'The event schedule could not be verified for this admission.'
            USING ERRCODE = '23503';
    END IF;

    v_deadline := (
        (((v_event_date AT TIME ZONE 'Africa/Kampala')::date + 1)::timestamp)
        AT TIME ZONE 'Africa/Kampala'
    );

    IF pg_catalog.clock_timestamp() >= v_deadline THEN
        RAISE EXCEPTION 'This admission pass expired at midnight East Africa Time.'
            USING ERRCODE = '22023';
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.enforce_event_checkin_eat_expiry() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.enforce_event_checkin_eat_expiry()
    FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS trg_event_checkins_eat_expiry ON private.event_checkins;
CREATE TRIGGER trg_event_checkins_eat_expiry
    BEFORE INSERT ON private.event_checkins
    FOR EACH ROW
    EXECUTE FUNCTION private.enforce_event_checkin_eat_expiry();

DO $postflight$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'events'
           AND column_name = 'event_end_time'
           AND data_type = 'time without time zone'
    ) THEN
        RAISE EXCEPTION 'Event end-time column postflight failed.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_trigger
         WHERE tgrelid = 'private.event_checkins'::regclass
           AND tgname = 'trg_event_checkins_eat_expiry'
           AND NOT tgisinternal
    ) THEN
        RAISE EXCEPTION 'Event EAT check-in expiry trigger postflight failed.';
    END IF;

    IF pg_catalog.has_function_privilege('anon', 'private.enforce_event_checkin_eat_expiry()', 'EXECUTE')
       OR pg_catalog.has_function_privilege('authenticated', 'private.enforce_event_checkin_eat_expiry()', 'EXECUTE') THEN
        RAISE EXCEPTION 'Private event check-in expiry function is too widely executable.';
    END IF;
END;
$postflight$;

COMMIT;
