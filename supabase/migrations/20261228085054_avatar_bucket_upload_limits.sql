-- Enforce the avatar/church-logo restrictions at Supabase Storage itself.
-- The application upload forms already use JPEG, PNG or WebP and a 2 MiB limit.
-- Preserve the public bucket behavior; only constrain future uploads.
-- Abort rather than changing bucket policy if any existing object falls outside
-- the upload contract, so existing stored media is never silently altered.

BEGIN;

DO $migration$
DECLARE
    v_invalid_objects bigint;
    v_updated_rows bigint;
BEGIN
    IF NOT EXISTS (
        SELECT 1
          FROM storage.buckets
         WHERE id = 'avatars'
           AND public IS TRUE
    ) THEN
        RAISE EXCEPTION 'The expected public avatars bucket was not found.';
    END IF;

    SELECT count(*)
      INTO v_invalid_objects
      FROM storage.objects AS o
     WHERE o.bucket_id = 'avatars'
       AND (
           COALESCE((o.metadata->>'size')::bigint, 0) > 2097152
           OR COALESCE(o.metadata->>'mimetype', '') NOT IN (
               'image/jpeg', 'image/png', 'image/webp'
           )
       );

    IF v_invalid_objects > 0 THEN
        RAISE EXCEPTION
            'The avatars bucket contains % object(s) outside the 2 MiB JPEG/PNG/WebP upload contract. Review them before applying this change.',
            v_invalid_objects;
    END IF;

    UPDATE storage.buckets
       SET file_size_limit = 2097152,
           allowed_mime_types = ARRAY['image/jpeg', 'image/png', 'image/webp']::text[],
           updated_at = pg_catalog.clock_timestamp()
     WHERE id = 'avatars'
       AND public IS TRUE;

    GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
    IF v_updated_rows <> 1 THEN
        RAISE EXCEPTION 'The avatars bucket upload limits could not be updated.';
    END IF;
END;
$migration$;

COMMIT;
