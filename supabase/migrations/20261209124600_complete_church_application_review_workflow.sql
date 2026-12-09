BEGIN;

CREATE TABLE IF NOT EXISTS public.church_application_documents (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE CASCADE,
    applicant_user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    storage_path text NOT NULL UNIQUE,
    original_filename text NOT NULL,
    document_type text NOT NULL
        CHECK (document_type IN ('registration_certificate', 'authorization_letter', 'other')),
    content_type text NOT NULL
        CHECK (content_type IN ('application/pdf', 'image/jpeg', 'image/png', 'image/webp')),
    file_size_bytes integer NOT NULL
        CHECK (file_size_bytes BETWEEN 1 AND 5242880),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

CREATE INDEX IF NOT EXISTS church_application_documents_church_created_idx
    ON public.church_application_documents (church_id, created_at DESC);

ALTER TABLE public.church_application_documents ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.church_application_documents
    FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.church_application_documents TO authenticated;

DROP POLICY IF EXISTS church_application_documents_read_owner_or_platform_admin
    ON public.church_application_documents;
CREATE POLICY church_application_documents_read_owner_or_platform_admin
    ON public.church_application_documents
    FOR SELECT TO authenticated
    USING (
        public.is_super_admin()
        OR applicant_user_id = (SELECT auth.uid())
    );

INSERT INTO storage.buckets (
    id, name, public, file_size_limit, allowed_mime_types
)
VALUES (
    'church-application-documents',
    'church-application-documents',
    false,
    5242880,
    ARRAY['application/pdf', 'image/jpeg', 'image/png', 'image/webp']::text[]
)
ON CONFLICT (id) DO UPDATE
SET public = false,
    file_size_limit = 5242880,
    allowed_mime_types = ARRAY['application/pdf', 'image/jpeg', 'image/png', 'image/webp']::text[];

DROP POLICY IF EXISTS church_application_documents_storage_insert
    ON storage.objects;
CREATE POLICY church_application_documents_storage_insert
    ON storage.objects
    FOR INSERT TO authenticated
    WITH CHECK (
        bucket_id = 'church-application-documents'
        AND split_part(name, '/', 1) = (SELECT auth.uid())::text
        AND name ~ '^[0-9a-f-]{36}/[0-9a-f-]{36}/[A-Za-z0-9._-]+$'
        AND EXISTS (
            SELECT 1
            FROM public.churches AS c
            WHERE c.id::text = split_part(name, '/', 2)
              AND c.applicant_user_id = (SELECT auth.uid())
              AND c.status IN ('pending', 'changes requested', 'changes_requested', 'rejected')
        )
    );

DROP POLICY IF EXISTS church_application_documents_storage_read
    ON storage.objects;
CREATE POLICY church_application_documents_storage_read
    ON storage.objects
    FOR SELECT TO authenticated
    USING (
        bucket_id = 'church-application-documents'
        AND (
            public.is_super_admin()
            OR EXISTS (
                SELECT 1
                FROM public.church_application_documents AS d
                WHERE d.storage_path = storage.objects.name
                  AND d.applicant_user_id = (SELECT auth.uid())
            )
        )
    );

DROP POLICY IF EXISTS church_application_documents_storage_delete
    ON storage.objects;
CREATE POLICY church_application_documents_storage_delete
    ON storage.objects
    FOR DELETE TO authenticated
    USING (
        bucket_id = 'church-application-documents'
        AND (
            public.is_super_admin()
            OR (
                split_part(name, '/', 1) = (SELECT auth.uid())::text
                AND EXISTS (
                    SELECT 1
                    FROM public.churches AS c
                    WHERE c.id::text = split_part(name, '/', 2)
                      AND c.applicant_user_id = (SELECT auth.uid())
                      AND c.status IN ('pending', 'changes requested', 'changes_requested', 'rejected')
                )
            )
        )
    );

CREATE OR REPLACE FUNCTION public.add_my_church_application_document(
    p_church_id uuid,
    p_storage_path text,
    p_original_filename text,
    p_document_type text,
    p_content_type text,
    p_file_size_bytes integer
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_status text;
    v_document_id uuid;
    v_filename text := NULLIF(pg_catalog.btrim(COALESCE(p_original_filename, '')), '');
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication required.'
            USING ERRCODE = '42501';
    END IF;

    IF p_church_id IS NULL
       OR p_storage_path IS NULL
       OR v_filename IS NULL
       OR pg_catalog.length(v_filename) > 240
       OR p_file_size_bytes IS NULL
       OR p_file_size_bytes < 1
       OR p_file_size_bytes > 5242880
       OR p_document_type NOT IN ('registration_certificate', 'authorization_letter', 'other')
       OR p_content_type NOT IN ('application/pdf', 'image/jpeg', 'image/png', 'image/webp')
    THEN
        RAISE EXCEPTION 'The supporting document details are invalid. Use a PDF, JPG, PNG or WebP file up to 5 MB.'
            USING ERRCODE = '22023';
    END IF;

    IF p_storage_path !~ (
        '^' || v_actor_id::text || '/' || p_church_id::text || '/[A-Za-z0-9._-]+$'
    ) THEN
        RAISE EXCEPTION 'The supporting document path is not valid for this application.'
            USING ERRCODE = '42501';
    END IF;

    SELECT c.status
      INTO v_church_status
      FROM public.churches AS c
      JOIN public.profiles AS p
        ON p.id = v_actor_id
       AND p.church_id = c.id
     WHERE c.id = p_church_id
       AND c.applicant_user_id = v_actor_id
     FOR UPDATE OF c;

    IF NOT FOUND
       OR v_church_status NOT IN ('pending', 'changes requested', 'changes_requested', 'rejected')
    THEN
        RAISE EXCEPTION 'Supporting documents can only be added to your own application awaiting review or resubmission.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM storage.objects AS o
        WHERE o.bucket_id = 'church-application-documents'
          AND o.name = p_storage_path
          AND o.owner = v_actor_id
    ) THEN
        RAISE EXCEPTION 'The uploaded file could not be verified. Please upload it again.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO public.church_application_documents (
        church_id, applicant_user_id, storage_path, original_filename,
        document_type, content_type, file_size_bytes
    )
    VALUES (
        p_church_id, v_actor_id, p_storage_path, v_filename,
        p_document_type, p_content_type, p_file_size_bytes
    )
    RETURNING id INTO v_document_id;

    RETURN v_document_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.add_my_church_application_document(
    uuid, text, text, text, text, integer
) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.add_my_church_application_document(
    uuid, text, text, text, text, integer
) TO authenticated;

CREATE OR REPLACE FUNCTION public.submit_church_application(
    p_name text,
    p_location text,
    p_address text,
    p_logo_url text,
    p_admin_position text,
    p_country_code text,
    p_billing_currency text,
    p_admin_phone text
)
RETURNS TABLE(church_id uuid, join_code text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_phone text := pg_catalog.regexp_replace(
        pg_catalog.btrim(COALESCE(p_admin_phone, '')),
        '[^0-9+]', '', 'g'
    );
    v_church_id uuid;
    v_updated_rows integer;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Please sign in before submitting a church application.'
            USING ERRCODE = '42501';
    END IF;

    IF v_phone !~ '^\+?[0-9]{7,15}$' THEN
        RAISE EXCEPTION 'Enter a valid administrator contact number with 7 to 15 digits. Include the country code where possible.'
            USING ERRCODE = '22023';
    END IF;

    SELECT submitted.church_id
      INTO v_church_id
      FROM public.submit_church_application(
          p_name, p_location, p_address, p_logo_url, p_admin_position,
          p_country_code, p_billing_currency
      ) AS submitted
     LIMIT 1;

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'The church application could not be created.'
            USING ERRCODE = 'P0001';
    END IF;

    UPDATE public.profiles
       SET phone = v_phone
     WHERE id = v_actor_id
       AND church_id = v_church_id
       AND role = 'member';

    GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
    IF v_updated_rows <> 1 THEN
        RAISE EXCEPTION 'The applicant contact number could not be saved. The application has not been completed.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY SELECT v_church_id, NULL::text;
END;
$function$;

CREATE OR REPLACE FUNCTION public.resubmit_church_application(
    p_name text,
    p_location text,
    p_address text,
    p_logo_url text,
    p_admin_position text,
    p_country_code text,
    p_billing_currency text,
    p_admin_phone text
)
RETURNS TABLE(church_id uuid, join_code text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_phone text := pg_catalog.regexp_replace(
        pg_catalog.btrim(COALESCE(p_admin_phone, '')),
        '[^0-9+]', '', 'g'
    );
    v_church_id uuid;
    v_updated_rows integer;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Please sign in before resubmitting a church application.'
            USING ERRCODE = '42501';
    END IF;

    IF v_phone !~ '^\+?[0-9]{7,15}$' THEN
        RAISE EXCEPTION 'Enter a valid administrator contact number with 7 to 15 digits. Include the country code where possible.'
            USING ERRCODE = '22023';
    END IF;

    SELECT submitted.church_id
      INTO v_church_id
      FROM public.resubmit_church_application(
          p_name, p_location, p_address, p_logo_url, p_admin_position,
          p_country_code, p_billing_currency
      ) AS submitted
     LIMIT 1;

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'The church application could not be resubmitted.'
            USING ERRCODE = 'P0001';
    END IF;

    UPDATE public.profiles
       SET phone = v_phone
     WHERE id = v_actor_id
       AND church_id = v_church_id
       AND role = 'member';

    GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
    IF v_updated_rows <> 1 THEN
        RAISE EXCEPTION 'The applicant contact number could not be saved. The resubmission has not been completed.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY SELECT v_church_id, NULL::text;
END;
$function$;

REVOKE ALL ON FUNCTION public.submit_church_application(
    text, text, text, text, text, text, text
) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.submit_church_application(
    text, text, text, text, text
) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.resubmit_church_application(
    text, text, text, text, text, text, text
) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.submit_church_application(
    text, text, text, text, text, text, text, text
) TO authenticated;
GRANT EXECUTE ON FUNCTION public.resubmit_church_application(
    text, text, text, text, text, text, text, text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.list_church_applications_v2()
RETURNS TABLE (
    application_id uuid,
    church_name text,
    church_location text,
    church_address text,
    church_description text,
    registered_at timestamptz,
    submitted_at timestamptz,
    application_status text,
    subscription_status text,
    trial_ends_at timestamptz,
    admin_feedback text,
    logo_url text,
    applicant_user_id uuid,
    applicant_full_name text,
    applicant_email text,
    applicant_phone text,
    applicant_profile_status text,
    applicant_is_verified boolean,
    applicant_is_blocked boolean,
    country_code text,
    billing_currency text,
    documents jsonb,
    history jsonb
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Not authorized to view church applications.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT
        c.id, c.name, c.location, c.address, c.description, c.created_at,
        COALESCE(c.last_submitted_at, c.created_at), c.status,
        c.subscription_status, c.trial_ends_at, c.admin_feedback, c.logo_url,
        c.applicant_user_id, p.full_name, p.email, p.phone, p.status,
        p.is_verified, COALESCE(p.is_blocked, false), c.country_code,
        c.billing_currency,
        COALESCE((
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'id', d.id,
                    'original_filename', d.original_filename,
                    'document_type', d.document_type,
                    'content_type', d.content_type,
                    'file_size_bytes', d.file_size_bytes,
                    'created_at', d.created_at
                )
                ORDER BY d.created_at DESC
            )
            FROM public.church_application_documents AS d
            WHERE d.church_id = c.id
        ), '[]'::jsonb),
        COALESCE((
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'id', h.id,
                    'event_type', h.event_type,
                    'previous_status', h.previous_status,
                    'new_status', h.new_status,
                    'previous_feedback', h.previous_feedback,
                    'new_feedback', h.new_feedback,
                    'occurred_at', h.occurred_at
                )
                ORDER BY h.occurred_at DESC
            )
            FROM public.church_application_status_history AS h
            WHERE h.church_id = c.id
        ), '[]'::jsonb)
    FROM public.churches AS c
    LEFT JOIN public.profiles AS p ON p.id = c.applicant_user_id
    WHERE c.status IN ('pending', 'changes requested', 'changes_requested')
    ORDER BY COALESCE(c.last_submitted_at, c.created_at) DESC, c.id;
END;
$function$;

REVOKE ALL ON FUNCTION public.list_church_applications_v2()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.list_church_applications_v2()
    TO authenticated;

CREATE OR REPLACE FUNCTION public.get_my_church_application_status_v2()
RETURNS TABLE (
    church_id uuid,
    church_name text,
    church_location text,
    church_address text,
    submitted_at timestamptz,
    application_status text,
    admin_feedback text,
    billing_currency text,
    join_code text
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
        RAISE EXCEPTION 'Authentication required.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT
        c.id, c.name, c.location, c.address,
        COALESCE(c.last_submitted_at, c.created_at), c.status,
        c.admin_feedback, c.billing_currency,
        CASE
            WHEN c.status = 'approved'
                THEN COALESCE(NULLIF(c.join_code, ''), NULLIF(c.code, ''))
            ELSE NULL
        END
    FROM public.churches AS c
    INNER JOIN public.profiles AS p
      ON p.id = v_user_id AND p.church_id = c.id
    WHERE c.applicant_user_id = v_user_id
      AND p.status = 'active'
      AND COALESCE(p.is_blocked, false) = false
    ORDER BY COALESCE(c.last_submitted_at, c.created_at) DESC
    LIMIT 1;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_my_church_application_status_v2()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_my_church_application_status_v2()
    TO authenticated;

CREATE OR REPLACE FUNCTION public.get_my_church_registration_details()
RETURNS TABLE (
    church_id uuid,
    church_name text,
    church_location text,
    church_address text,
    church_logo_url text,
    country_code text,
    billing_currency text,
    application_status text,
    admin_feedback text,
    join_code text,
    admin_position text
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
        RAISE EXCEPTION 'Authentication required.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT
        c.id, c.name, c.location, c.address, c.logo_url,
        c.country_code, c.billing_currency, c.status, c.admin_feedback,
        CASE
            WHEN c.status = 'approved'
                THEN COALESCE(NULLIF(c.join_code, ''), NULLIF(c.code, ''))
            ELSE NULL
        END,
        p.position
    FROM public.churches AS c
    JOIN public.profiles AS p
      ON p.id = v_user_id AND p.church_id = c.id
    WHERE c.applicant_user_id = v_user_id
      AND p.status = 'active'
      AND COALESCE(p.is_blocked, false) = false
    ORDER BY COALESCE(c.last_submitted_at, c.created_at) DESC
    LIMIT 1;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_my_church_registration_details()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_my_church_registration_details()
    TO authenticated;

CREATE OR REPLACE FUNCTION public.approve_church_application(p_church_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_status text;
    v_applicant_id uuid;
    v_applicant_church_id uuid;
    v_applicant_role text;
    v_applicant_status text;
    v_applicant_is_blocked boolean;
    v_trial_start timestamptz;
    v_trial_end timestamptz;
    v_billing_currency text;
    v_base_fee numeric(18,2);
    v_additional_member_fee numeric(18,2);
    v_church_name text;
    v_updated_rows integer;
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Unauthorized: Super Admin required.'
            USING ERRCODE = '42501';
    END IF;

    SELECT c.status, c.applicant_user_id, c.billing_currency, c.name
      INTO v_status, v_applicant_id, v_billing_currency, v_church_name
      FROM public.churches AS c
     WHERE c.id = p_church_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Church registration request not found.';
    END IF;

    IF v_status IS NULL
       OR v_status NOT IN ('pending', 'changes requested', 'changes_requested')
    THEN
        RAISE EXCEPTION 'This church registration is not awaiting review.';
    END IF;

    IF v_applicant_id IS NULL THEN
        RAISE EXCEPTION 'This record has no registration applicant.';
    END IF;

    SELECT p.church_id, p.role, p.status, COALESCE(p.is_blocked, false)
      INTO v_applicant_church_id, v_applicant_role, v_applicant_status, v_applicant_is_blocked
      FROM public.profiles AS p
     WHERE p.id = v_applicant_id
     FOR UPDATE;

    IF NOT FOUND
       OR v_applicant_church_id IS DISTINCT FROM p_church_id
       OR v_applicant_role IS DISTINCT FROM 'member'
       OR v_applicant_status IS DISTINCT FROM 'active'
       OR v_applicant_is_blocked IS TRUE
    THEN
        RAISE EXCEPTION 'The applicant must be an active, unblocked member linked to this application.';
    END IF;

    SELECT pc.monthly_base_fee, pc.monthly_additional_member_fee
      INTO v_base_fee, v_additional_member_fee
      FROM public.subscription_price_catalog AS pc
     WHERE pc.currency = v_billing_currency
       AND pc.is_enabled IS TRUE
       AND pc.monthly_base_fee IS NOT NULL
       AND pc.monthly_additional_member_fee IS NOT NULL;

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'Subscription pricing is not configured for currency %. Configure an approved price before approving this church.',
            COALESCE(v_billing_currency, '(not selected)');
    END IF;

    PERFORM public.assign_profile_role(v_applicant_id, 'church_admin', p_church_id);

    v_trial_start := pg_catalog.clock_timestamp();
    v_trial_end := v_trial_start + INTERVAL '60 days';

    UPDATE public.churches
       SET status = 'approved',
           subscription_status = 'trial',
           trial_ends_at = v_trial_end,
           admin_feedback = NULL
     WHERE id = p_church_id;

    UPDATE public.profiles AS p
       SET is_approved = true
     WHERE p.id = v_applicant_id
       AND p.church_id = p_church_id
       AND p.role = 'church_admin'
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) = false;

    GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
    IF v_updated_rows <> 1 THEN
        RAISE EXCEPTION 'The approved church applicant could not be marked as approved.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO public.church_subscriptions (
        church_id, plan_name, currency, base_fee, included_members,
        additional_member_fee, billing_interval, status, trial_starts_at,
        trial_ends_at, next_invoice_at, grace_period_days, is_internal_test
    )
    VALUES (
        p_church_id, 'standard', v_billing_currency, v_base_fee, 100,
        v_additional_member_fee, 'monthly', 'trial', v_trial_start,
        v_trial_end, v_trial_end, 7, false
    )
    ON CONFLICT (church_id) DO UPDATE
       SET plan_name = EXCLUDED.plan_name,
           currency = EXCLUDED.currency,
           base_fee = EXCLUDED.base_fee,
           included_members = EXCLUDED.included_members,
           additional_member_fee = EXCLUDED.additional_member_fee,
           billing_interval = EXCLUDED.billing_interval,
           status = EXCLUDED.status,
           trial_starts_at = EXCLUDED.trial_starts_at,
           trial_ends_at = EXCLUDED.trial_ends_at,
           next_invoice_at = EXCLUDED.next_invoice_at,
           grace_period_days = EXCLUDED.grace_period_days,
           is_internal_test = EXCLUDED.is_internal_test;

    INSERT INTO public.notifications (
        user_id, church_id, title, message, type, is_read, actor_id, link
    )
    VALUES (
        v_applicant_id, p_church_id, 'Church application approved',
        'Your church "' || v_church_name || '" has been approved. Your 60-day free trial has started and your account is now the first Church Admin.',
        'church_application', false, v_actor_id, '/church-status.html'
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.reject_church_application(
    p_church_id uuid,
    p_feedback text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_status text;
    v_applicant_id uuid;
    v_church_name text;
    v_feedback text := NULLIF(pg_catalog.btrim(COALESCE(p_feedback, '')), '');
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Unauthorized: Super Admin required.'
            USING ERRCODE = '42501';
    END IF;
    IF v_feedback IS NULL OR pg_catalog.length(v_feedback) < 10
       OR pg_catalog.length(v_feedback) > 1000
    THEN
        RAISE EXCEPTION 'Enter a rejection reason between 10 and 1000 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT c.status, c.applicant_user_id, c.name
      INTO v_status, v_applicant_id, v_church_name
      FROM public.churches AS c
     WHERE c.id = p_church_id
     FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Church registration request not found.';
    END IF;
    IF v_status NOT IN ('pending', 'changes requested', 'changes_requested') THEN
        RAISE EXCEPTION 'This church registration is not awaiting review.';
    END IF;
    IF v_applicant_id IS NULL THEN
        RAISE EXCEPTION 'This record has no registration applicant.';
    END IF;

    UPDATE public.churches
       SET status = 'rejected',
           subscription_status = 'rejected',
           admin_feedback = v_feedback
     WHERE id = p_church_id;

    INSERT INTO public.notifications (
        user_id, church_id, title, message, type, is_read, actor_id, link
    )
    VALUES (
        v_applicant_id, p_church_id, 'Church application decision',
        'Your church application for "' || v_church_name || '" was not approved. Review the feedback and update the application before resubmitting.',
        'church_application', false, v_actor_id, '/church-status.html'
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.request_changes_church_application(
    p_church_id uuid,
    p_feedback text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_status text;
    v_applicant_id uuid;
    v_church_name text;
    v_feedback text := NULLIF(pg_catalog.btrim(COALESCE(p_feedback, '')), '');
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Unauthorized: Super Admin required.'
            USING ERRCODE = '42501';
    END IF;
    IF v_feedback IS NULL OR pg_catalog.length(v_feedback) < 10
       OR pg_catalog.length(v_feedback) > 1000
    THEN
        RAISE EXCEPTION 'Enter the requested changes between 10 and 1000 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT c.status, c.applicant_user_id, c.name
      INTO v_status, v_applicant_id, v_church_name
      FROM public.churches AS c
     WHERE c.id = p_church_id
     FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Church registration request not found.';
    END IF;
    IF v_status NOT IN ('pending', 'changes requested', 'changes_requested') THEN
        RAISE EXCEPTION 'This church registration is not awaiting review.';
    END IF;
    IF v_applicant_id IS NULL THEN
        RAISE EXCEPTION 'This record has no registration applicant.';
    END IF;

    UPDATE public.churches
       SET status = 'changes requested',
           subscription_status = 'pending_trial',
           admin_feedback = v_feedback
     WHERE id = p_church_id;

    INSERT INTO public.notifications (
        user_id, church_id, title, message, type, is_read, actor_id, link
    )
    VALUES (
        v_applicant_id, p_church_id, 'Church application needs changes',
        'The review team needs more information for "' || v_church_name || '". Open your application status page to read the instructions and resubmit.',
        'church_application', false, v_actor_id, '/church-status.html'
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.approve_church_application(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.reject_church_application(uuid, text)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.request_changes_church_application(uuid, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.approve_church_application(uuid)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.reject_church_application(uuid, text)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.request_changes_church_application(uuid, text)
    TO authenticated;

COMMIT;
