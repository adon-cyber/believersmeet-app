-- BelieversMeet Staging candidate migration
-- Secure event creation through a narrowly scoped SECURITY DEFINER RPC.
-- Review before applying. This file is not executed by the installer.

BEGIN;

CREATE OR REPLACE FUNCTION public.create_event_secure(
    p_title text,
    p_category text,
    p_event_date timestamp with time zone,
    p_location text,
    p_description text,
    p_coupon_color text DEFAULT '#2563eb',
    p_image_url text DEFAULT NULL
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
    v_coupon_color text := COALESCE(
        NULLIF(pg_catalog.btrim(p_coupon_color), ''),
        '#2563eb'
    );
    v_image_url text := NULLIF(pg_catalog.btrim(p_image_url), '');
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required to create an event.'
            USING ERRCODE = '42501';
    END IF;

    IF v_title IS NULL THEN
        RAISE EXCEPTION 'Event title is required.'
            USING ERRCODE = '22023';
    END IF;

    IF p_event_date IS NULL THEN
        RAISE EXCEPTION 'Event date and time are required.'
            USING ERRCODE = '22023';
    END IF;

    IF v_location IS NULL THEN
        RAISE EXCEPTION 'Event location is required.'
            USING ERRCODE = '22023';
    END IF;

    IF v_description IS NULL THEN
        RAISE EXCEPTION 'Event description is required.'
            USING ERRCODE = '22023';
    END IF;

    IF v_category IS NULL OR v_category NOT IN (
        'Fellowship',
        'Bible Study',
        'Singles Meetup',
        'Conference',
        'Outreach'
    ) THEN
        RAISE EXCEPTION 'Select a valid event category.'
            USING ERRCODE = '22023';
    END IF;

    IF v_coupon_color !~ '^#[0-9A-Fa-f]{6}$' THEN
        RAISE EXCEPTION 'Coupon color must be a six-digit hexadecimal color.'
            USING ERRCODE = '22023';
    END IF;

    IF v_image_url IS NOT NULL
       AND v_image_url !~ '^https?://' THEN
        RAISE EXCEPTION 'Event image URL must use HTTP or HTTPS.'
            USING ERRCODE = '22023';
    END IF;

    -- The church and profile identity come from the authenticated session,
    -- never from client-supplied ownership fields.
    SELECT p.id, p.church_id
      INTO v_profile_id, v_church_id
      FROM public.profiles AS p
     WHERE p.id = v_actor_id;

    -- Preserve the existing Staging authorization rules, including the
    -- church_admin content-management check and platform-admin allowlist.
    IF NOT public.can_create_event(
        v_church_id,
        NULL,
        v_actor_id,
        v_profile_id
    ) THEN
        RAISE EXCEPTION 'You are not authorised to create an event for this church.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO public.events (
        title,
        description,
        event_date,
        location,
        church_id,
        created_by,
        category,
        image_url,
        host_church_id,
        invited_church_ids,
        coupon_color,
        user_id
    )
    VALUES (
        v_title,
        v_description,
        p_event_date,
        v_location,
        v_church_id,
        v_actor_id,
        v_category,
        v_image_url,
        NULL,
        ARRAY[]::uuid[],
        v_coupon_color,
        v_profile_id
    )
    RETURNING id INTO v_event_id;

    RETURN v_event_id;
END;
$function$;

ALTER FUNCTION public.create_event_secure(
    text, text, timestamp with time zone, text, text, text, text
) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.create_event_secure(
    text, text, timestamp with time zone, text, text, text, text
) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.create_event_secure(
    text, text, timestamp with time zone, text, text, text, text
) TO authenticated;

COMMENT ON FUNCTION public.create_event_secure(
    text, text, timestamp with time zone, text, text, text, text
) IS 'Creates a church event for the authenticated actor after enforcing public.can_create_event; ownership fields are derived server-side.';

COMMIT;
