-- BelieversMeet M2: distinct parent-organisation registration.
-- A registered organisation is provisioned through the existing church
-- application flow: its first church becomes the primary branch. The wrapper
-- writes the parent application in the same transaction as that submission.
-- Candidate only. Do not apply to Staging or Production without approval.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
BEGIN
    IF to_regclass('public.churches') IS NULL
       OR to_regclass('public.profiles') IS NULL
       OR to_regclass('public.church_organizations') IS NULL
       OR to_regclass('public.church_organization_branches') IS NULL THEN
        RAISE EXCEPTION 'M2 organisation registration requires the church and M2 organization/branch foundations.';
    END IF;

    IF to_regprocedure('public.submit_church_application(text,text,text,text,text,text,text,text)') IS NULL THEN
        RAISE EXCEPTION 'M2 organisation registration requires the verified eight-argument church application RPC.';
    END IF;

    IF to_regprocedure('public.is_super_admin()') IS NULL THEN
        RAISE EXCEPTION 'M2 organisation registration requires the existing Super Admin authorization helper.';
    END IF;
END;
$preflight$;

CREATE TABLE private.organization_registration_applications (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL UNIQUE
        REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    primary_church_id uuid NOT NULL UNIQUE
        REFERENCES public.churches(id) ON DELETE RESTRICT,
    applicant_user_id uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE RESTRICT,
    organization_type text NOT NULL
        CHECK (organization_type IN (
            'denomination',
            'church_network',
            'ministry_network',
            'faith_based_organization',
            'other'
        )),
    registered_name text NOT NULL
        CHECK (pg_catalog.char_length(pg_catalog.btrim(registered_name)) BETWEEN 2 AND 160),
    registration_number text,
    website_url text,
    representative_full_name text NOT NULL
        CHECK (pg_catalog.char_length(pg_catalog.btrim(representative_full_name)) BETWEEN 2 AND 150),
    representative_title text NOT NULL
        CHECK (pg_catalog.char_length(pg_catalog.btrim(representative_title)) BETWEEN 2 AND 100),
    application_status text NOT NULL DEFAULT 'pending'
        CHECK (application_status IN ('pending', 'changes_requested', 'approved', 'rejected')),
    review_feedback text,
    submitted_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    reviewed_at timestamptz,
    reviewed_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT organization_registration_applications_website_https
        CHECK (website_url IS NULL OR website_url ~* '^https://'),
    CONSTRAINT organization_registration_applications_review_state
        CHECK (
            (application_status IN ('approved', 'rejected') AND reviewed_at IS NOT NULL)
            OR application_status IN ('pending', 'changes_requested')
        )
);

CREATE INDEX organization_registration_applications_status_submitted_idx
    ON private.organization_registration_applications (application_status, submitted_at DESC);

ALTER TABLE private.organization_registration_applications ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.organization_registration_applications
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.submit_organization_church_application(
    p_organization_name text,
    p_organization_type text,
    p_registration_number text,
    p_website_url text,
    p_representative_title text,
    p_representative_full_name text,
    p_primary_church_name text,
    p_location text,
    p_address text,
    p_logo_url text,
    p_admin_position text,
    p_country_code text,
    p_billing_currency text,
    p_admin_phone text
)
RETURNS TABLE (
    church_id uuid,
    join_code text,
    organization_id uuid,
    organization_application_id uuid
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_name text := NULLIF(pg_catalog.btrim(COALESCE(p_organization_name, '')), '');
    v_organization_type text := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_organization_type, '')));
    v_registration_number text := NULLIF(pg_catalog.btrim(COALESCE(p_registration_number, '')), '');
    v_website_url text := NULLIF(pg_catalog.btrim(COALESCE(p_website_url, '')), '');
    v_representative_title text := NULLIF(pg_catalog.btrim(COALESCE(p_representative_title, '')), '');
    v_representative_full_name text := NULLIF(pg_catalog.btrim(COALESCE(p_representative_full_name, '')), '');
    v_church_id uuid;
    v_join_code text;
    v_organization_id uuid;
    v_application_id uuid;
    v_rows integer;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Please sign in before submitting an organisation application.'
            USING ERRCODE = '42501';
    END IF;

    IF v_organization_name IS NULL OR pg_catalog.char_length(v_organization_name) > 160 THEN
        RAISE EXCEPTION 'Enter an organisation name between 2 and 160 characters.'
            USING ERRCODE = '22023';
    END IF;

    IF v_organization_type NOT IN (
        'denomination', 'church_network', 'ministry_network',
        'faith_based_organization', 'other'
    ) THEN
        RAISE EXCEPTION 'Choose a supported organisation type.'
            USING ERRCODE = '22023';
    END IF;

    IF v_registration_number IS NOT NULL AND pg_catalog.char_length(v_registration_number) > 100 THEN
        RAISE EXCEPTION 'The organisation registration number must not exceed 100 characters.'
            USING ERRCODE = '22023';
    END IF;

    IF v_website_url IS NOT NULL
       AND (pg_catalog.char_length(v_website_url) > 255 OR v_website_url !~* '^https://') THEN
        RAISE EXCEPTION 'The organisation website must be a valid HTTPS URL no longer than 255 characters.'
            USING ERRCODE = '22023';
    END IF;

    IF v_representative_full_name IS NULL
       OR pg_catalog.char_length(v_representative_full_name) > 150 THEN
        RAISE EXCEPTION 'Enter the authorised representative full name (2 to 150 characters).'
            USING ERRCODE = '22023';
    END IF;

    IF v_representative_title IS NULL OR pg_catalog.char_length(v_representative_title) > 100 THEN
        RAISE EXCEPTION 'Enter the applicant representative role or title.'
            USING ERRCODE = '22023';
    END IF;

    -- Reuse the existing OTP-protected church application path. Its insert
    -- provisions the first church as the organisation's primary branch.
    SELECT submitted.church_id, submitted.join_code
      INTO v_church_id, v_join_code
      FROM public.submit_church_application(
          p_primary_church_name,
          p_location,
          p_address,
          p_logo_url,
          p_admin_position,
          p_country_code,
          p_billing_currency,
          p_admin_phone
      ) AS submitted
     LIMIT 1;

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'The primary church application was not created.'
            USING ERRCODE = 'P0001';
    END IF;

    SELECT b.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS b
      JOIN public.church_organizations AS o
        ON o.id = b.organization_id
       AND o.primary_church_id = b.church_id
     WHERE b.church_id = v_church_id;

    IF v_organization_id IS NULL THEN
        RAISE EXCEPTION 'The primary church was created without its M2 organisation and primary-branch mapping.'
            USING ERRCODE = '23503';
    END IF;

    UPDATE public.church_organizations
       SET name = v_organization_name,
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = v_organization_id
       AND primary_church_id = v_church_id;

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows <> 1 THEN
        RAISE EXCEPTION 'The parent organisation identity could not be attached to its primary branch.'
            USING ERRCODE = '23514';
    END IF;

    INSERT INTO private.organization_registration_applications (
        organization_id,
        primary_church_id,
        applicant_user_id,
        organization_type,
        registered_name,
        registration_number,
        website_url,
        representative_full_name,
        representative_title
    )
    VALUES (
        v_organization_id,
        v_church_id,
        v_actor_id,
        v_organization_type,
        v_organization_name,
        v_registration_number,
        v_website_url,
        v_representative_full_name,
        v_representative_title
    )
    RETURNING id INTO v_application_id;

    RETURN QUERY
    SELECT v_church_id, v_join_code, v_organization_id, v_application_id;
END;
$function$;

CREATE OR REPLACE FUNCTION private.sync_organization_registration_application_status()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_status text;
    v_is_terminal boolean;
BEGIN
    v_status := CASE pg_catalog.lower(pg_catalog.btrim(COALESCE(NEW.status, '')))
        WHEN 'approved' THEN 'approved'
        WHEN 'rejected' THEN 'rejected'
        WHEN 'changes requested' THEN 'changes_requested'
        WHEN 'changes_requested' THEN 'changes_requested'
        ELSE 'pending'
    END;
    v_is_terminal := v_status IN ('approved', 'rejected');

    UPDATE private.organization_registration_applications AS application
       SET application_status = v_status,
           review_feedback = CASE
               WHEN v_status IN ('changes_requested', 'rejected')
                   THEN NULLIF(pg_catalog.btrim(COALESCE(NEW.admin_feedback, '')), '')
               ELSE NULL
           END,
           reviewed_at = CASE WHEN v_is_terminal THEN pg_catalog.statement_timestamp() ELSE NULL END,
           reviewed_by = CASE WHEN v_is_terminal THEN auth.uid() ELSE NULL END,
           updated_at = pg_catalog.statement_timestamp()
     WHERE application.primary_church_id = NEW.id
       AND application.application_status IS DISTINCT FROM v_status;

    RETURN NEW;
END;
$function$;

CREATE TRIGGER m2_organization_registration_application_status_after_update
AFTER UPDATE OF status ON public.churches
FOR EACH ROW
WHEN (OLD.status IS DISTINCT FROM NEW.status)
EXECUTE FUNCTION private.sync_organization_registration_application_status();

CREATE OR REPLACE FUNCTION public.get_my_organization_registration_application()
RETURNS TABLE (
    organization_id uuid,
    primary_church_id uuid,
    organization_name text,
    organization_type text,
    registration_number text,
    website_url text,
    representative_full_name text,
    representative_title text,
    application_status text,
    review_feedback text,
    submitted_at timestamptz,
    reviewed_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Sign in to view your organisation application.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT application.organization_id,
           application.primary_church_id,
           organization.name,
           application.organization_type,
           application.registration_number,
           application.website_url,
           application.representative_full_name,
           application.representative_title,
           application.application_status,
           application.review_feedback,
           application.submitted_at,
           application.reviewed_at
      FROM private.organization_registration_applications AS application
      JOIN public.church_organizations AS organization
        ON organization.id = application.organization_id
     WHERE application.applicant_user_id = auth.uid()
     LIMIT 1;
END;
$function$;

CREATE OR REPLACE FUNCTION public.super_admin_list_organization_registration_applications()
RETURNS TABLE (
    organization_id uuid,
    primary_church_id uuid,
    organization_name text,
    organization_type text,
    registration_number text,
    website_url text,
    representative_full_name text,
    representative_title text,
    application_status text,
    submitted_at timestamptz,
    review_feedback text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Unauthorized: Super Admin access is required.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT application.organization_id,
           application.primary_church_id,
           organization.name,
           application.organization_type,
           application.registration_number,
           application.website_url,
           application.representative_full_name,
           application.representative_title,
           application.application_status,
           application.submitted_at,
           application.review_feedback
      FROM private.organization_registration_applications AS application
      JOIN public.church_organizations AS organization
        ON organization.id = application.organization_id
     ORDER BY application.submitted_at DESC;
END;
$function$;

ALTER FUNCTION private.sync_organization_registration_application_status() OWNER TO postgres;
ALTER FUNCTION public.submit_organization_church_application(text,text,text,text,text,text,text,text,text,text,text,text,text,text) OWNER TO postgres;
ALTER FUNCTION public.get_my_organization_registration_application() OWNER TO postgres;
ALTER FUNCTION public.super_admin_list_organization_registration_applications() OWNER TO postgres;

REVOKE ALL ON FUNCTION private.sync_organization_registration_application_status() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.submit_organization_church_application(text,text,text,text,text,text,text,text,text,text,text,text,text,text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.get_my_organization_registration_application() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.super_admin_list_organization_registration_applications() FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.submit_organization_church_application(text,text,text,text,text,text,text,text,text,text,text,text,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_organization_registration_application() TO authenticated;
GRANT EXECUTE ON FUNCTION public.super_admin_list_organization_registration_applications() TO authenticated;

COMMENT ON TABLE private.organization_registration_applications IS
    'Private parent-organisation applications. The first submitted church is the organisation primary branch and is reviewed through the existing Super Admin church approval process.';
COMMENT ON FUNCTION public.submit_organization_church_application(text,text,text,text,text,text,text,text,text,text,text,text,text,text) IS
    'OTP-protected organisation registration wrapper: submits the primary church through the existing secure church application RPC, then records the parent organisation details atomically.';
COMMENT ON FUNCTION public.super_admin_list_organization_registration_applications() IS
    'Super Admin-only organisation application details for the existing church application review queue.';

COMMIT;
