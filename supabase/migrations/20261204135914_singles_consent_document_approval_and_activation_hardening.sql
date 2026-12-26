BEGIN;

CREATE SCHEMA IF NOT EXISTS private;

CREATE TABLE private.singles_consent_document_approval_events (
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
    document_sha256 character(64) NOT NULL CHECK (
        btrim(document_sha256::text) ~ '^[0-9a-f]{64}$'
    ),
    decision text NOT NULL CHECK (decision IN ('approved', 'revoked')),
    decided_by uuid NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    decision_source text NOT NULL CHECK (
        decision_source IN ('authenticated_super_admin', 'owner_directive_chat')
    ),
    decision_reason text NOT NULL CHECK (
        decision_reason ~ '[^[:space:]]'
        AND length(btrim(decision_reason)) BETWEEN 12 AND 1500
    ),
    decided_at timestamp with time zone NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT singles_consent_approval_actor_source_chk CHECK (
        (decision_source = 'authenticated_super_admin' AND decided_by IS NOT NULL)
        OR (decision_source = 'owner_directive_chat' AND decided_by IS NULL)
    )
);

CREATE INDEX singles_consent_approval_lookup_idx
ON private.singles_consent_document_approval_events
(consent_type, document_version, document_sha256, decided_at DESC, id DESC);

ALTER TABLE private.singles_consent_document_approval_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.singles_consent_document_approval_events FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.singles_guard_consent_approval_event_immutable()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Singles consent approval events are append-only; record a new revocation or approval event instead.'
        USING ERRCODE = '42501';
END;
$function$;

REVOKE ALL ON FUNCTION private.singles_guard_consent_approval_event_immutable()
FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER singles_consent_approval_events_immutable
BEFORE UPDATE OR DELETE ON private.singles_consent_document_approval_events
FOR EACH ROW EXECUTE FUNCTION private.singles_guard_consent_approval_event_immutable();

CREATE OR REPLACE FUNCTION private.singles_consent_document_is_approved(
    p_consent_type text,
    p_document_version text,
    p_document_sha256 text
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT COALESCE((
        SELECT approval_event.decision = 'approved'
        FROM private.singles_consent_document_approval_events AS approval_event
        WHERE approval_event.consent_type = p_consent_type
          AND approval_event.document_version = p_document_version
          AND approval_event.document_sha256 = p_document_sha256
        ORDER BY approval_event.decided_at DESC, approval_event.id DESC
        LIMIT 1
    ), false);
$function$;

REVOKE ALL ON FUNCTION private.singles_consent_document_is_approved(text, text, text)
FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.decide_singles_consent_document_approval(
    p_consent_type text,
    p_document_version text,
    p_document_sha256 text,
    p_decision text,
    p_decision_reason text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_document_id uuid;
    v_event_id uuid;
BEGIN
    IF v_user_id IS NULL OR NOT COALESCE(public.is_super_admin(), false) THEN
        RAISE EXCEPTION 'Only an active Platform Super Admin can approve or revoke a Singles consent document.'
            USING ERRCODE = '42501';
    END IF;

    IF p_consent_type IS NULL OR p_consent_type NOT IN (
        'singles_participation',
        'profile_discovery',
        'faith_data_processing',
        'profile_photos_processing',
        'terms_acceptance',
        'privacy_notice'
    ) THEN
        RAISE EXCEPTION 'Unsupported Singles consent document type.' USING ERRCODE = '22023';
    END IF;

    IF p_decision IS NULL OR p_decision NOT IN ('approved', 'revoked') THEN
        RAISE EXCEPTION 'Decision must be approved or revoked.' USING ERRCODE = '22023';
    END IF;

    IF p_document_version IS NULL
       OR p_document_version !~ '[^[:space:]]'
       OR length(btrim(p_document_version)) NOT BETWEEN 1 AND 80 THEN
        RAISE EXCEPTION 'A valid consent document version is required.' USING ERRCODE = '22023';
    END IF;

    IF p_document_sha256 IS NULL
       OR btrim(p_document_sha256) !~ '^[0-9a-f]{64}$' THEN
        RAISE EXCEPTION 'A valid lowercase SHA-256 content hash is required.' USING ERRCODE = '22023';
    END IF;

    IF p_decision_reason IS NULL
       OR p_decision_reason !~ '[^[:space:]]'
       OR length(btrim(p_decision_reason)) NOT BETWEEN 12 AND 1500 THEN
        RAISE EXCEPTION 'Provide an approval or revocation reason between 12 and 1500 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT d.id
      INTO v_document_id
      FROM public.singles_consent_documents AS d
     WHERE d.consent_type = p_consent_type
       AND d.document_version = btrim(p_document_version)
       AND btrim(d.document_sha256::text) = btrim(p_document_sha256)
       AND d.is_published = true
       AND (p_decision = 'revoked' OR d.is_current = true)
     FOR SHARE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The exact published consent document version and content hash were not found; approval requires the current version.'
            USING ERRCODE = '22023';
    END IF;

    INSERT INTO private.singles_consent_document_approval_events (
        consent_type,
        document_version,
        document_sha256,
        decision,
        decided_by,
        decision_source,
        decision_reason
    ) VALUES (
        p_consent_type,
        btrim(p_document_version),
        btrim(p_document_sha256),
        p_decision,
        v_user_id,
        'authenticated_super_admin',
        btrim(p_decision_reason)
    )
    RETURNING id INTO v_event_id;

    RETURN v_event_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.decide_singles_consent_document_approval(text, text, text, text, text)
FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.decide_singles_consent_document_approval(text, text, text, text, text)
TO authenticated;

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
    v_latest_consent record;
    v_account_status text;
    v_account_blocked boolean;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    IF p_consent_type IS NULL OR p_consent_type NOT IN (
        'singles_participation',
        'profile_discovery',
        'faith_data_processing',
        'profile_photos_processing',
        'terms_acceptance',
        'privacy_notice'
    ) THEN
        RAISE EXCEPTION 'Unsupported Singles consent type.' USING ERRCODE = '22023';
    END IF;

    IF p_consent_action IS NULL OR p_consent_action NOT IN ('granted', 'withdrawn') THEN
        RAISE EXCEPTION 'Consent action must be granted or withdrawn.' USING ERRCODE = '22023';
    END IF;

    IF p_document_version IS NULL
       OR p_document_version !~ '[^[:space:]]'
       OR length(btrim(p_document_version)) NOT BETWEEN 1 AND 80 THEN
        RAISE EXCEPTION 'A valid document version is required.' USING ERRCODE = '22023';
    END IF;

    IF p_consent_action = 'granted' THEN
        IF NOT EXISTS (
            SELECT 1
            FROM public.singles_age_gate AS age_gate
            WHERE age_gate.user_id = v_user_id
              AND age_gate.date_of_birth <= (current_date - interval '18 years')::date
        ) THEN
            RAISE EXCEPTION 'Complete the adult age check before recording Singles consent.'
                USING ERRCODE = '42501';
        END IF;

        SELECT account.status, COALESCE(account.is_blocked, false)
          INTO v_account_status, v_account_blocked
          FROM public.profiles AS account
         WHERE account.id = v_user_id;

        IF NOT FOUND OR v_account_status <> 'active' OR v_account_blocked THEN
            RAISE EXCEPTION 'An active, unblocked BelieversMeet account is required to grant Singles consent.'
                USING ERRCODE = '42501';
        END IF;

        SELECT d.document_sha256
          INTO v_document_sha256
          FROM public.singles_consent_documents AS d
         WHERE d.consent_type = p_consent_type
           AND d.document_version = btrim(p_document_version)
           AND d.is_published = true
           AND d.is_current = true
         FOR SHARE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'The requested consent document is not the current published version.'
                USING ERRCODE = '22023';
        END IF;

        IF NOT private.singles_consent_document_is_approved(
            p_consent_type,
            btrim(p_document_version),
            btrim(v_document_sha256::text)
        ) THEN
            RAISE EXCEPTION 'Consent cannot be granted: this exact document version and content hash has not been approved.'
                USING ERRCODE = '42501';
        END IF;
    ELSE
        SELECT c.consent_action, c.document_version, c.document_sha256
          INTO v_latest_consent
          FROM public.singles_consents AS c
         WHERE c.user_id = v_user_id
           AND c.consent_type = p_consent_type
         ORDER BY c.recorded_at DESC, c.id DESC
         LIMIT 1;

        IF NOT FOUND
           OR v_latest_consent.consent_action <> 'granted'
           OR v_latest_consent.document_version <> btrim(p_document_version) THEN
            RAISE EXCEPTION 'Only the latest active grant for this consent type can be withdrawn.'
                USING ERRCODE = '22023';
        END IF;

        v_document_sha256 := v_latest_consent.document_sha256;

        IF NOT EXISTS (
            SELECT 1
            FROM public.singles_consent_documents AS d
            WHERE d.consent_type = p_consent_type
              AND d.document_version = btrim(p_document_version)
              AND d.document_sha256 = v_document_sha256
        ) THEN
            RAISE EXCEPTION 'The document linked to the latest consent grant could not be found.'
                USING ERRCODE = '22023';
        END IF;
    END IF;

    INSERT INTO public.singles_consents (
        user_id,
        consent_type,
        consent_action,
        document_version,
        document_sha256
    ) VALUES (
        v_user_id,
        p_consent_type,
        p_consent_action,
        btrim(p_document_version),
        v_document_sha256
    )
    RETURNING id INTO v_consent_id;

    IF p_consent_action = 'withdrawn'
       AND p_consent_type IN (
           'singles_participation',
           'faith_data_processing',
           'terms_acceptance',
           'privacy_notice'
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

REVOKE ALL ON FUNCTION public.record_singles_consent(text, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_singles_consent(text, text, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.singles_has_current_consents(p_user_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT COALESCE((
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
          AND private.singles_consent_document_is_approved(
              latest.consent_type,
              latest.document_version,
              btrim(latest.document_sha256::text)
          )
    ), false);
$function$;

CREATE OR REPLACE FUNCTION public.singles_has_current_discovery_consent(p_user_id uuid)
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
         AND current_document.is_published = true
         AND current_document.is_current = true
        WHERE latest.consent_action = 'granted'
          AND private.singles_consent_document_is_approved(
              'profile_discovery',
              latest.document_version,
              btrim(latest.document_sha256::text)
          )
    ), false);
$function$;

CREATE OR REPLACE FUNCTION public.singles_has_current_photo_consent(p_user_id uuid)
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
          AND private.singles_consent_document_is_approved(
              'profile_photos_processing',
              latest.document_version,
              btrim(latest.document_sha256::text)
          )
    ), false);
$function$;

CREATE OR REPLACE FUNCTION public.activate_singles_profile()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_account_status text;
    v_account_blocked boolean;
    v_christian_declaration boolean;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.singles_age_gate AS age_gate
        WHERE age_gate.user_id = v_user_id
          AND age_gate.date_of_birth <= (current_date - interval '18 years')::date
    ) THEN
        RAISE EXCEPTION 'A valid adult age-gate record is required before profile activation.'
            USING ERRCODE = '42501';
    END IF;

    SELECT account.status, COALESCE(account.is_blocked, false)
      INTO v_account_status, v_account_blocked
      FROM public.profiles AS account
     WHERE account.id = v_user_id
     FOR SHARE;

    IF NOT FOUND OR v_account_status <> 'active' OR v_account_blocked THEN
        RAISE EXCEPTION 'An active, unblocked BelieversMeet account is required for Singles profile activation.'
            USING ERRCODE = '42501';
    END IF;

    SELECT singles_profile.christian_declaration
      INTO v_christian_declaration
      FROM public.singles_profiles AS singles_profile
     WHERE singles_profile.user_id = v_user_id
       AND singles_profile.profile_status IN ('draft', 'paused')
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'A draft or paused Singles profile is required before activation.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_christian_declaration IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'A positive Christian declaration is required before Singles profile activation.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT public.singles_has_current_consents(v_user_id) THEN
        RAISE EXCEPTION 'All four required core Singles consents must be granted for the current approved document versions before activation.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE public.singles_profiles
       SET profile_status = 'active',
           updated_at = pg_catalog.clock_timestamp()
     WHERE user_id = v_user_id
       AND profile_status IN ('draft', 'paused');
END;
$function$;

REVOKE ALL ON FUNCTION public.activate_singles_profile() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.activate_singles_profile() TO authenticated;

DO $seed$
DECLARE
    v_document_count integer;
BEGIN
    SELECT count(*)
      INTO v_document_count
      FROM public.singles_consent_documents AS d
     WHERE d.consent_type IN (
         'singles_participation',
         'profile_discovery',
         'faith_data_processing',
         'profile_photos_processing',
         'terms_acceptance',
         'privacy_notice'
     )
       AND d.document_version = '0.3-draft'
       AND d.is_published = true
       AND d.is_current = true;

    -- Existing Staging installations may already contain the six documents
    -- approved by the owner. A clean database has no manually seeded document
    -- content, so there is nothing to approve there. Do not fabricate legal
    -- documents or owner approval events during a clean schema replay.
    IF v_document_count = 0 THEN
        RAISE NOTICE 'No Singles Corner 0.3-draft consent documents exist; skipping owner-directed approval-event seed on this clean database.';
    ELSIF v_document_count <> 6 THEN
        RAISE EXCEPTION
            'Expected either zero or exactly six current published Singles Corner 0.3-draft documents for owner-directed approval; found %.',
            v_document_count;
    ELSE
        INSERT INTO private.singles_consent_document_approval_events (
            consent_type,
            document_version,
            document_sha256,
            decision,
            decided_by,
            decision_source,
            decision_reason
        )
        SELECT
            d.consent_type,
            d.document_version,
            d.document_sha256,
            'approved',
            NULL,
            'owner_directive_chat',
            'Explicit owner instruction in ChatGPT on 2026-12-04. The owner accepts responsibility for the legal content and compliance. This is an owner-directed operational/database approval, not an independent legal review or legal-compliance certification. The current Privacy Notice still contains unresolved placeholders for its effective date, organisational legal identity/registration/address, DPO details, and multiple retention periods; the owner was informed and explicitly directed approval regardless.'
        FROM public.singles_consent_documents AS d
        WHERE d.consent_type IN (
            'singles_participation',
            'profile_discovery',
            'faith_data_processing',
            'profile_photos_processing',
            'terms_acceptance',
            'privacy_notice'
        )
          AND d.document_version = '0.3-draft'
          AND d.is_published = true
          AND d.is_current = true;
    END IF;
END;
$seed$;

COMMIT;