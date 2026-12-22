-- Restore the chat-directory function before the event Finance-contact RPC
-- starts using it. The same function is intentionally redefined by the later
-- same_church_auto_connection_and_cross_church_message_gate migration.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
BEGIN
    IF to_regclass('public.profiles') IS NULL
       OR to_regclass('public.churches') IS NULL
       OR to_regclass('public.connections') IS NULL
       OR to_regclass('public.blocks') IS NULL THEN
        RAISE EXCEPTION 'Chat-directory prerequisite requires profiles, churches, connections and blocks.';
    END IF;

    IF to_regprocedure('public.get_chat_directory(boolean)') IS NOT NULL THEN
        RAISE EXCEPTION 'Chat-directory function already exists; reconcile schema history before replaying this recovery.';
    END IF;
END;
$preflight$;

CREATE FUNCTION public.get_chat_directory(p_same_church boolean DEFAULT true)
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
REVOKE ALL ON FUNCTION public.get_chat_directory(boolean)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_chat_directory(boolean)
    TO authenticated;

COMMIT;
