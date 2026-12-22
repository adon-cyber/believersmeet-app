-- Restore direct-message authorization before the secure event-finance contact
-- migration creates message policies that call this helper. The later
-- same_church_auto_connection_and_cross_church_message_gate migration keeps its
-- replace-safe canonical definition and comment.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
BEGIN
    IF to_regclass('public.profiles') IS NULL
       OR to_regclass('public.churches') IS NULL
       OR to_regclass('public.connections') IS NULL
       OR to_regclass('public.blocks') IS NULL THEN
        RAISE EXCEPTION 'Direct-message authorization requires profiles, churches, connections and blocks.';
    END IF;

    IF to_regprocedure('public.can_access_direct_message(uuid,uuid)') IS NOT NULL THEN
        RAISE EXCEPTION 'Direct-message authorization helper already exists; reconcile schema history before replaying this recovery.';
    END IF;
END;
$preflight$;

CREATE FUNCTION public.can_access_direct_message(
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
REVOKE ALL ON FUNCTION public.can_access_direct_message(uuid, uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_access_direct_message(uuid, uuid)
    TO authenticated;

COMMENT ON FUNCTION public.can_access_direct_message(uuid, uuid)
IS 'Authorizes direct messaging between active, unblocked users of approved churches when they share a church or have an accepted cross-church connection.';

COMMIT;
