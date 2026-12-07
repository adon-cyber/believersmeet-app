-- Private, event-scoped storage for attendee photos attached to admission coupons.
-- Only an authorised event manager can upload; only the attendee or an event
-- manager can read; no anonymous or public object access is granted.

BEGIN;

INSERT INTO storage.buckets (
    id,
    name,
    public,
    file_size_limit,
    allowed_mime_types
)
VALUES (
    'event-attendee-photos',
    'event-attendee-photos',
    false,
    5242880,
    ARRAY['image/jpeg', 'image/png', 'image/webp']::text[]
)
ON CONFLICT (id) DO UPDATE
SET
    name = EXCLUDED.name,
    public = false,
    file_size_limit = EXCLUDED.file_size_limit,
    allowed_mime_types = EXCLUDED.allowed_mime_types;

CREATE OR REPLACE FUNCTION public.can_upload_event_attendee_photo(p_object_name TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_parts TEXT[];
    v_event_id UUID;
BEGIN
    IF auth.uid() IS NULL OR NULLIF(p_object_name, '') IS NULL THEN
        RETURN FALSE;
    END IF;

    v_parts := pg_catalog.string_to_array(p_object_name, '/');

    IF pg_catalog.array_length(v_parts, 1) <> 3
       OR v_parts[1] !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       OR v_parts[2] <> auth.uid()::TEXT
       OR v_parts[3] !~* '^[a-z0-9][a-z0-9._-]{0,100}\.(jpg|jpeg|png|webp)$' THEN
        RETURN FALSE;
    END IF;

    v_event_id := v_parts[1]::UUID;
    RETURN public.can_manage_event(v_event_id);
EXCEPTION
    WHEN invalid_text_representation THEN
        RETURN FALSE;
END;
$function$;

CREATE OR REPLACE FUNCTION public.can_read_event_attendee_photo(p_object_name TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_parts TEXT[];
    v_event_id UUID;
BEGIN
    IF auth.uid() IS NULL OR NULLIF(p_object_name, '') IS NULL THEN
        RETURN FALSE;
    END IF;

    v_parts := pg_catalog.string_to_array(p_object_name, '/');

    IF pg_catalog.array_length(v_parts, 1) <> 3
       OR v_parts[1] !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       OR v_parts[2] !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       OR v_parts[3] !~* '^[a-z0-9][a-z0-9._-]{0,100}\.(jpg|jpeg|png|webp)$' THEN
        RETURN FALSE;
    END IF;

    v_event_id := v_parts[1]::UUID;

    RETURN public.can_manage_event(v_event_id)
        OR (
            v_parts[2] = auth.uid()::TEXT
            AND EXISTS (
                SELECT 1
                  FROM public.event_registrations AS r
                 WHERE r.event_id = v_event_id
                   AND r.profile_id = auth.uid()
                   AND public.is_current_user_active()
            )
        );
EXCEPTION
    WHEN invalid_text_representation THEN
        RETURN FALSE;
END;
$function$;

REVOKE ALL ON FUNCTION public.can_upload_event_attendee_photo(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can_upload_event_attendee_photo(TEXT) TO authenticated;
REVOKE ALL ON FUNCTION public.can_read_event_attendee_photo(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can_read_event_attendee_photo(TEXT) TO authenticated;

DROP POLICY IF EXISTS event_attendee_photos_authorised_upload ON storage.objects;
CREATE POLICY event_attendee_photos_authorised_upload
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
    bucket_id = 'event-attendee-photos'
    AND public.can_upload_event_attendee_photo(name)
);

DROP POLICY IF EXISTS event_attendee_photos_authorised_read ON storage.objects;
CREATE POLICY event_attendee_photos_authorised_read
ON storage.objects
FOR SELECT
TO authenticated
USING (
    bucket_id = 'event-attendee-photos'
    AND public.can_read_event_attendee_photo(name)
);

DROP POLICY IF EXISTS event_attendee_photos_authorised_delete ON storage.objects;
CREATE POLICY event_attendee_photos_authorised_delete
ON storage.objects
FOR DELETE
TO authenticated
USING (
    bucket_id = 'event-attendee-photos'
    AND public.can_upload_event_attendee_photo(name)
);

COMMENT ON FUNCTION public.can_upload_event_attendee_photo(TEXT)
IS 'Allows only an active authorised event manager to upload an attendee photo under event_id/auth_uid/file path.';

COMMENT ON FUNCTION public.can_read_event_attendee_photo(TEXT)
IS 'Allows an attendee to read their own registered event photo, or an authorised event manager to read event attendee photos.';

COMMIT;
