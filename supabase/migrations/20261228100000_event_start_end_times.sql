-- Add explicit same-day event start/end times in the enabled Uganda event market.
-- event_date remains the event's calendar date, stored as midnight Africa/Kampala.
-- Free coupon expiry continues to be midnight Africa/Kampala after that calendar date.

BEGIN;

ALTER TABLE public.events
    ADD COLUMN IF NOT EXISTS event_start_time time without time zone,
    ADD COLUMN IF NOT EXISTS event_end_time time without time zone;

DO $migration$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_constraint
        WHERE conrelid = 'public.events'::regclass
          AND conname = 'events_schedule_times_order_chk'
    ) THEN
        ALTER TABLE public.events
            ADD CONSTRAINT events_schedule_times_order_chk
            CHECK (
                (event_start_time IS NULL AND event_end_time IS NULL)
                OR (
                    event_start_time IS NOT NULL
                    AND event_end_time IS NOT NULL
                    AND event_start_time < event_end_time
                )
            );
    END IF;
END;
$migration$;

-- Direct publication uses the existing capacity-aware secure creator; the
-- schedule fields are persisted in the same database transaction.
CREATE OR REPLACE FUNCTION public.create_event_with_schedule_secure(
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
    p_event_start_time time without time zone,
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
    IF p_event_start_time IS NULL
       OR p_event_end_time IS NULL
       OR p_event_end_time <= p_event_start_time THEN
        RAISE EXCEPTION 'Enter an event start time and an end time later on the same day.'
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

    UPDATE public.events AS event_row
       SET event_start_time = p_event_start_time,
           event_end_time = p_event_end_time
     WHERE event_row.id = v_event_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The new event could not be configured with its schedule.'
            USING ERRCODE = 'P0002';
    END IF;

    RETURN v_event_id;
END;
$function$;

ALTER FUNCTION public.create_event_with_schedule_secure(
    text, text, timestamptz, text, text, text, text, text, numeric, text,
    integer, time without time zone, time without time zone
) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.create_event_with_schedule_secure(
    text, text, timestamptz, text, text, text, text, text, numeric, text,
    integer, time without time zone, time without time zone
) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_event_with_schedule_secure(
    text, text, timestamptz, text, text, text, text, text, numeric, text,
    integer, time without time zone, time without time zone
) TO authenticated;

-- save_event_draft_secure intentionally rebuilds its JSON from an allowlist.
-- This wrapper adds only the two validated schedule values after that check.
CREATE OR REPLACE FUNCTION public.save_event_draft_with_schedule_secure(
    p_draft_id uuid,
    p_payload jsonb
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_start_time time without time zone;
    v_end_time time without time zone;
    v_draft_id uuid;
BEGIN
    IF p_payload IS NULL
       OR pg_catalog.jsonb_typeof(p_payload) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION 'Event draft data must be a JSON object.'
            USING ERRCODE = '22023';
    END IF;

    v_start_time := NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'event_start_time', '')), '')::time;
    v_end_time := NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'event_end_time', '')), '')::time;

    IF (v_start_time IS NULL) <> (v_end_time IS NULL)
       OR (v_start_time IS NOT NULL AND v_start_time >= v_end_time) THEN
        RAISE EXCEPTION 'The event draft must have both times, with the end time later than the start time.'
            USING ERRCODE = '22023';
    END IF;

    v_draft_id := public.save_event_draft_with_capacity_secure(p_draft_id, p_payload);

    UPDATE private.event_drafts AS draft
       SET payload = draft.payload || pg_catalog.jsonb_build_object(
               'event_start_time', v_start_time,
               'event_end_time', v_end_time
           ),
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

ALTER FUNCTION public.save_event_draft_with_schedule_secure(uuid, jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.save_event_draft_with_schedule_secure(uuid, jsonb)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.save_event_draft_with_schedule_secure(uuid, jsonb)
    TO authenticated;

-- Publish the schedule together with the existing secure draft publication.
CREATE OR REPLACE FUNCTION public.publish_event_draft_with_schedule_secure(p_draft_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_payload jsonb;
    v_start_time time without time zone;
    v_end_time time without time zone;
    v_event_id uuid;
BEGIN
    SELECT draft.payload
      INTO v_payload
      FROM private.event_drafts AS draft
     WHERE draft.id = p_draft_id
       AND draft.created_by = auth.uid()
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The event draft was not found or is not yours.'
            USING ERRCODE = 'P0002';
    END IF;

    v_start_time := NULLIF(pg_catalog.btrim(COALESCE(v_payload->>'event_start_time', '')), '')::time;
    v_end_time := NULLIF(pg_catalog.btrim(COALESCE(v_payload->>'event_end_time', '')), '')::time;

    IF v_start_time IS NULL
       OR v_end_time IS NULL
       OR v_end_time <= v_start_time THEN
        RAISE EXCEPTION 'Add an event start time and an end time later on the same day before publishing.'
            USING ERRCODE = '22023';
    END IF;

    v_event_id := public.publish_event_draft_with_capacity_secure(p_draft_id);

    UPDATE public.events AS event_row
       SET event_start_time = v_start_time,
           event_end_time = v_end_time
     WHERE event_row.id = v_event_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The published event could not be configured with its schedule.'
            USING ERRCODE = 'P0002';
    END IF;

    RETURN v_event_id;
END;
$function$;

ALTER FUNCTION public.publish_event_draft_with_schedule_secure(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.publish_event_draft_with_schedule_secure(uuid)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.publish_event_draft_with_schedule_secure(uuid)
    TO authenticated;

-- Preserve the same public-safe field list as get_visible_events, with only
-- the two non-sensitive event schedule fields added.
CREATE OR REPLACE FUNCTION public.get_visible_events_with_schedule()
RETURNS TABLE (
    id uuid,
    title text,
    description text,
    event_date timestamptz,
    location text,
    bible_link text,
    category text,
    image_url text,
    church_id uuid,
    host_church_id uuid,
    coupon_color text,
    pricing_type text,
    ticket_price numeric,
    currency_code text,
    event_start_time time without time zone,
    event_end_time time without time zone
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        event_row.id,
        event_row.title,
        event_row.description,
        event_row.event_date,
        event_row.location,
        event_row.bible_link,
        event_row.category,
        event_row.image_url,
        event_row.church_id,
        event_row.host_church_id,
        event_row.coupon_color,
        event_row.pricing_type,
        event_row.ticket_price,
        event_row.currency_code,
        event_row.event_start_time,
        event_row.event_end_time
    FROM public.events AS event_row
    WHERE public.can_view_event(event_row.id)
    ORDER BY event_row.event_date ASC;
$function$;


CREATE OR REPLACE FUNCTION public.get_event_ticket_payment_events_with_schedule()
RETURNS TABLE (
    event_id uuid,
    event_title text,
    event_date timestamptz,
    event_start_time time without time zone,
    event_end_time time without time zone,
    pricing_type text,
    ticket_price numeric,
    currency_code text,
    church_id uuid,
    can_manage boolean,
    can_record_payment boolean,
    can_approve_payment boolean,
    can_read_payments boolean
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Authentication is required to view event payment operations.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT
        event_row.id,
        event_row.title,
        event_row.event_date,
        event_row.event_start_time,
        event_row.event_end_time,
        event_row.pricing_type,
        event_row.ticket_price,
        pg_catalog.upper(COALESCE(event_row.currency_code, 'UGX')),
        event_row.church_id,
        public.can_manage_event(event_row.id),
        public.has_church_financial_permission(event_row.church_id, 'events.payments.record'),
        public.has_church_financial_permission(event_row.church_id, 'events.payments.approve'),
        public.has_church_financial_permission(event_row.church_id, 'events.payments.read')
    FROM public.events AS event_row
    WHERE public.can_manage_event(event_row.id)
       OR public.has_church_financial_permission(event_row.church_id, 'events.payments.record')
       OR public.has_church_financial_permission(event_row.church_id, 'events.payments.approve')
       OR public.has_church_financial_permission(event_row.church_id, 'events.payments.read')
    ORDER BY event_row.event_date DESC
    LIMIT 100;
END;
$function$;

ALTER FUNCTION public.get_event_ticket_payment_events_with_schedule() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_event_ticket_payment_events_with_schedule()
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_event_ticket_payment_events_with_schedule()
    TO authenticated;

COMMENT ON FUNCTION public.get_event_ticket_payment_events_with_schedule() IS
    'Returns only events available to event managers and assigned event Finance roles, including event date and Kampala start/end clock times.';

ALTER FUNCTION public.get_visible_events_with_schedule() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_visible_events_with_schedule()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_visible_events_with_schedule()
    TO anon, authenticated;

COMMENT ON COLUMN public.events.event_start_time IS
    'Local start clock time for the event in the currently enabled Africa/Kampala event market.';
COMMENT ON COLUMN public.events.event_end_time IS
    'Local end clock time for the event in the currently enabled Africa/Kampala event market.';
COMMENT ON FUNCTION public.get_visible_events_with_schedule() IS
    'Returns the same public-safe event fields as get_visible_events plus event start/end clock times.';

COMMIT;
