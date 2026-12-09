-- BelieversMeet: authorize private Realtime Presence and Broadcast for a live group call.
-- The channel topic is group-call:<group_video_call_sessions.id>.
-- Only users who still pass can_access_group_video_call for the active session may
-- publish/receive presence or ephemeral reactions.
-- Existing public.messages RLS remains authoritative for persistent chat messages.

BEGIN;

DO $policies$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_policies
        WHERE schemaname = 'realtime'
          AND tablename = 'messages'
          AND policyname = 'group_video_call_realtime_receive'
    ) THEN
        CREATE POLICY group_video_call_realtime_receive
            ON realtime.messages
            FOR SELECT
            TO authenticated
            USING (
                realtime.messages.extension IN ('broadcast', 'presence')
                AND EXISTS (
                    SELECT 1
                    FROM public.group_video_call_sessions AS s
                    WHERE ('group-call:' || s.id::text) = (SELECT realtime.topic())
                      AND s.status = 'active'
                      AND s.expires_at > pg_catalog.clock_timestamp()
                      AND public.can_access_group_video_call(s.group_id)
                )
            );
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_policies
        WHERE schemaname = 'realtime'
          AND tablename = 'messages'
          AND policyname = 'group_video_call_realtime_send'
    ) THEN
        CREATE POLICY group_video_call_realtime_send
            ON realtime.messages
            FOR INSERT
            TO authenticated
            WITH CHECK (
                realtime.messages.extension IN ('broadcast', 'presence')
                AND EXISTS (
                    SELECT 1
                    FROM public.group_video_call_sessions AS s
                    WHERE ('group-call:' || s.id::text) = (SELECT realtime.topic())
                      AND s.status = 'active'
                      AND s.expires_at > pg_catalog.clock_timestamp()
                      AND public.can_access_group_video_call(s.group_id)
                )
            );
    END IF;
END;
$policies$;

COMMIT;
