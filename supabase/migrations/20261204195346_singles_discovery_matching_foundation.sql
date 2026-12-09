-- BelieversMeet Singles Corner: Discovery, mutual interests and matches
-- Staging installation of the Singles Corner Discovery & Matching backend.
-- This installs the privacy-gated RPCs and private ledgers; it does NOT open discovery.
-- Discovery remains closed unless a current, published, operationally approved,
-- NON-DRAFT profile_discovery consent has been granted separately by the member.
-- Do not publish/approve a non-draft discovery document until privacy/legal review,
-- controller details, transfer safeguards, retention schedule and launch checklist are complete.
-- No direct member-to-member messaging or profile-photo display is implemented.

BEGIN;

CREATE SCHEMA IF NOT EXISTS private;

-- -----------------------------------------------------------------------------
-- Private member discovery settings and interaction ledgers
-- -----------------------------------------------------------------------------

CREATE TABLE private.singles_discovery_settings (
    user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    discovery_public_id uuid NOT NULL UNIQUE DEFAULT pg_catalog.gen_random_uuid(),
    discovery_enabled boolean NOT NULL DEFAULT false,
    visible_fields text[] NOT NULL DEFAULT ARRAY[]::text[],
    created_at timestamp with time zone NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamp with time zone NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT singles_discovery_fields_allowed_chk CHECK (
        visible_fields <@ ARRAY[
            'gender_identity',
            'relationship_intention',
            'bio',
            'occupation',
            'interests',
            'country_code',
            'region'
        ]::text[]
        AND pg_catalog.cardinality(visible_fields) <= 7
    )
);

CREATE TABLE private.singles_interactions (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    actor_user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    target_user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    action text NOT NULL,
    created_at timestamp with time zone NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamp with time zone NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT singles_interactions_no_self_chk CHECK (actor_user_id <> target_user_id),
    CONSTRAINT singles_interactions_action_chk CHECK (action IN ('like', 'pass')),
    CONSTRAINT singles_interactions_unique_pair UNIQUE (actor_user_id, target_user_id)
);

CREATE TABLE private.singles_matches (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    user_low_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    user_high_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    match_state text NOT NULL DEFAULT 'active',
    created_at timestamp with time zone NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    ended_at timestamp with time zone,
    ended_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    end_reason text,
    CONSTRAINT singles_matches_sorted_pair_chk CHECK (user_low_id < user_high_id),
    CONSTRAINT singles_matches_state_chk CHECK (match_state IN ('active', 'ended')),
    CONSTRAINT singles_matches_end_fields_chk CHECK (
        (match_state = 'active' AND ended_at IS NULL AND ended_by IS NULL AND end_reason IS NULL)
        OR
        (match_state = 'ended' AND ended_at IS NOT NULL AND end_reason IN ('unmatched', 'blocked'))
    ),
    CONSTRAINT singles_matches_unique_pair UNIQUE (user_low_id, user_high_id)
);

ALTER TABLE private.singles_discovery_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.singles_interactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.singles_matches ENABLE ROW LEVEL SECURITY;

CREATE INDEX singles_interactions_actor_recent_idx
    ON private.singles_interactions (actor_user_id, updated_at DESC);
CREATE INDEX singles_interactions_target_recent_idx
    ON private.singles_interactions (target_user_id, created_at DESC);
CREATE INDEX singles_matches_low_active_idx
    ON private.singles_matches (user_low_id, created_at DESC)
    WHERE match_state = 'active';
CREATE INDEX singles_matches_high_active_idx
    ON private.singles_matches (user_high_id, created_at DESC)
    WHERE match_state = 'active';

COMMENT ON TABLE private.singles_discovery_settings IS
'Private member opt-in and field-level visibility settings for Singles Corner discovery. No direct Data API access.';
COMMENT ON TABLE private.singles_interactions IS
'Private directional like/pass ledger for Singles Corner. No direct Data API access.';
COMMENT ON TABLE private.singles_matches IS
'Private reciprocal-like connection ledger for Singles Corner. No direct Data API access.';

REVOKE ALL ON TABLE
    private.singles_discovery_settings,
    private.singles_interactions,
    private.singles_matches
FROM PUBLIC, anon, authenticated, service_role;

-- -----------------------------------------------------------------------------
-- Private eligibility and pair-visibility helpers
-- -----------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION private.singles_has_live_discovery_consent(p_user_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT COALESCE(EXISTS (
        SELECT 1
        FROM (
            SELECT c.consent_action, c.document_version, c.document_sha256
            FROM public.singles_consents AS c
            WHERE c.user_id = p_user_id
              AND c.consent_type = 'profile_discovery'
            ORDER BY c.recorded_at DESC, c.id DESC
            LIMIT 1
        ) AS latest
        JOIN public.singles_consent_documents AS current_document
          ON current_document.consent_type = 'profile_discovery'
         AND current_document.document_version = latest.document_version
         AND current_document.document_sha256 = latest.document_sha256
         AND current_document.is_published IS TRUE
         AND current_document.is_current IS TRUE
        WHERE latest.consent_action = 'granted'
          AND latest.document_version !~* '-draft$'
          AND private.singles_consent_document_is_approved(
              'profile_discovery',
              latest.document_version,
              pg_catalog.btrim(latest.document_sha256::text)
          )
    ), false);
$function$;

CREATE OR REPLACE FUNCTION private.singles_is_discovery_eligible(p_user_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT COALESCE(
        p_user_id IS NOT NULL
        AND EXISTS (
            SELECT 1
            FROM public.singles_profiles AS sp
            JOIN public.profiles AS account ON account.id = sp.user_id
            JOIN public.singles_age_gate AS age_gate ON age_gate.user_id = sp.user_id
            JOIN private.singles_discovery_settings AS settings ON settings.user_id = sp.user_id
            WHERE sp.user_id = p_user_id
              AND sp.profile_status = 'active'
              AND sp.christian_declaration IS TRUE
              AND account.status = 'active'
              AND COALESCE(account.is_blocked, false) = false
              AND age_gate.date_of_birth <= (CURRENT_DATE - INTERVAL '18 years')::date
              AND settings.discovery_enabled IS TRUE
              AND public.singles_has_current_consents(sp.user_id)
              AND private.singles_has_live_discovery_consent(sp.user_id)
        ),
        false
    );
$function$;

CREATE OR REPLACE FUNCTION private.singles_mutual_preferences_allow(
    p_viewer_id uuid,
    p_target_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT COALESCE(EXISTS (
        SELECT 1
        FROM public.singles_profiles AS viewer
        JOIN public.singles_age_gate AS viewer_age ON viewer_age.user_id = viewer.user_id
        JOIN public.singles_profiles AS target ON target.user_id = p_target_id
        JOIN public.singles_age_gate AS target_age ON target_age.user_id = target.user_id
        LEFT JOIN public.singles_preferences AS viewer_pref ON viewer_pref.user_id = viewer.user_id
        LEFT JOIN public.singles_preferences AS target_pref ON target_pref.user_id = target.user_id
        WHERE viewer.user_id = p_viewer_id
          AND p_viewer_id <> p_target_id
          AND pg_catalog.date_part('year', pg_catalog.age(CURRENT_DATE, target_age.date_of_birth))::integer
              BETWEEN COALESCE(viewer_pref.minimum_age, 18) AND COALESCE(viewer_pref.maximum_age, 100)
          AND pg_catalog.date_part('year', pg_catalog.age(CURRENT_DATE, viewer_age.date_of_birth))::integer
              BETWEEN COALESCE(target_pref.minimum_age, 18) AND COALESCE(target_pref.maximum_age, 100)
          AND (
              COALESCE(pg_catalog.cardinality(viewer_pref.preferred_gender_identities), 0) = 0
              OR target.gender_identity = ANY(viewer_pref.preferred_gender_identities)
          )
          AND (
              COALESCE(pg_catalog.cardinality(target_pref.preferred_gender_identities), 0) = 0
              OR viewer.gender_identity = ANY(target_pref.preferred_gender_identities)
          )
          AND (
              COALESCE(pg_catalog.cardinality(viewer_pref.preferred_relationship_intentions), 0) = 0
              OR target.relationship_intention = ANY(viewer_pref.preferred_relationship_intentions)
          )
          AND (
              COALESCE(pg_catalog.cardinality(target_pref.preferred_relationship_intentions), 0) = 0
              OR viewer.relationship_intention = ANY(target_pref.preferred_relationship_intentions)
          )
          AND (viewer_pref.preferred_country_code IS NULL OR target.country_code = viewer_pref.preferred_country_code)
          AND (target_pref.preferred_country_code IS NULL OR viewer.country_code = target_pref.preferred_country_code)
          AND (
              viewer_pref.preferred_region IS NULL
              OR pg_catalog.lower(pg_catalog.btrim(target.region)) = pg_catalog.lower(pg_catalog.btrim(viewer_pref.preferred_region))
          )
          AND (
              target_pref.preferred_region IS NULL
              OR pg_catalog.lower(pg_catalog.btrim(viewer.region)) = pg_catalog.lower(pg_catalog.btrim(target_pref.preferred_region))
          )
          AND (
              viewer_pref.preferred_district IS NULL
              OR pg_catalog.lower(pg_catalog.btrim(target.district)) = pg_catalog.lower(pg_catalog.btrim(viewer_pref.preferred_district))
          )
          AND (
              target_pref.preferred_district IS NULL
              OR pg_catalog.lower(pg_catalog.btrim(viewer.district)) = pg_catalog.lower(pg_catalog.btrim(target_pref.preferred_district))
          )
    ), false);
$function$;

CREATE OR REPLACE FUNCTION private.singles_pair_is_discoverable(
    p_viewer_id uuid,
    p_target_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT COALESCE(
        p_viewer_id IS NOT NULL
        AND p_target_id IS NOT NULL
        AND p_viewer_id <> p_target_id
        AND private.singles_is_discovery_eligible(p_viewer_id)
        AND private.singles_is_discovery_eligible(p_target_id)
        AND private.singles_mutual_preferences_allow(p_viewer_id, p_target_id)
        AND NOT EXISTS (
            SELECT 1
            FROM public.singles_blocks AS block_row
            WHERE (block_row.blocker_user_id = p_viewer_id AND block_row.blocked_user_id = p_target_id)
               OR (block_row.blocker_user_id = p_target_id AND block_row.blocked_user_id = p_viewer_id)
        ),
        false
    );
$function$;

REVOKE ALL ON FUNCTION private.singles_has_live_discovery_consent(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.singles_is_discovery_eligible(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.singles_mutual_preferences_allow(uuid, uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.singles_pair_is_discoverable(uuid, uuid) FROM PUBLIC, anon, authenticated, service_role;

-- -----------------------------------------------------------------------------
-- Public authenticated RPCs
-- -----------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.get_singles_my_discovery_settings()
RETURNS TABLE(discovery_enabled boolean, visible_fields text[])
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT COALESCE(settings.discovery_enabled, false),
           COALESCE(settings.visible_fields, ARRAY[]::text[])
    FROM (SELECT v_user_id AS user_id) AS own_user
    LEFT JOIN private.singles_discovery_settings AS settings
      ON settings.user_id = own_user.user_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_singles_discovery_settings(
    p_discovery_enabled boolean,
    p_visible_fields text[]
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_fields text[] := COALESCE(p_visible_fields, ARRAY[]::text[]);
    v_account_status text;
    v_account_blocked boolean;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;
    IF p_discovery_enabled IS NULL THEN
        RAISE EXCEPTION 'Choose whether profile discovery is enabled.' USING ERRCODE = '22023';
    END IF;
    IF NOT (v_fields <@ ARRAY[
        'gender_identity', 'relationship_intention', 'bio', 'occupation',
        'interests', 'country_code', 'region'
    ]::text[])
       OR pg_catalog.cardinality(v_fields) > 7
       OR pg_catalog.cardinality(v_fields) <> (
           SELECT pg_catalog.count(DISTINCT item)::integer
           FROM pg_catalog.unnest(v_fields) AS item
       ) THEN
        RAISE EXCEPTION 'One or more discovery visibility fields are unsupported or duplicated.'
            USING ERRCODE = '22023';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.singles_profiles WHERE user_id = v_user_id
    ) THEN
        RAISE EXCEPTION 'Create a Singles profile before changing discovery settings.'
            USING ERRCODE = 'P0002';
    END IF;

    IF p_discovery_enabled THEN
        SELECT account.status, COALESCE(account.is_blocked, false)
          INTO v_account_status, v_account_blocked
          FROM public.profiles AS account
         WHERE account.id = v_user_id;

        IF NOT FOUND OR v_account_status <> 'active' OR v_account_blocked THEN
            RAISE EXCEPTION 'An active, unblocked BelieversMeet account is required.'
                USING ERRCODE = '42501';
        END IF;

        IF NOT EXISTS (
            SELECT 1
            FROM public.singles_profiles AS sp
            JOIN public.singles_age_gate AS age_gate ON age_gate.user_id = sp.user_id
            WHERE sp.user_id = v_user_id
              AND sp.profile_status = 'active'
              AND sp.christian_declaration IS TRUE
              AND age_gate.date_of_birth <= (CURRENT_DATE - INTERVAL '18 years')::date
              AND public.singles_has_current_consents(v_user_id)
              AND private.singles_has_live_discovery_consent(v_user_id)
        ) THEN
            RAISE EXCEPTION 'An adult active profile, four current core consents, positive faith declaration and current approved non-draft discovery consent are required to enable discovery.'
                USING ERRCODE = '42501';
        END IF;
    END IF;

    INSERT INTO private.singles_discovery_settings(user_id, discovery_enabled, visible_fields)
    VALUES (v_user_id, p_discovery_enabled, v_fields)
    ON CONFLICT (user_id) DO UPDATE
       SET discovery_enabled = EXCLUDED.discovery_enabled,
           visible_fields = EXCLUDED.visible_fields,
           updated_at = pg_catalog.clock_timestamp();
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_singles_discovery_profiles(
    p_limit integer DEFAULT 20,
    p_offset integer DEFAULT 0
)
RETURNS TABLE(
    discovery_id uuid,
    display_name text,
    age integer,
    gender_identity text,
    relationship_intention text,
    bio text,
    occupation text,
    interests text[],
    country_code text,
    region text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;
    IF p_limit IS NULL OR p_limit < 1 OR p_limit > 30
       OR p_offset IS NULL OR p_offset < 0 OR p_offset > 10000 THEN
        RAISE EXCEPTION 'Discovery page size or offset is outside the permitted range.' USING ERRCODE = '22023';
    END IF;
    IF NOT private.singles_is_discovery_eligible(v_user_id) THEN
        RAISE EXCEPTION 'Your active profile, four core consents, age attestation, faith declaration and separate current non-draft discovery consent are required to browse Singles Corner.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT
        target_settings.discovery_public_id,
        target.display_name,
        pg_catalog.date_part('year', pg_catalog.age(CURRENT_DATE, target_age.date_of_birth))::integer,
        CASE WHEN 'gender_identity' = ANY(target_settings.visible_fields) THEN target.gender_identity END,
        CASE WHEN 'relationship_intention' = ANY(target_settings.visible_fields) THEN target.relationship_intention END,
        CASE WHEN 'bio' = ANY(target_settings.visible_fields) THEN target.bio END,
        CASE WHEN 'occupation' = ANY(target_settings.visible_fields) THEN target.occupation END,
        CASE WHEN 'interests' = ANY(target_settings.visible_fields) THEN target.interests END,
        CASE WHEN 'country_code' = ANY(target_settings.visible_fields) THEN target.country_code END,
        CASE WHEN 'region' = ANY(target_settings.visible_fields) THEN target.region END
    FROM public.singles_profiles AS target
    JOIN public.singles_age_gate AS target_age ON target_age.user_id = target.user_id
    JOIN private.singles_discovery_settings AS target_settings ON target_settings.user_id = target.user_id
    WHERE private.singles_pair_is_discoverable(v_user_id, target.user_id)
      AND NOT EXISTS (
          SELECT 1 FROM private.singles_interactions AS interaction
          WHERE interaction.actor_user_id = v_user_id
            AND interaction.target_user_id = target.user_id
      )
      AND NOT EXISTS (
          SELECT 1 FROM private.singles_matches AS match_row
          WHERE match_row.user_low_id = LEAST(v_user_id, target.user_id)
            AND match_row.user_high_id = GREATEST(v_user_id, target.user_id)
      )
    ORDER BY target.created_at DESC, target_settings.discovery_public_id
    LIMIT p_limit OFFSET p_offset;
END;
$function$;

CREATE OR REPLACE FUNCTION public.record_singles_interest(
    p_discovery_id uuid,
    p_action text
)
RETURNS TABLE(is_match boolean, match_id uuid)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_target_id uuid;
    v_match_id uuid;
    v_reverse_like boolean := false;
    v_recent_actions integer;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;
    IF p_action IS NULL OR p_action NOT IN ('like', 'pass') THEN
        RAISE EXCEPTION 'Choose like or pass.' USING ERRCODE = '22023';
    END IF;
    IF NOT private.singles_is_discovery_eligible(v_user_id) THEN
        RAISE EXCEPTION 'Your account and Singles profile are not eligible for discovery actions.' USING ERRCODE = '42501';
    END IF;

    SELECT settings.user_id
      INTO v_target_id
      FROM private.singles_discovery_settings AS settings
     WHERE settings.discovery_public_id = p_discovery_id
       AND settings.discovery_enabled IS TRUE;

    IF NOT FOUND OR v_target_id = v_user_id THEN
        RAISE EXCEPTION 'This profile is no longer available for discovery.' USING ERRCODE = '42501';
    END IF;

    -- Serialize likes and blocks for this pair. Recheck eligibility only after
    -- acquiring the lock so a concurrent block cannot race a new like.
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(
            LEAST(v_user_id::text, v_target_id::text) || ':' || GREATEST(v_user_id::text, v_target_id::text),
            0
        )
    );

    IF NOT private.singles_pair_is_discoverable(v_user_id, v_target_id) THEN
        RAISE EXCEPTION 'This profile is no longer available for discovery.' USING ERRCODE = '42501';
    END IF;

    IF EXISTS (
        SELECT 1 FROM private.singles_matches AS match_row
        WHERE match_row.user_low_id = LEAST(v_user_id, v_target_id)
          AND match_row.user_high_id = GREATEST(v_user_id, v_target_id)
    ) THEN
        RAISE EXCEPTION 'A connection already exists or was previously ended.' USING ERRCODE = '42501';
    END IF;

    SELECT pg_catalog.count(*)::integer
      INTO v_recent_actions
      FROM private.singles_interactions AS interaction
     WHERE interaction.actor_user_id = v_user_id
       AND interaction.updated_at >= pg_catalog.clock_timestamp() - INTERVAL '24 hours';

    IF v_recent_actions >= 100 THEN
        RAISE EXCEPTION 'You have reached the limit of 100 distinct profile decisions in a rolling 24-hour window. Try again later.' USING ERRCODE = 'P0001';
    END IF;

    INSERT INTO private.singles_interactions(actor_user_id, target_user_id, action)
    VALUES (v_user_id, v_target_id, p_action)
    ON CONFLICT (actor_user_id, target_user_id) DO UPDATE
       SET action = EXCLUDED.action,
           updated_at = pg_catalog.clock_timestamp();

    IF p_action = 'like' THEN
        SELECT EXISTS (
            SELECT 1 FROM private.singles_interactions AS reverse_action
            WHERE reverse_action.actor_user_id = v_target_id
              AND reverse_action.target_user_id = v_user_id
              AND reverse_action.action = 'like'
        ) INTO v_reverse_like;

        IF v_reverse_like THEN
            INSERT INTO private.singles_matches(user_low_id, user_high_id)
            VALUES (LEAST(v_user_id, v_target_id), GREATEST(v_user_id, v_target_id))
            ON CONFLICT (user_low_id, user_high_id) DO NOTHING;

            SELECT match_row.id
              INTO v_match_id
              FROM private.singles_matches AS match_row
             WHERE match_row.user_low_id = LEAST(v_user_id, v_target_id)
               AND match_row.user_high_id = GREATEST(v_user_id, v_target_id)
               AND match_row.match_state = 'active';
        END IF;
    END IF;

    RETURN QUERY SELECT (v_match_id IS NOT NULL), v_match_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_singles_matches()
RETURNS TABLE(
    match_id uuid,
    discovery_id uuid,
    display_name text,
    age integer,
    gender_identity text,
    relationship_intention text,
    bio text,
    occupation text,
    interests text[],
    country_code text,
    region text,
    matched_at timestamp with time zone
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT
        match_row.id,
        discovery_settings.discovery_public_id,
        other_profile.display_name,
        pg_catalog.date_part('year', pg_catalog.age(CURRENT_DATE, other_age.date_of_birth))::integer,
        CASE WHEN 'gender_identity' = ANY(discovery_settings.visible_fields) THEN other_profile.gender_identity END,
        CASE WHEN 'relationship_intention' = ANY(discovery_settings.visible_fields) THEN other_profile.relationship_intention END,
        CASE WHEN 'bio' = ANY(discovery_settings.visible_fields) THEN other_profile.bio END,
        CASE WHEN 'occupation' = ANY(discovery_settings.visible_fields) THEN other_profile.occupation END,
        CASE WHEN 'interests' = ANY(discovery_settings.visible_fields) THEN other_profile.interests END,
        CASE WHEN 'country_code' = ANY(discovery_settings.visible_fields) THEN other_profile.country_code END,
        CASE WHEN 'region' = ANY(discovery_settings.visible_fields) THEN other_profile.region END,
        match_row.created_at
    FROM private.singles_matches AS match_row
    JOIN public.singles_profiles AS other_profile
      ON other_profile.user_id = CASE
          WHEN match_row.user_low_id = v_user_id THEN match_row.user_high_id
          ELSE match_row.user_low_id
      END
    JOIN public.singles_age_gate AS other_age ON other_age.user_id = other_profile.user_id
    JOIN private.singles_discovery_settings AS discovery_settings ON discovery_settings.user_id = other_profile.user_id
    WHERE match_row.match_state = 'active'
      AND (match_row.user_low_id = v_user_id OR match_row.user_high_id = v_user_id)
      AND private.singles_is_discovery_eligible(v_user_id)
      AND private.singles_is_discovery_eligible(other_profile.user_id)
      AND NOT EXISTS (
          SELECT 1
          FROM public.singles_blocks AS block_row
          WHERE (block_row.blocker_user_id = v_user_id AND block_row.blocked_user_id = other_profile.user_id)
             OR (block_row.blocker_user_id = other_profile.user_id AND block_row.blocked_user_id = v_user_id)
      )
    ORDER BY match_row.created_at DESC;
END;
$function$;

CREATE OR REPLACE FUNCTION public.end_singles_match(p_match_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    UPDATE private.singles_matches
       SET match_state = 'ended',
           ended_at = pg_catalog.clock_timestamp(),
           ended_by = v_user_id,
           end_reason = 'unmatched'
     WHERE id = p_match_id
       AND match_state = 'active'
       AND (user_low_id = v_user_id OR user_high_id = v_user_id);

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Active connection not found.' USING ERRCODE = 'P0002';
    END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.block_singles_member(p_discovery_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_target_id uuid;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    SELECT settings.user_id
      INTO v_target_id
      FROM private.singles_discovery_settings AS settings
     WHERE settings.discovery_public_id = p_discovery_id;

    IF NOT FOUND OR v_target_id = v_user_id THEN
        RAISE EXCEPTION 'Member could not be blocked.' USING ERRCODE = 'P0002';
    END IF;

    -- Use the same pair lock as record_singles_interest so a concurrent like
    -- cannot slip through while a block is being committed.
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(
            LEAST(v_user_id::text, v_target_id::text) || ':' || GREATEST(v_user_id::text, v_target_id::text),
            0
        )
    );

    INSERT INTO public.singles_blocks(blocker_user_id, blocked_user_id)
    VALUES (v_user_id, v_target_id)
    ON CONFLICT (blocker_user_id, blocked_user_id) DO NOTHING;

    UPDATE private.singles_matches
       SET match_state = 'ended',
           ended_at = pg_catalog.clock_timestamp(),
           ended_by = v_user_id,
           end_reason = 'blocked'
     WHERE match_state = 'active'
       AND user_low_id = LEAST(v_user_id, v_target_id)
       AND user_high_id = GREATEST(v_user_id, v_target_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.report_singles_member(
    p_discovery_id uuid,
    p_reason text,
    p_details text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_target_id uuid;
    v_report_id uuid;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;
    IF p_reason IS NULL OR p_reason NOT IN (
        'fake_profile', 'underage_concern', 'harassment',
        'scam_or_financial_request', 'inappropriate_content', 'other'
    ) THEN
        RAISE EXCEPTION 'Choose a valid report reason.' USING ERRCODE = '22023';
    END IF;
    IF p_details IS NOT NULL AND pg_catalog.length(p_details) > 3000 THEN
        RAISE EXCEPTION 'Report details must be 3000 characters or fewer.' USING ERRCODE = '22023';
    END IF;

    SELECT settings.user_id
      INTO v_target_id
      FROM private.singles_discovery_settings AS settings
     WHERE settings.discovery_public_id = p_discovery_id;

    IF NOT FOUND OR v_target_id = v_user_id THEN
        RAISE EXCEPTION 'Member could not be reported.' USING ERRCODE = 'P0002';
    END IF;

    INSERT INTO public.singles_reports(reporter_user_id, reported_user_id, reason, details)
    VALUES (v_user_id, v_target_id, p_reason, NULLIF(pg_catalog.btrim(p_details), ''))
    RETURNING id INTO v_report_id;

    RETURN v_report_id;
END;
$function$;

-- -----------------------------------------------------------------------------
-- Automatically hide profiles when consent, profile or account eligibility ends
-- -----------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION private.singles_disable_discovery_on_consent_withdrawal()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF NEW.consent_type = 'profile_discovery' AND NEW.consent_action = 'withdrawn' THEN
        UPDATE private.singles_discovery_settings
           SET discovery_enabled = false,
               updated_at = pg_catalog.clock_timestamp()
         WHERE user_id = NEW.user_id
           AND discovery_enabled IS TRUE;
    END IF;
    RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS singles_disable_discovery_after_consent_withdrawal ON public.singles_consents;
CREATE TRIGGER singles_disable_discovery_after_consent_withdrawal
AFTER INSERT ON public.singles_consents
FOR EACH ROW
EXECUTE FUNCTION private.singles_disable_discovery_on_consent_withdrawal();

CREATE OR REPLACE FUNCTION private.singles_disable_discovery_on_profile_inactive()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    UPDATE private.singles_discovery_settings
       SET discovery_enabled = false,
           updated_at = pg_catalog.clock_timestamp()
     WHERE user_id = NEW.user_id
       AND discovery_enabled IS TRUE;
    RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS singles_disable_discovery_after_profile_inactive ON public.singles_profiles;
CREATE TRIGGER singles_disable_discovery_after_profile_inactive
AFTER UPDATE OF profile_status ON public.singles_profiles
FOR EACH ROW
WHEN (OLD.profile_status = 'active' AND NEW.profile_status <> 'active')
EXECUTE FUNCTION private.singles_disable_discovery_on_profile_inactive();

CREATE OR REPLACE FUNCTION private.singles_disable_discovery_on_account_ineligible()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    UPDATE private.singles_discovery_settings
       SET discovery_enabled = false,
           updated_at = pg_catalog.clock_timestamp()
     WHERE user_id = NEW.id
       AND discovery_enabled IS TRUE;
    RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS singles_disable_discovery_after_account_ineligible ON public.profiles;
CREATE TRIGGER singles_disable_discovery_after_account_ineligible
AFTER UPDATE OF status, is_blocked ON public.profiles
FOR EACH ROW
WHEN (NEW.status IS DISTINCT FROM 'active' OR NEW.is_blocked IS TRUE)
EXECUTE FUNCTION private.singles_disable_discovery_on_account_ineligible();

-- -----------------------------------------------------------------------------
-- Tight function/table privileges: browser may call RPCs, not read ledgers
-- -----------------------------------------------------------------------------

REVOKE ALL ON FUNCTION private.singles_disable_discovery_on_consent_withdrawal() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.singles_disable_discovery_on_profile_inactive() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.singles_disable_discovery_on_account_ineligible() FROM PUBLIC, anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.get_singles_my_discovery_settings() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.set_singles_discovery_settings(boolean, text[]) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.get_singles_discovery_profiles(integer, integer) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.record_singles_interest(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.list_my_singles_matches() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.end_singles_match(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.block_singles_member(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.report_singles_member(uuid, text, text) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.get_singles_my_discovery_settings() TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_singles_discovery_settings(boolean, text[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_singles_discovery_profiles(integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.record_singles_interest(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_singles_matches() TO authenticated;
GRANT EXECUTE ON FUNCTION public.end_singles_match(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.block_singles_member(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.report_singles_member(uuid, text, text) TO authenticated;

COMMENT ON FUNCTION public.get_singles_discovery_profiles(integer, integer) IS
'Authenticated Singles discovery feed. Returns only display name, calculated age and explicitly selected optional fields for eligible mutually compatible members. Never returns DOB, account identifiers, contact details, church membership, district, faith declaration or photos.';
COMMENT ON FUNCTION public.record_singles_interest(uuid, text) IS
'Authenticated like/pass action. A match is created only for reciprocal likes after rechecking both members'' eligibility, mutual preferences and blocks.';
COMMENT ON FUNCTION public.list_my_singles_matches() IS
'Lists active reciprocal-like connections for the authenticated member using the same discovery eligibility and field-level visibility checks.';

COMMIT;
