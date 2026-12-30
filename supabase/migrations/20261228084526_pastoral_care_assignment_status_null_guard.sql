-- Reject NULL assignment statuses before the request can fall through to the close branch.
-- Existing assignments and request records are not changed by this function replacement.

BEGIN;

CREATE OR REPLACE FUNCTION public.update_my_pastoral_care_assignment_status(
    p_assignment_id uuid,
    p_new_status text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_request_id uuid;
    v_church_id uuid;
    v_request_status text;
    v_retention_days integer;
    v_rows integer;
BEGIN
    IF v_actor_id IS NULL
       OR p_assignment_id IS NULL
       OR p_new_status IS NULL
       OR p_new_status NOT IN ('contacted', 'closed') THEN
        RAISE EXCEPTION 'Choose a valid assignment and Contacted or Closed status.'
            USING ERRCODE = '22023';
    END IF;

    SELECT a.request_id, a.church_id, r.status, r.retention_days_snapshot
      INTO v_request_id, v_church_id, v_request_status, v_retention_days
      FROM public.pastoral_care_assignments AS a
      JOIN public.pastoral_care_requests AS r
        ON r.id = a.request_id AND r.church_id = a.church_id
     WHERE a.id = p_assignment_id
       AND a.recipient_profile_id = v_actor_id
       AND a.assignment_status IN ('assigned', 'contacted')
     FOR UPDATE OF a, r;

    IF NOT FOUND
       OR NOT public.can_view_assigned_pastoral_care_request(v_request_id) THEN
        RAISE EXCEPTION 'You are not authorized to update this exact assigned pastoral-care request.'
            USING ERRCODE = '42501';
    END IF;

    IF v_request_status NOT IN ('assigned', 'contacted') THEN
        RAISE EXCEPTION 'This pastoral-care request is no longer open.'
            USING ERRCODE = '55000';
    END IF;

    IF p_new_status = 'contacted' THEN
        UPDATE public.pastoral_care_requests
           SET status = 'contacted',
               updated_at = pg_catalog.clock_timestamp()
         WHERE id = v_request_id
           AND status IN ('assigned', 'contacted');

        UPDATE public.pastoral_care_assignments
           SET assignment_status = 'contacted'
         WHERE id = p_assignment_id
           AND recipient_profile_id = v_actor_id
           AND assignment_status IN ('assigned', 'contacted');
    ELSE
        UPDATE public.pastoral_care_requests
           SET status = 'closed',
               updated_at = pg_catalog.clock_timestamp(),
               retention_expires_at = pg_catalog.clock_timestamp()
                   + pg_catalog.make_interval(days => v_retention_days)
         WHERE id = v_request_id
           AND status IN ('assigned', 'contacted');

        UPDATE public.pastoral_care_assignments
           SET assignment_status = 'closed'
         WHERE request_id = v_request_id
           AND assignment_status IN ('assigned', 'contacted');
    END IF;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows < 1 THEN
        RAISE EXCEPTION 'The pastoral-care assignment changed before it could be updated.'
            USING ERRCODE = '55000';
    END IF;
END;
$function$;

ALTER FUNCTION public.update_my_pastoral_care_assignment_status(uuid, text)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.update_my_pastoral_care_assignment_status(uuid, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.update_my_pastoral_care_assignment_status(uuid, text)
    TO authenticated;

COMMIT;
