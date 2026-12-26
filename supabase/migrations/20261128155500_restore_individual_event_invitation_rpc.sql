-- Restore the established individual event invitation RPC before the
-- migration that hardens invitation visibility and access.
CREATE OR REPLACE FUNCTION public.invite_member_to_event(
    p_event_id uuid,
    p_member_id uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_member_church_id uuid;
    v_invitation_id uuid;
BEGIN
    IF p_event_id IS NULL OR p_member_id IS NULL THEN
        RAISE EXCEPTION 'An event and member are required.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.events e
        WHERE e.id = p_event_id
    ) THEN
        RAISE EXCEPTION 'The selected event does not exist.'
            USING ERRCODE = 'P0002';
    END IF;

    -- Preserve the existing event ownership/role authorization boundary.
    IF NOT public.can_manage_event(p_event_id) THEN
        RAISE EXCEPTION 'You are not authorised to invite members.'
            USING ERRCODE = '42501';
    END IF;

    -- Keep the existing active, unblocked, church-linked target requirements.
    -- Deliberately do not require profile approval or same-church membership.
    SELECT p.church_id
      INTO v_member_church_id
      FROM public.profiles p
     WHERE p.id = p_member_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) = false;

    IF NOT FOUND OR v_member_church_id IS NULL THEN
        RAISE EXCEPTION 'The selected member is not eligible for invitation.'
            USING ERRCODE = '22023';
    END IF;

    -- Preserve event/member uniqueness and re-invite reset behavior.
    INSERT INTO public.event_invitations (event_id, member_id)
    VALUES (p_event_id, p_member_id)
    ON CONFLICT (event_id, member_id)
    DO UPDATE SET status = 'invited'
    RETURNING id INTO v_invitation_id;

    RETURN v_invitation_id;
END;
$function$;

ALTER FUNCTION public.invite_member_to_event(uuid, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.invite_member_to_event(uuid, uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.invite_member_to_event(uuid, uuid)
    TO authenticated;
