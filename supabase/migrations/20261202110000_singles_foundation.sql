-- BelieversMeet Singles Corner — Tranche 1 foundation
-- REVIEW DRAFT ONLY. Do not execute until the Staging preflight and full SQL review pass.
-- Target: BelieversMeet-Staging only.
-- This migration intentionally does not modify public.profiles or existing storage buckets.

BEGIN;

-- -----------------------------------------------------------------------------
-- 1. Adult age gate (self-declared DOB, checked before any Singles consent).
-- The date of birth is stored once in a private, owner-readable table; direct
-- writes are denied and the authenticated RPC validates adulthood.
-- -----------------------------------------------------------------------------
CREATE TABLE public.singles_age_gate (
    user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    date_of_birth date NOT NULL,
    attested_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

ALTER TABLE public.singles_age_gate ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.singles_age_gate FROM PUBLIC, anon, authenticated;

GRANT SELECT ON TABLE public.singles_age_gate TO authenticated;

CREATE POLICY singles_age_gate_select_own
    ON public.singles_age_gate FOR SELECT TO authenticated
    USING (user_id = (SELECT auth.uid()));

-- -----------------------------------------------------------------------------
-- 2. Append-only consent history
-- -----------------------------------------------------------------------------
-- Verify that pgcrypto is installed in the schema used by this migration.
DO $precondition$
BEGIN
    IF pg_catalog.to_regprocedure('extensions.digest(bytea,text)') IS NULL THEN
        RAISE EXCEPTION 'Required pgcrypto function extensions.digest(bytea,text) is unavailable. Install pgcrypto in the extensions schema before applying Singles Foundation.';
    END IF;
END;
$precondition$;

CREATE TABLE public.singles_consent_documents (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    consent_type text NOT NULL CHECK (consent_type IN (
        'singles_participation',
        'profile_discovery',
        'faith_data_processing',
        'profile_photos_processing',
        'terms_acceptance',
        'privacy_notice'
    )),
    document_version text NOT NULL CHECK (
        document_version ~ '[^[:space:]]'
        AND length(btrim(document_version)) BETWEEN 1 AND 80
    ),
    document_title text NOT NULL CHECK (
        document_title ~ '[^[:space:]]'
        AND length(btrim(document_title)) BETWEEN 1 AND 160
    ),
    document_body text NOT NULL CHECK (
        document_body ~ '[^[:space:]]'
        AND length(btrim(document_body)) BETWEEN 1 AND 100000
    ),
    document_sha256 character(64) NOT NULL CHECK (document_sha256 ~ '^[0-9a-f]{64}$'),
    is_published boolean NOT NULL DEFAULT false,
    is_current boolean NOT NULL DEFAULT false,
    published_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT singles_consent_documents_version_unique UNIQUE (consent_type, document_version),
    CONSTRAINT singles_consent_documents_published_timestamp_check CHECK (
        is_published = (published_at IS NOT NULL)
    ),
    CONSTRAINT singles_consent_documents_current_is_published_check CHECK (
        is_current = false OR is_published = true
    )
);

-- The database verifies each supplied SHA-256 value against the exact UTF-8
-- document body. A well-formed 64-character string alone is not sufficient.
CREATE OR REPLACE FUNCTION public.singles_guard_consent_document_hash()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_expected_sha256 text;
BEGIN
    v_expected_sha256 := pg_catalog.encode(
        extensions.digest(
            pg_catalog.convert_to(NEW.document_body, 'UTF8'),
            'sha256'
        ),
        'hex'
    );

    IF pg_catalog.btrim(NEW.document_sha256::text) IS DISTINCT FROM v_expected_sha256 THEN
        RAISE EXCEPTION 'Consent document SHA-256 does not match its UTF-8 document body.'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.singles_guard_consent_document_hash() OWNER TO postgres;

REVOKE ALL ON FUNCTION public.singles_guard_consent_document_hash()
    FROM PUBLIC, anon, authenticated;

CREATE TRIGGER singles_consent_documents_hash_integrity
    BEFORE INSERT OR UPDATE ON public.singles_consent_documents
    FOR EACH ROW EXECUTE FUNCTION public.singles_guard_consent_document_hash();

CREATE UNIQUE INDEX singles_consent_documents_one_current_idx
    ON public.singles_consent_documents (consent_type)
    WHERE is_published = true AND is_current = true;

ALTER TABLE public.singles_consent_documents ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.singles_consent_documents FROM PUBLIC, anon, authenticated;

GRANT SELECT ON TABLE public.singles_consent_documents TO authenticated;

CREATE OR REPLACE FUNCTION public.singles_guard_consent_document_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF TG_OP = 'DELETE' THEN
        IF OLD.published_at IS NOT NULL THEN
            RAISE EXCEPTION 'A consent document version that has been published cannot be deleted.'
                USING ERRCODE = '42501';
        END IF;
        RETURN OLD;
    END IF;

    IF OLD.published_at IS NOT NULL AND (
        NEW.consent_type IS DISTINCT FROM OLD.consent_type
        OR NEW.document_version IS DISTINCT FROM OLD.document_version
        OR NEW.document_title IS DISTINCT FROM OLD.document_title
        OR NEW.document_body IS DISTINCT FROM OLD.document_body
        OR NEW.document_sha256 IS DISTINCT FROM OLD.document_sha256
        OR NEW.published_at IS DISTINCT FROM OLD.published_at
        OR NEW.is_published IS DISTINCT FROM OLD.is_published
    ) THEN
        RAISE EXCEPTION 'Published consent document content and identity are immutable; publish a new version instead.'
            USING ERRCODE = '42501';
    END IF;

    -- A retired published version cannot become current again. Otherwise an
    -- old grant could silently become valid again without fresh user consent.
    IF OLD.published_at IS NOT NULL
       AND OLD.is_current = false
       AND NEW.is_current = true THEN
        RAISE EXCEPTION 'A retired consent document version cannot be reactivated; publish a new version and collect fresh consent.'
            USING ERRCODE = '42501';
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.singles_guard_consent_document_mutation() OWNER TO postgres;

REVOKE ALL ON FUNCTION public.singles_guard_consent_document_mutation()
    FROM PUBLIC, anon, authenticated;

CREATE TRIGGER singles_consent_documents_immutable_content
    BEFORE UPDATE OR DELETE ON public.singles_consent_documents
    FOR EACH ROW EXECUTE FUNCTION public.singles_guard_consent_document_mutation();

CREATE POLICY singles_consent_documents_read_published
    ON public.singles_consent_documents FOR SELECT TO authenticated
    USING (is_published = true);

-- The catalogue is managed server-side by the Singles legal/content operator.
-- Authenticated users can read published versions but cannot publish or edit them.

CREATE TABLE public.singles_consents (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    consent_type text NOT NULL CHECK (consent_type IN (
        'singles_participation',
        'profile_discovery',
        'faith_data_processing',
        'profile_photos_processing',
        'terms_acceptance',
        'privacy_notice'
    )),
    consent_action text NOT NULL CHECK (consent_action IN ('granted', 'withdrawn')),
    document_version text NOT NULL CHECK (
        document_version ~ '[^[:space:]]'
        AND length(btrim(document_version)) BETWEEN 1 AND 80
    ),
    document_sha256 character(64) NOT NULL CHECK (document_sha256 ~ '^[0-9a-f]{64}$'),
    recorded_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT singles_consents_document_fk
        FOREIGN KEY (consent_type, document_version)
        REFERENCES public.singles_consent_documents (consent_type, document_version)
        ON UPDATE RESTRICT ON DELETE RESTRICT
);

CREATE INDEX singles_consents_user_latest_idx
    ON public.singles_consents (user_id, consent_type, recorded_at DESC, id DESC);

ALTER TABLE public.singles_consents ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.singles_consents FROM PUBLIC, anon, authenticated;

GRANT SELECT ON TABLE public.singles_consents TO authenticated;

CREATE POLICY singles_consents_select_own
    ON public.singles_consents
    FOR SELECT TO authenticated
    USING (user_id = (SELECT auth.uid()));

-- -----------------------------------------------------------------------------
-- 2. Private Singles profile. DOB remains in the separate owner-only age-gate table.
-- Faith identity is an explicit user declaration; it is never inferred from
-- public.profiles.church_id or church membership.
-- -----------------------------------------------------------------------------
CREATE TABLE public.singles_profiles (
    user_id uuid PRIMARY KEY REFERENCES public.singles_age_gate(user_id) ON DELETE CASCADE,
    display_name text NOT NULL CHECK (
        display_name ~ '[^[:space:]]'
        AND length(btrim(display_name)) BETWEEN 2 AND 60
    ),
    gender_identity text NOT NULL CHECK (gender_identity IN (
        'man', 'woman', 'non_binary', 'self_described', 'prefer_not_to_say'
    )),
    relationship_intention text NOT NULL CHECK (relationship_intention IN (
        'marriage', 'serious_relationship', 'friendship_first'
    )),
    christian_declaration boolean NOT NULL DEFAULT false,
    bio text CHECK (bio IS NULL OR length(bio) <= 600),
    occupation text CHECK (occupation IS NULL OR length(occupation) <= 100),
    interests text[] NOT NULL DEFAULT ARRAY[]::text[]
        CHECK (cardinality(interests) <= 20),
    country_code character(2) NOT NULL DEFAULT 'UG'
        CHECK (country_code ~ '^[A-Z]{2}$'),
    region text CHECK (region IS NULL OR length(region) <= 100),
    district text CHECK (district IS NULL OR length(district) <= 100),
    profile_status text NOT NULL DEFAULT 'draft'
        CHECK (profile_status IN ('draft', 'active', 'paused', 'under_review', 'suspended')),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

CREATE OR REPLACE FUNCTION public.record_singles_age_gate(p_date_of_birth date)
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

    IF p_date_of_birth IS NULL
       OR p_date_of_birth > (CURRENT_DATE - INTERVAL '18 years')::date THEN
        RAISE EXCEPTION 'Singles Corner is available only to adults aged 18 and above.'
            USING ERRCODE = '22023';
    END IF;

    INSERT INTO public.singles_age_gate AS existing_age_gate (user_id, date_of_birth)
    VALUES (v_user_id, p_date_of_birth)
    ON CONFLICT (user_id) DO UPDATE
       SET date_of_birth = EXCLUDED.date_of_birth,
           attested_at = pg_catalog.clock_timestamp(),
           updated_at = pg_catalog.clock_timestamp()
     WHERE NOT EXISTS (
         SELECT 1 FROM public.singles_profiles AS existing_profile
         WHERE existing_profile.user_id = v_user_id
     ) OR existing_age_gate.date_of_birth = EXCLUDED.date_of_birth;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Date of birth cannot be changed after a Singles profile has been created. Contact support for a verified correction.'
            USING ERRCODE = '42501';
    END IF;
END;
$function$;

ALTER FUNCTION public.record_singles_age_gate(date) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.record_singles_age_gate(date)
    FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.record_singles_age_gate(date)
    TO authenticated;

CREATE INDEX singles_profiles_active_location_idx
    ON public.singles_profiles (country_code, region, district)
    WHERE profile_status = 'active';

ALTER TABLE public.singles_profiles ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.singles_profiles FROM PUBLIC, anon, authenticated;

GRANT SELECT ON TABLE public.singles_profiles TO authenticated;

GRANT INSERT (
    user_id, display_name, gender_identity,
    relationship_intention, christian_declaration, bio, occupation,
    interests, country_code, region, district
) ON public.singles_profiles TO authenticated;

GRANT UPDATE (
    display_name, gender_identity, relationship_intention,
    christian_declaration, bio, occupation, interests,
    country_code, region, district
) ON public.singles_profiles TO authenticated;

CREATE POLICY singles_profiles_select_own
    ON public.singles_profiles
    FOR SELECT TO authenticated
    USING (user_id = (SELECT auth.uid()));

CREATE POLICY singles_profiles_insert_own_draft
    ON public.singles_profiles
    FOR INSERT TO authenticated
    WITH CHECK (
        user_id = (SELECT auth.uid())
        AND profile_status = 'draft'
    );

CREATE POLICY singles_profiles_update_own
    ON public.singles_profiles
    FOR UPDATE TO authenticated
    USING (user_id = (SELECT auth.uid()))
    WITH CHECK (user_id = (SELECT auth.uid()));

-- -----------------------------------------------------------------------------
-- 3. Private discovery preferences
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.singles_touch_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    NEW.updated_at := pg_catalog.clock_timestamp();
    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.singles_touch_updated_at() OWNER TO postgres;

REVOKE ALL ON FUNCTION public.singles_touch_updated_at()
    FROM PUBLIC, anon, authenticated;

CREATE TABLE public.singles_preferences (
    user_id uuid PRIMARY KEY REFERENCES public.singles_profiles(user_id) ON DELETE CASCADE,
    minimum_age smallint NOT NULL DEFAULT 18 CHECK (minimum_age BETWEEN 18 AND 100),
    maximum_age smallint NOT NULL DEFAULT 99 CHECK (maximum_age BETWEEN 18 AND 100),
    preferred_gender_identities text[] NOT NULL DEFAULT ARRAY[]::text[]
        CHECK (
            cardinality(preferred_gender_identities) <= 5
            AND preferred_gender_identities <@ ARRAY[
                'man', 'woman', 'non_binary', 'self_described', 'prefer_not_to_say'
            ]::text[]
        ),
    preferred_relationship_intentions text[] NOT NULL DEFAULT ARRAY[]::text[]
        CHECK (
            cardinality(preferred_relationship_intentions) <= 3
            AND preferred_relationship_intentions <@ ARRAY[
                'marriage', 'serious_relationship', 'friendship_first'
            ]::text[]
        ),
    preferred_country_code character(2),
    preferred_region text CHECK (preferred_region IS NULL OR length(preferred_region) <= 100),
    preferred_district text CHECK (preferred_district IS NULL OR length(preferred_district) <= 100),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT singles_preferences_age_range_check CHECK (minimum_age <= maximum_age),
    CONSTRAINT singles_preferences_country_check CHECK (
        preferred_country_code IS NULL OR preferred_country_code ~ '^[A-Z]{2}$'
    )
);

ALTER TABLE public.singles_preferences ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.singles_preferences FROM PUBLIC, anon, authenticated;

GRANT SELECT ON TABLE public.singles_preferences TO authenticated;

GRANT INSERT (
    user_id, minimum_age, maximum_age, preferred_gender_identities,
    preferred_relationship_intentions, preferred_country_code,
    preferred_region, preferred_district
) ON public.singles_preferences TO authenticated;

GRANT UPDATE (
    minimum_age, maximum_age, preferred_gender_identities,
    preferred_relationship_intentions, preferred_country_code,
    preferred_region, preferred_district
) ON public.singles_preferences TO authenticated;

CREATE POLICY singles_preferences_select_own
    ON public.singles_preferences
    FOR SELECT TO authenticated
    USING (user_id = (SELECT auth.uid()));

CREATE POLICY singles_preferences_insert_own
    ON public.singles_preferences
    FOR INSERT TO authenticated
    WITH CHECK (user_id = (SELECT auth.uid()));

CREATE POLICY singles_preferences_update_own
    ON public.singles_preferences
    FOR UPDATE TO authenticated
    USING (user_id = (SELECT auth.uid()))
    WITH CHECK (user_id = (SELECT auth.uid()));

CREATE TRIGGER singles_preferences_touch_updated_at
    BEFORE UPDATE ON public.singles_preferences
    FOR EACH ROW EXECUTE FUNCTION public.singles_touch_updated_at();

-- -----------------------------------------------------------------------------
-- 4. Blocks and safety reports
-- -----------------------------------------------------------------------------
CREATE TABLE public.singles_blocks (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    blocker_user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    blocked_user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT singles_blocks_no_self_block CHECK (blocker_user_id <> blocked_user_id),
    CONSTRAINT singles_blocks_unique_pair UNIQUE (blocker_user_id, blocked_user_id)
);

CREATE INDEX singles_blocks_blocked_user_idx
    ON public.singles_blocks (blocked_user_id, blocker_user_id);

ALTER TABLE public.singles_blocks ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.singles_blocks FROM PUBLIC, anon, authenticated;

GRANT SELECT, DELETE ON TABLE public.singles_blocks TO authenticated;

GRANT INSERT (blocker_user_id, blocked_user_id) ON public.singles_blocks TO authenticated;

CREATE POLICY singles_blocks_select_own
    ON public.singles_blocks FOR SELECT TO authenticated
    USING (blocker_user_id = (SELECT auth.uid()));

CREATE POLICY singles_blocks_insert_own
    ON public.singles_blocks FOR INSERT TO authenticated
    WITH CHECK (blocker_user_id = (SELECT auth.uid()));

CREATE POLICY singles_blocks_delete_own
    ON public.singles_blocks FOR DELETE TO authenticated
    USING (blocker_user_id = (SELECT auth.uid()));

CREATE TABLE public.singles_reports (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    reporter_user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    reported_user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    reason text NOT NULL CHECK (reason IN (
        'fake_profile', 'underage_concern', 'harassment',
        'scam_or_financial_request', 'inappropriate_content', 'other'
    )),
    details text CHECK (details IS NULL OR length(details) <= 3000),
    report_status text NOT NULL DEFAULT 'open'
        CHECK (report_status IN ('open', 'reviewing', 'resolved', 'dismissed')),
    resolution_note text CHECK (resolution_note IS NULL OR length(resolution_note) <= 2000),
    reviewed_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    reviewed_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT singles_reports_no_self_report CHECK (
        reported_user_id IS NULL OR reporter_user_id <> reported_user_id
    ),
    CONSTRAINT singles_reports_resolution_note_required CHECK (
        report_status NOT IN ('resolved', 'dismissed')
        OR (resolution_note IS NOT NULL AND resolution_note ~ '[^[:space:]]')
    )
);

CREATE INDEX singles_reports_open_idx
    ON public.singles_reports (created_at DESC)
    WHERE report_status IN ('open', 'reviewing');

ALTER TABLE public.singles_reports ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.singles_reports FROM PUBLIC, anon, authenticated;

GRANT SELECT ON TABLE public.singles_reports TO authenticated;

GRANT INSERT (reporter_user_id, reported_user_id, reason, details)
    ON public.singles_reports TO authenticated;

GRANT UPDATE (report_status, resolution_note)
    ON public.singles_reports TO authenticated;

-- Full report rows (including moderator identity) are restricted to Super Admins.
-- Reporters receive a safe projection through list_my_singles_reports().
CREATE POLICY singles_reports_select_super_admin
    ON public.singles_reports FOR SELECT TO authenticated
    USING (public.is_super_admin());

CREATE OR REPLACE FUNCTION public.list_my_singles_reports()
RETURNS TABLE (
    report_id uuid,
    reported_user_id uuid,
    reason text,
    details text,
    report_status text,
    resolution_note text,
    created_at timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        report_row.id,
        report_row.reported_user_id,
        report_row.reason,
        report_row.details,
        report_row.report_status,
        report_row.resolution_note,
        report_row.created_at
    FROM public.singles_reports AS report_row
    WHERE report_row.reporter_user_id = (SELECT auth.uid())
    ORDER BY report_row.created_at DESC, report_row.id DESC;
$function$;

ALTER FUNCTION public.list_my_singles_reports() OWNER TO postgres;

REVOKE ALL ON FUNCTION public.list_my_singles_reports()
    FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.list_my_singles_reports()
    TO authenticated;

CREATE POLICY singles_reports_insert_own
    ON public.singles_reports FOR INSERT TO authenticated
    WITH CHECK (
        reporter_user_id = (SELECT auth.uid())
        AND (reported_user_id IS NULL OR reported_user_id <> (SELECT auth.uid()))
        AND report_status = 'open'
        AND reviewed_by IS NULL
        AND reviewed_at IS NULL
        AND resolution_note IS NULL
    );

CREATE OR REPLACE FUNCTION public.singles_guard_report_moderation_audit()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    -- The reviewer foreign key is ON DELETE SET NULL. When PostgreSQL runs
    -- that referential action, its internal trigger invokes this row trigger
    -- at a nested trigger depth. Preserve the historical timestamp while
    -- allowing the FK action to clear the deleted reviewer identity.
    IF NEW.reviewed_by IS NULL
       AND OLD.reviewed_by IS NOT NULL
       AND pg_catalog.pg_trigger_depth() > 1 THEN
        NEW.reviewed_at := OLD.reviewed_at;
        RETURN NEW;
    END IF;

    -- Reviewer identity and timestamp cannot be supplied or forged by the client.
    NEW.reviewed_by := OLD.reviewed_by;
    NEW.reviewed_at := OLD.reviewed_at;

    IF NEW.report_status IS DISTINCT FROM OLD.report_status
       OR NEW.resolution_note IS DISTINCT FROM OLD.resolution_note THEN
        IF auth.uid() IS NULL OR NOT public.is_super_admin() THEN
            RAISE EXCEPTION 'Only an authenticated Super Admin can resolve Singles reports.'
                USING ERRCODE = '42501';
        END IF;
        NEW.reviewed_by := auth.uid();
        NEW.reviewed_at := pg_catalog.clock_timestamp();
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.singles_guard_report_moderation_audit() OWNER TO postgres;

REVOKE ALL ON FUNCTION public.singles_guard_report_moderation_audit()
    FROM PUBLIC, anon, authenticated;

CREATE TRIGGER singles_reports_moderation_audit
    BEFORE UPDATE ON public.singles_reports
    FOR EACH ROW EXECUTE FUNCTION public.singles_guard_report_moderation_audit();

CREATE POLICY singles_reports_update_super_admin
    ON public.singles_reports FOR UPDATE TO authenticated
    USING (public.is_super_admin())
    WITH CHECK (public.is_super_admin());

-- -----------------------------------------------------------------------------
-- 5. Immutable consent helper and consent-recording RPC
-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.singles_has_current_consents(p_user_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT (
        SELECT pg_catalog.count(*) = 5
        FROM (
            SELECT DISTINCT ON (c.consent_type)
                c.consent_type,
                c.consent_action,
                c.document_version,
                c.document_sha256
            FROM public.singles_consents AS c
            WHERE c.user_id = p_user_id
              AND c.consent_type IN (
                  'singles_participation',
                  'profile_discovery',
                  'faith_data_processing',
                  'terms_acceptance',
                  'privacy_notice'
              )
            ORDER BY c.consent_type, c.recorded_at DESC, c.id DESC
        ) AS latest
        JOIN public.singles_consent_documents AS current_document
          ON current_document.consent_type = latest.consent_type
         AND current_document.document_version = latest.document_version
         AND current_document.document_sha256 = latest.document_sha256
         AND current_document.is_published = true
         AND current_document.is_current = true
        WHERE latest.consent_action = 'granted'
    );
$function$;

ALTER FUNCTION public.singles_has_current_consents(uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.singles_has_current_consents(uuid)
    FROM PUBLIC, anon, authenticated;

-- Photo processing is optional: a member can participate without uploading
-- photos. A current, separate photo-processing consent is required only for
-- uploading and displaying that member's photos.
CREATE OR REPLACE FUNCTION public.singles_has_current_photo_consent(p_user_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM (
            SELECT c.consent_action, c.document_version, c.document_sha256
            FROM public.singles_consents AS c
            WHERE c.user_id = p_user_id
              AND c.consent_type = 'profile_photos_processing'
            ORDER BY c.recorded_at DESC, c.id DESC
            LIMIT 1
        ) AS latest
        JOIN public.singles_consent_documents AS current_document
          ON current_document.consent_type = 'profile_photos_processing'
         AND current_document.document_version = latest.document_version
         AND current_document.document_sha256 = latest.document_sha256
         AND current_document.is_published = true
         AND current_document.is_current = true
        WHERE latest.consent_action = 'granted'
    );
$function$;

ALTER FUNCTION public.singles_has_current_photo_consent(uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.singles_has_current_photo_consent(uuid)
    FROM PUBLIC, anon, authenticated;

-- Consent required before a dating profile is first stored or edited.
-- Profile discovery is separate: users can create a private draft before
-- opting in to be shown to other eligible Singles participants.
CREATE OR REPLACE FUNCTION public.singles_has_profile_collection_consents(p_user_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT (
        SELECT pg_catalog.count(*) = 3
        FROM (
            SELECT DISTINCT ON (c.consent_type)
                c.consent_type,
                c.consent_action,
                c.document_version,
                c.document_sha256
            FROM public.singles_consents AS c
            WHERE c.user_id = p_user_id
              AND c.consent_type IN (
                  'singles_participation',
                  'terms_acceptance',
                  'privacy_notice'
              )
            ORDER BY c.consent_type, c.recorded_at DESC, c.id DESC
        ) AS latest
        JOIN public.singles_consent_documents AS current_document
          ON current_document.consent_type = latest.consent_type
         AND current_document.document_version = latest.document_version
         AND current_document.document_sha256 = latest.document_sha256
         AND current_document.is_published = true
         AND current_document.is_current = true
        WHERE latest.consent_action = 'granted'
    );
$function$;

ALTER FUNCTION public.singles_has_profile_collection_consents(uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.singles_has_profile_collection_consents(uuid)
    FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.record_singles_consent(
    p_consent_type text,
    p_consent_action text,
    p_document_version text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_consent_id uuid;
    v_document_sha256 character(64);
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.singles_age_gate AS age_gate
        WHERE age_gate.user_id = v_user_id
          AND age_gate.date_of_birth <= (CURRENT_DATE - INTERVAL '18 years')::date
    ) THEN
        RAISE EXCEPTION 'Complete the adult age check before recording Singles consent.'
            USING ERRCODE = '42501';
    END IF;

    IF p_consent_type NOT IN (
        'singles_participation', 'profile_discovery',
        'faith_data_processing', 'profile_photos_processing',
        'terms_acceptance', 'privacy_notice'
    ) THEN
        RAISE EXCEPTION 'Unsupported Singles consent type.' USING ERRCODE = '22023';
    END IF;

    IF p_consent_action NOT IN ('granted', 'withdrawn') THEN
        RAISE EXCEPTION 'Consent action must be granted or withdrawn.' USING ERRCODE = '22023';
    END IF;

    IF p_document_version IS NULL
       OR p_document_version !~ '[^[:space:]]'
       OR length(btrim(p_document_version)) NOT BETWEEN 1 AND 80 THEN
        RAISE EXCEPTION 'A valid document version is required.' USING ERRCODE = '22023';
    END IF;

    SELECT d.document_sha256
      INTO v_document_sha256
      FROM public.singles_consent_documents AS d
     WHERE d.consent_type = p_consent_type
       AND d.document_version = btrim(p_document_version)
       AND (
           (p_consent_action = 'granted' AND d.is_published = true AND d.is_current = true)
           OR (
               p_consent_action = 'withdrawn'
               AND EXISTS (
                   SELECT 1
                   FROM public.singles_consents AS prior_consent
                   WHERE prior_consent.user_id = v_user_id
                     AND prior_consent.consent_type = p_consent_type
                     AND prior_consent.document_version = d.document_version
                     AND prior_consent.consent_action = 'granted'
                     AND prior_consent.id = (
                         SELECT latest_consent.id
                         FROM public.singles_consents AS latest_consent
                         WHERE latest_consent.user_id = v_user_id
                           AND latest_consent.consent_type = p_consent_type
                         ORDER BY latest_consent.recorded_at DESC, latest_consent.id DESC
                         LIMIT 1
                     )
               )
           )
       );

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The requested consent document version is not published or is not the current version for a new grant.'
            USING ERRCODE = '22023';
    END IF;

    INSERT INTO public.singles_consents (
        user_id, consent_type, consent_action, document_version, document_sha256
    ) VALUES (
        v_user_id, p_consent_type, p_consent_action,
        btrim(p_document_version), v_document_sha256
    ) RETURNING id INTO v_consent_id;

    -- Withdrawal of required participation/discovery/faith/legal consents
    -- pauses the profile. Withdrawing optional photo consent leaves the text
    -- profile active but makes all of that user's photos inaccessible to others
    -- through can_view_singles_photo(); the owner can still remove their files.
    IF p_consent_action = 'withdrawn'
       AND p_consent_type IN (
           'singles_participation', 'profile_discovery', 'faith_data_processing',
           'terms_acceptance', 'privacy_notice'
       ) THEN
        UPDATE public.singles_profiles
           SET profile_status = 'paused',
               christian_declaration = CASE
                   WHEN p_consent_type = 'faith_data_processing' THEN false
                   ELSE christian_declaration
               END,
               updated_at = pg_catalog.clock_timestamp()
         WHERE user_id = v_user_id
           AND (
               profile_status IN ('active', 'draft')
               OR (p_consent_type = 'faith_data_processing' AND christian_declaration = true)
           );
    END IF;

    RETURN v_consent_id;
END;
$function$;

ALTER FUNCTION public.record_singles_consent(text, text, text) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.record_singles_consent(text, text, text)
    FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.record_singles_consent(text, text, text)
    TO authenticated;

-- -----------------------------------------------------------------------------
-- 6. Profile guard and lifecycle RPCs
-- Photo visibility is implemented after singles_profile_photos is created.
-- The storage policy helper accepts a random photo UUID, not a target user UUID,
-- so it does not become a profile-participation enumeration endpoint.
-- -----------------------------------------------------------------------------

-- -----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.singles_guard_profile_write()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_account_status text;
    v_account_blocked boolean;
    v_profile_data_changed boolean := false;
    v_verified_dob date;
BEGIN
    IF auth.uid() IS NOT NULL AND NEW.user_id <> auth.uid() THEN
        RAISE EXCEPTION 'A Singles profile can only be changed by its owner.' USING ERRCODE = '42501';
    END IF;

    IF TG_OP = 'INSERT' THEN
        IF auth.uid() IS NULL OR NEW.user_id <> auth.uid() OR NEW.profile_status <> 'draft' THEN
            RAISE EXCEPTION 'New Singles profiles must be created by the owner in draft status.' USING ERRCODE = '42501';
        END IF;
        v_profile_data_changed := true;
    ELSE
        IF NEW.user_id <> OLD.user_id THEN
            RAISE EXCEPTION 'Singles profile ownership cannot be changed.' USING ERRCODE = '42501';
        END IF;

        v_profile_data_changed :=
            NEW.display_name IS DISTINCT FROM OLD.display_name
            OR NEW.gender_identity IS DISTINCT FROM OLD.gender_identity
            OR NEW.relationship_intention IS DISTINCT FROM OLD.relationship_intention
            OR (NEW.christian_declaration IS DISTINCT FROM OLD.christian_declaration
                AND NEW.christian_declaration = true)
            OR NEW.bio IS DISTINCT FROM OLD.bio
            OR NEW.occupation IS DISTINCT FROM OLD.occupation
            OR NEW.interests IS DISTINCT FROM OLD.interests
            OR NEW.country_code IS DISTINCT FROM OLD.country_code
            OR NEW.region IS DISTINCT FROM OLD.region
            OR NEW.district IS DISTINCT FROM OLD.district;
    END IF;

    -- Do not allow inactive or blocked BelieversMeet accounts to create or
    -- edit even a private draft profile. Status-only pause remains permitted.
    IF v_profile_data_changed THEN
        SELECT p.status, COALESCE(p.is_blocked, false)
          INTO v_account_status, v_account_blocked
          FROM public.profiles AS p
         WHERE p.id = NEW.user_id;

        IF NOT FOUND OR v_account_status IS DISTINCT FROM 'active' OR v_account_blocked THEN
            RAISE EXCEPTION 'Your BelieversMeet account must be active and unblocked to create or edit a Singles profile.'
                USING ERRCODE = '42501';
        END IF;
    END IF;

    -- The only data-changing transition allowed after consent withdrawal is the
    -- trusted transition to paused performed by record_singles_consent().
    IF v_profile_data_changed
       AND NOT public.singles_has_profile_collection_consents(NEW.user_id) THEN
        RAISE EXCEPTION 'Before creating or editing a Singles profile, grant Singles participation, Terms, and Privacy Notice consent.' USING ERRCODE = '42501';
    END IF;

    -- Lock the age-gate row for this transaction so its DOB cannot change
    -- concurrently between the eligibility check and profile write.
    SELECT age_gate.date_of_birth
      INTO v_verified_dob
      FROM public.singles_age_gate AS age_gate
     WHERE age_gate.user_id = NEW.user_id
     FOR SHARE;

    IF NOT FOUND
       OR v_verified_dob > (CURRENT_DATE - INTERVAL '18 years')::date THEN
        RAISE EXCEPTION 'Complete the adult age check before creating or editing your Singles profile.'
            USING ERRCODE = '42501';
    END IF;

    IF NEW.christian_declaration = true
       AND NOT EXISTS (
           SELECT 1
           FROM public.singles_consents AS c
           WHERE c.user_id = NEW.user_id
             AND c.consent_type = 'faith_data_processing'
             AND c.consent_action = 'granted'
             AND c.id = (
                 SELECT c2.id
                 FROM public.singles_consents AS c2
                 WHERE c2.user_id = NEW.user_id
                   AND c2.consent_type = 'faith_data_processing'
                 ORDER BY c2.recorded_at DESC, c2.id DESC
                 LIMIT 1
             )
             AND EXISTS (
                 SELECT 1
                 FROM public.singles_consent_documents AS d
                 WHERE d.consent_type = c.consent_type
                   AND d.document_version = c.document_version
                   AND d.document_sha256 = c.document_sha256
                   AND d.is_published = true
                   AND d.is_current = true
             )
       ) THEN
        RAISE EXCEPTION 'Consent to process the voluntary Christian faith declaration is required.' USING ERRCODE = '42501';
    END IF;

    IF NEW.profile_status = 'active' THEN
        IF NEW.christian_declaration IS DISTINCT FROM true
           OR NOT public.singles_has_current_consents(NEW.user_id) THEN
            RAISE EXCEPTION 'All five required current Singles participation, discovery, faith-processing, Terms and Privacy consents are required before activation; photo-processing consent is separately required before photo upload.' USING ERRCODE = '42501';
        END IF;

        SELECT p.status, COALESCE(p.is_blocked, false)
          INTO v_account_status, v_account_blocked
          FROM public.profiles AS p
         WHERE p.id = NEW.user_id;

        IF NOT FOUND OR v_account_status IS DISTINCT FROM 'active' OR v_account_blocked THEN
            RAISE EXCEPTION 'Your BelieversMeet account must be active and unblocked to activate Singles Corner.' USING ERRCODE = '42501';
        END IF;
    END IF;

    NEW.updated_at := pg_catalog.clock_timestamp();
    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.singles_guard_profile_write() OWNER TO postgres;

REVOKE ALL ON FUNCTION public.singles_guard_profile_write()
    FROM PUBLIC, anon, authenticated;

CREATE TRIGGER singles_profiles_guard_write
    BEFORE INSERT OR UPDATE ON public.singles_profiles
    FOR EACH ROW EXECUTE FUNCTION public.singles_guard_profile_write();

CREATE OR REPLACE FUNCTION public.activate_singles_profile()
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

    UPDATE public.singles_profiles
       SET profile_status = 'active',
           updated_at = pg_catalog.clock_timestamp()
     WHERE user_id = v_user_id
       AND profile_status IN ('draft', 'paused');

    IF NOT FOUND THEN
        RAISE EXCEPTION 'A draft or paused Singles profile is required before activation.' USING ERRCODE = 'P0002';
    END IF;
END;
$function$;

ALTER FUNCTION public.activate_singles_profile() OWNER TO postgres;

REVOKE ALL ON FUNCTION public.activate_singles_profile()
    FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.activate_singles_profile()
    TO authenticated;

CREATE OR REPLACE FUNCTION public.pause_singles_profile()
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

    UPDATE public.singles_profiles
       SET profile_status = 'paused',
           updated_at = pg_catalog.clock_timestamp()
     WHERE user_id = v_user_id
       AND profile_status = 'active';
END;
$function$;

ALTER FUNCTION public.pause_singles_profile() OWNER TO postgres;

REVOKE ALL ON FUNCTION public.pause_singles_profile()
    FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.pause_singles_profile()
    TO authenticated;

-- -----------------------------------------------------------------------------
-- 8. Private profile-photo metadata and moderation state
-- -----------------------------------------------------------------------------
CREATE TABLE public.singles_profile_photos (
    photo_id uuid PRIMARY KEY,
    user_id uuid NOT NULL REFERENCES public.singles_profiles(user_id) ON DELETE CASCADE,
    object_path text NOT NULL UNIQUE,
    display_order smallint NOT NULL DEFAULT 0 CHECK (display_order BETWEEN 0 AND 5),
    moderation_status text NOT NULL DEFAULT 'pending'
        CHECK (moderation_status IN ('pending', 'approved', 'rejected')),
    moderation_note text CHECK (moderation_note IS NULL OR length(moderation_note) <= 500),
    reviewed_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    reviewed_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT singles_photo_path_owner_check CHECK (
        object_path ~* ('^' || user_id::text || '/' || photo_id::text || '\.(jpg|jpeg|png|webp)$')
    ),
    CONSTRAINT singles_profile_photos_user_display_order_unique UNIQUE (user_id, display_order)
);

CREATE INDEX singles_profile_photos_user_order_idx
    ON public.singles_profile_photos (user_id, display_order);

ALTER TABLE public.singles_profile_photos ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.singles_profile_photos FROM PUBLIC, anon, authenticated;

GRANT SELECT, DELETE ON TABLE public.singles_profile_photos TO authenticated;

GRANT INSERT (photo_id, user_id, object_path, display_order)
    ON public.singles_profile_photos TO authenticated;

GRANT UPDATE (moderation_status, moderation_note)
    ON public.singles_profile_photos TO authenticated;

CREATE OR REPLACE FUNCTION public.singles_guard_profile_photo_insert()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_photo_count integer;
    v_account_status text;
    v_account_blocked boolean;
BEGIN
    IF auth.uid() IS NULL OR NEW.user_id <> auth.uid() THEN
        RAISE EXCEPTION 'A Singles photo can only be uploaded by its profile owner.' USING ERRCODE = '42501';
    END IF;

    SELECT p.status, COALESCE(p.is_blocked, false)
      INTO v_account_status, v_account_blocked
      FROM public.profiles AS p
     WHERE p.id = NEW.user_id;

    IF NOT FOUND OR v_account_status IS DISTINCT FROM 'active' OR v_account_blocked THEN
        RAISE EXCEPTION 'Your BelieversMeet account must be active and unblocked to upload Singles photos.'
            USING ERRCODE = '42501';
    END IF;

    IF NEW.moderation_status <> 'pending'
       OR NEW.reviewed_by IS NOT NULL
       OR NEW.reviewed_at IS NOT NULL THEN
        RAISE EXCEPTION 'New Singles photos must enter the pending moderation queue.' USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.singles_profiles AS sp
        WHERE sp.user_id = NEW.user_id
          AND sp.profile_status IN ('draft', 'active')
          AND sp.christian_declaration IS TRUE
    ) OR NOT public.singles_has_current_consents(NEW.user_id)
       OR NOT public.singles_has_current_photo_consent(NEW.user_id) THEN
        RAISE EXCEPTION 'A draft or active Singles profile with an affirmative Christian declaration, all five required current consents, and current photo-processing consent are required before uploading photos.' USING ERRCODE = '42501';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended('singles-photo-limit:' || NEW.user_id::text, 0)
    );

    SELECT pg_catalog.count(*)::integer
      INTO v_photo_count
      FROM public.singles_profile_photos AS existing_photo
     WHERE existing_photo.user_id = NEW.user_id;

    IF v_photo_count >= 6 THEN
        RAISE EXCEPTION 'A Singles profile can have at most six photos.' USING ERRCODE = '22023';
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.singles_guard_profile_photo_insert() OWNER TO postgres;

REVOKE ALL ON FUNCTION public.singles_guard_profile_photo_insert()
    FROM PUBLIC, anon, authenticated;

CREATE TRIGGER singles_profile_photos_guard_insert
    BEFORE INSERT ON public.singles_profile_photos
    FOR EACH ROW EXECUTE FUNCTION public.singles_guard_profile_photo_insert();

-- Photo-scoped Super Admin moderation helper. The UUID argument is a random
-- photo ID, not a user ID. Owners retain access through owner SELECT policies;
-- cross-member photo visibility will be introduced only with the later secure
-- discovery tranche.
CREATE OR REPLACE FUNCTION public.can_view_singles_photo(p_photo_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT COALESCE(
        (SELECT auth.uid()) IS NOT NULL
        AND p_photo_id IS NOT NULL
        AND EXISTS (
            SELECT 1
            FROM public.singles_profile_photos AS target_photo
            JOIN public.singles_profiles AS target_singles
              ON target_singles.user_id = target_photo.user_id
            JOIN public.profiles AS target_account
              ON target_account.id = target_singles.user_id
            JOIN public.singles_age_gate AS target_age
              ON target_age.user_id = target_singles.user_id
            WHERE target_photo.photo_id = p_photo_id
              AND target_age.date_of_birth <= (CURRENT_DATE - INTERVAL '18 years')::date
              AND target_account.status = 'active'
              AND COALESCE(target_account.is_blocked, false) = false
              -- Super Admin moderation includes pending, approved and rejected
              -- photos only while existing account, age and consent safeguards
              -- remain satisfied. Ordinary members cannot view other members.
              AND target_photo.moderation_status IN ('pending', 'approved', 'rejected')
              AND public.is_super_admin()
              AND public.singles_has_current_consents(target_singles.user_id)
              AND public.singles_has_current_photo_consent(target_singles.user_id)
        ),
        false
    );
$function$;

ALTER FUNCTION public.can_view_singles_photo(uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.can_view_singles_photo(uuid)
    FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.can_view_singles_photo(uuid)
    TO authenticated;

CREATE POLICY singles_profile_photos_select_authorized
    ON public.singles_profile_photos FOR SELECT TO authenticated
    USING (
        user_id = (SELECT auth.uid())
        OR public.can_view_singles_photo(photo_id)
    );

-- Restrictive guard keeps future permissive SELECT policies from granting
-- cross-member access before secure discovery is introduced.
CREATE POLICY singles_profile_photos_select_visibility_guard
    ON public.singles_profile_photos AS RESTRICTIVE FOR SELECT TO authenticated
    USING (
        user_id = (SELECT auth.uid())
        OR public.can_view_singles_photo(photo_id)
    );

CREATE POLICY singles_profile_photos_insert_own
    ON public.singles_profile_photos FOR INSERT TO authenticated
    WITH CHECK (
        user_id = (SELECT auth.uid())
        AND moderation_status = 'pending'
        AND reviewed_by IS NULL
        AND reviewed_at IS NULL
        AND EXISTS (
            SELECT 1 FROM public.singles_profiles AS sp
            WHERE sp.user_id = (SELECT auth.uid())
              AND sp.profile_status IN ('draft', 'active')
        )
    );

CREATE POLICY singles_profile_photos_delete_own
    ON public.singles_profile_photos FOR DELETE TO authenticated
    USING (user_id = (SELECT auth.uid()));

CREATE OR REPLACE FUNCTION public.singles_guard_photo_moderation_audit()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    -- The reviewer foreign key is ON DELETE SET NULL. When PostgreSQL runs
    -- that referential action, its internal trigger invokes this row trigger
    -- at a nested trigger depth. Preserve the historical timestamp while
    -- allowing the FK action to clear the deleted reviewer identity.
    IF NEW.reviewed_by IS NULL
       AND OLD.reviewed_by IS NOT NULL
       AND pg_catalog.pg_trigger_depth() > 1 THEN
        NEW.reviewed_at := OLD.reviewed_at;
        RETURN NEW;
    END IF;

    -- These audit fields are controlled by the database, not by the browser.
    NEW.reviewed_by := OLD.reviewed_by;
    NEW.reviewed_at := OLD.reviewed_at;

    IF NEW.moderation_status IS DISTINCT FROM OLD.moderation_status
       OR NEW.moderation_note IS DISTINCT FROM OLD.moderation_note THEN
        IF auth.uid() IS NULL OR NOT public.is_super_admin() THEN
            RAISE EXCEPTION 'Only an authenticated Super Admin can moderate Singles photos.'
                USING ERRCODE = '42501';
        END IF;
        NEW.reviewed_by := auth.uid();
        NEW.reviewed_at := pg_catalog.clock_timestamp();
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION public.singles_guard_photo_moderation_audit() OWNER TO postgres;

REVOKE ALL ON FUNCTION public.singles_guard_photo_moderation_audit()
    FROM PUBLIC, anon, authenticated;

CREATE TRIGGER singles_profile_photos_moderation_audit
    BEFORE UPDATE ON public.singles_profile_photos
    FOR EACH ROW EXECUTE FUNCTION public.singles_guard_photo_moderation_audit();

CREATE POLICY singles_profile_photos_moderate_super_admin
    ON public.singles_profile_photos FOR UPDATE TO authenticated
    USING (public.is_super_admin())
    WITH CHECK (public.is_super_admin());

-- -----------------------------------------------------------------------------
-- 9. Dedicated private photo bucket. Existing avatars/documents are untouched.
-- -----------------------------------------------------------------------------
DO $bucket$
BEGIN
    IF EXISTS (
        SELECT 1 FROM storage.buckets
        WHERE id = 'singles-photos' AND public = true
    ) THEN
        RAISE EXCEPTION 'The singles-photos bucket already exists as public. Manual review is required.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM storage.buckets WHERE id = 'singles-photos'
    ) THEN
        INSERT INTO storage.buckets (
            id, name, public, file_size_limit, allowed_mime_types
        ) VALUES (
            'singles-photos', 'singles-photos', false, 5242880,
            ARRAY['image/jpeg', 'image/png', 'image/webp']::text[]
        );
    ELSE
        IF EXISTS (
            SELECT 1 FROM storage.buckets
            WHERE id = 'singles-photos'
              AND (
                  public IS DISTINCT FROM false
                  OR file_size_limit IS DISTINCT FROM 5242880
                  OR allowed_mime_types IS DISTINCT FROM ARRAY['image/jpeg', 'image/png', 'image/webp']::text[]
              )
        ) THEN
            RAISE EXCEPTION 'The existing singles-photos bucket configuration differs from the expected private 5 MB image-only configuration. Manual review is required.';
        END IF;
    END IF;
END;
$bucket$;

CREATE POLICY singles_photos_owner_select
    ON storage.objects FOR SELECT TO authenticated
    USING (
        bucket_id = 'singles-photos'
        AND split_part(name, '/', 1) = (SELECT auth.uid())::text
    );

CREATE POLICY singles_photos_authorized_profile_select
    ON storage.objects FOR SELECT TO authenticated
    USING (
        bucket_id = 'singles-photos'
        AND EXISTS (
            SELECT 1
            FROM public.singles_profile_photos AS photo
            WHERE photo.object_path = storage.objects.name
              AND public.can_view_singles_photo(photo.photo_id)
        )
    );

-- Restrictive guard prevents any other permissive Storage policy from exposing
-- another member's Singles object before the secure discovery tranche.
CREATE POLICY singles_photos_select_visibility_guard
    ON storage.objects AS RESTRICTIVE FOR SELECT TO authenticated
    USING (
        bucket_id <> 'singles-photos'
        OR split_part(name, '/', 1) = (SELECT auth.uid())::text
        OR EXISTS (
            SELECT 1
            FROM public.singles_profile_photos AS photo
            WHERE photo.object_path = storage.objects.name
              AND public.can_view_singles_photo(photo.photo_id)
        )
    );

-- Anonymous access must not expose Singles objects through another permissive
-- Storage policy; private Singles photos remain unavailable without a user.
CREATE POLICY singles_photos_select_anonymous_guard
    ON storage.objects AS RESTRICTIVE FOR SELECT TO anon
    USING (bucket_id <> 'singles-photos');

-- Re-check the account, profile and current consents at the actual Storage
-- object upload. A valid metadata row created earlier must not be reusable
-- after account suspension or consent withdrawal.
CREATE OR REPLACE FUNCTION public.can_upload_singles_photo(p_object_path text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT COALESCE(
        (SELECT auth.uid()) IS NOT NULL
        AND p_object_path IS NOT NULL
        AND pg_catalog.split_part(p_object_path, '/', 1) = (SELECT auth.uid())::text
        AND EXISTS (
            SELECT 1
            FROM public.singles_profile_photos AS photo
            JOIN public.singles_profiles AS singles_profile
              ON singles_profile.user_id = photo.user_id
            JOIN public.profiles AS account
              ON account.id = photo.user_id
            JOIN public.singles_age_gate AS age_gate
              ON age_gate.user_id = photo.user_id
            WHERE photo.object_path = p_object_path
              AND age_gate.date_of_birth <= (CURRENT_DATE - INTERVAL '18 years')::date
              AND photo.user_id = (SELECT auth.uid())
              AND photo.moderation_status = 'pending'
              AND singles_profile.profile_status IN ('draft', 'active')
              AND singles_profile.christian_declaration IS TRUE
              AND account.status = 'active'
              AND COALESCE(account.is_blocked, false) = false
              AND public.singles_has_current_consents(photo.user_id)
              AND public.singles_has_current_photo_consent(photo.user_id)
        ),
        false
    );
$function$;

ALTER FUNCTION public.can_upload_singles_photo(text) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.can_upload_singles_photo(text)
    FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.can_upload_singles_photo(text) TO authenticated;

CREATE POLICY singles_photos_owner_insert
    ON storage.objects FOR INSERT TO authenticated
    WITH CHECK (
        bucket_id = 'singles-photos'
        AND public.can_upload_singles_photo(name)
    );

CREATE POLICY singles_photos_owner_delete
    ON storage.objects FOR DELETE TO authenticated
    USING (
        bucket_id = 'singles-photos'
        AND split_part(name, '/', 1) = (SELECT auth.uid())::text
    );

COMMIT;
