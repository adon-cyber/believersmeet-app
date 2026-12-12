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
        WHEN (storage.foldername(storage.objects.name))[1] = 'direct'
             AND (storage.foldername(storage.objects.name))[2] = (SELECT auth.uid())::text
             AND (storage.foldername(storage.objects.name))[3] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
             AND (storage.foldername(storage.objects.name))[4] IN ('general', 'finance')
        THEN
            CASE (storage.foldername(storage.objects.name))[4]
                WHEN 'general' THEN
                    public.can_access_direct_message(
                        (storage.foldername(storage.objects.name))[2]::uuid,
                        (storage.foldername(storage.objects.name))[3]::uuid
                    )
                WHEN 'finance' THEN
                    (
                        public.can_access_direct_message(
                            (storage.foldername(storage.objects.name))[2]::uuid,
                            (storage.foldername(storage.objects.name))[3]::uuid
                        )
                        AND public.can_access_finance_message(
                            (storage.foldername(storage.objects.name))[2]::uuid,
                            (storage.foldername(storage.objects.name))[3]::uuid,
                            (storage.foldername(storage.objects.name))[3]::uuid
                        )
                    )
                    OR public.can_access_event_finance_message(
                        (storage.foldername(storage.objects.name))[2]::uuid,
                        (storage.foldername(storage.objects.name))[3]::uuid,
                        (storage.foldername(storage.objects.name))[3]::uuid
                    )
                ELSE false
            END
        WHEN (storage.foldername(storage.objects.name))[1] = 'groups'
             AND (storage.foldername(storage.objects.name))[2] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
             AND (storage.foldername(storage.objects.name))[3] = (SELECT auth.uid())::text
        THEN
            public.is_approved_group_member(
                (storage.foldername(storage.objects.name))[2]::uuid
            )
            OR EXISTS (
                SELECT 1
                  FROM public.groups AS g
                 WHERE g.id = (storage.foldername(storage.objects.name))[2]::uuid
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
        WHEN (storage.foldername(storage.objects.name))[1] = 'direct'
             AND (storage.foldername(storage.objects.name))[2] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
             AND (storage.foldername(storage.objects.name))[3] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
             AND (storage.foldername(storage.objects.name))[4] IN ('general', 'finance')
        THEN
            CASE (storage.foldername(storage.objects.name))[4]
                WHEN 'general' THEN
                    public.can_access_direct_message(
                        (storage.foldername(storage.objects.name))[2]::uuid,
                        (storage.foldername(storage.objects.name))[3]::uuid
                    )
                WHEN 'finance' THEN
                    (
                        public.can_access_direct_message(
                            (storage.foldername(storage.objects.name))[2]::uuid,
                            (storage.foldername(storage.objects.name))[3]::uuid
                        )
                        AND public.can_access_finance_message(
                            (storage.foldername(storage.objects.name))[2]::uuid,
                            (storage.foldername(storage.objects.name))[3]::uuid,
                            (storage.foldername(storage.objects.name))[3]::uuid
                        )
                    )
                    OR public.can_access_event_finance_message(
                        (storage.foldername(storage.objects.name))[2]::uuid,
                        (storage.foldername(storage.objects.name))[3]::uuid,
                        (storage.foldername(storage.objects.name))[3]::uuid
                    )
                ELSE false
            END
        WHEN (storage.foldername(storage.objects.name))[1] = 'groups'
             AND (storage.foldername(storage.objects.name))[2] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        THEN
            public.is_approved_group_member(
                (storage.foldername(storage.objects.name))[2]::uuid
            )
            OR EXISTS (
                SELECT 1
                  FROM public.groups AS g
                 WHERE g.id = (storage.foldername(storage.objects.name))[2]::uuid
                   AND public.can_manage_church_content(g.church_id)
            )
        ELSE false
    END
);
