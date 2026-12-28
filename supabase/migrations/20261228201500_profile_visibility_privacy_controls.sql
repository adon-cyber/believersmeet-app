-- Fellowship Connect profile privacy preferences.
-- The setting is owner-controlled through a column-level grant and the
-- Existing profiles owner-only SELECT/UPDATE RLS policies. The UPDATE grant
-- is column-scoped and reuses profiles_update_own_avatar, whose predicate
-- still requires auth.uid() = profiles.id.
ALTER TABLE public.profiles
    ADD COLUMN profile_visibility text NOT NULL DEFAULT 'everyone';

ALTER TABLE public.profiles
    ADD CONSTRAINT profiles_profile_visibility_check
    CHECK (profile_visibility IN ('everyone', 'connected_only'));

GRANT SELECT (profile_visibility), UPDATE (profile_visibility)
    ON TABLE public.profiles TO authenticated;

COMMENT ON COLUMN public.profiles.profile_visibility IS
    'Fellowship Connect profile audience: everyone in eligible directories or connected members only.';

CREATE OR REPLACE FUNCTION public.get_chat_directory(p_same_church boolean DEFAULT true)
RETURNS TABLE(
    id uuid,
    full_name text,
    church_id uuid,
    is_verified boolean,
    avatar_url text,
    connection_id uuid,
    connection_status text,
    connection_requester_id uuid
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        CASE
            WHEN target.profile_visibility = 'connected_only'
             AND target.church_id IS DISTINCT FROM actor.church_id
             AND conn.status = 'pending'
             AND conn.requester_id = target.id
             AND conn.recipient_id = actor.id
            THEN NULL::uuid
            ELSE target.id
        END AS id,
        CASE
            WHEN target.profile_visibility = 'connected_only'
             AND target.church_id IS DISTINCT FROM actor.church_id
             AND conn.status = 'pending'
             AND conn.requester_id = target.id
             AND conn.recipient_id = actor.id
            THEN 'Private member'::text
            ELSE target.full_name
        END AS full_name,
        CASE
            WHEN target.profile_visibility = 'connected_only'
             AND target.church_id IS DISTINCT FROM actor.church_id
             AND conn.status = 'pending'
             AND conn.requester_id = target.id
             AND conn.recipient_id = actor.id
            THEN NULL::uuid
            ELSE target.church_id
        END AS church_id,
        CASE
            WHEN target.profile_visibility = 'connected_only'
             AND target.church_id IS DISTINCT FROM actor.church_id
             AND conn.status = 'pending'
             AND conn.requester_id = target.id
             AND conn.recipient_id = actor.id
            THEN false
            ELSE target.is_verified
        END AS is_verified,
        CASE
            WHEN target.profile_visibility = 'connected_only'
             AND target.church_id IS DISTINCT FROM actor.church_id
             AND conn.status = 'pending'
             AND conn.requester_id = target.id
             AND conn.recipient_id = actor.id
            THEN NULL::text
            ELSE target.avatar_url
        END AS avatar_url,
        CASE
            WHEN target.church_id = actor.church_id THEN NULL::uuid
            ELSE conn.id
        END AS connection_id,
        CASE
            WHEN target.church_id = actor.church_id THEN 'accepted'::text
            ELSE conn.status
        END AS connection_status,
        CASE
            WHEN target.church_id = actor.church_id
              OR (
                target.profile_visibility = 'connected_only'
                AND target.church_id IS DISTINCT FROM actor.church_id
                AND conn.status = 'pending'
                AND conn.requester_id = target.id
                AND conn.recipient_id = actor.id
              )
            THEN NULL::uuid
            ELSE conn.requester_id
        END AS connection_requester_id
    FROM public.profiles AS actor
    INNER JOIN public.churches AS actor_church
        ON actor_church.id = actor.church_id
    CROSS JOIN public.profiles AS target
    INNER JOIN public.churches AS target_church
        ON target_church.id = target.church_id
    LEFT JOIN LATERAL (
        SELECT c.id, c.status, c.requester_id, c.recipient_id
        FROM public.connections AS c
        WHERE
            (c.requester_id = actor.id AND c.recipient_id = target.id)
            OR
            (c.requester_id = target.id AND c.recipient_id = actor.id)
        ORDER BY
            CASE
                WHEN c.status = 'accepted' THEN 0
                WHEN c.status = 'pending' THEN 1
                ELSE 2
            END,
            c.updated_at DESC NULLS LAST,
            c.created_at DESC NULLS LAST,
            c.id
        LIMIT 1
    ) AS conn ON true
    WHERE actor.id = auth.uid()
      AND actor.status = 'active'
      AND COALESCE(actor.is_blocked, false) = false
      AND actor_church.status = 'approved'
      AND target.id <> actor.id
      AND target.status = 'active'
      AND COALESCE(target.is_blocked, false) = false
      AND target_church.status = 'approved'
      AND (
          (
              COALESCE(p_same_church, true)
              AND target.church_id = actor.church_id
          )
          OR
          (
              NOT COALESCE(p_same_church, true)
              AND target.church_id IS DISTINCT FROM actor.church_id
          )
      )
      AND (
          COALESCE(target.profile_visibility, 'everyone') = 'everyone'
          OR target.church_id = actor.church_id
          OR conn.status = 'accepted'
          OR (
              conn.status = 'pending'
              AND conn.requester_id = target.id
              AND conn.recipient_id = actor.id
          )
      )
      AND NOT EXISTS (
          SELECT 1
          FROM public.blocks AS b
          WHERE
              (b.blocker_id = actor.id AND b.blocked_id = target.id)
              OR
              (b.blocker_id = target.id AND b.blocked_id = actor.id)
      )
    ORDER BY target.full_name NULLS LAST, target.id;
$function$;

ALTER FUNCTION public.get_chat_directory(boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_chat_directory(boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_chat_directory(boolean) TO authenticated;

COMMENT ON FUNCTION public.get_chat_directory(boolean)
IS 'Returns a limited approved church member directory while enforcing each target member profile visibility. Same-church and accepted cross-church members remain visible; unconnected users cannot view connected-only profiles. Incoming requests from private members are returned without profile details.';

CREATE OR REPLACE FUNCTION public.request_connection(p_recipient_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_actor_name text;
    v_actor_church_id uuid;
    v_recipient_church_id uuid;
    v_recipient_visibility text;
    v_now timestamptz;
    v_connection public.connections%ROWTYPE;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.'
            USING ERRCODE = '42501';
    END IF;

    IF p_recipient_id IS NULL OR p_recipient_id = v_actor_id THEN
        RAISE EXCEPTION 'Invalid connection recipient.'
            USING ERRCODE = '22023';
    END IF;

    SELECT p.church_id
      INTO v_actor_church_id
      FROM public.profiles AS p
      JOIN public.churches AS c ON c.id = p.church_id
     WHERE p.id = v_actor_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) = false
       AND c.status = 'approved';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Connection requests are available only to active members of approved churches.'
            USING ERRCODE = '42501';
    END IF;

    SELECT p.church_id, COALESCE(p.profile_visibility, 'everyone')
      INTO v_recipient_church_id, v_recipient_visibility
      FROM public.profiles AS p
      JOIN public.churches AS c ON c.id = p.church_id
     WHERE p.id = p_recipient_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) = false
       AND c.status = 'approved';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'This member is not available for connection requests.'
            USING ERRCODE = '42501';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.blocks AS b
         WHERE (b.blocker_id = v_actor_id AND b.blocked_id = p_recipient_id)
            OR (b.blocker_id = p_recipient_id AND b.blocked_id = v_actor_id)
    ) THEN
        RAISE EXCEPTION 'Connection requests are unavailable between these members.'
            USING ERRCODE = '42501';
    END IF;

    -- Same-church members are already connected under the platform rules.
    IF v_actor_church_id = v_recipient_church_id THEN
        RETURN pg_catalog.jsonb_build_object(
            'connection_id', NULL,
            'status', 'accepted',
            'same_church', true,
            'request_sent', false,
            'resent', false
        );
    END IF;

    -- A private profile cannot receive a new cross-church request from an
    -- unconnected member. An existing accepted or pending relationship is
    -- allowed to finish its existing workflow.
    IF v_recipient_visibility = 'connected_only'
       AND NOT EXISTS (
           SELECT 1
           FROM public.connections AS existing_connection
           WHERE (
               (existing_connection.requester_id = v_actor_id
                AND existing_connection.recipient_id = p_recipient_id)
               OR
               (existing_connection.requester_id = p_recipient_id
                AND existing_connection.recipient_id = v_actor_id)
           )
           AND existing_connection.status IN ('pending', 'accepted')
       )
    THEN
        RAISE EXCEPTION 'This member only accepts connection requests from connected members.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(NULLIF(pg_catalog.btrim(p.full_name), ''), 'A believer')
      INTO v_actor_name
      FROM public.profiles AS p
     WHERE p.id = v_actor_id;

    v_now := pg_catalog.clock_timestamp();

    INSERT INTO public.connections (requester_id, recipient_id, status, created_at, updated_at)
    VALUES (v_actor_id, p_recipient_id, 'pending', v_now, v_now)
    ON CONFLICT DO NOTHING
    RETURNING * INTO v_connection;

    IF FOUND THEN
        INSERT INTO public.notifications (user_id, title, message, is_read, type, actor_id, link)
        VALUES (
            p_recipient_id,
            'New Connection Request',
            v_actor_name || ' sent you a connection request.',
            false,
            'connection_request',
            v_actor_id,
            '/profile.html'
        );

        RETURN pg_catalog.jsonb_build_object(
            'connection_id', v_connection.id,
            'status', v_connection.status,
            'request_sent', true,
            'resent', false
        );
    END IF;

    SELECT c.*
      INTO v_connection
      FROM public.connections AS c
     WHERE (c.requester_id = v_actor_id AND c.recipient_id = p_recipient_id)
        OR (c.requester_id = p_recipient_id AND c.recipient_id = v_actor_id)
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Connection request could not be resolved. Please try again.';
    END IF;

    IF v_connection.status = 'accepted' THEN
        RETURN pg_catalog.jsonb_build_object(
            'connection_id', v_connection.id,
            'status', 'accepted',
            'request_sent', false,
            'resent', false
        );
    END IF;

    IF v_connection.status = 'pending' THEN
        RETURN pg_catalog.jsonb_build_object(
            'connection_id', v_connection.id,
            'status', 'pending',
            'request_sent', false,
            'resent', false
        );
    END IF;

    IF v_connection.status = 'rejected' THEN
        IF v_connection.requester_id <> v_actor_id THEN
            RETURN pg_catalog.jsonb_build_object(
                'connection_id', v_connection.id,
                'status', 'rejected',
                'request_sent', false,
                'resent', false
            );
        END IF;

        UPDATE public.connections AS c
           SET status = 'pending', updated_at = v_now
         WHERE c.id = v_connection.id
        RETURNING * INTO v_connection;

        INSERT INTO public.notifications (user_id, title, message, is_read, type, actor_id, link)
        VALUES (
            p_recipient_id,
            'New Connection Request',
            v_actor_name || ' resent you a connection request.',
            false,
            'connection_request',
            v_actor_id,
            '/profile.html'
        );

        RETURN pg_catalog.jsonb_build_object(
            'connection_id', v_connection.id,
            'status', v_connection.status,
            'request_sent', true,
            'resent', true
        );
    END IF;

    RAISE EXCEPTION 'Unexpected connection status.';
END;
$function$;

ALTER FUNCTION public.request_connection(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.request_connection(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.request_connection(uuid) TO authenticated;
