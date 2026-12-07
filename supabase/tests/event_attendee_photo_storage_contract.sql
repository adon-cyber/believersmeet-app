-- Read-only contract checks for the private event attendee-photo bucket.
-- Run after 20261207193000_private_event_attendee_photo_storage.sql on a disposable database.

DO $test$
DECLARE
    v_bucket RECORD;
    v_definition TEXT;
    v_security_definer BOOLEAN;
    v_policy_count INTEGER;
BEGIN
    SELECT id, public, file_size_limit, allowed_mime_types
      INTO v_bucket
      FROM storage.buckets
     WHERE id = 'event-attendee-photos';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Private event-attendee-photos bucket is missing.';
    END IF;
    IF v_bucket.public IS DISTINCT FROM FALSE THEN
        RAISE EXCEPTION 'Attendee photo bucket must remain private.';
    END IF;
    IF v_bucket.file_size_limit <> 5242880 THEN
        RAISE EXCEPTION 'Attendee photo bucket must enforce a 5 MB size limit.';
    END IF;
    IF NOT (v_bucket.allowed_mime_types @> ARRAY['image/jpeg','image/png','image/webp']::text[]) THEN
        RAISE EXCEPTION 'Attendee photo bucket MIME allowlist is incomplete.';
    END IF;

    SELECT pg_get_functiondef(p.oid), p.prosecdef
      INTO STRICT v_definition, v_security_definer
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname = 'can_upload_event_attendee_photo'
       AND pg_get_function_identity_arguments(p.oid) = 'p_object_name text';

    IF NOT v_security_definer
       OR position('auth.uid()' IN v_definition) = 0
       OR position('can_manage_event' IN v_definition) = 0 THEN
        RAISE EXCEPTION 'Upload function is missing SECURITY DEFINER, caller identity or event-manager checks.';
    END IF;

    SELECT pg_get_functiondef(p.oid), p.prosecdef
      INTO STRICT v_definition, v_security_definer
      FROM pg_proc p
      JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname = 'can_read_event_attendee_photo'
       AND pg_get_function_identity_arguments(p.oid) = 'p_object_name text';

    IF NOT v_security_definer
       OR position('event_registrations' IN v_definition) = 0
       OR position('r.profile_id = auth.uid()' IN v_definition) = 0
       OR position('r.photo_url' IN v_definition) = 0
       OR position('storage:event-attendee-photos/' IN v_definition) = 0
       OR position('can_manage_event' IN v_definition) = 0 THEN
        RAISE EXCEPTION 'Photo read function must restrict members to their own registration photo and permit their event manager.';
    END IF;

    IF has_function_privilege('anon', 'public.can_upload_event_attendee_photo(text)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.can_read_event_attendee_photo(text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'Anonymous users must not execute attendee photo access helpers.';
    END IF;

    SELECT count(*)
      INTO v_policy_count
      FROM pg_policies
     WHERE schemaname = 'storage'
       AND tablename = 'objects'
       AND policyname IN (
           'event_attendee_photos_authorised_upload',
           'event_attendee_photos_authorised_read',
           'event_attendee_photos_authorised_delete'
       );

    IF v_policy_count <> 3 THEN
        RAISE EXCEPTION 'Expected all three attendee photo storage policies.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_policies
         WHERE schemaname = 'storage'
           AND tablename = 'objects'
           AND policyname ILIKE '%event_attendee_photos%'
           AND roles::text ILIKE '%anon%'
    ) THEN
        RAISE EXCEPTION 'Anonymous access must not be granted to event attendee photos.';
    END IF;
END;
$test$;
