-- BelieversMeet: permit authorized Church Admins to start, join, and end
-- group video calls in their own church, without group_members membership.
-- Requires 20261127140000_group_video_call_sessions.sql to be applied first.

BEGIN;

-- Single authorization function shared by the browser UI and the database RPC.
-- Approved group members retain their existing access. Church Admin access is
-- limited to active, unblocked admins whose profile church matches the group
-- and who pass can_manage_church_content (approved church + entitlement).
CREATE OR REPLACE FUNCTION public.can_access_group_video_call(
    p_group_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        p_group_id IS NOT NULL
        AND auth.uid() IS NOT NULL
        AND EXISTS (
            SELECT 1
            FROM public.groups AS g
            JOIN public.profiles AS p
              ON p.id = auth.uid()
            WHERE g.id = p_group_id
              AND p.church_id = g.church_id
              AND p.status = 'active'
              AND COALESCE(p.is_blocked, false) = false
              AND (
                  public.is_approved_group_member(p_group_id)
                  OR (
                      p.role = 'church_admin'
                      AND public.can_manage_church_content(g.church_id)
                  )
              )
        );
$function$;

REVOKE ALL ON FUNCTION public.can_access_group_video_call(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_access_group_video_call(uuid)
    TO authenticated;
ALTER FUNCTION public.can_access_group_video_call(uuid) OWNER TO postgres;

-- Used by the call page to reveal the End Call button to the host or an
-- authorized Church Admin. The end RPC remains the authoritative guard.
CREATE OR REPLACE FUNCTION public.can_end_group_video_call(
    p_session_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        p_session_id IS NOT NULL
        AND auth.uid() IS NOT NULL
        AND EXISTS (
            SELECT 1
            FROM public.group_video_call_sessions AS s
            WHERE s.id = p_session_id
              AND s.status = 'active'
              AND (
                  s.created_by = auth.uid()
                  OR public.can_manage_church_content(s.church_id)
              )
        );
$function$;

REVOKE ALL ON FUNCTION public.can_end_group_video_call(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_end_group_video_call(uuid)
    TO authenticated;
ALTER FUNCTION public.can_end_group_video_call(uuid) OWNER TO postgres;

-- Replace the original member-only creation guard. All other safeguards from
-- the base migration are preserved: active/unblocked account, same church,
-- approved church, subscription entitlement, advisory lock, one active call,
-- and a two-hour database lease.
CREATE OR REPLACE FUNCTION public.create_group_video_call(
    p_group_id uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_church_id uuid;
    v_profile_church_id uuid;
    v_profile_status text;
    v_is_blocked boolean;
    v_church_status text;
    v_session_id uuid;
BEGIN
    IF v_actor IS NULL OR p_group_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a group are required.' USING ERRCODE = '42501';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended('believersmeet-group-call:' || p_group_id::text, 0)
    );

    SELECT p.church_id, p.status, COALESCE(p.is_blocked, false)
      INTO v_profile_church_id, v_profile_status, v_is_blocked
      FROM public.profiles AS p
     WHERE p.id = v_actor;

    IF NOT FOUND
       OR v_profile_status IS DISTINCT FROM 'active'
       OR v_is_blocked THEN
        RAISE EXCEPTION 'Your account is not eligible to start a group call.'
            USING ERRCODE = '42501';
    END IF;

    SELECT g.church_id, c.status
      INTO v_church_id, v_church_status
      FROM public.groups AS g
      JOIN public.churches AS c
        ON c.id = g.church_id
     WHERE g.id = p_group_id
     FOR UPDATE OF g;

    IF NOT FOUND OR v_church_status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'The group or its church is not available.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_profile_church_id IS DISTINCT FROM v_church_id
       OR NOT public.can_access_group_video_call(p_group_id) THEN
        RAISE EXCEPTION 'Only approved group members or an authorized Church Admin of this church can start a group call.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE public.group_video_call_sessions
       SET status = 'expired'
     WHERE group_id = p_group_id
       AND status = 'active'
       AND expires_at <= pg_catalog.clock_timestamp();

    IF EXISTS (
        SELECT 1
          FROM public.group_video_call_sessions AS s
         WHERE s.group_id = p_group_id
           AND s.status = 'active'
           AND s.expires_at > pg_catalog.clock_timestamp()
    ) THEN
        RAISE EXCEPTION 'A group video call is already active. Join the existing call instead.'
            USING ERRCODE = '23505';
    END IF;

    INSERT INTO public.group_video_call_sessions (
        church_id,
        group_id,
        created_by,
        status,
        expires_at
    ) VALUES (
        v_church_id,
        p_group_id,
        v_actor,
        'active',
        pg_catalog.clock_timestamp() + interval '2 hours'
    )
    RETURNING id INTO v_session_id;

    RETURN v_session_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.create_group_video_call(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_group_video_call(uuid)
    TO authenticated;
ALTER FUNCTION public.create_group_video_call(uuid) OWNER TO postgres;

COMMIT;
