-- BelieversMeet Singles Corner — consent and faith-write hardening
-- Version: follow-up to 20261202110000_singles_foundation.sql
-- Target: BelieversMeet-Staging ONLY. Do not run against Production.
-- This migration does not publish consent documents or enable member discovery.

BEGIN;

DO $precondition$
BEGIN
    IF pg_catalog.to_regclass('public.singles_consent_documents') IS NULL
       OR pg_catalog.to_regclass('public.singles_consents') IS NULL
       OR pg_catalog.to_regclass('public.singles_profiles') IS NULL THEN
        RAISE EXCEPTION 'Singles Foundation tables are missing; install the approved Staging foundation first.';
    END IF;
    IF pg_catalog.to_regprocedure('public.singles_guard_profile_write()') IS NULL
       OR pg_catalog.to_regprocedure('public.singles_guard_profile_photo_insert()') IS NULL
       OR pg_catalog.to_regprocedure('public.record_singles_consent(text,text,text)') IS NULL
       OR pg_catalog.to_regprocedure('public.singles_has_profile_collection_consents(uuid)') IS NULL
       OR pg_catalog.to_regprocedure('public.singles_has_current_photo_consent(uuid)') IS NULL
       OR pg_catalog.to_regclass('public.singles_age_gate') IS NULL THEN
        RAISE EXCEPTION 'Expected Singles Foundation functions or age-gate table are missing; refusing partial hardening.';
    END IF;
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_attribute
        WHERE attrelid = 'public.singles_consents'::regclass
          AND attname = 'document_sha256'
          AND attnum > 0
          AND NOT attisdropped
    ) THEN
        RAISE EXCEPTION 'The Singles consent hash column is missing; refusing partial hardening.';
    END IF;
END;
$precondition$;

-- Private profile activation requires four current documents:
-- participation, faith-data processing, Terms and Privacy Notice.
-- Discovery is a separate opt-in collected only when discovery is released.
CREATE OR REPLACE FUNCTION public.singles_has_current_consents(p_user_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT (
        SELECT pg_catalog.count(*) = 4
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

COMMENT ON FUNCTION public.singles_has_current_consents(uuid) IS
    'Returns true only when the user has current published grants for the four core Singles activation consents: participation, faith-data processing, Terms and Privacy. Profile discovery and photo processing are separate opt-ins.';

-- Separate current-discovery-consent helper for use by the later discovery tranche.
-- It is not called by profile activation and is not exposed as a public RPC.
CREATE OR REPLACE FUNCTION public.singles_has_current_discovery_consent(p_user_id uuid)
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
              AND c.consent_type = 'profile_discovery'
            ORDER BY c.recorded_at DESC, c.id DESC
            LIMIT 1
        ) AS latest
        JOIN public.singles_consent_documents AS current_document
          ON current_document.consent_type = 'profile_discovery'
         AND current_document.document_version = latest.document_version
         AND current_document.document_sha256 = latest.document_sha256
         AND current_document.is_published = true
         AND current_document.is_current = true
        WHERE latest.consent_action = 'granted'
    );
$function$;

ALTER FUNCTION public.singles_has_current_discovery_consent(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.singles_has_current_discovery_consent(uuid)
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

    -- The four core activation consents (participation, faith processing,
    -- Terms and Privacy) are required to keep an active profile. A future
    -- profile-discovery opt-in is separate and its withdrawal must disable
    -- discovery, not pause a private profile. Photo consent is also separate.
    IF p_consent_action = 'withdrawn'
       AND p_consent_type IN (
           'singles_participation', 'faith_data_processing',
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
            RAISE EXCEPTION 'The four required current Singles participation, faith-processing, Terms and Privacy consents are required before activation; profile-discovery consent is separate and photo-processing consent is required before photo upload.' USING ERRCODE = '42501';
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
        RAISE EXCEPTION 'A draft or active Singles profile with an affirmative Christian declaration, the four required current activation consents, and current photo-processing consent are required before uploading photos.' USING ERRCODE = '42501';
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

-- Faith declarations cannot be changed through ordinary table INSERT/UPDATE grants.
REVOKE INSERT (christian_declaration), UPDATE (christian_declaration)
    ON TABLE public.singles_profiles FROM PUBLIC, anon, authenticated;

-- A controlled RPC is the only route for changing the affirmative declaration.
-- Setting it false pauses an active profile. Withdrawing faith-processing consent
-- remains a separate, append-only action through record_singles_consent(), which
-- also clears the declaration and pauses the profile.
CREATE OR REPLACE FUNCTION public.set_singles_christian_declaration(p_is_christian boolean)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_profile_status text;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    IF p_is_christian IS NULL THEN
        RAISE EXCEPTION 'A true or false Christian declaration is required.' USING ERRCODE = '22023';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.singles_age_gate AS age_gate
        WHERE age_gate.user_id = v_user_id
          AND age_gate.date_of_birth <= (CURRENT_DATE - INTERVAL '18 years')::date
    ) THEN
        RAISE EXCEPTION 'Complete the adult age check before changing your Singles faith declaration.'
            USING ERRCODE = '42501';
    END IF;

    SELECT profile_row.profile_status
      INTO v_profile_status
      FROM public.singles_profiles AS profile_row
     WHERE profile_row.user_id = v_user_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Create your private Singles profile before setting the Christian declaration.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_profile_status NOT IN ('draft', 'active', 'paused') THEN
        RAISE EXCEPTION 'The Christian declaration cannot be changed while the Singles profile is under review or suspended.'
            USING ERRCODE = '42501';
    END IF;

    IF p_is_christian THEN
        UPDATE public.singles_profiles
           SET christian_declaration = true,
               updated_at = pg_catalog.clock_timestamp()
         WHERE user_id = v_user_id;
    ELSE
        UPDATE public.singles_profiles
           SET christian_declaration = false,
               profile_status = CASE
                   WHEN profile_status = 'active' THEN 'paused'
                   ELSE profile_status
               END,
               updated_at = pg_catalog.clock_timestamp()
         WHERE user_id = v_user_id;
    END IF;
END;
$function$;

ALTER FUNCTION public.set_singles_christian_declaration(boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.set_singles_christian_declaration(boolean)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.set_singles_christian_declaration(boolean)
    TO authenticated;

COMMENT ON FUNCTION public.set_singles_christian_declaration(boolean) IS
    'Authenticated owner-only RPC for changing the voluntary Christian declaration. Setting true is guarded by the current explicit faith-data-processing grant; setting false pauses an active profile. Consent withdrawal is separately recorded through record_singles_consent().';

COMMIT;
