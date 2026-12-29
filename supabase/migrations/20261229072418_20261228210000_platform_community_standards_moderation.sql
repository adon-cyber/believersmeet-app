-- BelieversMeet platform-wide community moderation gate.
-- Staging-first rollout. Apply only after review and explicit approval.
BEGIN;

CREATE TABLE IF NOT EXISTS private.community_moderation_passes (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    target_table text NOT NULL,
    payload_hash bytea NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    expires_at timestamptz NOT NULL
);
CREATE INDEX IF NOT EXISTS community_moderation_passes_lookup_idx
    ON private.community_moderation_passes(user_id, target_table, expires_at);

CREATE TABLE IF NOT EXISTS private.community_moderation_events (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    target_table text NOT NULL,
    categories text[] NOT NULL DEFAULT ARRAY[]::text[],
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);
CREATE INDEX IF NOT EXISTS community_moderation_events_user_time_idx
    ON private.community_moderation_events(user_id, created_at DESC);

CREATE TABLE IF NOT EXISTS private.community_communication_restrictions (
    user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    restricted_until timestamptz NOT NULL,
    reason text NOT NULL DEFAULT 'Repeated Community Standards violations',
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

ALTER TABLE private.community_moderation_passes ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.community_moderation_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.community_communication_restrictions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.community_moderation_passes,
    private.community_moderation_events,
    private.community_communication_restrictions
    FROM PUBLIC, anon, authenticated, service_role;

COMMENT ON TABLE private.community_moderation_passes IS
    'Short-lived, one-use content hashes issued only after server-side Community Standards review. Raw text is never stored.';
COMMENT ON TABLE private.community_moderation_events IS
    'Metadata-only moderation audit events; never stores submitted message text.';
COMMENT ON TABLE private.community_communication_restrictions IS
    'Temporary communication-only restrictions after repeated automated moderation blocks.';

CREATE OR REPLACE FUNCTION private.community_moderation_payload(
    p_target_table text,
    p_row jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
IMMUTABLE
SET search_path TO ''
AS $function$
DECLARE
    v_fields jsonb;
BEGIN
    CASE p_target_table
        WHEN 'messages' THEN
            v_fields := pg_catalog.jsonb_build_object('content', COALESCE(p_row -> 'content', 'null'::jsonb));
        WHEN 'posts' THEN
            v_fields := pg_catalog.jsonb_build_object('content', COALESCE(p_row -> 'content', 'null'::jsonb));
        WHEN 'comments' THEN
            v_fields := pg_catalog.jsonb_build_object('content', COALESCE(p_row -> 'content', 'null'::jsonb));
        WHEN 'fellowship_stories' THEN
            v_fields := pg_catalog.jsonb_build_object(
                'caption', COALESCE(p_row -> 'caption', 'null'::jsonb),
                'text_content', COALESCE(p_row -> 'text_content', 'null'::jsonb)
            );
        WHEN 'profiles' THEN
            v_fields := pg_catalog.jsonb_build_object('bio', COALESCE(p_row -> 'bio', 'null'::jsonb));
        WHEN 'events' THEN
            v_fields := pg_catalog.jsonb_build_object(
                'description', COALESCE(p_row -> 'description', 'null'::jsonb),
                'title', COALESCE(p_row -> 'title', 'null'::jsonb)
            );
        WHEN 'community_needs' THEN
            v_fields := pg_catalog.jsonb_build_object(
                'description', COALESCE(p_row -> 'description', 'null'::jsonb),
                'title', COALESCE(p_row -> 'title', 'null'::jsonb)
            );
        WHEN 'announcements' THEN
            v_fields := pg_catalog.jsonb_build_object(
                'content', COALESCE(p_row -> 'content', 'null'::jsonb),
                'title', COALESCE(p_row -> 'title', 'null'::jsonb)
            );
        WHEN 'business_proposals' THEN
            v_fields := pg_catalog.jsonb_build_object(
                'description', COALESCE(p_row -> 'description', 'null'::jsonb),
                'title', COALESCE(p_row -> 'title', 'null'::jsonb)
            );
        WHEN 'church_leaders' THEN
            v_fields := pg_catalog.jsonb_build_object(
                'bio', COALESCE(p_row -> 'bio', 'null'::jsonb),
                'name', COALESCE(p_row -> 'name', 'null'::jsonb),
                'role', COALESCE(p_row -> 'role', 'null'::jsonb)
            );
        WHEN 'business_proposals' THEN
            v_fields := pg_catalog.jsonb_build_object(
                'description', COALESCE(p_row -> 'description', 'null'::jsonb),
                'title', COALESCE(p_row -> 'title', 'null'::jsonb)
            );
        WHEN 'groups' THEN
            v_fields := pg_catalog.jsonb_build_object(
                'description', COALESCE(p_row -> 'description', 'null'::jsonb),
                'name', COALESCE(p_row -> 'name', 'null'::jsonb)
            );
        WHEN 'prayer_requests' THEN
            v_fields := pg_catalog.jsonb_build_object(
                'content', COALESCE(p_row -> 'content', 'null'::jsonb),
                'title', COALESCE(p_row -> 'title', 'null'::jsonb)
            );
        WHEN 'prayer_responses' THEN
            v_fields := pg_catalog.jsonb_build_object(
                'response_text', COALESCE(p_row -> 'response_text', 'null'::jsonb)
            );
        WHEN 'sermons' THEN
            v_fields := pg_catalog.jsonb_build_object(
                'description', COALESCE(p_row -> 'description', 'null'::jsonb),
                'title', COALESCE(p_row -> 'title', 'null'::jsonb)
            );
        WHEN 'programmes' THEN
            v_fields := pg_catalog.jsonb_build_object(
                'description', COALESCE(p_row -> 'description', 'null'::jsonb),
                'schedule_text', COALESCE(p_row -> 'schedule_text', 'null'::jsonb),
                'title', COALESCE(p_row -> 'title', 'null'::jsonb)
            );
        WHEN 'gallery_images' THEN
            v_fields := pg_catalog.jsonb_build_object(
                'caption', COALESCE(p_row -> 'caption', 'null'::jsonb)
            );
        WHEN 'volunteer_roster' THEN
            v_fields := pg_catalog.jsonb_build_object(
                'description', COALESCE(p_row -> 'description', 'null'::jsonb),
                'title', COALESCE(p_row -> 'title', 'null'::jsonb)
            );
        WHEN 'business_directory' THEN
            v_fields := pg_catalog.jsonb_build_object(
                'business_name', COALESCE(p_row -> 'business_name', 'null'::jsonb),
                'description', COALESCE(p_row -> 'description', 'null'::jsonb)
            );
        WHEN 'important_documents' THEN
            v_fields := pg_catalog.jsonb_build_object(
                'description', COALESCE(p_row -> 'description', 'null'::jsonb),
                'title', COALESCE(p_row -> 'title', 'null'::jsonb)
            );
        WHEN 'churches' THEN
            v_fields := pg_catalog.jsonb_build_object(
                'description', COALESCE(p_row -> 'description', 'null'::jsonb),
                'name', COALESCE(p_row -> 'name', 'null'::jsonb)
            );
        ELSE
            RAISE EXCEPTION 'This content area is not configured for moderation.'
                USING ERRCODE = '22023';
    END CASE;

    RETURN pg_catalog.jsonb_build_object(
        'target_table', p_target_table,
        'fields', v_fields
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_community_moderation_restriction(p_user_id uuid)
RETURNS timestamptz
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_until timestamptz;
BEGIN
    IF COALESCE(auth.role(), '') <> 'service_role' OR p_user_id IS NULL THEN
        RAISE EXCEPTION 'Service access is required.' USING ERRCODE = '42501';
    END IF;
    SELECT r.restricted_until INTO v_until
      FROM private.community_communication_restrictions AS r
     WHERE r.user_id = p_user_id
       AND r.restricted_until > pg_catalog.statement_timestamp();
    RETURN v_until;
END;
$function$;

CREATE OR REPLACE FUNCTION public.record_community_moderation_decision(
    p_user_id uuid,
    p_target_table text,
    p_payload jsonb,
    p_allowed boolean,
    p_categories text[] DEFAULT ARRAY[]::text[]
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_hash bytea;
    v_attempt_count integer := 0;
    v_restricted_until timestamptz;
    v_categories text[] := COALESCE(p_categories, ARRAY[]::text[]);
BEGIN
    IF COALESCE(auth.role(), '') <> 'service_role' THEN
        RAISE EXCEPTION 'Service access is required.' USING ERRCODE = '42501';
    END IF;
    IF p_user_id IS NULL OR p_allowed IS NULL OR p_target_table IS NULL OR p_target_table NOT IN (
        'messages','posts','comments','fellowship_stories','profiles','events',
        'community_needs','announcements','church_leaders','business_proposals','groups',
        'prayer_requests','prayer_responses','sermons','programmes','gallery_images','volunteer_roster',
        'business_directory','important_documents','churches'
    ) OR p_payload IS NULL THEN
        RAISE EXCEPTION 'Invalid moderation decision.' USING ERRCODE = '22023';
    END IF;

    v_hash := extensions.digest(
        private.community_moderation_payload(p_target_table, p_payload)::text,
        'sha256'
    );

    DELETE FROM private.community_moderation_passes
     WHERE expires_at <= pg_catalog.clock_timestamp();
    DELETE FROM private.community_moderation_events
     WHERE created_at < pg_catalog.clock_timestamp() - INTERVAL '90 days';

    IF p_allowed THEN
        INSERT INTO private.community_moderation_passes(user_id, target_table, payload_hash, expires_at)
        VALUES (p_user_id, p_target_table, v_hash, pg_catalog.clock_timestamp() + INTERVAL '2 minutes');
        RETURN pg_catalog.jsonb_build_object('allowed', true, 'restricted_until', NULL);
    END IF;

    INSERT INTO private.community_moderation_events(user_id, target_table, categories)
    VALUES (p_user_id, p_target_table, v_categories);

    SELECT pg_catalog.count(*)::integer
      INTO v_attempt_count
      FROM private.community_moderation_events AS e
     WHERE e.user_id = p_user_id
       AND e.created_at >= pg_catalog.clock_timestamp() - INTERVAL '7 days';

    IF v_attempt_count >= 3 THEN
        v_restricted_until := pg_catalog.clock_timestamp() + INTERVAL '24 hours';
        INSERT INTO private.community_communication_restrictions(
            user_id, restricted_until, updated_at
        ) VALUES (p_user_id, v_restricted_until, pg_catalog.clock_timestamp())
        ON CONFLICT (user_id) DO UPDATE
            SET restricted_until = GREATEST(
                    private.community_communication_restrictions.restricted_until,
                    EXCLUDED.restricted_until
                ),
                updated_at = EXCLUDED.updated_at;
    END IF;

    -- Keep the existing Super Admin moderation queue as the review avenue.
    -- Record metadata only; never copy the submitted text into the report.
    IF v_attempt_count IN (1, 3) THEN
        INSERT INTO public.violations(
            reporter_id, reported_user_id, reason, details, status
        ) VALUES (
            NULL,
            p_user_id,
            'Automated Community Standards',
            'A submission in the ' || p_target_table ||
            ' area was blocked by automated Community Standards review. Categories: ' ||
            pg_catalog.array_to_string(v_categories, ', ') ||
            '. Blocked attempts in the last seven days: ' || v_attempt_count || '.',
            'pending'
        );
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'allowed', false,
        'blocked_attempts_7d', v_attempt_count,
        'restriction_applied', v_attempt_count >= 3,
        'restricted_until', v_restricted_until
    );
END;
$function$;

CREATE OR REPLACE FUNCTION private.enforce_community_content_moderation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_payload jsonb;
    v_hash bytea;
    v_pass_id uuid;
    v_restricted_until timestamptz;
BEGIN
    -- Service-role server operations and database-owner maintenance remain
    -- trusted; ordinary authenticated browser writes must consume a pass.
    IF COALESCE(auth.role(), '') <> 'authenticated' OR v_user_id IS NULL THEN
        RETURN NEW;
    END IF;

    IF TG_OP = 'UPDATE'
       AND private.community_moderation_payload(TG_TABLE_NAME, pg_catalog.to_jsonb(NEW))
           = private.community_moderation_payload(TG_TABLE_NAME, pg_catalog.to_jsonb(OLD)) THEN
        RETURN NEW;
    END IF;

    SELECT r.restricted_until INTO v_restricted_until
      FROM private.community_communication_restrictions AS r
     WHERE r.user_id = v_user_id
       AND r.restricted_until > pg_catalog.clock_timestamp();

    IF v_restricted_until IS NOT NULL THEN
        RAISE EXCEPTION 'Messaging and community posting are temporarily paused on this account while a Community Standards review is pending.'
            USING ERRCODE = '42501';
    END IF;

    -- Structured voice notes and file references are not text content, but
    -- they still respect any active communication restriction above.
    IF TG_TABLE_NAME = 'messages'
       AND (
           COALESCE(pg_catalog.to_jsonb(NEW) ->> 'content', '') LIKE 'BMVOICE1:%'
           OR COALESCE(pg_catalog.to_jsonb(NEW) ->> 'content', '') LIKE 'BMATTACH1:%'
       ) THEN
        RETURN NEW;
    END IF;

    v_payload := private.community_moderation_payload(TG_TABLE_NAME, pg_catalog.to_jsonb(NEW));
    v_hash := extensions.digest(v_payload::text, 'sha256');

    SELECT p.id INTO v_pass_id
      FROM private.community_moderation_passes AS p
     WHERE p.user_id = v_user_id
       AND p.target_table = TG_TABLE_NAME
       AND p.payload_hash = v_hash
       AND p.expires_at > pg_catalog.clock_timestamp()
     ORDER BY p.created_at
     LIMIT 1
     FOR UPDATE;

    IF v_pass_id IS NULL THEN
        RAISE EXCEPTION 'This content must pass BelieversMeet Community Standards review before it can be published.'
            USING ERRCODE = '42501';
    END IF;

    DELETE FROM private.community_moderation_passes WHERE id = v_pass_id;
    RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.community_moderation_payload(text, jsonb)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.enforce_community_content_moderation()
    FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.get_community_moderation_restriction(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.record_community_moderation_decision(uuid, text, jsonb, boolean, text[])
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_community_moderation_restriction(uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.record_community_moderation_decision(uuid, text, jsonb, boolean, text[])
    TO service_role;

DROP TRIGGER IF EXISTS community_moderation_messages ON public.messages;
CREATE TRIGGER community_moderation_messages
    BEFORE INSERT OR UPDATE OF content ON public.messages
    FOR EACH ROW EXECUTE FUNCTION private.enforce_community_content_moderation();

DROP TRIGGER IF EXISTS community_moderation_posts ON public.posts;
CREATE TRIGGER community_moderation_posts
    BEFORE INSERT OR UPDATE OF content ON public.posts
    FOR EACH ROW EXECUTE FUNCTION private.enforce_community_content_moderation();

DROP TRIGGER IF EXISTS community_moderation_comments ON public.comments;
CREATE TRIGGER community_moderation_comments
    BEFORE INSERT OR UPDATE OF content ON public.comments
    FOR EACH ROW EXECUTE FUNCTION private.enforce_community_content_moderation();

DROP TRIGGER IF EXISTS community_moderation_stories ON public.fellowship_stories;
CREATE TRIGGER community_moderation_stories
    BEFORE INSERT OR UPDATE OF text_content, caption ON public.fellowship_stories
    FOR EACH ROW EXECUTE FUNCTION private.enforce_community_content_moderation();

DROP TRIGGER IF EXISTS community_moderation_profile_bio ON public.profiles;
CREATE TRIGGER community_moderation_profile_bio
    BEFORE INSERT OR UPDATE OF bio ON public.profiles
    FOR EACH ROW EXECUTE FUNCTION private.enforce_community_content_moderation();

DROP TRIGGER IF EXISTS community_moderation_events ON public.events;
CREATE TRIGGER community_moderation_events
    BEFORE INSERT OR UPDATE OF title, description ON public.events
    FOR EACH ROW EXECUTE FUNCTION private.enforce_community_content_moderation();

DROP TRIGGER IF EXISTS community_moderation_community_needs ON public.community_needs;
CREATE TRIGGER community_moderation_community_needs
    BEFORE INSERT OR UPDATE OF title, description ON public.community_needs
    FOR EACH ROW EXECUTE FUNCTION private.enforce_community_content_moderation();

DROP TRIGGER IF EXISTS community_moderation_announcements ON public.announcements;
CREATE TRIGGER community_moderation_announcements
    BEFORE INSERT OR UPDATE OF title, content ON public.announcements
    FOR EACH ROW EXECUTE FUNCTION private.enforce_community_content_moderation();

DROP TRIGGER IF EXISTS community_moderation_business_proposals ON public.business_proposals;
CREATE TRIGGER community_moderation_business_proposals
    BEFORE INSERT OR UPDATE OF title, description ON public.business_proposals
    FOR EACH ROW EXECUTE FUNCTION private.enforce_community_content_moderation();

DROP TRIGGER IF EXISTS community_moderation_church_leaders ON public.church_leaders;
CREATE TRIGGER community_moderation_church_leaders
    BEFORE INSERT OR UPDATE OF name, role, bio ON public.church_leaders
    FOR EACH ROW EXECUTE FUNCTION private.enforce_community_content_moderation();

DROP TRIGGER IF EXISTS community_moderation_groups ON public.groups;
CREATE TRIGGER community_moderation_groups
    BEFORE INSERT OR UPDATE OF name, description ON public.groups
    FOR EACH ROW EXECUTE FUNCTION private.enforce_community_content_moderation();

DROP TRIGGER IF EXISTS community_moderation_prayer_requests ON public.prayer_requests;
CREATE TRIGGER community_moderation_prayer_requests
    BEFORE INSERT OR UPDATE OF content, title ON public.prayer_requests
    FOR EACH ROW EXECUTE FUNCTION private.enforce_community_content_moderation();

DROP TRIGGER IF EXISTS community_moderation_prayer_responses ON public.prayer_responses;
CREATE TRIGGER community_moderation_prayer_responses
    BEFORE INSERT OR UPDATE OF response_text ON public.prayer_responses
    FOR EACH ROW EXECUTE FUNCTION private.enforce_community_content_moderation();

DROP TRIGGER IF EXISTS community_moderation_sermons ON public.sermons;
CREATE TRIGGER community_moderation_sermons
    BEFORE INSERT OR UPDATE OF title, description ON public.sermons
    FOR EACH ROW EXECUTE FUNCTION private.enforce_community_content_moderation();

DROP TRIGGER IF EXISTS community_moderation_programmes ON public.programmes;
CREATE TRIGGER community_moderation_programmes
    BEFORE INSERT OR UPDATE OF title, description, schedule_text ON public.programmes
    FOR EACH ROW EXECUTE FUNCTION private.enforce_community_content_moderation();

DROP TRIGGER IF EXISTS community_moderation_gallery_captions ON public.gallery_images;
CREATE TRIGGER community_moderation_gallery_captions
    BEFORE INSERT OR UPDATE OF caption ON public.gallery_images
    FOR EACH ROW EXECUTE FUNCTION private.enforce_community_content_moderation();

DROP TRIGGER IF EXISTS community_moderation_volunteer_roster ON public.volunteer_roster;
CREATE TRIGGER community_moderation_volunteer_roster
    BEFORE INSERT OR UPDATE OF title, description ON public.volunteer_roster
    FOR EACH ROW EXECUTE FUNCTION private.enforce_community_content_moderation();

DROP TRIGGER IF EXISTS community_moderation_business_directory ON public.business_directory;
CREATE TRIGGER community_moderation_business_directory
    BEFORE INSERT OR UPDATE OF business_name, description ON public.business_directory
    FOR EACH ROW EXECUTE FUNCTION private.enforce_community_content_moderation();

DROP TRIGGER IF EXISTS community_moderation_important_documents ON public.important_documents;
CREATE TRIGGER community_moderation_important_documents
    BEFORE INSERT OR UPDATE OF title, description ON public.important_documents
    FOR EACH ROW EXECUTE FUNCTION private.enforce_community_content_moderation();

DROP TRIGGER IF EXISTS community_moderation_churches ON public.churches;
CREATE TRIGGER community_moderation_churches
    BEFORE INSERT OR UPDATE OF name, description ON public.churches
    FOR EACH ROW EXECUTE FUNCTION private.enforce_community_content_moderation();

COMMIT;
