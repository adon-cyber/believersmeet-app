-- BelieversMeet Fellowship Connect Stories.
-- Stories are visible only to same-church members or accepted cross-church
-- connections. Blocks are enforced in database and Storage policies.
-- All stories expire exactly 24 hours after their database-created timestamp.

BEGIN;

CREATE TABLE public.fellowship_stories (
    id uuid PRIMARY KEY,
    user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    story_type text NOT NULL CHECK (story_type IN ('text', 'image')),
    text_content text,
    caption text,
    media_path text UNIQUE,
    created_at timestamptz NOT NULL,
    expires_at timestamptz NOT NULL,
    CONSTRAINT fellowship_stories_exact_expiry
        CHECK (expires_at = created_at + INTERVAL '24 hours'),
    CONSTRAINT fellowship_stories_content_shape
        CHECK (
            (story_type = 'text'
                AND text_content IS NOT NULL
                AND pg_catalog.char_length(text_content) BETWEEN 1 AND 500
                AND caption IS NULL
                AND media_path IS NULL)
            OR
            (story_type = 'image'
                AND text_content IS NULL
                AND media_path IS NOT NULL
                AND (caption IS NULL OR pg_catalog.char_length(caption) <= 240))
        )
);

CREATE INDEX fellowship_stories_active_by_user
    ON public.fellowship_stories (user_id, expires_at DESC);

CREATE INDEX fellowship_stories_active_expiry
    ON public.fellowship_stories (expires_at);

CREATE TABLE public.fellowship_story_views (
    story_id uuid NOT NULL REFERENCES public.fellowship_stories(id) ON DELETE CASCADE,
    viewer_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
    viewed_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    PRIMARY KEY (story_id, viewer_id)
);

CREATE INDEX fellowship_story_views_by_story
    ON public.fellowship_story_views (story_id, viewed_at DESC);

ALTER TABLE public.fellowship_stories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.fellowship_story_views ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.fellowship_stories FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.fellowship_story_views FROM PUBLIC, anon, authenticated;

-- The private bucket is deliberately separate from the public avatars bucket.
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
    'fellowship-stories',
    'fellowship-stories',
    false,
    4194304,
    ARRAY['image/jpeg', 'image/png', 'image/webp']::text[]
)
ON CONFLICT (id) DO UPDATE
SET
    name = EXCLUDED.name,
    public = false,
    file_size_limit = EXCLUDED.file_size_limit,
    allowed_mime_types = EXCLUDED.allowed_mime_types;

CREATE OR REPLACE FUNCTION private.can_access_fellowship_story_owner(p_owner_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.profiles AS actor
        INNER JOIN public.churches AS actor_church
            ON actor_church.id = actor.church_id
           AND actor_church.status = 'approved'
        INNER JOIN public.profiles AS owner_profile
            ON owner_profile.id = p_owner_id
           AND owner_profile.status = 'active'
           AND COALESCE(owner_profile.is_blocked, false) = false
        INNER JOIN public.churches AS owner_church
            ON owner_church.id = owner_profile.church_id
           AND owner_church.status = 'approved'
        WHERE actor.id = (SELECT auth.uid())
          AND actor.status = 'active'
          AND COALESCE(actor.is_blocked, false) = false
          AND (
              owner_profile.id = actor.id
              OR owner_profile.church_id = actor.church_id
              OR EXISTS (
                  SELECT 1
                  FROM public.connections AS connection_row
                  WHERE connection_row.status = 'accepted'
                    AND (
                        (connection_row.requester_id = actor.id
                         AND connection_row.recipient_id = owner_profile.id)
                        OR
                        (connection_row.requester_id = owner_profile.id
                         AND connection_row.recipient_id = actor.id)
                    )
              )
          )
          AND NOT EXISTS (
              SELECT 1
              FROM public.blocks AS block_row
              WHERE
                  (block_row.blocker_id = actor.id AND block_row.blocked_id = owner_profile.id)
                  OR
                  (block_row.blocker_id = owner_profile.id AND block_row.blocked_id = actor.id)
          )
    );
$function$;

ALTER FUNCTION private.can_access_fellowship_story_owner(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.can_access_fellowship_story_owner(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT USAGE ON SCHEMA private TO authenticated;
GRANT EXECUTE ON FUNCTION private.can_access_fellowship_story_owner(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION private.can_read_fellowship_story_media(p_object_name text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.fellowship_stories AS story
        WHERE story.media_path = p_object_name
          AND story.expires_at > pg_catalog.statement_timestamp()
          AND private.can_access_fellowship_story_owner(story.user_id)
    );
$function$;

ALTER FUNCTION private.can_read_fellowship_story_media(text) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.can_read_fellowship_story_media(text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION private.can_read_fellowship_story_media(text) TO authenticated;

DROP POLICY IF EXISTS fellowship_stories_private_upload_owner ON storage.objects;
CREATE POLICY fellowship_stories_private_upload_owner
ON storage.objects
FOR INSERT TO authenticated
WITH CHECK (
    bucket_id = 'fellowship-stories'
    AND (storage.foldername(name))[1] = (SELECT auth.uid())::text
    AND name ~ (
        '^' || (SELECT auth.uid())::text ||
        '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.](jpg|jpeg|png|webp)$'
    )
    AND EXISTS (
        SELECT 1
        FROM public.profiles AS profile
        INNER JOIN public.churches AS church
            ON church.id = profile.church_id
           AND church.status = 'approved'
        WHERE profile.id = (SELECT auth.uid())
          AND profile.status = 'active'
          AND COALESCE(profile.is_blocked, false) = false
    )
);

DROP POLICY IF EXISTS fellowship_stories_private_read_connected ON storage.objects;
CREATE POLICY fellowship_stories_private_read_connected
ON storage.objects
FOR SELECT TO authenticated
USING (
    bucket_id = 'fellowship-stories'
    AND private.can_read_fellowship_story_media(name)
);

DROP POLICY IF EXISTS fellowship_stories_private_delete_owner ON storage.objects;
CREATE POLICY fellowship_stories_private_delete_owner
ON storage.objects
FOR DELETE TO authenticated
USING (
    bucket_id = 'fellowship-stories'
    AND (storage.foldername(name))[1] = (SELECT auth.uid())::text
    AND name ~ (
        '^' || (SELECT auth.uid())::text ||
        '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}[.](jpg|jpeg|png|webp)$'
    )
);

CREATE OR REPLACE FUNCTION public.get_fellowship_stories()
RETURNS TABLE (
    story_id uuid,
    owner_id uuid,
    owner_name text,
    owner_avatar_url text,
    story_type text,
    text_content text,
    caption text,
    media_path text,
    created_at timestamptz,
    expires_at timestamptz,
    viewer_count bigint,
    viewed_by_me boolean
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        story.id,
        story.user_id,
        COALESCE(NULLIF(owner_profile.full_name, ''), 'BelieversMeet member'),
        owner_profile.avatar_url,
        story.story_type,
        story.text_content,
        story.caption,
        story.media_path,
        story.created_at,
        story.expires_at,
        CASE WHEN story.user_id = (SELECT auth.uid())
            THEN (
                SELECT pg_catalog.count(*)
                FROM public.fellowship_story_views AS view_row
                WHERE view_row.story_id = story.id
            )
            ELSE 0::bigint
        END,
        EXISTS (
            SELECT 1
            FROM public.fellowship_story_views AS view_row
            WHERE view_row.story_id = story.id
              AND view_row.viewer_id = (SELECT auth.uid())
        )
    FROM public.fellowship_stories AS story
    INNER JOIN public.profiles AS owner_profile
        ON owner_profile.id = story.user_id
    WHERE story.expires_at > pg_catalog.statement_timestamp()
      AND private.can_access_fellowship_story_owner(story.user_id)
    ORDER BY story.created_at DESC, story.id;
$function$;

ALTER FUNCTION public.get_fellowship_stories() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_fellowship_stories()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_fellowship_stories() TO authenticated;

CREATE OR REPLACE FUNCTION public.create_fellowship_text_story(p_text_content text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_story_id uuid := pg_catalog.gen_random_uuid();
    v_now timestamptz := pg_catalog.statement_timestamp();
    v_text text := pg_catalog.btrim(COALESCE(p_text_content, ''));
    v_active_count integer;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;
    IF pg_catalog.char_length(v_text) NOT BETWEEN 1 AND 500 THEN
        RAISE EXCEPTION 'A text story must contain between 1 and 500 characters.' USING ERRCODE = '22023';
    END IF;
    IF NOT private.can_access_fellowship_story_owner(v_user_id) THEN
        RAISE EXCEPTION 'Your account must be active and linked to an approved church to post a story.' USING ERRCODE = '42501';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended('fellowship-stories:' || v_user_id::text, 0)
    );

    SELECT pg_catalog.count(*)::integer
      INTO v_active_count
      FROM public.fellowship_stories AS existing_story
     WHERE existing_story.user_id = v_user_id
       AND existing_story.expires_at > v_now;

    IF v_active_count >= 10 THEN
        RAISE EXCEPTION 'You can have up to 10 active stories at a time.' USING ERRCODE = 'P4290';
    END IF;

    INSERT INTO public.fellowship_stories (
        id, user_id, story_type, text_content, caption, media_path, created_at, expires_at
    ) VALUES (
        v_story_id, v_user_id, 'text', v_text, NULL, NULL,
        v_now, v_now + INTERVAL '24 hours'
    );

    RETURN v_story_id;
EXCEPTION
    WHEN SQLSTATE '42501' OR SQLSTATE '22023' OR SQLSTATE 'P4290' THEN
        RAISE;
    WHEN OTHERS THEN
        RAISE LOG 'Fellowship text story creation failed (SQLSTATE=%)', SQLSTATE;
        RAISE EXCEPTION 'We could not publish your story. Please try again.' USING ERRCODE = 'P0001';
END;
$function$;

ALTER FUNCTION public.create_fellowship_text_story(text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.create_fellowship_text_story(text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_fellowship_text_story(text) TO authenticated;

CREATE OR REPLACE FUNCTION public.create_fellowship_image_story(
    p_story_id uuid,
    p_media_path text,
    p_caption text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_now timestamptz := pg_catalog.statement_timestamp();
    v_caption text := pg_catalog.btrim(COALESCE(p_caption, ''));
    v_active_count integer;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;
    IF p_story_id IS NULL OR p_media_path IS NULL
       OR p_media_path !~ (
            '^' || v_user_id::text || '/' || p_story_id::text ||
            '[.](jpg|jpeg|png|webp)$'
       ) THEN
        RAISE EXCEPTION 'The selected story photo could not be verified.' USING ERRCODE = '22023';
    END IF;
    IF pg_catalog.char_length(v_caption) > 240 THEN
        RAISE EXCEPTION 'A photo caption must be 240 characters or fewer.' USING ERRCODE = '22023';
    END IF;
    IF NOT private.can_access_fellowship_story_owner(v_user_id) THEN
        RAISE EXCEPTION 'Your account must be active and linked to an approved church to post a story.' USING ERRCODE = '42501';
    END IF;
    IF NOT EXISTS (
        SELECT 1
        FROM storage.objects AS stored_object
        WHERE stored_object.bucket_id = 'fellowship-stories'
          AND stored_object.name = p_media_path
    ) THEN
        RAISE EXCEPTION 'The story photo upload could not be verified.' USING ERRCODE = '22023';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended('fellowship-stories:' || v_user_id::text, 0)
    );

    SELECT pg_catalog.count(*)::integer
      INTO v_active_count
      FROM public.fellowship_stories AS existing_story
     WHERE existing_story.user_id = v_user_id
       AND existing_story.expires_at > v_now;

    IF v_active_count >= 10 THEN
        RAISE EXCEPTION 'You can have up to 10 active stories at a time.' USING ERRCODE = 'P4290';
    END IF;

    INSERT INTO public.fellowship_stories (
        id, user_id, story_type, text_content, caption, media_path, created_at, expires_at
    ) VALUES (
        p_story_id, v_user_id, 'image', NULL, NULLIF(v_caption, ''), p_media_path,
        v_now, v_now + INTERVAL '24 hours'
    );

    RETURN p_story_id;
EXCEPTION
    WHEN SQLSTATE '42501' OR SQLSTATE '22023' OR SQLSTATE 'P4290' THEN
        RAISE;
    WHEN OTHERS THEN
        RAISE LOG 'Fellowship image story creation failed (SQLSTATE=%)', SQLSTATE;
        RAISE EXCEPTION 'We could not publish your story photo. Please try again.' USING ERRCODE = 'P0001';
END;
$function$;

ALTER FUNCTION public.create_fellowship_image_story(uuid, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.create_fellowship_image_story(uuid, text, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_fellowship_image_story(uuid, text, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.mark_fellowship_story_viewed(p_story_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_owner_id uuid;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    SELECT story.user_id
      INTO v_owner_id
      FROM public.fellowship_stories AS story
     WHERE story.id = p_story_id
       AND story.expires_at > pg_catalog.statement_timestamp();

    IF NOT FOUND OR NOT private.can_access_fellowship_story_owner(v_owner_id) THEN
        RAISE EXCEPTION 'This story is no longer available.' USING ERRCODE = '42501';
    END IF;
    IF v_owner_id = v_user_id THEN
        RETURN;
    END IF;

    INSERT INTO public.fellowship_story_views (story_id, viewer_id)
    VALUES (p_story_id, v_user_id)
    ON CONFLICT (story_id, viewer_id) DO NOTHING;
END;
$function$;

ALTER FUNCTION public.mark_fellowship_story_viewed(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.mark_fellowship_story_viewed(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.mark_fellowship_story_viewed(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_fellowship_story_viewers(p_story_id uuid)
RETURNS TABLE (
    viewer_id uuid,
    viewer_name text,
    viewer_avatar_url text,
    viewed_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;
    IF NOT EXISTS (
        SELECT 1
        FROM public.fellowship_stories AS story
        WHERE story.id = p_story_id
          AND story.user_id = auth.uid()
          AND story.expires_at > pg_catalog.statement_timestamp()
          AND private.can_access_fellowship_story_owner(story.user_id)
    ) THEN
        RAISE EXCEPTION 'Only the story owner can view its audience.' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT
        viewer.id,
        COALESCE(NULLIF(viewer.full_name, ''), 'BelieversMeet member'),
        viewer.avatar_url,
        view_row.viewed_at
    FROM public.fellowship_story_views AS view_row
    INNER JOIN public.profiles AS viewer
        ON viewer.id = view_row.viewer_id
       AND viewer.status = 'active'
       AND COALESCE(viewer.is_blocked, false) = false
    WHERE view_row.story_id = p_story_id
    ORDER BY view_row.viewed_at DESC, viewer.id;
END;
$function$;

ALTER FUNCTION public.get_fellowship_story_viewers(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_fellowship_story_viewers(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_fellowship_story_viewers(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.list_my_expired_fellowship_stories()
RETURNS TABLE (story_id uuid, media_path text)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT story.id, story.media_path
    FROM public.fellowship_stories AS story
    WHERE story.user_id = (SELECT auth.uid())
      AND story.expires_at <= pg_catalog.statement_timestamp()
    ORDER BY story.expires_at, story.id;
$function$;

ALTER FUNCTION public.list_my_expired_fellowship_stories() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.list_my_expired_fellowship_stories()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.list_my_expired_fellowship_stories() TO authenticated;

CREATE OR REPLACE FUNCTION public.delete_fellowship_story(p_story_id uuid)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_media_path text;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    DELETE FROM public.fellowship_stories AS story
     WHERE story.id = p_story_id
       AND story.user_id = auth.uid()
    RETURNING story.media_path INTO v_media_path;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'This story is no longer available to delete.' USING ERRCODE = 'P0002';
    END IF;
    RETURN v_media_path;
END;
$function$;

ALTER FUNCTION public.delete_fellowship_story(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.delete_fellowship_story(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.delete_fellowship_story(uuid) TO authenticated;

COMMENT ON TABLE public.fellowship_stories
IS '24-hour member Stories. Visibility is restricted to same-church members and accepted cross-church connections.';
COMMENT ON TABLE public.fellowship_story_views
IS 'First-view records for active Fellowship Connect Stories; only the story owner can retrieve its viewers.';
COMMENT ON FUNCTION public.get_fellowship_stories()
IS 'Returns active stories only to the author, same-church members and accepted cross-church connections, excluding either-direction blocks.';
COMMENT ON FUNCTION public.create_fellowship_text_story(text)
IS 'Creates a text story with a server-controlled expiry exactly 24 hours after creation.';
COMMENT ON FUNCTION public.create_fellowship_image_story(uuid, text, text)
IS 'Creates an image story only after verifying a unique upload in the private fellowship-stories bucket.';
COMMENT ON FUNCTION public.get_fellowship_story_viewers(uuid)
IS 'Returns viewer identities only to the owner of an active story.';
COMMENT ON FUNCTION public.delete_fellowship_story(uuid)
IS 'Deletes only a story owned by the authenticated member and returns its private Storage path for file cleanup.';

COMMIT;
