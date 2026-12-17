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
        target.id,
        target.full_name,
        target.church_id,
        target.is_verified,
        target.avatar_url,
        CASE
            WHEN target.church_id = actor.church_id THEN NULL::uuid
            ELSE conn.id
        END AS connection_id,
        CASE
            WHEN target.church_id = actor.church_id THEN 'accepted'::text
            ELSE conn.status
        END AS connection_status,
        CASE
            WHEN target.church_id = actor.church_id THEN NULL::uuid
            ELSE conn.requester_id
        END AS connection_requester_id
    FROM public.profiles AS actor
    INNER JOIN public.churches AS actor_church
        ON actor_church.id = actor.church_id
    CROSS JOIN public.profiles AS target
    INNER JOIN public.churches AS target_church
        ON target_church.id = target.church_id
    LEFT JOIN LATERAL (
        SELECT c.id, c.status, c.requester_id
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

    SELECT p.church_id
      INTO v_recipient_church_id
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

    -- Same-church membership is automatically connected; no request row or notification.
    IF v_actor_church_id = v_recipient_church_id THEN
        RETURN pg_catalog.jsonb_build_object(
            'connection_id', NULL,
            'status', 'accepted',
            'same_church', true,
            'request_sent', false,
            'resent', false
        );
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

CREATE OR REPLACE FUNCTION public.can_access_direct_message(
    p_sender_id uuid,
    p_receiver_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        auth.uid() IS NOT NULL
        AND p_sender_id IS NOT NULL
        AND p_receiver_id IS NOT NULL
        AND p_sender_id <> p_receiver_id
        AND auth.uid() IN (p_sender_id, p_receiver_id)
        AND EXISTS (
            SELECT 1
            FROM public.profiles AS sender
            INNER JOIN public.churches AS sender_church
                ON sender_church.id = sender.church_id
            INNER JOIN public.profiles AS receiver
                ON receiver.id = p_receiver_id
            INNER JOIN public.churches AS receiver_church
                ON receiver_church.id = receiver.church_id
            WHERE sender.id = p_sender_id
              AND sender.status = 'active'
              AND COALESCE(sender.is_blocked, false) = false
              AND sender_church.status = 'approved'
              AND receiver.status = 'active'
              AND COALESCE(receiver.is_blocked, false) = false
              AND receiver_church.status = 'approved'
              AND (
                  sender.church_id = receiver.church_id
                  OR EXISTS (
                      SELECT 1
                      FROM public.connections AS accepted_connection
                      WHERE accepted_connection.status = 'accepted'
                        AND (
                            (accepted_connection.requester_id = p_sender_id
                             AND accepted_connection.recipient_id = p_receiver_id)
                            OR
                            (accepted_connection.requester_id = p_receiver_id
                             AND accepted_connection.recipient_id = p_sender_id)
                        )
                  )
              )
        )
        AND NOT EXISTS (
            SELECT 1
            FROM public.blocks AS b
            WHERE
                (b.blocker_id = p_sender_id AND b.blocked_id = p_receiver_id)
                OR
                (b.blocker_id = p_receiver_id AND b.blocked_id = p_sender_id)
        );
$function$;

ALTER FUNCTION public.can_access_direct_message(uuid, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.can_access_direct_message(uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.can_access_direct_message(uuid, uuid) TO authenticated;

COMMENT ON FUNCTION public.get_chat_directory(boolean)
IS 'Returns a limited directory projection. Members of the same approved church are automatically marked connected; cross-church connections use explicit accepted requests.';
COMMENT ON FUNCTION public.request_connection(uuid)
IS 'Creates cross-church connection requests only. Members in the same approved church are automatically connected and no request row or notification is created.';
COMMENT ON FUNCTION public.can_access_direct_message(uuid, uuid)
IS 'Authorizes direct messaging between active, unblocked users of approved churches when they share a church or have an accepted cross-church connection.';
