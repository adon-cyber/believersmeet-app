
-- Private voice-message storage. Audio access is derived from the same
-- direct-message and approved-group membership rules as public.messages.
INSERT INTO storage.buckets (
    id,
    name,
    public,
    file_size_limit,
    allowed_mime_types
)
VALUES (
    'chat-voice-messages',
    'chat-voice-messages',
    false,
    8388608,
    ARRAY[
        'audio/webm',
        'audio/ogg',
        'audio/mp4',
        'audio/aac',
        'audio/mpeg',
        'audio/wav'
    ]::text[]
)
ON CONFLICT (id) DO UPDATE
SET public = false,
    file_size_limit = 8388608,
    allowed_mime_types = EXCLUDED.allowed_mime_types;

DROP POLICY IF EXISTS chat_voice_messages_upload_authorized
    ON storage.objects;
DROP POLICY IF EXISTS chat_voice_messages_read_authorized
    ON storage.objects;
DROP POLICY IF EXISTS chat_voice_messages_delete_owner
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
        THEN
            CASE (storage.foldername(name))[4]
                WHEN 'general' THEN
                    public.can_access_direct_message(
                        (storage.foldername(name))[2]::uuid,
                        (storage.foldername(name))[3]::uuid
                    )
                WHEN 'finance' THEN
                    (
                        public.can_access_direct_message(
                            (storage.foldername(name))[2]::uuid,
                            (storage.foldername(name))[3]::uuid
                        )
                        AND public.can_access_finance_message(
                            (storage.foldername(name))[2]::uuid,
                            (storage.foldername(name))[3]::uuid,
                            (storage.foldername(name))[3]::uuid
                        )
                    )
                    OR public.can_access_event_finance_message(
                        (storage.foldername(name))[2]::uuid,
                        (storage.foldername(name))[3]::uuid,
                        (storage.foldername(name))[3]::uuid
                    )
                ELSE false
            END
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
        THEN
            CASE (storage.foldername(name))[4]
                WHEN 'general' THEN
                    public.can_access_direct_message(
                        (storage.foldername(name))[2]::uuid,
                        (storage.foldername(name))[3]::uuid
                    )
                WHEN 'finance' THEN
                    (
                        public.can_access_direct_message(
                            (storage.foldername(name))[2]::uuid,
                            (storage.foldername(name))[3]::uuid
                        )
                        AND public.can_access_finance_message(
                            (storage.foldername(name))[2]::uuid,
                            (storage.foldername(name))[3]::uuid,
                            (storage.foldername(name))[3]::uuid
                        )
                    )
                    OR public.can_access_event_finance_message(
                        (storage.foldername(name))[2]::uuid,
                        (storage.foldername(name))[3]::uuid,
                        (storage.foldername(name))[3]::uuid
                    )
                ELSE false
            END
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

CREATE POLICY chat_voice_messages_delete_owner
ON storage.objects
FOR DELETE
TO authenticated
USING (
    bucket_id = 'chat-voice-messages'
    AND (
        (
            (storage.foldername(name))[1] = 'direct'
            AND (storage.foldername(name))[2] = (SELECT auth.uid())::text
        )
        OR
        (
            (storage.foldername(name))[1] = 'groups'
            AND (storage.foldername(name))[3] = (SELECT auth.uid())::text
        )
    )
);
