CREATE OR REPLACE FUNCTION private.can_access_chat_voice_direct_message(
    p_sender_id uuid,
    p_receiver_id uuid,
    p_department text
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
        AND p_department IN ('general', 'finance')
        AND auth.uid() IN (p_sender_id, p_receiver_id)
        AND public.can_access_direct_message(p_sender_id, p_receiver_id)
        AND (
            EXISTS (
                SELECT 1
                  FROM public.profiles AS sender
                  JOIN public.profiles AS receiver
                    ON receiver.id = p_receiver_id
                 WHERE sender.id = p_sender_id
                   AND sender.church_id = receiver.church_id
                   AND sender.church_id IS NOT NULL
            )
            OR EXISTS (
                SELECT 1
                  FROM public.connections AS connection
                 WHERE connection.status = 'accepted'
                   AND (
                        (connection.requester_id = p_sender_id
                         AND connection.recipient_id = p_receiver_id)
                        OR
                        (connection.requester_id = p_receiver_id
                         AND connection.recipient_id = p_sender_id)
                   )
            )
        )
        AND (
            p_department = 'general'
            OR (
                p_department = 'finance'
                AND (
                    public.can_access_finance_message(
                        p_sender_id,
                        p_receiver_id,
                        p_receiver_id
                    )
                    OR public.can_access_event_finance_message(
                        p_sender_id,
                        p_receiver_id,
                        p_receiver_id
                    )
                )
            )
        );
$function$;

ALTER FUNCTION private.can_access_chat_voice_direct_message(uuid, uuid, text)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION private.can_access_chat_voice_direct_message(uuid, uuid, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.can_access_chat_voice_direct_message(uuid, uuid, text)
    TO authenticated;

DROP POLICY IF EXISTS chat_voice_messages_upload_authorized
    ON storage.objects;
DROP POLICY IF EXISTS chat_voice_messages_read_authorized
    ON storage.objects;

CREATE POLICY chat_voice_messages_upload_authorized
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
    bucket_id = 'chat-voice-messages'
    AND CASE
        WHEN (storage.foldername(name))[1] = 'direct'
             AND (storage.foldername(name))[2] = (SELECT auth.uid())::text
             AND (storage.foldername(name))[3] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
             AND (storage.foldername(name))[4] IN ('general', 'finance')
        THEN private.can_access_chat_voice_direct_message(
            (storage.foldername(name))[2]::uuid,
            (storage.foldername(name))[3]::uuid,
            (storage.foldername(name))[4]
        )
        WHEN (storage.foldername(name))[1] = 'groups'
             AND (storage.foldername(name))[2] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
             AND (storage.foldername(name))[3] = (SELECT auth.uid())::text
        THEN
            public.is_approved_group_member(
                (storage.foldername(name))[2]::uuid
            )
            OR EXISTS (
                SELECT 1
                  FROM public.groups AS g
                 WHERE g.id = (storage.foldername(name))[2]::uuid
                   AND public.can_manage_church_content(g.church_id)
            )
        ELSE false
    END
);

CREATE POLICY chat_voice_messages_read_authorized
ON storage.objects
FOR SELECT
TO authenticated
USING (
    bucket_id = 'chat-voice-messages'
    AND CASE
        WHEN (storage.foldername(name))[1] = 'direct'
             AND (storage.foldername(name))[2] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
             AND (storage.foldername(name))[3] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
             AND (storage.foldername(name))[4] IN ('general', 'finance')
        THEN private.can_access_chat_voice_direct_message(
            (storage.foldername(name))[2]::uuid,
            (storage.foldername(name))[3]::uuid,
            (storage.foldername(name))[4]
        )
        WHEN (storage.foldername(name))[1] = 'groups'
             AND (storage.foldername(name))[2] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        THEN
            public.is_approved_group_member(
                (storage.foldername(name))[2]::uuid
            )
            OR EXISTS (
                SELECT 1
                  FROM public.groups AS g
                 WHERE g.id = (storage.foldername(name))[2]::uuid
                   AND public.can_manage_church_content(g.church_id)
            )
        ELSE false
    END
);
