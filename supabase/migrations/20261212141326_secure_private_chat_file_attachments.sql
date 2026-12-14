INSERT INTO storage.buckets (
    id, name, public, file_size_limit, allowed_mime_types
)
VALUES (
    'chat-attachments',
    'chat-attachments',
    false,
    15728640,
    ARRAY[
        'application/pdf',
        'image/jpeg',
        'image/png',
        'image/webp',
        'image/gif',
        'text/plain',
        'text/csv',
        'application/msword',
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        'application/vnd.ms-excel',
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        'application/vnd.ms-powerpoint',
        'application/vnd.openxmlformats-officedocument.presentationml.presentation',
        'application/zip'
    ]::text[]
)
ON CONFLICT (id) DO UPDATE
SET public = false,
    file_size_limit = 15728640,
    allowed_mime_types = EXCLUDED.allowed_mime_types;

CREATE POLICY chat_attachments_upload_authorized
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
    bucket_id = 'chat-attachments'
    AND CASE
        WHEN (storage.foldername(storage.objects.name))[1] = 'direct'
             AND (storage.foldername(storage.objects.name))[2] = (SELECT auth.uid())::text
             AND (storage.foldername(storage.objects.name))[3] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
             AND (storage.foldername(storage.objects.name))[4] IN ('general', 'finance')
        THEN private.can_access_chat_voice_direct_message(
            (storage.foldername(storage.objects.name))[2]::uuid,
            (storage.foldername(storage.objects.name))[3]::uuid,
            (storage.foldername(storage.objects.name))[4]
        )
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

CREATE POLICY chat_attachments_read_authorized
ON storage.objects
FOR SELECT
TO authenticated
USING (
    bucket_id = 'chat-attachments'
    AND CASE
        WHEN (storage.foldername(storage.objects.name))[1] = 'direct'
             AND (storage.foldername(storage.objects.name))[2] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
             AND (storage.foldername(storage.objects.name))[3] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
             AND (storage.foldername(storage.objects.name))[4] IN ('general', 'finance')
        THEN private.can_access_chat_voice_direct_message(
            (storage.foldername(storage.objects.name))[2]::uuid,
            (storage.foldername(storage.objects.name))[3]::uuid,
            (storage.foldername(storage.objects.name))[4]
        )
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

CREATE POLICY chat_attachments_delete_owner
ON storage.objects
FOR DELETE
TO authenticated
USING (
    bucket_id = 'chat-attachments'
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

COMMENT ON POLICY chat_attachments_upload_authorized ON storage.objects
IS 'Only the sender can upload to an authorized direct chat or approved group; group managers may also upload.';
COMMENT ON POLICY chat_attachments_read_authorized ON storage.objects
IS 'Private chat files are readable only by active direct-chat participants or authorized approved group members/managers.';
