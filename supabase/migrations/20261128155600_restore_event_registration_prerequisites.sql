-- Restore the active-account predicate and existing free-event registration
-- RPC before the next migration adds individual-invitation registration support.
-- These definitions are based on the read-only Staging function definitions.

CREATE OR REPLACE FUNCTION public.is_current_user_active()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.profiles AS p
        WHERE p.id = (SELECT auth.uid())
          AND p.status = 'active'
          AND COALESCE(p.is_blocked, false) = false
    );
$function$;

ALTER FUNCTION public.is_current_user_active() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.is_current_user_active()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_current_user_active()
    TO authenticated;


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
        RAISE EXCEPTION 'An active, unblocked account is required to register.'
            USING ERRCODE = '42501';
    END IF;

    IF p_event_id IS NULL THEN
        RAISE EXCEPTION 'An event is required.'
            USING ERRCODE = '22023';
    END IF;

    SELECT e.pricing_type
      INTO v_pricing_type
      FROM public.events AS e
     WHERE e.id = p_event_id
       AND public.can_view_event(e.id)
     FOR SHARE OF e;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'You are not authorised to register for this event.'
            USING ERRCODE = '42501';
    END IF;

    IF v_pricing_type = 'legacy_unpriced' THEN
        RAISE EXCEPTION 'This event has not been assigned a price yet. Contact the event organiser.'
            USING ERRCODE = '55000';
    ELSIF v_pricing_type = 'paid' THEN
        RAISE EXCEPTION 'This is a paid event. Registration is unavailable until verified ticket checkout is enabled.'
            USING ERRCODE = '55000';
    ELSIF v_pricing_type IS DISTINCT FROM 'free' THEN
        RAISE EXCEPTION 'This event has an invalid pricing configuration. Contact the event organiser.'
            USING ERRCODE = '55000';
    END IF;

    SELECT p.full_name, COALESCE(p.email, auth.jwt() ->> 'email')
      INTO v_name, v_email
      FROM public.profiles AS p
     WHERE p.id = auth.uid();

    INSERT INTO public.event_registrations (
        event_id,
        profile_id,
        user_id,
        attendee_name,
        attendee_email,
        amount_paid,
        is_free
    ) VALUES (
        p_event_id,
        auth.uid(),
        auth.uid(),
        v_name,
        v_email,
        0,
        true
    )
    RETURNING id INTO v_registration_id;

    RETURN v_registration_id;
END;
$function$;

ALTER FUNCTION public.register_for_event(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.register_for_event(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.register_for_event(uuid)
    TO authenticated;
