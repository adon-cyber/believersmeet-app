-- BelieversMeet M2: secure onboarding for additional branches.
-- Only existing, eligible Organization Owners may request a new branch.
-- The platform reviews and approves the branch. Existing independent churches
-- are deliberately not re-parented here because their organisation-level
-- billing and financial history require a separate, consent-based transfer.
-- Candidate only. Do not apply to Staging or Production without approval.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
BEGIN
    IF to_regclass('public.church_organizations') IS NULL
       OR to_regclass('public.church_organization_branches') IS NULL
       OR to_regclass('public.organization_role_assignments') IS NULL
       OR to_regclass('private.organization_audit_log') IS NULL
       OR to_regprocedure('private.m2_provision_church_organization_branch()') IS NULL
       OR to_regprocedure('private.m2_refresh_organization_lifecycle(uuid)') IS NULL
       OR to_regprocedure('public.is_super_admin()') IS NULL THEN
        RAISE EXCEPTION 'M2 additional-branch onboarding requires the complete organization/branch foundation and platform review services.';
    END IF;
END;
$preflight$;

CREATE TABLE private.organization_branch_registration_applications (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL
        REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    requested_by uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE RESTRICT,
    branch_name text NOT NULL
        CHECK (pg_catalog.char_length(pg_catalog.btrim(branch_name)) BETWEEN 2 AND 150),
    branch_code text
        CHECK (branch_code IS NULL OR pg_catalog.char_length(branch_code) BETWEEN 1 AND 32),
    location text NOT NULL
        CHECK (pg_catalog.char_length(pg_catalog.btrim(location)) BETWEEN 1 AND 160),
    address text NOT NULL
        CHECK (pg_catalog.char_length(pg_catalog.btrim(address)) BETWEEN 1 AND 300),
    country_code text NOT NULL
        CHECK (country_code ~ '^[A-Z]{2}$'),
    billing_currency text NOT NULL
        CHECK (billing_currency ~ '^[A-Z]{3}$'),
    logo_url text
        CHECK (logo_url IS NULL OR (pg_catalog.char_length(logo_url) <= 2000 AND logo_url ~* '^https://')),
    application_status text NOT NULL DEFAULT 'pending'
        CHECK (application_status IN ('pending', 'changes_requested', 'provisioning', 'approved', 'rejected')),
    branch_church_id uuid UNIQUE
        REFERENCES public.churches(id) ON DELETE RESTRICT,
    review_feedback text,
    submitted_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    reviewed_at timestamptz,
    reviewed_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT organization_branch_registration_branch_state
        CHECK (
            (branch_church_id IS NULL AND application_status <> 'approved')
            OR (branch_church_id IS NOT NULL AND application_status = 'approved')
        )
);

CREATE INDEX organization_branch_registration_pending_idx
    ON private.organization_branch_registration_applications (application_status, submitted_at DESC);

CREATE INDEX organization_branch_registration_org_idx
    ON private.organization_branch_registration_applications (organization_id, submitted_at DESC);

ALTER TABLE private.organization_branch_registration_applications ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.organization_branch_registration_applications
    FROM PUBLIC, anon, authenticated, service_role;

-- One-time, private branch_auth handoff from the Super Admin review RPC to
-- the existing M2 church-insert trigger. Unlike a custom GUC, this cannot be
-- forged by an API caller using set_config. The row is consumed by the trigger
-- in the same backend transaction and rolled back if provisioning fails.
CREATE TABLE private.organization_branch_provisioning_authorizations (
    backend_pid integer NOT NULL,
    transaction_id bigint NOT NULL,
    application_id uuid NOT NULL UNIQUE
        REFERENCES private.organization_branch_registration_applications(id) ON DELETE CASCADE,
    organization_id uuid NOT NULL
        REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    authorized_by uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    PRIMARY KEY (backend_pid, transaction_id)
);
REVOKE ALL ON TABLE private.organization_branch_provisioning_authorizations
    FROM PUBLIC, anon, authenticated, service_role;

-- This private trigger adapter consumes a one-transaction branch_auth row
-- created only by the Super Admin approval RPC. Normal church registration
-- retains the original M2 provisioning path unchanged.
CREATE OR REPLACE FUNCTION private.m2_provision_church_organization_branch()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_organization_id uuid;
    v_mapped_organization_id uuid;
    v_profile_church_id uuid;
    v_branch_application_id uuid;
    v_authorized_organization_id uuid;
    v_branch_code text;
    v_branch_application_status text;
BEGIN
    SELECT branch_auth.application_id,
           branch_auth.organization_id
      INTO v_branch_application_id,
           v_authorized_organization_id
      FROM private.organization_branch_provisioning_authorizations AS branch_auth
     WHERE branch_auth.backend_pid = pg_catalog.pg_backend_pid()
       AND branch_auth.transaction_id = pg_catalog.txid_current()
     FOR UPDATE;

    IF FOUND THEN
        DELETE FROM private.organization_branch_provisioning_authorizations AS branch_auth
         WHERE branch_auth.backend_pid = pg_catalog.pg_backend_pid()
           AND branch_auth.transaction_id = pg_catalog.txid_current()
        RETURNING branch_auth.application_id INTO v_branch_application_id;

        SELECT application.organization_id,
               application.branch_code,
               application.application_status
          INTO v_organization_id,
               v_branch_code,
               v_branch_application_status
          FROM private.organization_branch_registration_applications AS application
         WHERE application.id = v_branch_application_id
           AND application.organization_id = v_authorized_organization_id
         FOR UPDATE;

        IF NOT FOUND
           OR v_branch_application_status IS DISTINCT FROM 'provisioning'
           OR NEW.applicant_user_id IS NOT NULL
           OR NEW.status IS DISTINCT FROM 'approved' THEN
            RAISE EXCEPTION 'The branch could not be provisioned from its approved, one-time registration application.'
                USING ERRCODE = '42501';
        END IF;

        IF NOT EXISTS (
            SELECT 1
              FROM public.church_organizations AS organization
             WHERE organization.id = v_organization_id
               AND organization.status = 'active'
        ) THEN
            RAISE EXCEPTION 'The target organization is not active and cannot accept another branch.'
                USING ERRCODE = '55000';
        END IF;

        INSERT INTO public.church_organization_branches (
            organization_id,
            church_id,
            branch_code,
            branch_status,
            created_at
        )
        VALUES (
            v_organization_id,
            NEW.id,
            v_branch_code,
            'approved',
            COALESCE(NEW.created_at, pg_catalog.statement_timestamp())
        );

        SELECT branch.organization_id
          INTO v_mapped_organization_id
          FROM public.church_organization_branches AS branch
         WHERE branch.church_id = NEW.id;

        IF v_mapped_organization_id IS DISTINCT FROM v_organization_id THEN
            RAISE EXCEPTION 'The new branch was not mapped to its approved parent organization.'
                USING ERRCODE = '23505';
        END IF;

        -- Do not create another organization, billing account or Owner.
        -- The parent organization's existing bill-to branch and subscription
        -- remain untouched. Staff join this approved branch through scoped
        -- branch invitations after it is provisioned.
        PERFORM private.m2_refresh_organization_lifecycle(v_organization_id);
        RETURN NEW;
    END IF;

    -- Existing M2 behavior for ordinary, independent church registration.
    SELECT b.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS b
     WHERE b.church_id = NEW.id;

    IF NOT FOUND THEN
        SELECT o.id
          INTO v_organization_id
          FROM public.church_organizations AS o
         WHERE o.primary_church_id = NEW.id
         ORDER BY o.created_at, o.id
         LIMIT 1
         FOR UPDATE;

        IF NOT FOUND THEN
            INSERT INTO public.church_organizations (
                name,
                primary_church_id,
                country_code,
                billing_currency,
                status,
                created_by
            )
            VALUES (
                NEW.name,
                NEW.id,
                NULLIF(pg_catalog.upper(pg_catalog.btrim(NEW.country_code)), ''),
                COALESCE(NULLIF(pg_catalog.upper(pg_catalog.btrim(NEW.billing_currency)), ''), 'UGX'),
                CASE
                    WHEN NEW.status = 'approved' THEN 'active'
                    WHEN NEW.status IN ('rejected', 'closed') THEN 'closed'
                    WHEN NEW.status = 'suspended' THEN 'suspended'
                    ELSE 'pending'
                END,
                (
                    SELECT p.id
                    FROM public.profiles AS p
                    WHERE p.id = NEW.applicant_user_id
                )
            )
            RETURNING id INTO v_organization_id;
        END IF;

        INSERT INTO public.church_organization_branches (
            organization_id,
            church_id,
            branch_status,
            created_at
        )
        VALUES (
            v_organization_id,
            NEW.id,
            COALESCE(NEW.status, 'pending'),
            COALESCE(NEW.created_at, pg_catalog.statement_timestamp())
        )
        ON CONFLICT (church_id) DO NOTHING;

        SELECT b.organization_id
          INTO v_mapped_organization_id
          FROM public.church_organization_branches AS b
         WHERE b.church_id = NEW.id;

        IF v_mapped_organization_id IS DISTINCT FROM v_organization_id THEN
            RAISE EXCEPTION 'Church % was concurrently or previously mapped to a different organization.', NEW.id
                USING ERRCODE = '23505';
        END IF;
    END IF;

    INSERT INTO public.organization_billing_accounts (
        organization_id,
        bill_to_church_id,
        billing_contact_user_id,
        billing_currency
    )
    SELECT
        o.id,
        o.primary_church_id,
        (
            SELECT p.id
            FROM public.churches AS primary_church
            JOIN public.profiles AS p
              ON p.id = primary_church.applicant_user_id
            WHERE primary_church.id = o.primary_church_id
        ),
        o.billing_currency
    FROM public.church_organizations AS o
    WHERE o.id = v_organization_id
    ON CONFLICT (organization_id) DO NOTHING;

    IF NEW.applicant_user_id IS NOT NULL THEN
        SELECT p.church_id
          INTO v_profile_church_id
          FROM public.profiles AS p
         WHERE p.id = NEW.applicant_user_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Church applicant profile % does not exist.', NEW.applicant_user_id
                USING ERRCODE = '23503';
        END IF;

        IF v_profile_church_id IS NOT NULL
           AND v_profile_church_id IS DISTINCT FROM NEW.id THEN
            RAISE EXCEPTION 'Church applicant % is already linked to another primary branch.', NEW.applicant_user_id
                USING ERRCODE = '23514';
        END IF;

        INSERT INTO public.organization_memberships (
            organization_id,
            user_id,
            membership_status,
            membership_source,
            joined_at,
            created_at,
            updated_at
        )
        SELECT
            v_organization_id,
            p.id,
            COALESCE(p.status, 'pending'),
            'legacy_profile_link',
            NULL,
            COALESCE(p.created_at, pg_catalog.statement_timestamp()),
            pg_catalog.statement_timestamp()
        FROM public.profiles AS p
        WHERE p.id = NEW.applicant_user_id
        ON CONFLICT (organization_id, user_id) DO NOTHING;

        INSERT INTO public.branch_memberships (
            organization_id,
            church_id,
            user_id,
            membership_status,
            membership_source,
            is_approved,
            is_billable_member,
            joined_at,
            created_at,
            updated_at
        )
        SELECT
            v_organization_id,
            NEW.id,
            p.id,
            COALESCE(p.status, 'pending'),
            'legacy_profile_link',
            COALESCE(p.is_approved, false),
            (p.role = 'member'),
            NULL,
            COALESCE(p.created_at, pg_catalog.statement_timestamp()),
            pg_catalog.statement_timestamp()
        FROM public.profiles AS p
        WHERE p.id = NEW.applicant_user_id
        ON CONFLICT (church_id, user_id) DO NOTHING;
    END IF;

    PERFORM private.m2_refresh_organization_lifecycle(v_organization_id);
    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.m2_provision_church_organization_branch() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.m2_provision_church_organization_branch()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.create_my_organization_branch_registration_application(
    p_organization_id uuid,
    p_branch_name text,
    p_branch_location text,
    p_branch_address text,
    p_country_code text,
    p_branch_code text DEFAULT NULL,
    p_logo_url text DEFAULT NULL
)
RETURNS TABLE (application_id uuid, application_status text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_status text;
    v_billing_currency text;
    v_branch_name text := NULLIF(pg_catalog.btrim(COALESCE(p_branch_name, '')), '');
    v_location text := NULLIF(pg_catalog.btrim(COALESCE(p_branch_location, '')), '');
    v_address text := NULLIF(pg_catalog.btrim(COALESCE(p_branch_address, '')), '');
    v_country_code text := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_country_code, '')));
    v_branch_code text := NULLIF(pg_catalog.upper(pg_catalog.btrim(COALESCE(p_branch_code, ''))), '');
    v_logo_url text := NULLIF(pg_catalog.btrim(COALESCE(p_logo_url, '')), '');
    v_application_id uuid;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in as an Organization Owner to request a new branch.'
            USING ERRCODE = '42501';
    END IF;

    IF p_organization_id IS NULL
       OR v_branch_name IS NULL OR pg_catalog.char_length(v_branch_name) > 150
       OR v_location IS NULL OR pg_catalog.char_length(v_location) > 160
       OR v_address IS NULL OR pg_catalog.char_length(v_address) > 300
       OR v_country_code !~ '^[A-Z]{2}$'
       OR (v_branch_code IS NOT NULL AND pg_catalog.char_length(v_branch_code) > 32)
       OR (v_logo_url IS NOT NULL AND (pg_catalog.char_length(v_logo_url) > 2000 OR v_logo_url !~* '^https://')) THEN
        RAISE EXCEPTION 'Enter a valid branch name, location, physical address, two-letter country code and optional HTTPS logo URL.'
            USING ERRCODE = '22023';
    END IF;

    SELECT organization.status, organization.billing_currency
      INTO v_organization_status, v_billing_currency
      FROM public.church_organizations AS organization
     WHERE organization.id = p_organization_id
     FOR UPDATE;

    IF NOT FOUND OR v_organization_status IS DISTINCT FROM 'active' THEN
        RAISE EXCEPTION 'Only an active organization can register an additional branch.'
            USING ERRCODE = '55000';
    END IF;

    PERFORM profile.id
      FROM public.profiles AS profile
      JOIN public.organization_memberships AS membership
        ON membership.organization_id = p_organization_id
       AND membership.user_id = profile.id
      JOIN public.organization_role_assignments AS role_assignment
        ON role_assignment.organization_id = membership.organization_id
       AND role_assignment.user_id = membership.user_id
     WHERE profile.id = v_actor_id
       AND profile.status = 'active'
       AND COALESCE(profile.is_blocked, false) IS FALSE
       AND membership.membership_status = 'active'
       AND membership.profile_status_snapshot = 'active'
       AND membership.profile_is_blocked_snapshot IS FALSE
       AND role_assignment.role_code = 'owner'
       AND role_assignment.assignment_status = 'active'
       AND role_assignment.revoked_at IS NULL
     FOR UPDATE OF profile, membership, role_assignment;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Only an active, eligible Organization Owner may request an additional branch.'
            USING ERRCODE = '42501';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.churches AS church
         WHERE pg_catalog.lower(pg_catalog.btrim(church.name)) = pg_catalog.lower(v_branch_name)
    ) THEN
        RAISE EXCEPTION 'A church with that name already exists. Use a distinctive registered branch name.'
            USING ERRCODE = '23505';
    END IF;

    IF v_branch_code IS NOT NULL AND EXISTS (
        SELECT 1
          FROM public.church_organization_branches AS branch
         WHERE branch.organization_id = p_organization_id
           AND pg_catalog.upper(COALESCE(branch.branch_code, '')) = v_branch_code
    ) THEN
        RAISE EXCEPTION 'That branch code is already in use within this organization.'
            USING ERRCODE = '23505';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM private.organization_branch_registration_applications AS application
         WHERE application.organization_id = p_organization_id
           AND pg_catalog.lower(application.branch_name) = pg_catalog.lower(v_branch_name)
           AND application.application_status IN ('pending', 'changes_requested', 'provisioning')
    ) THEN
        RAISE EXCEPTION 'A branch application with that name is already awaiting review.'
            USING ERRCODE = '23505';
    END IF;

    INSERT INTO private.organization_branch_registration_applications (
        organization_id,
        requested_by,
        branch_name,
        branch_code,
        location,
        address,
        country_code,
        billing_currency,
        logo_url
    )
    VALUES (
        p_organization_id,
        v_actor_id,
        v_branch_name,
        v_branch_code,
        v_location,
        v_address,
        v_country_code,
        v_billing_currency,
        v_logo_url
    )
    RETURNING id INTO v_application_id;

    INSERT INTO private.organization_audit_log (
        organization_id,
        actor_user_id,
        action,
        details
    )
    VALUES (
        p_organization_id,
        v_actor_id,
        'branch_registration_application_submitted',
        jsonb_build_object(
            'application_id', v_application_id,
            'branch_name', v_branch_name,
            'branch_code', v_branch_code,
            'country_code', v_country_code,
            'billing_currency', v_billing_currency
        )
    );

    RETURN QUERY SELECT v_application_id, 'pending'::text;
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_organization_branch_registration_applications(
    p_organization_id uuid
)
RETURNS TABLE (
    application_id uuid,
    branch_name text,
    branch_code text,
    location text,
    address text,
    country_code text,
    billing_currency text,
    logo_url text,
    application_status text,
    branch_church_id uuid,
    join_code text,
    review_feedback text,
    submitted_at timestamptz,
    reviewed_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_organization_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose an organization to view branch applications.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.profiles AS profile
          JOIN public.organization_memberships AS membership
            ON membership.user_id = profile.id
           AND membership.organization_id = p_organization_id
          JOIN public.organization_role_assignments AS role_assignment
            ON role_assignment.user_id = profile.id
           AND role_assignment.organization_id = p_organization_id
         WHERE profile.id = auth.uid()
           AND profile.status = 'active'
           AND COALESCE(profile.is_blocked, false) IS FALSE
           AND membership.membership_status = 'active'
           AND membership.profile_status_snapshot = 'active'
           AND membership.profile_is_blocked_snapshot IS FALSE
           AND role_assignment.role_code IN ('owner', 'administrator')
           AND role_assignment.assignment_status = 'active'
           AND role_assignment.revoked_at IS NULL
    ) THEN
        RAISE EXCEPTION 'You do not have permission to view branch registration applications for this organization.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT application.id,
           application.branch_name,
           application.branch_code,
           application.location,
           application.address,
           application.country_code,
           application.billing_currency,
           application.logo_url,
           application.application_status,
           application.branch_church_id,
           CASE
               WHEN application.application_status = 'approved'
                    AND branch_church.status = 'approved'
               THEN COALESCE(NULLIF(branch_church.join_code, ''), NULLIF(branch_church.code, ''))
               ELSE NULL
           END,
           application.review_feedback,
           application.submitted_at,
           application.reviewed_at
      FROM private.organization_branch_registration_applications AS application
      LEFT JOIN public.churches AS branch_church
        ON branch_church.id = application.branch_church_id
     WHERE application.organization_id = p_organization_id
     ORDER BY application.submitted_at DESC, application.id DESC;
END;
$function$;

CREATE OR REPLACE FUNCTION public.update_my_organization_branch_registration_application(
    p_application_id uuid,
    p_branch_name text,
    p_branch_location text,
    p_branch_address text,
    p_country_code text,
    p_branch_code text DEFAULT NULL,
    p_logo_url text DEFAULT NULL
)
RETURNS TABLE (application_id uuid, application_status text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_organization_status text;
    v_billing_currency text;
    v_current_status text;
    v_name text := NULLIF(pg_catalog.btrim(COALESCE(p_branch_name, '')), '');
    v_location text := NULLIF(pg_catalog.btrim(COALESCE(p_branch_location, '')), '');
    v_address text := NULLIF(pg_catalog.btrim(COALESCE(p_branch_address, '')), '');
    v_country text := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_country_code, '')));
    v_code text := NULLIF(pg_catalog.upper(pg_catalog.btrim(COALESCE(p_branch_code, ''))), '');
    v_logo text := NULLIF(pg_catalog.btrim(COALESCE(p_logo_url, '')), '');
BEGIN
    IF v_actor_id IS NULL OR p_application_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose the branch application you are updating.' USING ERRCODE = '42501';
    END IF;
    IF v_name IS NULL OR pg_catalog.char_length(v_name) > 150
       OR v_location IS NULL OR pg_catalog.char_length(v_location) > 160
       OR v_address IS NULL OR pg_catalog.char_length(v_address) > 300
       OR v_country !~ '^[A-Z]{2}$'
       OR (v_code IS NOT NULL AND pg_catalog.char_length(v_code) > 32)
       OR (v_logo IS NOT NULL AND (pg_catalog.char_length(v_logo) > 2000 OR v_logo !~* '^https://')) THEN
        RAISE EXCEPTION 'Enter a valid branch name, location, physical address, two-letter country code and optional HTTPS logo URL.' USING ERRCODE = '22023';
    END IF;

    SELECT application.organization_id, application.application_status
      INTO v_organization_id, v_current_status
      FROM private.organization_branch_registration_applications AS application
     WHERE application.id = p_application_id
       AND application.requested_by = v_actor_id
     FOR UPDATE;
    IF NOT FOUND OR v_current_status IS DISTINCT FROM 'changes_requested' THEN
        RAISE EXCEPTION 'Only your own branch application with requested changes can be updated.' USING ERRCODE = '42501';
    END IF;

    SELECT organization.status, organization.billing_currency
      INTO v_organization_status, v_billing_currency
      FROM public.church_organizations AS organization
     WHERE organization.id = v_organization_id
     FOR UPDATE;
    IF NOT FOUND OR v_organization_status IS DISTINCT FROM 'active' THEN
        RAISE EXCEPTION 'The parent organization is not active.' USING ERRCODE = '55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.profiles AS profile
          JOIN public.organization_memberships AS membership
            ON membership.organization_id = v_organization_id AND membership.user_id = profile.id
          JOIN public.organization_role_assignments AS assignment
            ON assignment.organization_id = membership.organization_id AND assignment.user_id = membership.user_id
         WHERE profile.id = v_actor_id
           AND profile.status = 'active' AND COALESCE(profile.is_blocked, false) IS FALSE
           AND membership.membership_status = 'active'
           AND membership.profile_status_snapshot = 'active'
           AND membership.profile_is_blocked_snapshot IS FALSE
           AND assignment.role_code = 'owner'
           AND assignment.assignment_status = 'active' AND assignment.revoked_at IS NULL
    ) THEN
        RAISE EXCEPTION 'Only an active, eligible Organization Owner may update this branch application.' USING ERRCODE = '42501';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.churches AS church
         WHERE pg_catalog.lower(pg_catalog.btrim(church.name)) = pg_catalog.lower(v_name)
    ) THEN
        RAISE EXCEPTION 'A church with that name already exists. Use a distinctive registered branch name.' USING ERRCODE = '23505';
    END IF;
    IF v_code IS NOT NULL AND EXISTS (
        SELECT 1 FROM public.church_organization_branches AS branch
         WHERE branch.organization_id = v_organization_id
           AND pg_catalog.upper(COALESCE(branch.branch_code, '')) = v_code
    ) THEN
        RAISE EXCEPTION 'That branch code is already in use within this organization.' USING ERRCODE = '23505';
    END IF;
    IF EXISTS (
        SELECT 1 FROM private.organization_branch_registration_applications AS application
         WHERE application.organization_id = v_organization_id
           AND application.id <> p_application_id
           AND pg_catalog.lower(application.branch_name) = pg_catalog.lower(v_name)
           AND application.application_status IN ('pending', 'changes_requested', 'provisioning')
    ) THEN
        RAISE EXCEPTION 'Another branch application with that name is already awaiting review.' USING ERRCODE = '23505';
    END IF;

    UPDATE private.organization_branch_registration_applications
       SET branch_name = v_name,
           branch_code = v_code,
           location = v_location,
           address = v_address,
           country_code = v_country,
           billing_currency = v_billing_currency,
           logo_url = v_logo,
           application_status = 'pending',
           review_feedback = NULL,
           submitted_at = pg_catalog.statement_timestamp(),
           reviewed_at = NULL,
           reviewed_by = NULL,
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_application_id;

    INSERT INTO private.organization_audit_log (organization_id, actor_user_id, action, details)
    VALUES (v_organization_id, v_actor_id, 'branch_registration_application_resubmitted',
            jsonb_build_object('application_id', p_application_id, 'branch_name', v_name));

    RETURN QUERY SELECT p_application_id, 'pending'::text;
END;
$function$;

CREATE OR REPLACE FUNCTION public.super_admin_list_organization_branch_registration_applications()
RETURNS TABLE (
    application_id uuid,
    organization_id uuid,
    organization_name text,
    branch_name text,
    branch_code text,
    location text,
    address text,
    country_code text,
    billing_currency text,
    application_status text,
    requested_by uuid,
    applicant_name text,
    applicant_email text,
    submitted_at timestamptz,
    review_feedback text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Unauthorized: Super Admin access is required.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT application.id,
           application.organization_id,
           organization.name,
           application.branch_name,
           application.branch_code,
           application.location,
           application.address,
           application.country_code,
           application.billing_currency,
           application.application_status,
           application.requested_by,
           profile.full_name,
           profile.email,
           application.submitted_at,
           application.review_feedback
      FROM private.organization_branch_registration_applications AS application
      JOIN public.church_organizations AS organization
        ON organization.id = application.organization_id
      LEFT JOIN public.profiles AS profile
        ON profile.id = application.requested_by
     WHERE application.application_status IN ('pending', 'changes_requested')
     ORDER BY application.submitted_at DESC, application.id DESC;
END;
$function$;

CREATE OR REPLACE FUNCTION public.super_admin_review_organization_branch_registration_application(
    p_application_id uuid,
    p_decision text,
    p_feedback text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_organization_status text;
    v_branch_name text;
    v_branch_code text;
    v_location text;
    v_address text;
    v_country_code text;
    v_billing_currency text;
    v_logo_url text;
    v_application_status text;
    v_feedback text := NULLIF(pg_catalog.btrim(COALESCE(p_feedback, '')), '');
    v_join_prefix text;
    v_join_code text;
    v_church_id uuid;
    v_rows integer;
BEGIN
    IF v_actor_id IS NULL OR NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Unauthorized: Super Admin access is required to review branch registrations.'
            USING ERRCODE = '42501';
    END IF;

    IF p_application_id IS NULL
       OR p_decision NOT IN ('approve', 'request_changes', 'reject') THEN
        RAISE EXCEPTION 'Choose a valid branch application and review decision.'
            USING ERRCODE = '22023';
    END IF;

    IF p_decision IN ('request_changes', 'reject')
       AND (v_feedback IS NULL OR pg_catalog.char_length(v_feedback) NOT BETWEEN 10 AND 1000) THEN
        RAISE EXCEPTION 'Enter review feedback between 10 and 1000 characters.'
            USING ERRCODE = '22023';
    END IF;

    -- Consistent lock order: target organization, then application.
    SELECT application.organization_id
      INTO v_organization_id
      FROM private.organization_branch_registration_applications AS application
     WHERE application.id = p_application_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The branch registration application could not be found.'
            USING ERRCODE = 'P0002';
    END IF;

    SELECT organization.status
      INTO v_organization_status
      FROM public.church_organizations AS organization
     WHERE organization.id = v_organization_id
     FOR UPDATE;

    IF NOT FOUND OR v_organization_status IS DISTINCT FROM 'active' THEN
        RAISE EXCEPTION 'The parent organization is not active and cannot receive another branch.'
            USING ERRCODE = '55000';
    END IF;

    SELECT application.organization_id,
           application.branch_name,
           application.branch_code,
           application.location,
           application.address,
           application.country_code,
           application.billing_currency,
           application.logo_url,
           application.application_status
      INTO v_organization_id,
           v_branch_name,
           v_branch_code,
           v_location,
           v_address,
           v_country_code,
           v_billing_currency,
           v_logo_url,
           v_application_status
      FROM private.organization_branch_registration_applications AS application
     WHERE application.id = p_application_id
     FOR UPDATE;

    IF v_application_status NOT IN ('pending', 'changes_requested') THEN
        RAISE EXCEPTION 'This branch application is not awaiting a review decision.'
            USING ERRCODE = '55000';
    END IF;

    IF p_decision = 'request_changes' THEN
        UPDATE private.organization_branch_registration_applications
           SET application_status = 'changes_requested',
               review_feedback = v_feedback,
               reviewed_at = pg_catalog.statement_timestamp(),
               reviewed_by = v_actor_id,
               updated_at = pg_catalog.statement_timestamp()
         WHERE id = p_application_id;

        INSERT INTO private.organization_audit_log (
            organization_id, actor_user_id, action, details
        )
        VALUES (
            v_organization_id,
            v_actor_id,
            'branch_registration_changes_requested',
            jsonb_build_object('application_id', p_application_id, 'feedback', v_feedback)
        );

        RETURN jsonb_build_object('status', 'changes_requested', 'application_id', p_application_id);
    END IF;

    IF p_decision = 'reject' THEN
        UPDATE private.organization_branch_registration_applications
           SET application_status = 'rejected',
               review_feedback = v_feedback,
               reviewed_at = pg_catalog.statement_timestamp(),
               reviewed_by = v_actor_id,
               updated_at = pg_catalog.statement_timestamp()
         WHERE id = p_application_id;

        INSERT INTO private.organization_audit_log (
            organization_id, actor_user_id, action, details
        )
        VALUES (
            v_organization_id,
            v_actor_id,
            'branch_registration_rejected',
            jsonb_build_object('application_id', p_application_id, 'feedback', v_feedback)
        );

        RETURN jsonb_build_object('status', 'rejected', 'application_id', p_application_id);
    END IF;

    -- Approval requires the organization to retain at least one active,
    -- eligible Owner. A new branch never creates another Organization Owner.
    IF NOT EXISTS (
        SELECT 1
          FROM public.organization_memberships AS membership
          JOIN public.organization_role_assignments AS assignment
            ON assignment.organization_id = membership.organization_id
           AND assignment.user_id = membership.user_id
          JOIN public.profiles AS profile
            ON profile.id = membership.user_id
         WHERE membership.organization_id = v_organization_id
           AND membership.membership_status = 'active'
           AND membership.profile_status_snapshot = 'active'
           AND membership.profile_is_blocked_snapshot IS FALSE
           AND assignment.role_code = 'owner'
           AND assignment.assignment_status = 'active'
           AND assignment.revoked_at IS NULL
           AND profile.status = 'active'
           AND COALESCE(profile.is_blocked, false) IS FALSE
    ) THEN
        RAISE EXCEPTION 'The organization must have an active, eligible Owner before a new branch can be approved.'
            USING ERRCODE = '42501';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.churches AS church
         WHERE pg_catalog.lower(pg_catalog.btrim(church.name)) = pg_catalog.lower(v_branch_name)
    ) THEN
        RAISE EXCEPTION 'A church with this name already exists. Request a distinctive branch name before approval.'
            USING ERRCODE = '23505';
    END IF;

    v_join_prefix := pg_catalog.upper(
        pg_catalog.substr(
            pg_catalog.regexp_replace(v_branch_name, '[^a-zA-Z0-9]', '', 'g'),
            1,
            4
        )
    );
    IF v_join_prefix = '' THEN
        v_join_prefix := 'CHUR';
    END IF;

    LOOP
        v_join_code := v_join_prefix || pg_catalog.upper(
            pg_catalog.substr(
                pg_catalog.md5(pg_catalog.random()::text || pg_catalog.clock_timestamp()::text),
                1,
                6
            )
        );
        EXIT WHEN NOT EXISTS (
            SELECT 1 FROM public.churches AS church WHERE church.join_code = v_join_code
        );
    END LOOP;

    UPDATE private.organization_branch_registration_applications
       SET application_status = 'provisioning',
           review_feedback = NULL,
           reviewed_at = NULL,
           reviewed_by = NULL,
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_application_id;

    INSERT INTO private.organization_branch_provisioning_authorizations (
        backend_pid,
        transaction_id,
        application_id,
        organization_id,
        authorized_by
    )
    VALUES (
        pg_catalog.pg_backend_pid(),
        pg_catalog.txid_current(),
        p_application_id,
        v_organization_id,
        v_actor_id
    );

    INSERT INTO public.churches (
        id,
        name,
        location,
        address,
        join_code,
        applicant_user_id,
        subscription_status,
        trial_ends_at,
        logo_url,
        status,
        country_code,
        billing_currency
    )
    VALUES (
        pg_catalog.gen_random_uuid(),
        v_branch_name,
        v_location,
        v_address,
        v_join_code,
        NULL,
        'active',
        NULL,
        v_logo_url,
        'approved',
        v_country_code,
        v_billing_currency
    )
    RETURNING id INTO v_church_id;

    IF EXISTS (
        SELECT 1
          FROM private.organization_branch_provisioning_authorizations AS branch_auth
         WHERE branch_auth.backend_pid = pg_catalog.pg_backend_pid()
           AND branch_auth.transaction_id = pg_catalog.txid_current()
    ) THEN
        RAISE EXCEPTION 'The branch provisioning branch_auth was not consumed by the M2 church trigger.'
            USING ERRCODE = '23514';
    END IF;

    UPDATE private.organization_branch_registration_applications
       SET application_status = 'approved',
           branch_church_id = v_church_id,
           review_feedback = NULL,
           reviewed_at = pg_catalog.statement_timestamp(),
           reviewed_by = v_actor_id,
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_application_id
       AND application_status = 'provisioning';

    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows <> 1 THEN
        RAISE EXCEPTION 'The branch application status could not be finalized. No branch was activated.'
            USING ERRCODE = '23514';
    END IF;

    INSERT INTO private.organization_audit_log (
        organization_id,
        branch_church_id,
        actor_user_id,
        action,
        details
    )
    VALUES (
        v_organization_id,
        v_church_id,
        v_actor_id,
        'branch_registration_approved',
        jsonb_build_object(
            'application_id', p_application_id,
            'branch_name', v_branch_name,
            'branch_code', v_branch_code,
            'join_code_issued', true,
            'billing_account_unchanged', true
        )
    );

    RETURN jsonb_build_object(
        'status', 'approved',
        'application_id', p_application_id,
        'organization_id', v_organization_id,
        'branch_church_id', v_church_id,
        'join_code', v_join_code,
        'message', 'The new branch has been added to the organization and is ready for scoped member invitations.'
    );
END;
$function$;

ALTER FUNCTION public.create_my_organization_branch_registration_application(uuid, text, text, text, text, text, text)
    OWNER TO postgres;
ALTER FUNCTION public.list_my_organization_branch_registration_applications(uuid)
    OWNER TO postgres;
ALTER FUNCTION public.super_admin_list_organization_branch_registration_applications()
    OWNER TO postgres;
ALTER FUNCTION public.super_admin_review_organization_branch_registration_application(uuid, text, text)
    OWNER TO postgres;

REVOKE ALL ON FUNCTION public.create_my_organization_branch_registration_application(uuid, text, text, text, text, text, text)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.list_my_organization_branch_registration_applications(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.super_admin_list_organization_branch_registration_applications()
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.super_admin_review_organization_branch_registration_application(uuid, text, text)
    FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.create_my_organization_branch_registration_application(uuid, text, text, text, text, text, text)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_organization_branch_registration_applications(uuid)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.super_admin_list_organization_branch_registration_applications()
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.super_admin_review_organization_branch_registration_application(uuid, text, text)
    TO authenticated;

COMMENT ON TABLE private.organization_branch_registration_applications IS
    'Private requests by existing Organization Owners to add a new church as an additional branch. Super Admin approval provisions the church under the parent organization without creating another organization or billing account.';
COMMENT ON FUNCTION public.create_my_organization_branch_registration_application(uuid, text, text, text, text, text, text) IS
    'Creates a pending additional-branch request for an active organization. Only an active eligible Organization Owner may submit it.';
COMMENT ON FUNCTION public.super_admin_review_organization_branch_registration_application(uuid, text, text) IS
    'Super Admin-only approval workflow for additional branches. A one-time transaction-local context routes the church insert to the specified existing organization without creating a new organization, subscription or Owner.';

ALTER FUNCTION public.update_my_organization_branch_registration_application(uuid, text, text, text, text, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.update_my_organization_branch_registration_application(uuid, text, text, text, text, text, text) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.update_my_organization_branch_registration_application(uuid, text, text, text, text, text, text) TO authenticated;

COMMIT;
