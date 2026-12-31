-- M2: consent-based affiliation between separate church organisations.
-- This is an organisation-to-organisation relationship, not a branch transfer.
-- The source church retains its existing organisation, branch mapping, members,
-- subscription, invoices, payment references and billing account.
-- Affiliation grants no cross-branch access or shared billing.
-- Candidate only. Do not apply to Staging or Production without approval.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
BEGIN
    IF to_regclass('public.church_organizations') IS NULL
       OR to_regclass('public.church_organization_branches') IS NULL
       OR to_regclass('public.organization_memberships') IS NULL
       OR to_regclass('public.organization_role_assignments') IS NULL
       OR to_regclass('public.organization_billing_accounts') IS NULL
       OR to_regclass('private.organization_audit_log') IS NULL
       OR to_regprocedure('public.is_super_admin()') IS NULL THEN
        RAISE EXCEPTION 'M2 organisation affiliation requires the complete organisation/branch foundation and platform review service.';
    END IF;
    IF to_regclass('public.organization_affiliations') IS NOT NULL
       OR to_regclass('private.organization_affiliation_applications') IS NOT NULL THEN
        RAISE EXCEPTION 'M2 organisation affiliation objects already exist; reconcile before retrying.';
    END IF;
END;
$preflight$;

CREATE TABLE public.organization_affiliations (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    parent_organization_id uuid NOT NULL
        REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    affiliate_organization_id uuid NOT NULL UNIQUE
        REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    affiliate_church_id uuid NOT NULL
        REFERENCES public.churches(id) ON DELETE RESTRICT,
    requested_by uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE RESTRICT,
    source_consent_by uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE RESTRICT,
    approved_by uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE RESTRICT,
    affiliation_status text NOT NULL DEFAULT 'active'
        CHECK (affiliation_status IN ('active', 'suspended', 'terminated')),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT organization_affiliations_not_self
        CHECK (parent_organization_id <> affiliate_organization_id),
    CONSTRAINT organization_affiliations_source_branch_fkey
        FOREIGN KEY (affiliate_organization_id, affiliate_church_id)
        REFERENCES public.church_organization_branches (organization_id, church_id)
        ON DELETE RESTRICT
);

CREATE INDEX organization_affiliations_parent_idx
    ON public.organization_affiliations (parent_organization_id, created_at DESC);

CREATE TABLE private.organization_affiliation_applications (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    parent_organization_id uuid NOT NULL
        REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    affiliate_organization_id uuid NOT NULL
        REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    affiliate_church_id uuid NOT NULL
        REFERENCES public.churches(id) ON DELETE RESTRICT,
    requested_by uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE RESTRICT,
    source_consent_status text NOT NULL DEFAULT 'pending'
        CHECK (source_consent_status IN ('pending', 'accepted', 'declined')),
    source_consent_by uuid
        REFERENCES public.profiles(id) ON DELETE SET NULL,
    source_consent_at timestamptz,
    application_status text NOT NULL DEFAULT 'pending_source_consent'
        CHECK (application_status IN ('pending_source_consent', 'pending_platform_review', 'affiliated', 'rejected')),
    review_feedback text,
    reviewed_by uuid
        REFERENCES public.profiles(id) ON DELETE SET NULL,
    reviewed_at timestamptz,
    submitted_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT organization_affiliation_applications_not_self
        CHECK (parent_organization_id <> affiliate_organization_id),
    CONSTRAINT organization_affiliation_applications_source_branch_fkey
        FOREIGN KEY (affiliate_organization_id, affiliate_church_id)
        REFERENCES public.church_organization_branches (organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT organization_affiliation_applications_consent_state
        CHECK (
            (source_consent_status = 'pending' AND source_consent_by IS NULL AND source_consent_at IS NULL)
            OR
            (source_consent_status IN ('accepted', 'declined') AND source_consent_by IS NOT NULL AND source_consent_at IS NOT NULL)
        ),
    CONSTRAINT organization_affiliation_applications_approval_state
        CHECK (
            (application_status = 'affiliated' AND reviewed_by IS NOT NULL AND reviewed_at IS NOT NULL)
            OR application_status <> 'affiliated'
        )
);

CREATE UNIQUE INDEX organization_affiliation_applications_one_open_affiliate
    ON private.organization_affiliation_applications (affiliate_organization_id)
    WHERE application_status IN ('pending_source_consent', 'pending_platform_review');

CREATE INDEX organization_affiliation_applications_parent_status_idx
    ON private.organization_affiliation_applications (parent_organization_id, application_status, submitted_at DESC);

CREATE INDEX organization_affiliation_applications_source_status_idx
    ON private.organization_affiliation_applications (affiliate_organization_id, application_status, submitted_at DESC);

ALTER TABLE public.organization_affiliations ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.organization_affiliation_applications ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.organization_affiliations
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE private.organization_affiliation_applications
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.create_my_organization_affiliation_application(
    p_parent_organization_id uuid,
    p_source_church_join_code text
)
RETURNS TABLE (
    application_id uuid,
    application_status text,
    source_organization_name text,
    source_church_name text,
    source_country_code text,
    source_billing_currency text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_parent_status text;
    v_join_code text := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_source_church_join_code, '')));
    v_source_church_id uuid;
    v_source_organization_id uuid;
    v_source_church_name text;
    v_source_organization_name text;
    v_source_country_code text;
    v_source_currency text;
    v_application_id uuid;
    v_source_count integer;
BEGIN
    IF v_actor_id IS NULL OR p_parent_organization_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose the receiving organisation before requesting an affiliation.'
            USING ERRCODE = '42501';
    END IF;
    IF v_join_code IS NULL OR pg_catalog.char_length(v_join_code) NOT BETWEEN 6 AND 32 THEN
        RAISE EXCEPTION 'Enter a valid existing church join code.'
            USING ERRCODE = '22023';
    END IF;

    SELECT organization.status
      INTO v_parent_status
      FROM public.church_organizations AS organization
     WHERE organization.id = p_parent_organization_id
     FOR UPDATE;
    IF NOT FOUND OR v_parent_status IS DISTINCT FROM 'active' THEN
        RAISE EXCEPTION 'The receiving organisation must be active before it can request an affiliation.'
            USING ERRCODE = '55000';
    END IF;

    PERFORM profile.id
      FROM public.profiles AS profile
      JOIN public.organization_memberships AS membership
        ON membership.organization_id = p_parent_organization_id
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
        RAISE EXCEPTION 'Only an active, eligible Owner of the receiving organisation can request an affiliation.'
            USING ERRCODE = '42501';
    END IF;

    SELECT count(*)::integer
      INTO v_source_count
      FROM public.churches AS church
     WHERE pg_catalog.upper(COALESCE(NULLIF(church.join_code, ''), NULLIF(church.code, ''))) = v_join_code
       AND church.status = 'approved';
    IF v_source_count <> 1 THEN
        RAISE EXCEPTION 'The existing church join code was not found uniquely among approved churches.'
            USING ERRCODE = 'P0002';
    END IF;

    SELECT church.id,
           organization.id,
           church.name,
           organization.name,
           organization.country_code,
           organization.billing_currency
      INTO v_source_church_id,
           v_source_organization_id,
           v_source_church_name,
           v_source_organization_name,
           v_source_country_code,
           v_source_currency
      FROM public.churches AS church
      JOIN public.church_organization_branches AS branch
        ON branch.church_id = church.id
      JOIN public.church_organizations AS organization
        ON organization.id = branch.organization_id
     WHERE pg_catalog.upper(COALESCE(NULLIF(church.join_code, ''), NULLIF(church.code, ''))) = v_join_code
       AND church.status = 'approved'
       AND branch.branch_status = 'approved'
       AND organization.status = 'active'
       AND organization.primary_church_id = church.id
       AND (SELECT count(*)
              FROM public.church_organization_branches AS source_branch
             WHERE source_branch.organization_id = organization.id) = 1;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'This church is not an eligible independent single-branch organisation. Multi-branch source organisations require a separate organisation-level review.'
            USING ERRCODE = '55000';
    END IF;

    IF v_source_organization_id = p_parent_organization_id THEN
        RAISE EXCEPTION 'A church cannot affiliate its own organisation with itself.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.organization_memberships AS membership
          JOIN public.organization_role_assignments AS assignment
            ON assignment.organization_id = membership.organization_id
           AND assignment.user_id = membership.user_id
          JOIN public.profiles AS profile
            ON profile.id = membership.user_id
         WHERE membership.organization_id = v_source_organization_id
           AND membership.membership_status = 'active'
           AND membership.profile_status_snapshot = 'active'
           AND membership.profile_is_blocked_snapshot IS FALSE
           AND assignment.role_code = 'owner'
           AND assignment.assignment_status = 'active'
           AND assignment.revoked_at IS NULL
           AND profile.status = 'active'
           AND COALESCE(profile.is_blocked, false) IS FALSE
    ) THEN
        RAISE EXCEPTION 'The existing church organisation has no active, eligible Owner available to provide consent.'
            USING ERRCODE = '55000';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.organization_affiliations AS affiliation
         WHERE affiliation.affiliate_organization_id = v_source_organization_id
    ) THEN
        RAISE EXCEPTION 'This church organisation already has an affiliation relationship.'
            USING ERRCODE = '23505';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM private.organization_affiliation_applications AS application
         WHERE application.affiliate_organization_id = v_source_organization_id
           AND application.application_status IN ('pending_source_consent', 'pending_platform_review')
    ) THEN
        RAISE EXCEPTION 'An affiliation request for this church organisation is already awaiting a decision.'
            USING ERRCODE = '23505';
    END IF;

    INSERT INTO private.organization_affiliation_applications (
        parent_organization_id,
        affiliate_organization_id,
        affiliate_church_id,
        requested_by
    )
    VALUES (
        p_parent_organization_id,
        v_source_organization_id,
        v_source_church_id,
        v_actor_id
    )
    RETURNING id INTO v_application_id;

    INSERT INTO private.organization_audit_log (
        organization_id, actor_user_id, target_user_id, action, details
    )
    VALUES (
        p_parent_organization_id,
        v_actor_id,
        NULL,
        'organization_affiliation_requested',
        jsonb_build_object(
            'application_id', v_application_id,
            'affiliate_organization_id', v_source_organization_id,
            'affiliate_church_id', v_source_church_id,
            'source_consent_required', true,
            'billing_and_tenant_transfer', false
        )
    );

    INSERT INTO private.organization_audit_log (
        organization_id, actor_user_id, action, details
    )
    VALUES (
        v_source_organization_id,
        v_actor_id,
        'incoming_organization_affiliation_request_received',
        jsonb_build_object(
            'application_id', v_application_id,
            'parent_organization_id', p_parent_organization_id,
            'source_consent_required', true
        )
    );

    RETURN QUERY SELECT
        v_application_id,
        'pending_source_consent'::text,
        v_source_organization_name,
        v_source_church_name,
        v_source_country_code,
        v_source_currency;
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_organization_affiliation_applications(
    p_parent_organization_id uuid
)
RETURNS TABLE (
    application_id uuid,
    affiliate_organization_id uuid,
    source_organization_name text,
    source_church_name text,
    source_country_code text,
    source_billing_currency text,
    source_consent_status text,
    application_status text,
    review_feedback text,
    submitted_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_parent_organization_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose an organisation to view affiliation requests.'
            USING ERRCODE = '42501';
    END IF;
    IF NOT EXISTS (
        SELECT 1
          FROM public.profiles AS profile
          JOIN public.organization_memberships AS membership
            ON membership.user_id = profile.id
           AND membership.organization_id = p_parent_organization_id
          JOIN public.organization_role_assignments AS assignment
            ON assignment.user_id = membership.user_id
           AND assignment.organization_id = membership.organization_id
         WHERE profile.id = auth.uid()
           AND profile.status = 'active'
           AND COALESCE(profile.is_blocked, false) IS FALSE
           AND membership.membership_status = 'active'
           AND membership.profile_status_snapshot = 'active'
           AND membership.profile_is_blocked_snapshot IS FALSE
           AND assignment.role_code IN ('owner', 'administrator')
           AND assignment.assignment_status = 'active'
           AND assignment.revoked_at IS NULL
    ) THEN
        RAISE EXCEPTION 'You do not have permission to view affiliation requests for this organisation.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT application.id,
           application.affiliate_organization_id,
           affiliate.name,
           church.name,
           affiliate.country_code,
           affiliate.billing_currency,
           application.source_consent_status,
           application.application_status,
           application.review_feedback,
           application.submitted_at
      FROM private.organization_affiliation_applications AS application
      JOIN public.church_organizations AS affiliate
        ON affiliate.id = application.affiliate_organization_id
      JOIN public.churches AS church
        ON church.id = application.affiliate_church_id
     WHERE application.parent_organization_id = p_parent_organization_id
     ORDER BY application.submitted_at DESC, application.id DESC;
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_incoming_organization_affiliation_requests()
RETURNS TABLE (
    application_id uuid,
    affiliate_organization_id uuid,
    affiliate_organization_name text,
    affiliate_church_name text,
    parent_organization_id uuid,
    parent_organization_name text,
    requested_by_name text,
    requested_by_email text,
    submitted_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Sign in to view incoming affiliation requests.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT application.id,
           application.affiliate_organization_id,
           affiliate.name,
           church.name,
           application.parent_organization_id,
           parent.name,
           requester.full_name,
           requester.email,
           application.submitted_at
      FROM private.organization_affiliation_applications AS application
      JOIN public.church_organizations AS affiliate
        ON affiliate.id = application.affiliate_organization_id
      JOIN public.churches AS church
        ON church.id = application.affiliate_church_id
      JOIN public.church_organizations AS parent
        ON parent.id = application.parent_organization_id
      LEFT JOIN public.profiles AS requester
        ON requester.id = application.requested_by
     WHERE application.application_status = 'pending_source_consent'
       AND EXISTS (
            SELECT 1
              FROM public.profiles AS owner_profile
              JOIN public.organization_memberships AS owner_membership
                ON owner_membership.user_id = owner_profile.id
               AND owner_membership.organization_id = application.affiliate_organization_id
              JOIN public.organization_role_assignments AS owner_assignment
                ON owner_assignment.user_id = owner_profile.id
               AND owner_assignment.organization_id = owner_membership.organization_id
             WHERE owner_profile.id = auth.uid()
               AND owner_profile.status = 'active'
               AND COALESCE(owner_profile.is_blocked, false) IS FALSE
               AND owner_membership.membership_status = 'active'
               AND owner_membership.profile_status_snapshot = 'active'
               AND owner_membership.profile_is_blocked_snapshot IS FALSE
               AND owner_assignment.role_code = 'owner'
               AND owner_assignment.assignment_status = 'active'
               AND owner_assignment.revoked_at IS NULL
       )
     ORDER BY application.submitted_at DESC, application.id DESC;
END;
$function$;

CREATE OR REPLACE FUNCTION public.respond_to_my_organization_affiliation_request(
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
    v_parent_organization_id uuid;
    v_affiliate_organization_id uuid;
    v_source_church_id uuid;
    v_application_status text;
    v_feedback text := NULLIF(pg_catalog.btrim(COALESCE(p_feedback, '')), '');
BEGIN
    IF v_actor_id IS NULL OR p_application_id IS NULL OR p_decision IS NULL OR p_decision NOT IN ('accept', 'decline') THEN
        RAISE EXCEPTION 'Choose a valid incoming affiliation request and consent decision.'
            USING ERRCODE = '22023';
    END IF;
    IF p_decision = 'decline'
       AND (v_feedback IS NULL OR pg_catalog.char_length(v_feedback) NOT BETWEEN 10 AND 1000) THEN
        RAISE EXCEPTION 'Enter a reason between 10 and 1000 characters when declining an affiliation.'
            USING ERRCODE = '22023';
    END IF;

    SELECT application.parent_organization_id, application.affiliate_organization_id
      INTO v_parent_organization_id, v_affiliate_organization_id
      FROM private.organization_affiliation_applications AS application
     WHERE application.id = p_application_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'The affiliation request could not be found.'
            USING ERRCODE = 'P0002';
    END IF;

    PERFORM organization.id
      FROM public.church_organizations AS organization
     WHERE organization.id IN (v_parent_organization_id, v_affiliate_organization_id)
     ORDER BY organization.id
     FOR UPDATE;

    SELECT application.affiliate_church_id, application.application_status
      INTO v_source_church_id, v_application_status
      FROM private.organization_affiliation_applications AS application
     WHERE application.id = p_application_id
     FOR UPDATE;
    IF v_application_status IS DISTINCT FROM 'pending_source_consent' THEN
        RAISE EXCEPTION 'This affiliation request is no longer awaiting the existing church Owner consent.'
            USING ERRCODE = '55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.profiles AS profile
          JOIN public.organization_memberships AS membership
            ON membership.user_id = profile.id
           AND membership.organization_id = v_affiliate_organization_id
          JOIN public.organization_role_assignments AS assignment
            ON assignment.user_id = membership.user_id
           AND assignment.organization_id = membership.organization_id
         WHERE profile.id = v_actor_id
           AND profile.status = 'active'
           AND COALESCE(profile.is_blocked, false) IS FALSE
           AND membership.membership_status = 'active'
           AND membership.profile_status_snapshot = 'active'
           AND membership.profile_is_blocked_snapshot IS FALSE
           AND assignment.role_code = 'owner'
           AND assignment.assignment_status = 'active'
           AND assignment.revoked_at IS NULL
    ) THEN
        RAISE EXCEPTION 'Only an active, eligible Owner of the existing church organisation can provide consent.'
            USING ERRCODE = '42501';
    END IF;

    IF p_decision = 'accept' THEN
        UPDATE private.organization_affiliation_applications
           SET source_consent_status = 'accepted',
               source_consent_by = v_actor_id,
               source_consent_at = pg_catalog.statement_timestamp(),
               application_status = 'pending_platform_review',
               review_feedback = NULL,
               updated_at = pg_catalog.statement_timestamp()
         WHERE id = p_application_id;
    ELSE
        UPDATE private.organization_affiliation_applications
           SET source_consent_status = 'declined',
               source_consent_by = v_actor_id,
               source_consent_at = pg_catalog.statement_timestamp(),
               application_status = 'rejected',
               review_feedback = v_feedback,
               updated_at = pg_catalog.statement_timestamp()
         WHERE id = p_application_id;
    END IF;

    INSERT INTO private.organization_audit_log (
        organization_id, actor_user_id, target_user_id, action, details
    )
    VALUES (
        v_affiliate_organization_id,
        v_actor_id,
        NULL,
        CASE WHEN p_decision = 'accept'
             THEN 'organization_affiliation_source_consent_given'
             ELSE 'organization_affiliation_source_consent_declined' END,
        jsonb_build_object(
            'application_id', p_application_id,
            'parent_organization_id', v_parent_organization_id,
            'decision', p_decision,
            'feedback', v_feedback,
            'tenant_and_billing_unchanged', true
        )
    );

    INSERT INTO private.organization_audit_log (
        organization_id, actor_user_id, action, details
    )
    VALUES (
        v_parent_organization_id,
        v_actor_id,
        'organization_affiliation_source_consent_recorded',
        jsonb_build_object(
            'application_id', p_application_id,
            'affiliate_organization_id', v_affiliate_organization_id,
            'decision', p_decision
        )
    );

    RETURN jsonb_build_object(
        'status', CASE WHEN p_decision = 'accept' THEN 'pending_platform_review' ELSE 'rejected' END,
        'application_id', p_application_id,
        'source_consent_status', CASE WHEN p_decision = 'accept' THEN 'accepted' ELSE 'declined' END,
        'message', CASE WHEN p_decision = 'accept'
            THEN 'Your consent has been recorded. BelieversMeet Super Admin must complete the final affiliation review.'
            ELSE 'The affiliation request was declined. No organisation or billing records were changed.'
        END
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.super_admin_list_organization_affiliation_applications()
RETURNS TABLE (
    application_id uuid,
    parent_organization_id uuid,
    parent_organization_name text,
    affiliate_organization_id uuid,
    affiliate_organization_name text,
    affiliate_church_id uuid,
    affiliate_church_name text,
    source_country_code text,
    source_billing_currency text,
    requested_by_name text,
    requested_by_email text,
    source_consent_by_name text,
    source_consent_status text,
    submitted_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Unauthorized: Super Admin access is required to review organisation affiliations.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT application.id,
           application.parent_organization_id,
           parent.name,
           application.affiliate_organization_id,
           affiliate.name,
           application.affiliate_church_id,
           church.name,
           affiliate.country_code,
           affiliate.billing_currency,
           requester.full_name,
           requester.email,
           source_consent.full_name,
           application.source_consent_status,
           application.submitted_at
      FROM private.organization_affiliation_applications AS application
      JOIN public.church_organizations AS parent
        ON parent.id = application.parent_organization_id
      JOIN public.church_organizations AS affiliate
        ON affiliate.id = application.affiliate_organization_id
      JOIN public.churches AS church
        ON church.id = application.affiliate_church_id
      LEFT JOIN public.profiles AS requester
        ON requester.id = application.requested_by
      LEFT JOIN public.profiles AS source_consent
        ON source_consent.id = application.source_consent_by
     WHERE application.application_status = 'pending_platform_review'
       AND application.source_consent_status = 'accepted'
     ORDER BY application.submitted_at ASC, application.id ASC;
END;
$function$;

CREATE OR REPLACE FUNCTION public.super_admin_review_organization_affiliation_application(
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
    v_parent_organization_id uuid;
    v_affiliate_organization_id uuid;
    v_affiliate_church_id uuid;
    v_requested_by uuid;
    v_source_consent_by uuid;
    v_application_status text;
    v_parent_status text;
    v_affiliate_status text;
    v_feedback text := NULLIF(pg_catalog.btrim(COALESCE(p_feedback, '')), '');
BEGIN
    IF v_actor_id IS NULL OR NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Unauthorized: Super Admin access is required to review organisation affiliations.'
            USING ERRCODE = '42501';
    END IF;
    IF p_application_id IS NULL OR p_decision IS NULL OR p_decision NOT IN ('approve', 'reject') THEN
        RAISE EXCEPTION 'Choose a valid affiliation application and approve/reject decision.'
            USING ERRCODE = '22023';
    END IF;
    IF p_decision = 'reject'
       AND (v_feedback IS NULL OR pg_catalog.char_length(v_feedback) NOT BETWEEN 10 AND 1000) THEN
        RAISE EXCEPTION 'Enter a reason between 10 and 1000 characters when rejecting an affiliation.'
            USING ERRCODE = '22023';
    END IF;

    SELECT application.parent_organization_id, application.affiliate_organization_id
      INTO v_parent_organization_id, v_affiliate_organization_id
      FROM private.organization_affiliation_applications AS application
     WHERE application.id = p_application_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'The affiliation application could not be found.'
            USING ERRCODE = 'P0002';
    END IF;

    PERFORM organization.id
      FROM public.church_organizations AS organization
     WHERE organization.id IN (v_parent_organization_id, v_affiliate_organization_id)
     ORDER BY organization.id
     FOR UPDATE;

    SELECT application.parent_organization_id,
           application.affiliate_organization_id,
           application.affiliate_church_id,
           application.requested_by,
           application.source_consent_by,
           application.application_status
      INTO v_parent_organization_id,
           v_affiliate_organization_id,
           v_affiliate_church_id,
           v_requested_by,
           v_source_consent_by,
           v_application_status
      FROM private.organization_affiliation_applications AS application
     WHERE application.id = p_application_id
     FOR UPDATE;

    IF v_application_status IS DISTINCT FROM 'pending_platform_review' THEN
        RAISE EXCEPTION 'This affiliation application is not awaiting Super Admin review.'
            USING ERRCODE = '55000';
    END IF;

    SELECT organization.status
      INTO v_parent_status
      FROM public.church_organizations AS organization
     WHERE organization.id = v_parent_organization_id;
    SELECT organization.status
      INTO v_affiliate_status
      FROM public.church_organizations AS organization
     WHERE organization.id = v_affiliate_organization_id;

    IF v_parent_status IS DISTINCT FROM 'active'
       OR v_affiliate_status IS DISTINCT FROM 'active' THEN
        RAISE EXCEPTION 'Both organisations must remain active through final affiliation review.'
            USING ERRCODE = '55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.churches AS church
          JOIN public.church_organization_branches AS branch
            ON branch.church_id = church.id
          JOIN public.church_organizations AS affiliate
            ON affiliate.id = branch.organization_id
         WHERE church.id = v_affiliate_church_id
           AND branch.organization_id = v_affiliate_organization_id
           AND branch.branch_status = 'approved'
           AND church.status = 'approved'
           AND affiliate.primary_church_id = church.id
           AND (SELECT count(*)
                  FROM public.church_organization_branches AS source_branch
                 WHERE source_branch.organization_id = v_affiliate_organization_id) = 1
    ) THEN
        RAISE EXCEPTION 'The source church no longer qualifies as an independent single-branch organisation.'
            USING ERRCODE = '55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.organization_memberships AS membership
          JOIN public.organization_role_assignments AS assignment
            ON assignment.organization_id = membership.organization_id
           AND assignment.user_id = membership.user_id
          JOIN public.profiles AS profile
            ON profile.id = membership.user_id
         WHERE membership.organization_id = v_affiliate_organization_id
           AND membership.user_id = v_source_consent_by
           AND membership.membership_status = 'active'
           AND membership.profile_status_snapshot = 'active'
           AND membership.profile_is_blocked_snapshot IS FALSE
           AND assignment.role_code = 'owner'
           AND assignment.assignment_status = 'active'
           AND assignment.revoked_at IS NULL
           AND profile.status = 'active'
           AND COALESCE(profile.is_blocked, false) IS FALSE
    ) THEN
        RAISE EXCEPTION 'The source Owner who gave consent is no longer an active, eligible Owner. Obtain fresh consent before approval.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.organization_memberships AS membership
          JOIN public.organization_role_assignments AS assignment
            ON assignment.organization_id = membership.organization_id
           AND assignment.user_id = membership.user_id
          JOIN public.profiles AS profile
            ON profile.id = membership.user_id
         WHERE membership.organization_id = v_parent_organization_id
           AND membership.user_id = v_requested_by
           AND membership.membership_status = 'active'
           AND membership.profile_status_snapshot = 'active'
           AND membership.profile_is_blocked_snapshot IS FALSE
           AND assignment.role_code = 'owner'
           AND assignment.assignment_status = 'active'
           AND assignment.revoked_at IS NULL
           AND profile.status = 'active'
           AND COALESCE(profile.is_blocked, false) IS FALSE
    ) THEN
        RAISE EXCEPTION 'The receiving organisation Owner who requested affiliation is no longer eligible.'
            USING ERRCODE = '42501';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.organization_affiliations AS affiliation
         WHERE affiliation.affiliate_organization_id = v_affiliate_organization_id
    ) THEN
        RAISE EXCEPTION 'The source organisation already has an affiliation relationship.'
            USING ERRCODE = '23505';
    END IF;

    -- Prevent cycles in the organisation affiliation tree.
    IF EXISTS (
        WITH RECURSIVE descendants(organization_id) AS (
            SELECT affiliation.affiliate_organization_id
              FROM public.organization_affiliations AS affiliation
             WHERE affiliation.parent_organization_id = v_affiliate_organization_id
               AND affiliation.affiliation_status = 'active'
            UNION
            SELECT child.affiliate_organization_id
              FROM public.organization_affiliations AS child
              JOIN descendants AS parent
                ON child.parent_organization_id = parent.organization_id
             WHERE child.affiliation_status = 'active'
        )
        SELECT 1
          FROM descendants
         WHERE organization_id = v_parent_organization_id
    ) THEN
        RAISE EXCEPTION 'This affiliation would create a circular organisation relationship.'
            USING ERRCODE = '23514';
    END IF;

    IF p_decision = 'approve' THEN
        INSERT INTO public.organization_affiliations (
            parent_organization_id,
            affiliate_organization_id,
            affiliate_church_id,
            requested_by,
            source_consent_by,
            approved_by,
            affiliation_status
        )
        VALUES (
            v_parent_organization_id,
            v_affiliate_organization_id,
            v_affiliate_church_id,
            v_requested_by,
            v_source_consent_by,
            v_actor_id,
            'active'
        );

        UPDATE private.organization_affiliation_applications
           SET application_status = 'affiliated',
               review_feedback = NULL,
               reviewed_by = v_actor_id,
               reviewed_at = pg_catalog.statement_timestamp(),
               updated_at = pg_catalog.statement_timestamp()
         WHERE id = p_application_id;

        INSERT INTO private.organization_audit_log (
            organization_id, actor_user_id, target_user_id, action, details
        )
        VALUES (
            v_parent_organization_id,
            v_actor_id,
            v_source_consent_by,
            'organization_affiliation_approved',
            jsonb_build_object(
                'application_id', p_application_id,
                'affiliate_organization_id', v_affiliate_organization_id,
                'affiliate_church_id', v_affiliate_church_id,
                'existing_billing_and_tenant_unchanged', true,
                'cross_branch_data_access_granted', false
            )
        );

        INSERT INTO private.organization_audit_log (
            organization_id, actor_user_id, target_user_id, action, details
        )
        VALUES (
            v_affiliate_organization_id,
            v_actor_id,
            v_source_consent_by,
            'organization_affiliation_approved',
            jsonb_build_object(
                'application_id', p_application_id,
                'parent_organization_id', v_parent_organization_id,
                'existing_billing_and_tenant_unchanged', true,
                'cross_branch_data_access_granted', false
            )
        );

        RETURN jsonb_build_object(
            'status', 'affiliated',
            'application_id', p_application_id,
            'parent_organization_id', v_parent_organization_id,
            'affiliate_organization_id', v_affiliate_organization_id,
            'message', 'The organisation affiliation is approved. Both organisations retain their own members, branch access, subscriptions, billing and historical records.'
        );
    END IF;

    UPDATE private.organization_affiliation_applications
       SET application_status = 'rejected',
           review_feedback = v_feedback,
           reviewed_by = v_actor_id,
           reviewed_at = pg_catalog.statement_timestamp(),
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_application_id;

    INSERT INTO private.organization_audit_log (
        organization_id, actor_user_id, action, details
    )
    VALUES (
        v_parent_organization_id,
        v_actor_id,
        'organization_affiliation_rejected',
        jsonb_build_object('application_id', p_application_id, 'affiliate_organization_id', v_affiliate_organization_id, 'feedback', v_feedback)
    );

    INSERT INTO private.organization_audit_log (
        organization_id, actor_user_id, action, details
    )
    VALUES (
        v_affiliate_organization_id,
        v_actor_id,
        'organization_affiliation_rejected',
        jsonb_build_object('application_id', p_application_id, 'parent_organization_id', v_parent_organization_id, 'feedback', v_feedback)
    );

    RETURN jsonb_build_object(
        'status', 'rejected',
        'application_id', p_application_id,
        'message', 'The affiliation request was rejected. No branch mapping, billing account, subscription or historical record was transferred.'
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_organization_affiliations(
    p_organization_id uuid
)
RETURNS TABLE (
    affiliation_id uuid,
    relationship_role text,
    related_organization_id uuid,
    related_organization_name text,
    affiliate_church_name text,
    affiliation_status text,
    created_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_organization_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose an organisation to view affiliation relationships.'
            USING ERRCODE = '42501';
    END IF;
    IF NOT EXISTS (
        SELECT 1
          FROM public.profiles AS profile
          JOIN public.organization_memberships AS membership
            ON membership.user_id = profile.id
           AND membership.organization_id = p_organization_id
          JOIN public.organization_role_assignments AS assignment
            ON assignment.user_id = membership.user_id
           AND assignment.organization_id = membership.organization_id
         WHERE profile.id = auth.uid()
           AND profile.status = 'active'
           AND COALESCE(profile.is_blocked, false) IS FALSE
           AND membership.membership_status = 'active'
           AND membership.profile_status_snapshot = 'active'
           AND membership.profile_is_blocked_snapshot IS FALSE
           AND assignment.role_code IN ('owner', 'administrator')
           AND assignment.assignment_status = 'active'
           AND assignment.revoked_at IS NULL
    ) THEN
        RAISE EXCEPTION 'You do not have permission to view affiliation relationships for this organisation.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT affiliation.id,
           CASE WHEN affiliation.parent_organization_id = p_organization_id THEN 'affiliate' ELSE 'parent' END,
           CASE WHEN affiliation.parent_organization_id = p_organization_id
                THEN affiliation.affiliate_organization_id ELSE affiliation.parent_organization_id END,
           related.name,
           church.name,
           affiliation.affiliation_status,
           affiliation.created_at
      FROM public.organization_affiliations AS affiliation
      JOIN public.church_organizations AS related
        ON related.id = CASE
            WHEN affiliation.parent_organization_id = p_organization_id
            THEN affiliation.affiliate_organization_id
            ELSE affiliation.parent_organization_id
        END
      JOIN public.churches AS church
        ON church.id = affiliation.affiliate_church_id
     WHERE affiliation.parent_organization_id = p_organization_id
        OR affiliation.affiliate_organization_id = p_organization_id
     ORDER BY affiliation.created_at DESC, affiliation.id DESC;
END;
$function$;

ALTER FUNCTION public.create_my_organization_affiliation_application(uuid, text) OWNER TO postgres;
ALTER FUNCTION public.list_my_organization_affiliation_applications(uuid) OWNER TO postgres;
ALTER FUNCTION public.list_my_incoming_organization_affiliation_requests() OWNER TO postgres;
ALTER FUNCTION public.respond_to_my_organization_affiliation_request(uuid, text, text) OWNER TO postgres;
ALTER FUNCTION public.super_admin_list_organization_affiliation_applications() OWNER TO postgres;
ALTER FUNCTION public.super_admin_review_organization_affiliation_application(uuid, text, text) OWNER TO postgres;
ALTER FUNCTION public.list_my_organization_affiliations(uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.create_my_organization_affiliation_application(uuid, text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.list_my_organization_affiliation_applications(uuid) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.list_my_incoming_organization_affiliation_requests() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.respond_to_my_organization_affiliation_request(uuid, text, text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.super_admin_list_organization_affiliation_applications() FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.super_admin_review_organization_affiliation_application(uuid, text, text) FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.list_my_organization_affiliations(uuid) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.create_my_organization_affiliation_application(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_organization_affiliation_applications(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_incoming_organization_affiliation_requests() TO authenticated;
GRANT EXECUTE ON FUNCTION public.respond_to_my_organization_affiliation_request(uuid, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.super_admin_list_organization_affiliation_applications() TO authenticated;
GRANT EXECUTE ON FUNCTION public.super_admin_review_organization_affiliation_application(uuid, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_organization_affiliations(uuid) TO authenticated;

COMMENT ON TABLE public.organization_affiliations IS
    'Approved non-destructive relationship between two independent church organisations. It does not transfer branch ownership, members, subscriptions, billing, historical records or grant cross-branch access.';
COMMENT ON TABLE private.organization_affiliation_applications IS
    'Private bilateral affiliation requests. The receiving organisation Owner requests, the existing independent church Owner consents, and BelieversMeet Super Admin gives final approval.';
COMMENT ON FUNCTION public.create_my_organization_affiliation_application(uuid, text) IS
    'Creates an affiliation request from an active receiving-organisation Owner using an existing approved independent single-branch church join code. No church or billing data is transferred.';
COMMENT ON FUNCTION public.respond_to_my_organization_affiliation_request(uuid, text, text) IS
    'Records explicit accept/decline consent from an eligible Owner of the existing independent church organisation.';
COMMENT ON FUNCTION public.super_admin_review_organization_affiliation_application(uuid, text, text) IS
    'Super Admin final approval/rejection of a bilateral organisation affiliation. Approval creates only an affiliation relationship; both organisations retain their existing branch, membership and billing boundaries.';

COMMIT;
