-- BelieversMeet: private Super Admin <-> Church Admin merchant verification conversations.
-- The evidence workflow is separate from the event Pesapal currency enablement gate.
-- Accepting evidence NEVER enables a merchant currency automatically.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
BEGIN
    IF to_regnamespace('private') IS NULL
       OR to_regprocedure('public.is_super_admin()') IS NULL
       OR to_regprocedure('auth.uid()') IS NULL
       OR to_regclass('public.profiles') IS NULL
       OR to_regclass('public.churches') IS NULL
       OR to_regclass('public.notifications') IS NULL
       OR to_regclass('public.accounting_currency_catalog') IS NULL
       OR to_regclass('public.accounting_church_currencies') IS NULL
       OR to_regclass('private.platform_admins') IS NULL
       OR to_regclass('storage.objects') IS NULL
       OR to_regclass('storage.buckets') IS NULL THEN
        RAISE EXCEPTION 'Merchant verification communications preflight failed: required BelieversMeet schemas or helpers are missing.';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'anon')
       OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'authenticated')
       OR NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'service_role') THEN
        RAISE EXCEPTION 'Merchant verification communications preflight failed: required Supabase API roles are missing.';
    END IF;
END;
$preflight$;

CREATE TABLE private.merchant_verification_threads (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE CASCADE,
    currency_code text NOT NULL REFERENCES public.accounting_currency_catalog(currency_code) ON DELETE RESTRICT,
    subject text NOT NULL,
    status text NOT NULL DEFAULT 'awaiting_church'
        CHECK (status IN (
            'awaiting_church',
            'awaiting_super_admin',
            'under_review',
            'evidence_accepted',
            'changes_requested',
            'rejected',
            'closed'
        )),
    created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    updated_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    review_note text,
    evidence_reference text,
    reviewed_by uuid REFERENCES auth.users(id) ON DELETE RESTRICT,
    reviewed_at timestamptz,
    last_message_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    resolved_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT merchant_verification_thread_subject_length
        CHECK (pg_catalog.length(pg_catalog.btrim(subject)) BETWEEN 3 AND 160),
    CONSTRAINT merchant_verification_thread_evidence_length
        CHECK (
            evidence_reference IS NULL
            OR pg_catalog.length(pg_catalog.btrim(evidence_reference)) BETWEEN 3 AND 300
        ),
    CONSTRAINT merchant_verification_thread_review_note_length
        CHECK (
            review_note IS NULL
            OR pg_catalog.length(pg_catalog.btrim(review_note)) BETWEEN 10 AND 1000
        )
);

CREATE UNIQUE INDEX merchant_verification_one_open_thread_per_currency_idx
    ON private.merchant_verification_threads (church_id, currency_code)
    WHERE status NOT IN ('rejected', 'closed');

CREATE INDEX merchant_verification_threads_status_updated_idx
    ON private.merchant_verification_threads (status, updated_at DESC);

CREATE INDEX merchant_verification_threads_church_updated_idx
    ON private.merchant_verification_threads (church_id, updated_at DESC);

CREATE TABLE private.merchant_verification_messages (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    thread_id uuid NOT NULL REFERENCES private.merchant_verification_threads(id) ON DELETE CASCADE,
    sender_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    sender_side text NOT NULL CHECK (sender_side IN ('super_admin', 'church_admin')),
    body text NOT NULL DEFAULT '',
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT merchant_verification_message_body_length
        CHECK (pg_catalog.length(body) <= 5000)
);

CREATE INDEX merchant_verification_messages_thread_created_idx
    ON private.merchant_verification_messages (thread_id, created_at ASC, id ASC);

CREATE TABLE private.merchant_verification_attachments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    thread_id uuid NOT NULL REFERENCES private.merchant_verification_threads(id) ON DELETE CASCADE,
    message_id uuid NOT NULL REFERENCES private.merchant_verification_messages(id) ON DELETE CASCADE,
    uploaded_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    storage_path text NOT NULL UNIQUE,
    file_name text NOT NULL,
    mime_type text NOT NULL CHECK (mime_type IN ('application/pdf', 'image/jpeg', 'image/png', 'image/webp')),
    size_bytes bigint NOT NULL CHECK (size_bytes BETWEEN 1 AND 10485760),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT merchant_verification_attachment_name_length
        CHECK (
            pg_catalog.length(file_name) BETWEEN 1 AND 200
            AND file_name !~ '[/\\]'
        )
);

CREATE INDEX merchant_verification_attachments_message_idx
    ON private.merchant_verification_attachments (message_id, created_at ASC);

CREATE TABLE private.merchant_verification_thread_reads (
    thread_id uuid NOT NULL REFERENCES private.merchant_verification_threads(id) ON DELETE CASCADE,
    user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    last_read_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    PRIMARY KEY (thread_id, user_id)
);

CREATE TABLE private.merchant_verification_thread_audit (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    thread_id uuid NOT NULL REFERENCES private.merchant_verification_threads(id) ON DELETE CASCADE,
    actor_user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    actor_side text NOT NULL CHECK (actor_side IN ('super_admin', 'church_admin')),
    action text NOT NULL CHECK (action IN (
        'request_created',
        'message_sent',
        'review_started',
        'evidence_accepted',
        'changes_requested',
        'rejected',
        'closed'
    )),
    reason text NOT NULL CHECK (pg_catalog.length(pg_catalog.btrim(reason)) BETWEEN 3 AND 1000),
    before_snapshot jsonb,
    after_snapshot jsonb NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

CREATE INDEX merchant_verification_thread_audit_thread_created_idx
    ON private.merchant_verification_thread_audit (thread_id, created_at DESC);

ALTER TABLE private.merchant_verification_threads ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.merchant_verification_threads FORCE ROW LEVEL SECURITY;
ALTER TABLE private.merchant_verification_messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.merchant_verification_messages FORCE ROW LEVEL SECURITY;
ALTER TABLE private.merchant_verification_attachments ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.merchant_verification_attachments FORCE ROW LEVEL SECURITY;
ALTER TABLE private.merchant_verification_thread_reads ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.merchant_verification_thread_reads FORCE ROW LEVEL SECURITY;
ALTER TABLE private.merchant_verification_thread_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.merchant_verification_thread_audit FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
    private.merchant_verification_threads,
    private.merchant_verification_messages,
    private.merchant_verification_attachments,
    private.merchant_verification_thread_reads,
    private.merchant_verification_thread_audit
FROM PUBLIC, anon, authenticated, service_role;

COMMENT ON TABLE private.merchant_verification_threads IS
    'Private Super Admin to Church Admin conversation threads for church-owned Pesapal merchant currency verification.';
COMMENT ON TABLE private.merchant_verification_messages IS
    'Append-only private messages in a merchant verification conversation; message bodies are not copied into audit snapshots.';
COMMENT ON TABLE private.merchant_verification_attachments IS
    'Private PDF/image evidence metadata. Actual bytes live in the private merchant-verification-evidence Storage bucket.';
COMMENT ON TABLE private.merchant_verification_thread_audit IS
    'Append-only status and governance audit trail for merchant verification threads. Evidence acceptance is not merchant currency enablement.';

INSERT INTO storage.buckets (
    id, name, public, file_size_limit, allowed_mime_types
)
VALUES (
    'merchant-verification-evidence',
    'merchant-verification-evidence',
    false,
    10485760,
    ARRAY['application/pdf', 'image/jpeg', 'image/png', 'image/webp']::text[]
)
ON CONFLICT (id) DO UPDATE
SET name = EXCLUDED.name,
    public = false,
    file_size_limit = EXCLUDED.file_size_limit,
    allowed_mime_types = EXCLUDED.allowed_mime_types;

CREATE OR REPLACE FUNCTION public.can_access_merchant_verification_thread(
    p_thread_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_is_super_admin boolean := COALESCE(public.is_super_admin(), false);
BEGIN
    IF v_actor_id IS NULL OR p_thread_id IS NULL THEN
        RETURN false;
    END IF;

    IF v_is_super_admin THEN
        RETURN EXISTS (
            SELECT 1
            FROM private.merchant_verification_threads AS thread
            WHERE thread.id = p_thread_id
        );
    END IF;

    RETURN EXISTS (
        SELECT 1
        FROM private.merchant_verification_threads AS thread
        INNER JOIN public.profiles AS profile
            ON profile.church_id = thread.church_id
        INNER JOIN public.churches AS church
            ON church.id = thread.church_id
        WHERE thread.id = p_thread_id
          AND profile.id = v_actor_id
          AND profile.role IN ('admin', 'church_admin')
          AND profile.status = 'active'
          AND COALESCE(profile.is_blocked, false) IS FALSE
          AND church.status = 'approved'
    );
END;
$function$;

ALTER FUNCTION public.can_access_merchant_verification_thread(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.can_access_merchant_verification_thread(uuid)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_access_merchant_verification_thread(uuid)
TO authenticated;

CREATE OR REPLACE FUNCTION public.can_delete_unattached_merchant_verification_evidence(
    p_thread_id uuid,
    p_storage_path text
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        auth.uid() IS NOT NULL
        AND p_thread_id IS NOT NULL
        AND p_storage_path IS NOT NULL
        AND public.can_access_merchant_verification_thread(p_thread_id)
        AND pg_catalog.split_part(p_storage_path, '/', 1) = p_thread_id::text
        AND pg_catalog.split_part(p_storage_path, '/', 2) = auth.uid()::text
        AND NOT EXISTS (
            SELECT 1
            FROM private.merchant_verification_attachments AS attachment
            WHERE attachment.storage_path = p_storage_path
        );
$function$;

ALTER FUNCTION public.can_delete_unattached_merchant_verification_evidence(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.can_delete_unattached_merchant_verification_evidence(uuid, text)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_delete_unattached_merchant_verification_evidence(uuid, text)
TO authenticated;

DROP POLICY IF EXISTS merchant_verification_evidence_upload ON storage.objects;
DROP POLICY IF EXISTS merchant_verification_evidence_read ON storage.objects;
DROP POLICY IF EXISTS merchant_verification_evidence_cleanup_unattached ON storage.objects;

CREATE POLICY merchant_verification_evidence_upload
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
    bucket_id = 'merchant-verification-evidence'
    AND pg_catalog.array_length(storage.foldername(name), 1) = 2
    AND (storage.foldername(name))[1] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    AND (storage.foldername(name))[2] = (SELECT auth.uid())::text
    AND public.can_access_merchant_verification_thread((storage.foldername(name))[1]::uuid)
);

CREATE POLICY merchant_verification_evidence_read
ON storage.objects
FOR SELECT
TO authenticated
USING (
    bucket_id = 'merchant-verification-evidence'
    AND pg_catalog.array_length(storage.foldername(name), 1) = 2
    AND (storage.foldername(name))[1] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    AND public.can_access_merchant_verification_thread((storage.foldername(name))[1]::uuid)
);

CREATE POLICY merchant_verification_evidence_cleanup_unattached
ON storage.objects
FOR DELETE
TO authenticated
USING (
    bucket_id = 'merchant-verification-evidence'
    AND pg_catalog.array_length(storage.foldername(name), 1) = 2
    AND (storage.foldername(name))[1] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    AND public.can_delete_unattached_merchant_verification_evidence(
        (storage.foldername(name))[1]::uuid,
        name
    )
);

CREATE OR REPLACE FUNCTION public.list_my_merchant_verification_threads(
    p_status text DEFAULT 'all',
    p_church_id uuid DEFAULT NULL
)
RETURNS TABLE (
    thread_id uuid,
    church_id uuid,
    church_name text,
    currency_code text,
    currency_name text,
    subject text,
    status text,
    last_message_at timestamptz,
    created_at timestamptz,
    unread_count integer
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_is_super_admin boolean := COALESCE(public.is_super_admin(), false);
    v_actor_church_id uuid;
    v_actor_role text;
    v_actor_status text;
    v_actor_blocked boolean;
    v_church_status text;
    v_filter text := COALESCE(NULLIF(pg_catalog.lower(pg_catalog.btrim(p_status)), ''), 'all');
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.'
            USING ERRCODE = '42501';
    END IF;

    IF v_filter NOT IN (
        'all', 'awaiting_church', 'awaiting_super_admin', 'under_review',
        'evidence_accepted', 'changes_requested', 'rejected', 'closed'
    ) THEN
        RAISE EXCEPTION 'Choose a valid merchant verification status filter.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT v_is_super_admin THEN
        SELECT
            profile.church_id,
            profile.role,
            profile.status,
            COALESCE(profile.is_blocked, false),
            church.status
        INTO
            v_actor_church_id,
            v_actor_role,
            v_actor_status,
            v_actor_blocked,
            v_church_status
        FROM public.profiles AS profile
        LEFT JOIN public.churches AS church
            ON church.id = profile.church_id
        WHERE profile.id = v_actor_id;

        IF NOT FOUND
           OR v_actor_role NOT IN ('admin', 'church_admin')
           OR v_actor_status IS DISTINCT FROM 'active'
           OR v_actor_blocked IS TRUE
           OR v_actor_church_id IS NULL
           OR v_church_status IS DISTINCT FROM 'approved' THEN
            RAISE EXCEPTION 'An active Church Admin of an approved church is required.'
                USING ERRCODE = '42501';
        END IF;

        IF p_church_id IS NOT NULL AND p_church_id IS DISTINCT FROM v_actor_church_id THEN
            RAISE EXCEPTION 'You cannot view another church merchant verification conversation.'
                USING ERRCODE = '42501';
        END IF;
    END IF;

    RETURN QUERY
    SELECT
        thread.id,
        thread.church_id,
        church.name,
        thread.currency_code,
        currency.currency_name,
        thread.subject,
        thread.status,
        thread.last_message_at,
        thread.created_at,
        (
            SELECT pg_catalog.count(*)::integer
            FROM private.merchant_verification_messages AS message
            WHERE message.thread_id = thread.id
              AND message.sender_id <> v_actor_id
              AND message.created_at > COALESCE(
                  (
                      SELECT read_state.last_read_at
                      FROM private.merchant_verification_thread_reads AS read_state
                      WHERE read_state.thread_id = thread.id
                        AND read_state.user_id = v_actor_id
                  ),
                  '-infinity'::timestamptz
              )
        ) AS unread_count
    FROM private.merchant_verification_threads AS thread
    INNER JOIN public.churches AS church
        ON church.id = thread.church_id
    INNER JOIN public.accounting_currency_catalog AS currency
        ON currency.currency_code = thread.currency_code
    WHERE (v_is_super_admin OR thread.church_id = v_actor_church_id)
      AND (v_is_super_admin IS FALSE OR p_church_id IS NULL OR thread.church_id = p_church_id)
      AND (v_filter = 'all' OR thread.status = v_filter)
    ORDER BY thread.last_message_at DESC, thread.id DESC;
END;
$function$;

ALTER FUNCTION public.list_my_merchant_verification_threads(text, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.list_my_merchant_verification_threads(text, uuid)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.list_my_merchant_verification_threads(text, uuid)
TO authenticated;

CREATE OR REPLACE FUNCTION public.get_my_merchant_verification_thread(
    p_thread_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_result jsonb;
BEGIN
    IF NOT public.can_access_merchant_verification_thread(p_thread_id) THEN
        RAISE EXCEPTION 'This merchant verification conversation is not available to your account.'
            USING ERRCODE = '42501';
    END IF;

    SELECT pg_catalog.jsonb_build_object(
        'thread',
        pg_catalog.to_jsonb(thread)
            || pg_catalog.jsonb_build_object(
                'church_name', church.name,
                'currency_name', currency.currency_name
            ),
        'messages',
        COALESCE((
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'id', message.id,
                    'sender_id', message.sender_id,
                    'sender_side', message.sender_side,
                    'sender_name', COALESCE(profile.full_name, profile.display_name,
                        CASE WHEN message.sender_side = 'super_admin' THEN 'BelieversMeet Super Admin' ELSE 'Church Admin' END),
                    'body', message.body,
                    'created_at', message.created_at,
                    'attachments',
                    COALESCE((
                        SELECT pg_catalog.jsonb_agg(
                            pg_catalog.jsonb_build_object(
                                'id', attachment.id,
                                'storage_path', attachment.storage_path,
                                'file_name', attachment.file_name,
                                'mime_type', attachment.mime_type,
                                'size_bytes', attachment.size_bytes
                            )
                            ORDER BY attachment.created_at ASC
                        )
                        FROM private.merchant_verification_attachments AS attachment
                        WHERE attachment.message_id = message.id
                    ), '[]'::jsonb)
                )
                ORDER BY message.created_at ASC, message.id ASC
            )
            FROM private.merchant_verification_messages AS message
            LEFT JOIN public.profiles AS profile
                ON profile.id = message.sender_id
            WHERE message.thread_id = thread.id
        ), '[]'::jsonb)
    )
    INTO v_result
    FROM private.merchant_verification_threads AS thread
    INNER JOIN public.churches AS church
        ON church.id = thread.church_id
    INNER JOIN public.accounting_currency_catalog AS currency
        ON currency.currency_code = thread.currency_code
    WHERE thread.id = p_thread_id;

    RETURN v_result;
END;
$function$;

ALTER FUNCTION public.get_my_merchant_verification_thread(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_my_merchant_verification_thread(uuid)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_my_merchant_verification_thread(uuid)
TO authenticated;

CREATE OR REPLACE FUNCTION public.mark_my_merchant_verification_thread_read(
    p_thread_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
BEGIN
    IF v_actor_id IS NULL
       OR NOT public.can_access_merchant_verification_thread(p_thread_id) THEN
        RAISE EXCEPTION 'This merchant verification conversation is not available to your account.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.merchant_verification_thread_reads (
        thread_id, user_id, last_read_at
    )
    VALUES (
        p_thread_id, v_actor_id, pg_catalog.clock_timestamp()
    )
    ON CONFLICT (thread_id, user_id)
    DO UPDATE SET last_read_at = EXCLUDED.last_read_at;

    RETURN true;
END;
$function$;

ALTER FUNCTION public.mark_my_merchant_verification_thread_read(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.mark_my_merchant_verification_thread_read(uuid)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.mark_my_merchant_verification_thread_read(uuid)
TO authenticated;

CREATE OR REPLACE FUNCTION public.create_merchant_verification_request(
    p_church_id uuid,
    p_currency_code text,
    p_subject text,
    p_message text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_currency_code text := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_currency_code, '')));
    v_subject text := pg_catalog.btrim(COALESCE(p_subject, ''));
    v_message text := pg_catalog.btrim(COALESCE(p_message, ''));
    v_church_status text;
    v_thread_id uuid;
    v_message_id uuid;
    v_after jsonb;
BEGIN
    IF v_actor_id IS NULL OR NOT COALESCE(public.is_super_admin(), false) THEN
        RAISE EXCEPTION 'Only an allowlisted Super Admin may create a merchant verification request.'
            USING ERRCODE = '42501';
    END IF;

    IF p_church_id IS NULL
       OR v_currency_code !~ '^[A-Z]{3}$'
       OR pg_catalog.length(v_subject) NOT BETWEEN 3 AND 160
       OR pg_catalog.length(v_message) NOT BETWEEN 1 AND 5000 THEN
        RAISE EXCEPTION 'A church, valid ISO currency, subject and message are required.'
            USING ERRCODE = '22023';
    END IF;

    SELECT church.status
      INTO v_church_status
      FROM public.churches AS church
     WHERE church.id = p_church_id
     FOR UPDATE;

    IF NOT FOUND OR v_church_status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'Merchant verification can be requested only for an approved church.'
            USING ERRCODE = '55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.accounting_currency_catalog AS currency
        INNER JOIN public.accounting_church_currencies AS enabled_currency
            ON enabled_currency.currency_code = currency.currency_code
           AND enabled_currency.church_id = p_church_id
           AND enabled_currency.is_enabled IS TRUE
        WHERE currency.currency_code = v_currency_code
          AND currency.is_current IS TRUE
          AND currency.is_platform_supported IS TRUE
          AND currency.iso_item_type = 'currency'
          AND currency.is_fund IS FALSE
          AND currency.minor_unit_exponent BETWEEN 0 AND 4
          AND (currency.valid_from IS NULL OR currency.valid_from <= CURRENT_DATE)
          AND (currency.valid_to IS NULL OR currency.valid_to >= CURRENT_DATE)
    ) THEN
        RAISE EXCEPTION 'The selected currency must be current, supported and enabled in this church Accounting settings.'
            USING ERRCODE = '55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.profiles AS profile
        WHERE profile.church_id = p_church_id
          AND profile.role IN ('admin', 'church_admin')
          AND profile.status = 'active'
          AND COALESCE(profile.is_blocked, false) IS FALSE
    ) THEN
        RAISE EXCEPTION 'No active Church Admin is available to receive this verification request.'
            USING ERRCODE = '55000';
    END IF;

    INSERT INTO private.merchant_verification_threads (
        church_id, currency_code, subject, status, created_by, updated_by
    )
    VALUES (
        p_church_id, v_currency_code, v_subject, 'awaiting_church', v_actor_id, v_actor_id
    )
    ON CONFLICT (church_id, currency_code)
        WHERE status NOT IN ('rejected', 'closed')
    DO NOTHING
    RETURNING id INTO v_thread_id;

    IF v_thread_id IS NULL THEN
        RAISE EXCEPTION 'An active conversation already exists for this church and currency. Open it to continue; duplicate requests are not created.'
            USING ERRCODE = '23505';
    END IF;

    INSERT INTO private.merchant_verification_messages (
        thread_id, sender_id, sender_side, body
    )
    VALUES (
        v_thread_id, v_actor_id, 'super_admin', v_message
    )
    RETURNING id INTO v_message_id;

    SELECT pg_catalog.to_jsonb(thread)
      INTO v_after
      FROM private.merchant_verification_threads AS thread
     WHERE thread.id = v_thread_id;

    INSERT INTO private.merchant_verification_thread_audit (
        thread_id, actor_user_id, actor_side, action, reason, before_snapshot, after_snapshot
    )
    VALUES (
        v_thread_id, v_actor_id, 'super_admin', 'request_created',
        'Merchant verification request created.', NULL, v_after
    );

    INSERT INTO public.notifications (
        user_id, church_id, title, message, type, is_read, actor_id, link
    )
    SELECT
        profile.id,
        p_church_id,
        'Pesapal merchant verification requested',
        'BelieversMeet has requested merchant confirmation for ' || v_currency_code || '. Open the private conversation to respond.',
        'merchant_verification',
        false,
        v_actor_id,
        '/church-dashboard.html?merchant_verification_thread=' || v_thread_id::text || '#merchant-verification-centre'
    FROM public.profiles AS profile
    WHERE profile.church_id = p_church_id
      AND profile.role IN ('admin', 'church_admin')
      AND profile.status = 'active'
      AND COALESCE(profile.is_blocked, false) IS FALSE;

    RETURN v_thread_id;
END;
$function$;

ALTER FUNCTION public.create_merchant_verification_request(uuid, text, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.create_merchant_verification_request(uuid, text, text, text)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_merchant_verification_request(uuid, text, text, text)
TO authenticated;

CREATE OR REPLACE FUNCTION public.send_merchant_verification_message(
    p_thread_id uuid,
    p_body text,
    p_attachments jsonb DEFAULT '[]'::jsonb
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_is_super_admin boolean := COALESCE(public.is_super_admin(), false);
    v_actor_church_id uuid;
    v_actor_role text;
    v_actor_status text;
    v_actor_blocked boolean;
    v_church_status text;
    v_sender_side text;
    v_thread private.merchant_verification_threads%ROWTYPE;
    v_message_id uuid;
    v_item jsonb;
    v_storage_path text;
    v_file_name text;
    v_mime_type text;
    v_size_bytes bigint;
    v_attachment_count integer;
    v_before jsonb;
    v_after jsonb;
    v_next_status text;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.'
            USING ERRCODE = '42501';
    END IF;

    IF p_attachments IS NULL OR pg_catalog.jsonb_typeof(p_attachments) <> 'array' THEN
        RAISE EXCEPTION 'Attachments must be a JSON array.'
            USING ERRCODE = '22023';
    END IF;

    v_attachment_count := pg_catalog.jsonb_array_length(p_attachments);
    IF v_attachment_count > 5 THEN
        RAISE EXCEPTION 'A message may contain at most five evidence attachments.'
            USING ERRCODE = '22023';
    END IF;

    IF pg_catalog.length(COALESCE(p_body, '')) > 5000
       OR (pg_catalog.length(pg_catalog.btrim(COALESCE(p_body, ''))) = 0 AND v_attachment_count = 0) THEN
        RAISE EXCEPTION 'Enter a message up to 5,000 characters or attach evidence.'
            USING ERRCODE = '22023';
    END IF;

    IF v_is_super_admin THEN
        v_sender_side := 'super_admin';
    ELSE
        SELECT
            profile.church_id,
            profile.role,
            profile.status,
            COALESCE(profile.is_blocked, false),
            church.status
        INTO
            v_actor_church_id,
            v_actor_role,
            v_actor_status,
            v_actor_blocked,
            v_church_status
        FROM public.profiles AS profile
        LEFT JOIN public.churches AS church
            ON church.id = profile.church_id
        WHERE profile.id = v_actor_id;

        IF NOT FOUND
           OR v_actor_role NOT IN ('admin', 'church_admin')
           OR v_actor_status IS DISTINCT FROM 'active'
           OR v_actor_blocked IS TRUE
           OR v_church_status IS DISTINCT FROM 'approved' THEN
            RAISE EXCEPTION 'An active Church Admin of an approved church is required.'
                USING ERRCODE = '42501';
        END IF;
        v_sender_side := 'church_admin';
    END IF;

    IF NOT public.can_access_merchant_verification_thread(p_thread_id) THEN
        RAISE EXCEPTION 'This merchant verification conversation is not available to your account.'
            USING ERRCODE = '42501';
    END IF;

    SELECT *
      INTO v_thread
      FROM private.merchant_verification_threads AS thread
     WHERE thread.id = p_thread_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Merchant verification conversation not found.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_thread.status IN ('rejected', 'closed') THEN
        RAISE EXCEPTION 'This conversation is closed. A new request is required for further review.'
            USING ERRCODE = '55000';
    END IF;

    IF v_sender_side = 'church_admin'
       AND v_actor_church_id IS DISTINCT FROM v_thread.church_id THEN
        RAISE EXCEPTION 'You cannot reply to another church merchant verification conversation.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.merchant_verification_messages (
        thread_id, sender_id, sender_side, body
    )
    VALUES (
        p_thread_id, v_actor_id, v_sender_side, COALESCE(p_body, '')
    )
    RETURNING id INTO v_message_id;

    FOR v_item IN
        SELECT attachment.value
        FROM pg_catalog.jsonb_array_elements(p_attachments) AS attachment(value)
    LOOP
        v_storage_path := COALESCE(v_item ->> 'storage_path', '');
        v_file_name := COALESCE(v_item ->> 'file_name', '');
        v_mime_type := COALESCE(v_item ->> 'mime_type', '');

        IF COALESCE(v_item ->> 'size_bytes', '') !~ '^[0-9]{1,8}$' THEN
            RAISE EXCEPTION 'An evidence attachment has an invalid file size.'
                USING ERRCODE = '22023';
        END IF;
        v_size_bytes := (v_item ->> 'size_bytes')::bigint;

        IF v_storage_path !~ (
                '^' || p_thread_id::text || '/' || v_actor_id::text
                || '/[0-9a-f-]{36}\.(pdf|png|jpe?g|webp)$'
           )
           OR pg_catalog.length(v_file_name) NOT BETWEEN 1 AND 200
           OR v_file_name ~ '[/\\]'
           OR v_mime_type NOT IN ('application/pdf', 'image/jpeg', 'image/png', 'image/webp')
           OR v_size_bytes NOT BETWEEN 1 AND 10485760 THEN
            RAISE EXCEPTION 'An evidence attachment is invalid or exceeds the 10 MB limit.'
                USING ERRCODE = '22023';
        END IF;

        IF NOT EXISTS (
            SELECT 1
            FROM storage.objects AS object
            WHERE object.bucket_id = 'merchant-verification-evidence'
              AND object.name = v_storage_path
        ) THEN
            RAISE EXCEPTION 'An uploaded evidence file could not be found. Please upload it again.'
                USING ERRCODE = 'P0002';
        END IF;

        INSERT INTO private.merchant_verification_attachments (
            thread_id, message_id, uploaded_by, storage_path, file_name, mime_type, size_bytes
        )
        VALUES (
            p_thread_id, v_message_id, v_actor_id, v_storage_path, v_file_name, v_mime_type, v_size_bytes
        );
    END LOOP;

    v_next_status := CASE
        WHEN v_sender_side = 'super_admin' THEN 'awaiting_church'
        ELSE 'awaiting_super_admin'
    END;

    UPDATE private.merchant_verification_threads
       SET status = v_next_status,
           updated_by = v_actor_id,
           last_message_at = pg_catalog.clock_timestamp(),
           updated_at = pg_catalog.clock_timestamp()
     WHERE id = p_thread_id;

    v_before := pg_catalog.jsonb_build_object('status', v_thread.status);
    v_after := pg_catalog.jsonb_build_object('status', v_next_status, 'last_message_at', pg_catalog.clock_timestamp());

    INSERT INTO private.merchant_verification_thread_audit (
        thread_id, actor_user_id, actor_side, action, reason, before_snapshot, after_snapshot
    )
    VALUES (
        p_thread_id, v_actor_id, v_sender_side, 'message_sent',
        'Conversation message sent.', v_before, v_after
    );

    IF v_sender_side = 'super_admin' THEN
        INSERT INTO public.notifications (
            user_id, church_id, title, message, type, is_read, actor_id, link
        )
        SELECT
            profile.id,
            v_thread.church_id,
            'New merchant verification message',
            'BelieversMeet sent a new message about ' || v_thread.currency_code || ' merchant verification.',
            'merchant_verification',
            false,
            v_actor_id,
            '/church-dashboard.html?merchant_verification_thread=' || p_thread_id::text || '#merchant-verification-centre'
        FROM public.profiles AS profile
        WHERE profile.church_id = v_thread.church_id
          AND profile.role IN ('admin', 'church_admin')
          AND profile.status = 'active'
          AND COALESCE(profile.is_blocked, false) IS FALSE;
    ELSE
        INSERT INTO public.notifications (
            user_id, church_id, title, message, type, is_read, actor_id, link
        )
        SELECT
            platform_admin.user_id,
            v_thread.church_id,
            'Church replied to merchant verification',
            'A Church Admin replied about ' || v_thread.currency_code || ' merchant verification.',
            'merchant_verification',
            false,
            v_actor_id,
            '/super-admin.html?merchant_verification_thread=' || p_thread_id::text || '#merchant-verification-centre'
        FROM private.platform_admins AS platform_admin
        INNER JOIN public.profiles AS profile
            ON profile.id = platform_admin.user_id
        WHERE profile.status = 'active'
          AND COALESCE(profile.is_blocked, false) IS FALSE;
    END IF;

    RETURN v_message_id;
END;
$function$;

ALTER FUNCTION public.send_merchant_verification_message(uuid, text, jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.send_merchant_verification_message(uuid, text, jsonb)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.send_merchant_verification_message(uuid, text, jsonb)
TO authenticated;

CREATE OR REPLACE FUNCTION public.review_merchant_verification_thread(
    p_thread_id uuid,
    p_decision text,
    p_note text,
    p_evidence_reference text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_decision text := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_decision, '')));
    v_note text := pg_catalog.btrim(COALESCE(p_note, ''));
    v_evidence text := NULLIF(pg_catalog.btrim(COALESCE(p_evidence_reference, '')), '');
    v_thread private.merchant_verification_threads%ROWTYPE;
    v_after jsonb;
    v_resolved_at timestamptz;
    v_action text;
BEGIN
    IF v_actor_id IS NULL OR NOT COALESCE(public.is_super_admin(), false) THEN
        RAISE EXCEPTION 'Only an allowlisted Super Admin may review merchant verification evidence.'
            USING ERRCODE = '42501';
    END IF;

    IF v_decision NOT IN ('under_review', 'evidence_accepted', 'changes_requested', 'rejected', 'closed')
       OR pg_catalog.length(v_note) NOT BETWEEN 10 AND 1000 THEN
        RAISE EXCEPTION 'Choose a valid review decision and enter a 10–1,000 character review note.'
            USING ERRCODE = '22023';
    END IF;

    IF v_decision = 'evidence_accepted'
       AND (v_evidence IS NULL OR pg_catalog.length(v_evidence) NOT BETWEEN 3 AND 300) THEN
        RAISE EXCEPTION 'A written Pesapal confirmation reference (3–300 characters) is required before evidence can be accepted.'
            USING ERRCODE = '22023';
    END IF;

    SELECT *
      INTO v_thread
      FROM private.merchant_verification_threads AS thread
     WHERE thread.id = p_thread_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Merchant verification conversation not found.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_thread.status IN ('rejected', 'closed') THEN
        RAISE EXCEPTION 'This conversation is already closed. Create a new request to start another review.'
            USING ERRCODE = '55000';
    END IF;

    v_resolved_at := CASE
        WHEN v_decision IN ('evidence_accepted', 'rejected', 'closed') THEN pg_catalog.clock_timestamp()
        ELSE NULL
    END;

    UPDATE private.merchant_verification_threads
       SET status = v_decision,
           review_note = v_note,
           evidence_reference = CASE WHEN v_decision = 'evidence_accepted' THEN v_evidence ELSE NULL END,
           reviewed_by = v_actor_id,
           reviewed_at = pg_catalog.clock_timestamp(),
           resolved_at = v_resolved_at,
           updated_by = v_actor_id,
           updated_at = pg_catalog.clock_timestamp()
     WHERE id = p_thread_id;

    SELECT pg_catalog.to_jsonb(thread)
      INTO v_after
      FROM private.merchant_verification_threads AS thread
     WHERE thread.id = p_thread_id;

    v_action := CASE v_decision
        WHEN 'under_review' THEN 'review_started'
        WHEN 'evidence_accepted' THEN 'evidence_accepted'
        WHEN 'changes_requested' THEN 'changes_requested'
        WHEN 'rejected' THEN 'rejected'
        ELSE 'closed'
    END;

    INSERT INTO private.merchant_verification_thread_audit (
        thread_id, actor_user_id, actor_side, action, reason, before_snapshot, after_snapshot
    )
    VALUES (
        p_thread_id, v_actor_id, 'super_admin', v_action,
        v_note, pg_catalog.to_jsonb(v_thread), v_after
    );

    INSERT INTO public.notifications (
        user_id, church_id, title, message, type, is_read, actor_id, link
    )
    SELECT
        profile.id,
        v_thread.church_id,
        CASE v_decision
            WHEN 'evidence_accepted' THEN 'Merchant evidence accepted'
            WHEN 'changes_requested' THEN 'More merchant verification information needed'
            WHEN 'rejected' THEN 'Merchant verification declined'
            WHEN 'closed' THEN 'Merchant verification conversation closed'
            ELSE 'Merchant verification is under review'
        END,
        CASE v_decision
            WHEN 'evidence_accepted' THEN
                'The evidence for ' || v_thread.currency_code || ' has been accepted. Online event-ticket checkout is not enabled automatically; the platform Super Admin must complete the separate merchant capability step.'
            WHEN 'changes_requested' THEN
                'BelieversMeet needs more information for ' || v_thread.currency_code || ' merchant verification. Open the conversation to see the review note.'
            WHEN 'rejected' THEN
                'The ' || v_thread.currency_code || ' merchant verification request was declined. Open the conversation for the review note.'
            WHEN 'closed' THEN
                'The ' || v_thread.currency_code || ' merchant verification conversation was closed.'
            ELSE
                'The ' || v_thread.currency_code || ' merchant verification evidence is under review.'
        END,
        'merchant_verification',
        false,
        v_actor_id,
        '/church-dashboard.html?merchant_verification_thread=' || p_thread_id::text || '#merchant-verification-centre'
    FROM public.profiles AS profile
    WHERE profile.church_id = v_thread.church_id
      AND profile.role IN ('admin', 'church_admin')
      AND profile.status = 'active'
      AND COALESCE(profile.is_blocked, false) IS FALSE;

    RETURN pg_catalog.jsonb_build_object(
        'thread_id', p_thread_id,
        'status', v_decision,
        'evidence_reference', CASE WHEN v_decision = 'evidence_accepted' THEN v_evidence ELSE NULL END,
        'currency_enabled', false
    );
END;
$function$;

ALTER FUNCTION public.review_merchant_verification_thread(uuid, text, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.review_merchant_verification_thread(uuid, text, text, text)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.review_merchant_verification_thread(uuid, text, text, text)
TO authenticated;

COMMENT ON FUNCTION public.review_merchant_verification_thread(uuid, text, text, text) IS
'Allows an allowlisted Super Admin to record a merchant verification review decision. Evidence acceptance never enables Pesapal event-ticket checkout; that remains a separate audited capability action.';

-- Link the existing audited capability action to an accepted communication record.
-- The former function is retained as an internal private mutation so enablement
-- cannot bypass the church/currency-specific accepted evidence conversation.
ALTER FUNCTION public.super_admin_set_church_pesapal_currency_capability(uuid, text, boolean, text, text)
    RENAME TO super_admin_set_church_pesapal_currency_capability_unlinked_v1;

ALTER FUNCTION public.super_admin_set_church_pesapal_currency_capability_unlinked_v1(uuid, text, boolean, text, text)
    SET SCHEMA private;

REVOKE ALL ON FUNCTION private.super_admin_set_church_pesapal_currency_capability_unlinked_v1(uuid, text, boolean, text, text)
FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION public.super_admin_set_church_pesapal_currency_capability(
    p_church_id uuid,
    p_currency_code text,
    p_is_enabled boolean,
    p_evidence_reference text,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_currency_code text := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_currency_code, '')));
    v_evidence text := NULLIF(pg_catalog.btrim(COALESCE(p_evidence_reference, '')), '');
BEGIN
    IF auth.uid() IS NULL OR NOT COALESCE(public.is_super_admin(), false) THEN
        RAISE EXCEPTION 'Only an allowlisted Super Admin may change church Pesapal currency capabilities.'
            USING ERRCODE = '42501';
    END IF;

    IF p_is_enabled IS TRUE AND NOT EXISTS (
        SELECT 1
        FROM private.merchant_verification_threads AS thread
        WHERE thread.church_id = p_church_id
          AND thread.currency_code = v_currency_code
          AND thread.status = 'evidence_accepted'
          AND thread.evidence_reference = v_evidence
    ) THEN
        RAISE EXCEPTION 'Enablement requires an accepted merchant verification conversation for this church and currency, using the same written Pesapal confirmation reference.'
            USING ERRCODE = '55000';
    END IF;

    RETURN private.super_admin_set_church_pesapal_currency_capability_unlinked_v1(
        p_church_id,
        p_currency_code,
        p_is_enabled,
        p_evidence_reference,
        p_reason
    );
END;
$function$;

ALTER FUNCTION public.super_admin_set_church_pesapal_currency_capability(uuid, text, boolean, text, text)
    OWNER TO postgres;

REVOKE ALL ON FUNCTION public.super_admin_set_church_pesapal_currency_capability(uuid, text, boolean, text, text)
FROM PUBLIC, anon, service_role;

GRANT EXECUTE ON FUNCTION public.super_admin_set_church_pesapal_currency_capability(uuid, text, boolean, text, text)
TO authenticated;

COMMENT ON FUNCTION public.super_admin_set_church_pesapal_currency_capability(uuid, text, boolean, text, text) IS
    'Super Admin merchant capability mutation. Enabling requires the exact written Pesapal reference recorded in an evidence_accepted private merchant verification conversation for the same church and currency; disabling remains available.';

NOTIFY pgrst, 'reload schema';

COMMIT;
