-- Branch-scoped EAT event end times for the unified QR Events workspace.
-- Additive compatibility migration: existing branch RPCs remain available.
BEGIN;

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Branch event EAT schedule migration must be installed by postgres.';
    END IF;
    IF to_regclass('public.events') IS NULL
       OR to_regclass('private.event_drafts') IS NULL THEN
        RAISE EXCEPTION 'Branch event EAT schedule prerequisites are missing.';
    END IF;
    IF to_regprocedure('public.create_event_with_capacity_for_branch_secure(uuid,text,text,timestamp with time zone,text,text,text,text,text,numeric,text,integer)') IS NULL
       OR to_regprocedure('public.save_event_draft_for_branch_secure(uuid,uuid,jsonb)') IS NULL
       OR to_regprocedure('public.publish_event_draft_for_branch_secure(uuid,uuid)') IS NULL
       OR to_regprocedure('private.parse_event_capacity(text)') IS NULL THEN
        RAISE EXCEPTION 'M2 branch event/draft RPC prerequisites are missing; inspect the migration order.';
    END IF;
    IF NOT EXISTS (
        SELECT 1
          FROM information_schema.columns
         WHERE table_schema='public'
           AND table_name='events'
           AND column_name='event_date'
    ) THEN
        RAISE EXCEPTION 'The event start timestamp column is missing.';
    END IF;
END;
$preflight$;

ALTER TABLE public.events
    ADD COLUMN IF NOT EXISTS event_end_time time without time zone;

DO $schedule_constraint$
BEGIN
    IF NOT EXISTS (
        SELECT 1
          FROM pg_catalog.pg_constraint
         WHERE conrelid='public.events'::regclass
           AND conname='events_end_time_after_start_eat_chk'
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
    'Local event end time on the same Kampala calendar date as event_date; globally displayed as East Africa Time (UTC+03:00). NULL is retained for legacy events.';

-- New explicit overload: the selected church/branch id remains the first
-- authorization input. The original 12-argument RPC remains available.
CREATE FUNCTION public.create_event_with_capacity_for_branch_secure(
    p_church_id uuid,
    p_title text,
    p_category text,
    p_event_date timestamp with time zone,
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
    v_start_time time without time zone;
BEGIN
    IF p_event_date IS NULL OR p_event_end_time IS NULL THEN
        RAISE EXCEPTION 'Event start date/time and end time in EAT are required.'
            USING ERRCODE='22023';
    END IF;

    v_start_time := (p_event_date AT TIME ZONE 'Africa/Kampala')::time;
    IF p_event_end_time <= v_start_time THEN
        RAISE EXCEPTION 'Event end time must be later than its start time on the same Kampala calendar date.'
            USING ERRCODE='22023';
    END IF;

    v_event_id := public.create_event_with_capacity_for_branch_secure(
        p_church_id,p_title,p_category,p_event_date,p_location,p_description,
        p_coupon_color,p_image_url,p_pricing_type,p_ticket_price,p_currency_code,p_capacity
    );

    UPDATE public.events
       SET event_end_time=p_event_end_time
     WHERE id=v_event_id
       AND church_id IS NOT DISTINCT FROM p_church_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The selected-branch event schedule could not be saved; the transaction has been rolled back.'
            USING ERRCODE='P0002';
    END IF;
    RETURN v_event_id;
END;
$function$;

ALTER FUNCTION public.create_event_with_capacity_for_branch_secure(
    uuid,text,text,timestamp with time zone,text,text,text,text,text,numeric,text,integer,time without time zone
) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.create_event_with_capacity_for_branch_secure(
    uuid,text,text,timestamp with time zone,text,text,text,text,text,numeric,text,integer,time without time zone
) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.create_event_with_capacity_for_branch_secure(
    uuid,text,text,timestamp with time zone,text,text,text,text,text,numeric,text,integer,time without time zone
) TO authenticated;

COMMENT ON FUNCTION public.create_event_with_capacity_for_branch_secure(
    uuid,text,text,timestamp with time zone,text,text,text,text,text,numeric,text,integer,time without time zone
) IS 'Creates an event on an explicitly selected authorized branch and stores a validated Kampala/EAT end time.';

-- Drafts may be saved while incomplete, but a supplied end time is parsed and
-- checked. Publishing below requires a complete, valid start/end schedule.
CREATE OR REPLACE FUNCTION public.save_event_draft_with_capacity_for_branch_secure(
    p_church_id uuid,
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
    v_start_time timestamp with time zone;
BEGIN
    IF p_payload IS NULL OR pg_catalog.jsonb_typeof(p_payload) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION 'Event draft data must be a JSON object.'
            USING ERRCODE='22023';
    END IF;

    v_capacity := private.parse_event_capacity(p_payload->>'capacity');
    v_end_time_text := NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'event_end_time','')),'');

    IF v_end_time_text IS NOT NULL THEN
        BEGIN
            v_end_time := v_end_time_text::time without time zone;
        EXCEPTION
            WHEN invalid_datetime_format OR datetime_field_overflow THEN
                RAISE EXCEPTION 'Enter a valid event end time in EAT.'
                    USING ERRCODE='22023';
        END;

        BEGIN
            v_start_time := NULLIF(pg_catalog.btrim(COALESCE(p_payload->>'event_date','')),'')::timestamp with time zone;
        EXCEPTION
            WHEN invalid_datetime_format OR datetime_field_overflow THEN
                RAISE EXCEPTION 'Enter a valid event start date and time in EAT.'
                    USING ERRCODE='22023';
        END;

        IF v_start_time IS NOT NULL
           AND v_end_time <= (v_start_time AT TIME ZONE 'Africa/Kampala')::time THEN
            RAISE EXCEPTION 'Event end time must be later than its start time on the same Kampala calendar date.'
                USING ERRCODE='22023';
        END IF;
    END IF;

    v_draft_id := public.save_event_draft_for_branch_secure(p_church_id,p_draft_id,p_payload);

    UPDATE private.event_drafts AS draft
       SET payload = draft.payload
            || pg_catalog.jsonb_build_object('capacity',v_capacity)
            || pg_catalog.jsonb_build_object('event_end_time',v_end_time),
           updated_at = pg_catalog.clock_timestamp()
     WHERE draft.id=v_draft_id
       AND draft.church_id IS NOT DISTINCT FROM p_church_id
       AND draft.created_by=auth.uid();

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The selected-branch event draft could not be updated with its validated schedule.'
            USING ERRCODE='42501';
    END IF;
    RETURN v_draft_id;
END;
$function$;

ALTER FUNCTION public.save_event_draft_with_capacity_for_branch_secure(uuid,uuid,jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.save_event_draft_with_capacity_for_branch_secure(uuid,uuid,jsonb)
    FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.save_event_draft_with_capacity_for_branch_secure(uuid,uuid,jsonb)
    TO authenticated;

CREATE OR REPLACE FUNCTION public.publish_event_draft_with_capacity_for_branch_secure(
    p_church_id uuid,
    p_draft_id uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_draft_church_id uuid;
    v_payload jsonb;
    v_capacity integer;
    v_end_time time without time zone;
    v_start_time timestamp with time zone;
    v_event_id uuid;
BEGIN
    SELECT draft.church_id,draft.payload
      INTO v_draft_church_id,v_payload
      FROM private.event_drafts AS draft
     WHERE draft.id=p_draft_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The event draft was not found.'
            USING ERRCODE='P0002';
    END IF;
    IF v_draft_church_id IS DISTINCT FROM p_church_id THEN
        RAISE EXCEPTION 'The selected branch does not match this event draft.'
            USING ERRCODE='42501';
    END IF;

    v_capacity := private.parse_event_capacity(v_payload->>'capacity');
    BEGIN
        v_end_time := NULLIF(pg_catalog.btrim(COALESCE(v_payload->>'event_end_time','')),'')::time without time zone;
        v_start_time := NULLIF(pg_catalog.btrim(COALESCE(v_payload->>'event_date','')),'')::timestamp with time zone;
    EXCEPTION
        WHEN invalid_datetime_format OR datetime_field_overflow THEN
            RAISE EXCEPTION 'Enter a valid EAT event start and end time before publishing.'
                USING ERRCODE='22023';
    END;

    IF v_end_time IS NULL OR v_start_time IS NULL THEN
        RAISE EXCEPTION 'Add an event start date/time and an end time in EAT before publishing.'
            USING ERRCODE='22023';
    END IF;
    IF v_end_time <= (v_start_time AT TIME ZONE 'Africa/Kampala')::time THEN
        RAISE EXCEPTION 'Event end time must be later than its start time on the same Kampala calendar date.'
            USING ERRCODE='22023';
    END IF;

    v_event_id := public.publish_event_draft_for_branch_secure(p_church_id,p_draft_id);

    UPDATE public.events
       SET capacity=v_capacity,
           event_end_time=v_end_time
     WHERE id=v_event_id
       AND church_id IS NOT DISTINCT FROM p_church_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The published event schedule could not be saved; the transaction has been rolled back.'
            USING ERRCODE='P0002';
    END IF;
    RETURN v_event_id;
END;
$function$;

ALTER FUNCTION public.publish_event_draft_with_capacity_for_branch_secure(uuid,uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.publish_event_draft_with_capacity_for_branch_secure(uuid,uuid)
    FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.publish_event_draft_with_capacity_for_branch_secure(uuid,uuid)
    TO authenticated;

DO $postflight$
BEGIN
    IF to_regprocedure('public.create_event_with_capacity_for_branch_secure(uuid,text,text,timestamp with time zone,text,text,text,text,text,numeric,text,integer,time without time zone)') IS NULL
       OR to_regprocedure('public.save_event_draft_with_capacity_for_branch_secure(uuid,uuid,jsonb)') IS NULL
       OR to_regprocedure('public.publish_event_draft_with_capacity_for_branch_secure(uuid,uuid)') IS NULL THEN
        RAISE EXCEPTION 'Branch event EAT schedule functions were not installed.';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='public'
           AND table_name='events'
           AND column_name='event_end_time'
    ) THEN
        RAISE EXCEPTION 'The event end-time column is missing after migration.';
    END IF;
END;
$postflight$;

COMMIT;
