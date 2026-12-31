-- M2: consent-based affiliation between existing church organisations.
-- This creates a directory-only relationship. It intentionally does not move
-- churches, profiles, memberships, role assignments, subscriptions, invoices,
-- payments, journals, donations, giving or accounting history between orgs.
-- Candidate only; do not apply to Staging or Production without approval.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
BEGIN
    IF to_regclass('public.church_organizations') IS NULL
       OR to_regclass('public.church_organization_branches') IS NULL
       OR to_regclass('public.organization_memberships') IS NULL
       OR to_regclass('public.organization_role_assignments') IS NULL
       OR to_regclass('private.organization_audit_log') IS NULL
       OR to_regprocedure('public.is_super_admin()') IS NULL THEN
        RAISE EXCEPTION 'M2 organisation affiliation review requires the organisation, Owner-role and private audit foundations.';
    END IF;
END;
$preflight$;

CREATE TABLE private.organization_affiliation_applications (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    source_organization_id uuid NOT NULL
        REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    target_organization_id uuid NOT NULL
        REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    affiliation_type text NOT NULL
        CHECK (affiliation_type IN ('denominational_member', 'church_network_member', 'ministry_partner')),
    application_status text NOT NULL DEFAULT 'pending_target_consent'
        CHECK (application_status IN (
            'pending_target_consent',
            'pending_platform_review',
            'changes_requested',
            'approved',
            'rejected',
            'withdrawn'
        )),
    reason text NOT NULL
        CHECK (pg_catalog.char_length(pg_catalog.btrim(reason)) BETWEEN 10 AND 1500),
    directory_sharing_consent boolean NOT NULL DEFAULT false
        CHECK (directory_sharing_consent IS TRUE),
    source_owner_consent_by uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE RESTRICT,
    source_owner_consent_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    target_owner_consent_by uuid
        REFERENCES public.profiles(id) ON DELETE RESTRICT,
    target_owner_consent_at timestamptz,
    target_response_note text,
    review_feedback text,
    reviewed_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    reviewed_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT organization_affiliation_applications_distinct_orgs
        CHECK (source_organization_id <> target_organization_id),
    CONSTRAINT organization_affiliation_applications_target_consent_pair
        CHECK ((target_owner_consent_by IS NULL) = (target_owner_consent_at IS NULL))
);

CREATE INDEX organization_affiliation_applications_source_idx
    ON private.organization_affiliation_applications (source_organization_id, created_at DESC);
CREATE INDEX organization_affiliation_applications_target_idx
    ON private.organization_affiliation_applications (target_organization_id, created_at DESC);
CREATE INDEX organization_affiliation_applications_review_idx
    ON private.organization_affiliation_applications (application_status, created_at DESC);

CREATE UNIQUE INDEX organization_affiliation_applications_one_open_source
    ON private.organization_affiliation_applications (source_organization_id)
    WHERE application_status IN ('pending_target_consent', 'pending_platform_review', 'changes_requested');

CREATE TABLE private.organization_affiliations (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    application_id uuid NOT NULL UNIQUE
        REFERENCES private.organization_affiliation_applications(id) ON DELETE RESTRICT,
    source_organization_id uuid NOT NULL
        REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    target_organization_id uuid NOT NULL
        REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    source_primary_church_id uuid NOT NULL
        REFERENCES public.churches(id) ON DELETE RESTRICT,
    affiliation_type text NOT NULL
        CHECK (affiliation_type IN ('denominational_member', 'church_network_member', 'ministry_partner')),
    visibility_scope text NOT NULL DEFAULT 'directory_only'
        CHECK (visibility_scope = 'directory_only'),
    affiliation_status text NOT NULL DEFAULT 'active'
        CHECK (affiliation_status IN ('active', 'ended')),
    approved_by uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    ended_at timestamptz,
    ended_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    end_reason text,
    CONSTRAINT organization_affiliations_distinct_orgs
        CHECK (source_organization_id <> target_organization_id),
    CONSTRAINT organization_affiliations_source_branch_fkey
        FOREIGN KEY (source_organization_id, source_primary_church_id)
        REFERENCES public.church_organization_branches (organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT organization_affiliations_end_state
        CHECK (
            (affiliation_status = 'ended' AND ended_at IS NOT NULL AND ended_by IS NOT NULL AND end_reason IS NOT NULL)
            OR
            (affiliation_status = 'active' AND ended_at IS NULL AND ended_by IS NULL AND end_reason IS NULL)
        )
);

CREATE UNIQUE INDEX organization_affiliations_one_active_source
    ON private.organization_affiliations (source_organization_id)
    WHERE affiliation_status = 'active';
CREATE INDEX organization_affiliations_target_idx
    ON private.organization_affiliations (target_organization_id, created_at DESC);

ALTER TABLE private.organization_affiliation_applications ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.organization_affiliation_applications FORCE ROW LEVEL SECURITY;
ALTER TABLE private.organization_affiliations ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.organization_affiliations FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE private.organization_affiliation_applications
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON TABLE private.organization_affiliations
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.m2_is_eligible_organization_owner(
    p_organization_id uuid,
    p_user_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT EXISTS (
        SELECT 1
          FROM public.profiles AS profile
          JOIN public.organization_memberships AS membership
            ON membership.organization_id = p_organization_id
           AND membership.user_id = profile.id
          JOIN public.organization_role_assignments AS assignment
            ON assignment.organization_id = membership.organization_id
           AND assignment.user_id = membership.user_id
         WHERE profile.id = p_user_id
           AND profile.status = 'active'
           AND COALESCE(profile.is_blocked, false) IS FALSE
           AND membership.membership_status = 'active'
           AND membership.profile_status_snapshot = 'active'
           AND membership.profile_is_blocked_snapshot IS FALSE
           AND assignment.role_code = 'owner'
           AND assignment.assignment_status = 'active'
           AND assignment.revoked_at IS NULL
    );
$function$;

ALTER FUNCTION private.m2_is_eligible_organization_owner(uuid, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.m2_is_eligible_organization_owner(uuid, uuid)
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.list_my_organization_affiliation_options()
RETURNS TABLE (
    organization_id uuid,
    organization_name text,
    primary_church_id uuid,
    primary_church_name text,
    organization_status text
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT organization.id,
           organization.name,
           organization.primary_church_id,
           church.name,
           organization.status
      FROM public.church_organizations AS organization
      JOIN public.organization_memberships AS membership
        ON membership.organization_id = organization.id
       AND membership.user_id = auth.uid()
      JOIN public.organization_role_assignments AS assignment
        ON assignment.organization_id = membership.organization_id
       AND assignment.user_id = membership.user_id
      JOIN public.profiles AS actor
        ON actor.id = membership.user_id
      JOIN public.churches AS church
        ON church.id = organization.primary_church_id
     WHERE actor.status = 'active'
       AND COALESCE(actor.is_blocked, false) IS FALSE
       AND membership.membership_status = 'active'
       AND membership.profile_status_snapshot = 'active'
       AND membership.profile_is_blocked_snapshot IS FALSE
       AND assignment.role_code = 'owner'
       AND assignment.assignment_status = 'active'
       AND assignment.revoked_at IS NULL
     ORDER BY organization.name, organization.id;
$function$;

CREATE OR REPLACE FUNCTION public.search_my_organization_affiliation_targets(
    p_source_organization_id uuid,
    p_search text
)
RETURNS TABLE (
    target_organization_id uuid,
    target_organization_name text,
    primary_church_name text,
    country_code text,
    approved_branch_count integer
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_search text := NULLIF(pg_catalog.btrim(COALESCE(p_search, '')), '');
BEGIN
    IF auth.uid() IS NULL OR p_source_organization_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose your organisation to search for a network.'
            USING ERRCODE = '42501';
    END IF;
    IF v_search IS NULL OR pg_catalog.char_length(v_search) < 2 OR pg_catalog.char_length(v_search) > 120 THEN
        RAISE EXCEPTION 'Enter at least two characters to search active organisation names.'
            USING ERRCODE = '22023';
    END IF;
    IF NOT private.m2_is_eligible_organization_owner(p_source_organization_id, auth.uid()) THEN
        RAISE EXCEPTION 'Only an active Organisation Owner may search for affiliation partners.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.church_organizations AS source
         WHERE source.id = p_source_organization_id
           AND source.status = 'active'
    ) THEN
        RAISE EXCEPTION 'Your organisation must be active before requesting an affiliation.'
            USING ERRCODE = '55000';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM private.organization_affiliations AS affiliation
         WHERE affiliation.affiliation_status = 'active'
           AND (affiliation.source_organization_id = p_source_organization_id
                OR affiliation.target_organization_id = p_source_organization_id)
    ) THEN
        RAISE EXCEPTION 'Your organisation already participates in an active affiliation. End it before requesting another.'
            USING ERRCODE = '23505';
    END IF;

    RETURN QUERY
    SELECT target.id,
           target.name,
           primary_church.name,
           target.country_code,
           (
               SELECT pg_catalog.count(*)::integer
                 FROM public.church_organization_branches AS branch_count
                WHERE branch_count.organization_id = target.id
                  AND branch_count.branch_status = 'approved'
           )
      FROM public.church_organizations AS target
      JOIN public.churches AS primary_church
        ON primary_church.id = target.primary_church_id
     WHERE target.id <> p_source_organization_id
       AND target.status = 'active'
       AND primary_church.status = 'approved'
       AND target.name ILIKE '%' || v_search || '%'
       -- Affiliation is deliberately one level: a host must not itself be
       -- affiliated under another host. A source organisation cannot already
       -- be in an active affiliation in either direction.
       AND NOT EXISTS (
           SELECT 1
             FROM private.organization_affiliations AS host_affiliation
            WHERE host_affiliation.affiliation_status = 'active'
              AND host_affiliation.source_organization_id = target.id
       )
       AND NOT EXISTS (
           SELECT 1
             FROM private.organization_affiliation_applications AS existing
            WHERE existing.source_organization_id = p_source_organization_id
              AND existing.application_status IN ('pending_target_consent', 'pending_platform_review', 'changes_requested')
       )
       AND EXISTS (
           SELECT 1
             FROM public.organization_memberships AS owner_membership
             JOIN public.organization_role_assignments AS owner_assignment
               ON owner_assignment.organization_id = owner_membership.organization_id
              AND owner_assignment.user_id = owner_membership.user_id
             JOIN public.profiles AS owner_profile
               ON owner_profile.id = owner_membership.user_id
            WHERE owner_membership.organization_id = target.id
              AND owner_membership.membership_status = 'active'
              AND owner_membership.profile_status_snapshot = 'active'
              AND owner_membership.profile_is_blocked_snapshot IS FALSE
              AND owner_assignment.role_code = 'owner'
              AND owner_assignment.assignment_status = 'active'
              AND owner_assignment.revoked_at IS NULL
              AND owner_profile.status = 'active'
              AND COALESCE(owner_profile.is_blocked, false) IS FALSE
       )
     ORDER BY target.name, target.id
     LIMIT 20;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_my_organization_affiliation_application(
    p_source_organization_id uuid,
    p_target_organization_id uuid,
    p_affiliation_type text,
    p_reason text,
    p_directory_sharing_consent boolean
)
RETURNS TABLE (application_id uuid, application_status text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_source_status text;
    v_target_status text;
    v_source_primary_church_id uuid;
    v_application_id uuid;
    v_reason text := NULLIF(pg_catalog.btrim(COALESCE(p_reason, '')), '');
BEGIN
    IF v_actor_id IS NULL OR p_source_organization_id IS NULL OR p_target_organization_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select both organisations before requesting affiliation.'
            USING ERRCODE = '42501';
    END IF;
    IF p_source_organization_id = p_target_organization_id THEN
        RAISE EXCEPTION 'An organisation cannot affiliate with itself.'
            USING ERRCODE = '22023';
    END IF;
    IF p_affiliation_type IS NULL OR p_affiliation_type NOT IN ('denominational_member', 'church_network_member', 'ministry_partner') THEN
        RAISE EXCEPTION 'Choose a valid affiliation relationship type.'
            USING ERRCODE = '22023';
    END IF;
    IF v_reason IS NULL OR pg_catalog.char_length(v_reason) NOT BETWEEN 10 AND 1500 THEN
        RAISE EXCEPTION 'Enter a reason between 10 and 1500 characters.'
            USING ERRCODE = '22023';
    END IF;
    IF p_directory_sharing_consent IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Confirm directory-only affiliation and acknowledge that no church, member or financial records will be transferred.'
            USING ERRCODE = '22023';
    END IF;

    -- Lock both organisation rows in deterministic order before reading role
    -- or relationship state. This serialises concurrent affiliation requests.
    PERFORM organization.id
      FROM public.church_organizations AS organization
     WHERE organization.id IN (p_source_organization_id, p_target_organization_id)
     ORDER BY organization.id
     FOR UPDATE;

    SELECT source.status, source.primary_church_id
      INTO v_source_status, v_source_primary_church_id
      FROM public.church_organizations AS source
     WHERE source.id = p_source_organization_id;
    IF NOT FOUND OR v_source_status IS DISTINCT FROM 'active' THEN
        RAISE EXCEPTION 'The requesting organisation is not active.'
            USING ERRCODE = '55000';
    END IF;

    SELECT target.status
      INTO v_target_status
      FROM public.church_organizations AS target
     WHERE target.id = p_target_organization_id;
    IF NOT FOUND OR v_target_status IS DISTINCT FROM 'active' THEN
        RAISE EXCEPTION 'The proposed network organisation is not active.'
            USING ERRCODE = '55000';
    END IF;

    IF NOT private.m2_is_eligible_organization_owner(p_source_organization_id, v_actor_id) THEN
        RAISE EXCEPTION 'Only an active Owner of the requesting organisation may give source consent.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.churches AS primary_church
         WHERE primary_church.id = v_source_primary_church_id
           AND primary_church.status = 'approved'
    ) THEN
        RAISE EXCEPTION 'The requesting organisation must have an approved primary church.'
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
         WHERE membership.organization_id = p_target_organization_id
           AND membership.membership_status = 'active'
           AND membership.profile_status_snapshot = 'active'
           AND membership.profile_is_blocked_snapshot IS FALSE
           AND assignment.role_code = 'owner'
           AND assignment.assignment_status = 'active'
           AND assignment.revoked_at IS NULL
           AND profile.status = 'active'
           AND COALESCE(profile.is_blocked, false) IS FALSE
    ) THEN
        RAISE EXCEPTION 'The proposed network must have an active, eligible Organisation Owner.'
            USING ERRCODE = '55000';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM private.organization_affiliations AS affiliation
         WHERE affiliation.affiliation_status = 'active'
           AND (affiliation.source_organization_id IN (p_source_organization_id, p_target_organization_id)
                OR affiliation.target_organization_id = p_source_organization_id)
    ) THEN
        RAISE EXCEPTION 'One of these organisations already participates in an active affiliation. End the existing relationship before submitting another.'
            USING ERRCODE = '23505';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM private.organization_affiliation_applications AS existing
         WHERE existing.source_organization_id = p_source_organization_id
           AND existing.application_status IN ('pending_target_consent', 'pending_platform_review', 'changes_requested')
    ) THEN
        RAISE EXCEPTION 'Your organisation already has an affiliation application awaiting a decision.'
            USING ERRCODE = '23505';
    END IF;

    INSERT INTO private.organization_affiliation_applications (
        source_organization_id,
        target_organization_id,
        affiliation_type,
        application_status,
        reason,
        directory_sharing_consent,
        source_owner_consent_by,
        source_owner_consent_at
    )
    VALUES (
        p_source_organization_id,
        p_target_organization_id,
        p_affiliation_type,
        'pending_target_consent',
        v_reason,
        true,
        v_actor_id,
        pg_catalog.statement_timestamp()
    )
    RETURNING id INTO v_application_id;

    INSERT INTO private.organization_audit_log (
        organization_id, actor_user_id, action, details
    )
    VALUES
    (
        p_source_organization_id,
        v_actor_id,
        'organization_affiliation_requested',
        jsonb_build_object(
            'application_id', v_application_id,
            'target_organization_id', p_target_organization_id,
            'affiliation_type', p_affiliation_type,
            'visibility_scope', 'directory_only',
            'source_consent', true,
            'financial_or_member_transfer', false
        )
    ),
    (
        p_target_organization_id,
        v_actor_id,
        'organization_affiliation_consent_requested',
        jsonb_build_object(
            'application_id', v_application_id,
            'source_organization_id', p_source_organization_id,
            'affiliation_type', p_affiliation_type,
            'visibility_scope', 'directory_only',
            'financial_or_member_transfer', false
        )
    );

    RETURN QUERY SELECT v_application_id, 'pending_target_consent'::text;
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_organization_affiliation_applications(
    p_organization_id uuid
)
RETURNS TABLE (
    application_id uuid,
    affiliation_id uuid,
    viewer_side text,
    source_organization_id uuid,
    source_organization_name text,
    source_primary_church_name text,
    target_organization_id uuid,
    target_organization_name text,
    affiliation_type text,
    application_status text,
    visibility_scope text,
    reason text,
    source_owner_consent_at timestamptz,
    target_owner_consent_at timestamptz,
    target_response_note text,
    review_feedback text,
    affiliation_status text,
    submitted_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_organization_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose an organisation to view affiliation requests.'
            USING ERRCODE = '42501';
    END IF;
    IF NOT private.m2_is_eligible_organization_owner(p_organization_id, auth.uid()) THEN
        RAISE EXCEPTION 'Only an active Organisation Owner may view these affiliation requests.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT application.id,
           affiliation.id,
           CASE WHEN application.source_organization_id = p_organization_id THEN 'source' ELSE 'target' END,
           application.source_organization_id,
           source.name,
           source_church.name,
           application.target_organization_id,
           target.name,
           application.affiliation_type,
           application.application_status,
           COALESCE(affiliation.visibility_scope, 'directory_only'),
           application.reason,
           application.source_owner_consent_at,
           application.target_owner_consent_at,
           application.target_response_note,
           application.review_feedback,
           affiliation.affiliation_status,
           application.created_at
      FROM private.organization_affiliation_applications AS application
      JOIN public.church_organizations AS source
        ON source.id = application.source_organization_id
      JOIN public.churches AS source_church
        ON source_church.id = source.primary_church_id
      JOIN public.church_organizations AS target
        ON target.id = application.target_organization_id
      LEFT JOIN private.organization_affiliations AS affiliation
        ON affiliation.application_id = application.id
     WHERE application.source_organization_id = p_organization_id
        OR application.target_organization_id = p_organization_id
     ORDER BY application.created_at DESC, application.id DESC;
END;
$function$;

CREATE OR REPLACE FUNCTION public.respond_my_organization_affiliation_application(
    p_application_id uuid,
    p_decision text,
    p_response_note text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_source_organization_id uuid;
    v_target_organization_id uuid;
    v_status text;
    v_note text := NULLIF(pg_catalog.btrim(COALESCE(p_response_note, '')), '');
BEGIN
    IF v_actor_id IS NULL OR p_application_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose an affiliation request.'
            USING ERRCODE = '42501';
    END IF;
    IF p_decision IS NULL OR p_decision NOT IN ('approve', 'reject') THEN
        RAISE EXCEPTION 'Choose approve or reject.'
            USING ERRCODE = '22023';
    END IF;
    IF p_decision = 'reject' AND (v_note IS NULL OR pg_catalog.char_length(v_note) NOT BETWEEN 10 AND 1000) THEN
        RAISE EXCEPTION 'Enter a reason between 10 and 1000 characters when declining an affiliation.'
            USING ERRCODE = '22023';
    END IF;

    SELECT application.source_organization_id,
           application.target_organization_id,
           application.application_status
      INTO v_source_organization_id,
           v_target_organization_id,
           v_status
      FROM private.organization_affiliation_applications AS application
     WHERE application.id = p_application_id
     FOR UPDATE;

    IF NOT FOUND OR v_status IS DISTINCT FROM 'pending_target_consent' THEN
        RAISE EXCEPTION 'This affiliation request is no longer awaiting network consent.'
            USING ERRCODE = '55000';
    END IF;
    IF NOT private.m2_is_eligible_organization_owner(v_target_organization_id, v_actor_id) THEN
        RAISE EXCEPTION 'Only an active Owner of the proposed network may record its consent.'
            USING ERRCODE = '42501';
    END IF;

    IF p_decision = 'approve' THEN
        UPDATE private.organization_affiliation_applications
           SET application_status = 'pending_platform_review',
               target_owner_consent_by = v_actor_id,
               target_owner_consent_at = pg_catalog.statement_timestamp(),
               target_response_note = v_note,
               review_feedback = NULL,
               updated_at = pg_catalog.statement_timestamp()
         WHERE id = p_application_id;

        INSERT INTO private.organization_audit_log (
            organization_id, actor_user_id, action, details
        )
        VALUES (
            v_target_organization_id,
            v_actor_id,
            'organization_affiliation_target_consent_granted',
            jsonb_build_object('application_id', p_application_id, 'source_organization_id', v_source_organization_id)
        );

        RETURN jsonb_build_object('status', 'pending_platform_review', 'application_id', p_application_id);
    END IF;

    UPDATE private.organization_affiliation_applications
       SET application_status = 'rejected',
           target_owner_consent_by = v_actor_id,
           target_owner_consent_at = pg_catalog.statement_timestamp(),
           target_response_note = v_note,
           reviewed_at = pg_catalog.statement_timestamp(),
           reviewed_by = v_actor_id,
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_application_id;

    INSERT INTO private.organization_audit_log (
        organization_id, actor_user_id, action, details
    )
    VALUES
    (
        v_target_organization_id,
        v_actor_id,
        'organization_affiliation_target_consent_declined',
        jsonb_build_object('application_id', p_application_id, 'source_organization_id', v_source_organization_id, 'reason', v_note)
    ),
    (
        v_source_organization_id,
        v_actor_id,
        'organization_affiliation_declined_by_target',
        jsonb_build_object('application_id', p_application_id, 'target_organization_id', v_target_organization_id, 'reason', v_note)
    );

    RETURN jsonb_build_object('status', 'rejected', 'application_id', p_application_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.resubmit_my_organization_affiliation_application(
    p_application_id uuid,
    p_affiliation_type text,
    p_reason text,
    p_directory_sharing_consent boolean
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_source_organization_id uuid;
    v_target_organization_id uuid;
    v_status text;
    v_reason text := NULLIF(pg_catalog.btrim(COALESCE(p_reason, '')), '');
BEGIN
    IF v_actor_id IS NULL OR p_application_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select the affiliation request to resubmit.'
            USING ERRCODE = '42501';
    END IF;
    IF p_affiliation_type IS NULL OR p_affiliation_type NOT IN ('denominational_member', 'church_network_member', 'ministry_partner')
       OR v_reason IS NULL OR pg_catalog.char_length(v_reason) NOT BETWEEN 10 AND 1500
       OR p_directory_sharing_consent IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'Confirm directory-only sharing, select a relationship type and enter a reason between 10 and 1500 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT application.source_organization_id,
           application.target_organization_id,
           application.application_status
      INTO v_source_organization_id,
           v_target_organization_id,
           v_status
      FROM private.organization_affiliation_applications AS application
     WHERE application.id = p_application_id
     FOR UPDATE;

    IF NOT FOUND OR v_status IS DISTINCT FROM 'changes_requested' THEN
        RAISE EXCEPTION 'Only an affiliation request with changes requested can be resubmitted.'
            USING ERRCODE = '55000';
    END IF;
    IF NOT private.m2_is_eligible_organization_owner(v_source_organization_id, v_actor_id) THEN
        RAISE EXCEPTION 'Only an active Owner of the requesting organisation may resubmit this request.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE private.organization_affiliation_applications
       SET affiliation_type = p_affiliation_type,
           reason = v_reason,
           directory_sharing_consent = true,
           application_status = 'pending_target_consent',
           source_owner_consent_by = v_actor_id,
           source_owner_consent_at = pg_catalog.statement_timestamp(),
           target_owner_consent_by = NULL,
           target_owner_consent_at = NULL,
           target_response_note = NULL,
           review_feedback = NULL,
           reviewed_by = NULL,
           reviewed_at = NULL,
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_application_id;

    INSERT INTO private.organization_audit_log (
        organization_id, actor_user_id, action, details
    )
    VALUES (
        v_source_organization_id,
        v_actor_id,
        'organization_affiliation_resubmitted',
        jsonb_build_object('application_id', p_application_id, 'target_organization_id', v_target_organization_id)
    );

    RETURN jsonb_build_object('status', 'pending_target_consent', 'application_id', p_application_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.withdraw_my_organization_affiliation_application(
    p_application_id uuid,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_source_organization_id uuid;
    v_target_organization_id uuid;
    v_status text;
    v_reason text := NULLIF(pg_catalog.btrim(COALESCE(p_reason, '')), '');
BEGIN
    IF v_actor_id IS NULL OR p_application_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose an affiliation request.'
            USING ERRCODE = '42501';
    END IF;
    IF v_reason IS NULL OR pg_catalog.char_length(v_reason) NOT BETWEEN 10 AND 1000 THEN
        RAISE EXCEPTION 'Enter a withdrawal reason between 10 and 1000 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT application.source_organization_id,
           application.target_organization_id,
           application.application_status
      INTO v_source_organization_id,
           v_target_organization_id,
           v_status
      FROM private.organization_affiliation_applications AS application
     WHERE application.id = p_application_id
     FOR UPDATE;

    IF NOT FOUND OR v_status NOT IN ('pending_target_consent', 'pending_platform_review', 'changes_requested') THEN
        RAISE EXCEPTION 'This affiliation application cannot be withdrawn in its current state.'
            USING ERRCODE = '55000';
    END IF;
    IF NOT private.m2_is_eligible_organization_owner(v_source_organization_id, v_actor_id) THEN
        RAISE EXCEPTION 'Only an active Owner of the requesting organisation may withdraw this application.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE private.organization_affiliation_applications
       SET application_status = 'withdrawn',
           review_feedback = NULL,
           reviewed_at = pg_catalog.statement_timestamp(),
           reviewed_by = v_actor_id,
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_application_id;

    INSERT INTO private.organization_audit_log (
        organization_id, actor_user_id, action, details
    )
    VALUES
    (
        v_source_organization_id,
        v_actor_id,
        'organization_affiliation_withdrawn',
        jsonb_build_object('application_id', p_application_id, 'reason', v_reason)
    ),
    (
        v_target_organization_id,
        v_actor_id,
        'organization_affiliation_withdrawn_by_source',
        jsonb_build_object('application_id', p_application_id, 'reason', v_reason)
    );

    RETURN jsonb_build_object('status', 'withdrawn', 'application_id', p_application_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.end_my_organization_affiliation(
    p_affiliation_id uuid,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_source_organization_id uuid;
    v_target_organization_id uuid;
    v_status text;
    v_reason text := NULLIF(pg_catalog.btrim(COALESCE(p_reason, '')), '');
BEGIN
    IF v_actor_id IS NULL OR p_affiliation_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select the affiliation to end.'
            USING ERRCODE = '42501';
    END IF;
    IF v_reason IS NULL OR pg_catalog.char_length(v_reason) NOT BETWEEN 10 AND 1000 THEN
        RAISE EXCEPTION 'Enter an end-of-affiliation reason between 10 and 1000 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT affiliation.source_organization_id,
           affiliation.target_organization_id,
           affiliation.affiliation_status
      INTO v_source_organization_id,
           v_target_organization_id,
           v_status
      FROM private.organization_affiliations AS affiliation
     WHERE affiliation.id = p_affiliation_id
     FOR UPDATE;

    IF NOT FOUND OR v_status IS DISTINCT FROM 'active' THEN
        RAISE EXCEPTION 'This affiliation is not active.'
            USING ERRCODE = '55000';
    END IF;
    IF NOT private.m2_is_eligible_organization_owner(v_source_organization_id, v_actor_id)
       AND NOT private.m2_is_eligible_organization_owner(v_target_organization_id, v_actor_id) THEN
        RAISE EXCEPTION 'Only an active Owner of either organisation may end this affiliation.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE private.organization_affiliations
       SET affiliation_status = 'ended',
           ended_at = pg_catalog.statement_timestamp(),
           ended_by = v_actor_id,
           end_reason = v_reason
     WHERE id = p_affiliation_id;

    INSERT INTO private.organization_audit_log (
        organization_id, actor_user_id, action, details
    )
    VALUES
    (
        v_source_organization_id,
        v_actor_id,
        'organization_affiliation_ended',
        jsonb_build_object('affiliation_id', p_affiliation_id, 'target_organization_id', v_target_organization_id, 'reason', v_reason)
    ),
    (
        v_target_organization_id,
        v_actor_id,
        'organization_affiliation_ended',
        jsonb_build_object('affiliation_id', p_affiliation_id, 'source_organization_id', v_source_organization_id, 'reason', v_reason)
    );

    RETURN jsonb_build_object('status', 'ended', 'affiliation_id', p_affiliation_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.super_admin_list_organization_affiliation_applications()
RETURNS TABLE (
    application_id uuid,
    source_organization_id uuid,
    source_organization_name text,
    source_primary_church_name text,
    target_organization_id uuid,
    target_organization_name text,
    affiliation_type text,
    reason text,
    requested_by uuid,
    requested_by_name text,
    requested_by_email text,
    source_consent_at timestamptz,
    target_consent_by uuid,
    target_consent_name text,
    target_consent_at timestamptz,
    application_status text,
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
           application.source_organization_id,
           source.name,
           source_church.name,
           application.target_organization_id,
           target.name,
           application.affiliation_type,
           application.reason,
           application.source_owner_consent_by,
           source_owner.full_name,
           source_owner.email,
           application.source_owner_consent_at,
           application.target_owner_consent_by,
           target_owner.full_name,
           application.target_owner_consent_at,
           application.application_status,
           application.created_at
      FROM private.organization_affiliation_applications AS application
      JOIN public.church_organizations AS source
        ON source.id = application.source_organization_id
      JOIN public.churches AS source_church
        ON source_church.id = source.primary_church_id
      JOIN public.church_organizations AS target
        ON target.id = application.target_organization_id
      JOIN public.profiles AS source_owner
        ON source_owner.id = application.source_owner_consent_by
      LEFT JOIN public.profiles AS target_owner
        ON target_owner.id = application.target_owner_consent_by
     WHERE application.application_status = 'pending_platform_review'
     ORDER BY application.created_at ASC, application.id;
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
    v_source_organization_id uuid;
    v_target_organization_id uuid;
    v_source_status text;
    v_target_status text;
    v_source_primary_church_id uuid;
    v_affiliation_type text;
    v_application_status text;
    v_source_consent_by uuid;
    v_target_consent_by uuid;
    v_reason text;
    v_feedback text := NULLIF(pg_catalog.btrim(COALESCE(p_feedback, '')), '');
    v_affiliation_id uuid;
BEGIN
    IF v_actor_id IS NULL OR NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Unauthorized: Super Admin access is required to review organisation affiliations.'
            USING ERRCODE = '42501';
    END IF;
    IF p_application_id IS NULL OR p_decision IS NULL OR p_decision NOT IN ('approve', 'request_changes', 'reject') THEN
        RAISE EXCEPTION 'Choose a valid affiliation application and review decision.'
            USING ERRCODE = '22023';
    END IF;
    IF p_decision IN ('request_changes', 'reject')
       AND (v_feedback IS NULL OR pg_catalog.char_length(v_feedback) NOT BETWEEN 10 AND 1000) THEN
        RAISE EXCEPTION 'Enter review feedback between 10 and 1000 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT application.source_organization_id,
           application.target_organization_id
      INTO v_source_organization_id,
           v_target_organization_id
      FROM private.organization_affiliation_applications AS application
     WHERE application.id = p_application_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'The organisation affiliation application could not be found.'
            USING ERRCODE = 'P0002';
    END IF;

    PERFORM organization.id
      FROM public.church_organizations AS organization
     WHERE organization.id IN (v_source_organization_id, v_target_organization_id)
     ORDER BY organization.id
     FOR UPDATE;

    SELECT application.source_organization_id,
           application.target_organization_id,
           application.affiliation_type,
           application.application_status,
           application.source_owner_consent_by,
           application.target_owner_consent_by,
           application.reason
      INTO v_source_organization_id,
           v_target_organization_id,
           v_affiliation_type,
           v_application_status,
           v_source_consent_by,
           v_target_consent_by,
           v_reason
      FROM private.organization_affiliation_applications AS application
     WHERE application.id = p_application_id
     FOR UPDATE;

    IF v_application_status IS DISTINCT FROM 'pending_platform_review'
       OR v_source_consent_by IS NULL
       OR v_target_consent_by IS NULL THEN
        RAISE EXCEPTION 'Both organisation Owners must consent before the platform can complete this review.'
            USING ERRCODE = '55000';
    END IF;

    SELECT organization.status, organization.primary_church_id
      INTO v_source_status, v_source_primary_church_id
      FROM public.church_organizations AS organization
     WHERE organization.id = v_source_organization_id;
    IF NOT FOUND OR v_source_status IS DISTINCT FROM 'active' THEN
        RAISE EXCEPTION 'The requesting organisation is not active.'
            USING ERRCODE = '55000';
    END IF;

    SELECT organization.status
      INTO v_target_status
      FROM public.church_organizations AS organization
     WHERE organization.id = v_target_organization_id;
    IF NOT FOUND OR v_target_status IS DISTINCT FROM 'active' THEN
        RAISE EXCEPTION 'The proposed network organisation is not active.'
            USING ERRCODE = '55000';
    END IF;

    IF NOT private.m2_is_eligible_organization_owner(v_source_organization_id, v_source_consent_by)
       OR NOT private.m2_is_eligible_organization_owner(v_target_organization_id, v_target_consent_by) THEN
        RAISE EXCEPTION 'Source or target Owner consent is no longer valid. An active Owner from each organisation must reconfirm.'
            USING ERRCODE = '42501';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM private.organization_affiliations AS affiliation
         WHERE affiliation.affiliation_status = 'active'
           AND (affiliation.source_organization_id IN (v_source_organization_id, v_target_organization_id)
                OR affiliation.target_organization_id = v_source_organization_id)
    ) THEN
        RAISE EXCEPTION 'An organisation already participates in another active affiliation. Review the existing relationship first.'
            USING ERRCODE = '23505';
    END IF;

    IF p_decision = 'request_changes' THEN
        UPDATE private.organization_affiliation_applications
           SET application_status = 'changes_requested',
               review_feedback = v_feedback,
               reviewed_by = v_actor_id,
               reviewed_at = pg_catalog.statement_timestamp(),
               updated_at = pg_catalog.statement_timestamp()
         WHERE id = p_application_id;

        INSERT INTO private.organization_audit_log (
            organization_id, actor_user_id, action, details
        )
        VALUES (
            v_source_organization_id,
            v_actor_id,
            'organization_affiliation_changes_requested',
            jsonb_build_object('application_id', p_application_id, 'feedback', v_feedback)
        );

        RETURN jsonb_build_object('status', 'changes_requested', 'application_id', p_application_id);
    END IF;

    IF p_decision = 'reject' THEN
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
        VALUES
        (
            v_source_organization_id,
            v_actor_id,
            'organization_affiliation_rejected',
            jsonb_build_object('application_id', p_application_id, 'target_organization_id', v_target_organization_id, 'feedback', v_feedback)
        ),
        (
            v_target_organization_id,
            v_actor_id,
            'organization_affiliation_rejected',
            jsonb_build_object('application_id', p_application_id, 'source_organization_id', v_source_organization_id, 'feedback', v_feedback)
        );

        RETURN jsonb_build_object('status', 'rejected', 'application_id', p_application_id);
    END IF;

    -- Do not repoint church_organization_branches or profile memberships.
    -- The source primary church remains under its original organisation, and
    -- its billing account, subscription and historical records stay there.
    INSERT INTO private.organization_affiliations (
        application_id,
        source_organization_id,
        target_organization_id,
        source_primary_church_id,
        affiliation_type,
        visibility_scope,
        affiliation_status,
        approved_by
    )
    VALUES (
        p_application_id,
        v_source_organization_id,
        v_target_organization_id,
        v_source_primary_church_id,
        v_affiliation_type,
        'directory_only',
        'active',
        v_actor_id
    )
    RETURNING id INTO v_affiliation_id;

    UPDATE private.organization_affiliation_applications
       SET application_status = 'approved',
           review_feedback = NULL,
           reviewed_by = v_actor_id,
           reviewed_at = pg_catalog.statement_timestamp(),
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_application_id;

    INSERT INTO private.organization_audit_log (
        organization_id,
        actor_user_id,
        action,
        details
    )
    VALUES
    (
        v_source_organization_id,
        v_actor_id,
        'organization_affiliation_approved',
        jsonb_build_object(
            'affiliation_id', v_affiliation_id,
            'application_id', p_application_id,
            'target_organization_id', v_target_organization_id,
            'visibility_scope', 'directory_only',
            'member_or_financial_records_transferred', false
        )
    ),
    (
        v_target_organization_id,
        v_actor_id,
        'organization_affiliate_added',
        jsonb_build_object(
            'affiliation_id', v_affiliation_id,
            'application_id', p_application_id,
            'source_organization_id', v_source_organization_id,
            'source_primary_church_id', v_source_primary_church_id,
            'visibility_scope', 'directory_only',
            'member_or_financial_records_transferred', false
        )
    );

    RETURN jsonb_build_object(
        'status', 'approved',
        'application_id', p_application_id,
        'affiliation_id', v_affiliation_id,
        'source_organization_id', v_source_organization_id,
        'target_organization_id', v_target_organization_id,
        'visibility_scope', 'directory_only',
        'message', 'The directory-only affiliation is active. The church remains in its original organisation; no members, roles, subscriptions or financial history were transferred.'
    );
END;
$function$;

ALTER FUNCTION public.list_my_organization_affiliation_options() OWNER TO postgres;
ALTER FUNCTION public.search_my_organization_affiliation_targets(uuid, text) OWNER TO postgres;
ALTER FUNCTION public.create_my_organization_affiliation_application(uuid, uuid, text, text, boolean) OWNER TO postgres;
ALTER FUNCTION public.list_my_organization_affiliation_applications(uuid) OWNER TO postgres;
ALTER FUNCTION public.respond_my_organization_affiliation_application(uuid, text, text) OWNER TO postgres;
ALTER FUNCTION public.resubmit_my_organization_affiliation_application(uuid, text, text, boolean) OWNER TO postgres;
ALTER FUNCTION public.withdraw_my_organization_affiliation_application(uuid, text) OWNER TO postgres;
ALTER FUNCTION public.end_my_organization_affiliation(uuid, text) OWNER TO postgres;
ALTER FUNCTION public.super_admin_list_organization_affiliation_applications() OWNER TO postgres;
ALTER FUNCTION public.super_admin_review_organization_affiliation_application(uuid, text, text) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.list_my_organization_affiliation_options()
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.search_my_organization_affiliation_targets(uuid, text)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.create_my_organization_affiliation_application(uuid, uuid, text, text, boolean)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.list_my_organization_affiliation_applications(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.respond_my_organization_affiliation_application(uuid, text, text)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.resubmit_my_organization_affiliation_application(uuid, text, text, boolean)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.withdraw_my_organization_affiliation_application(uuid, text)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.end_my_organization_affiliation(uuid, text)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.super_admin_list_organization_affiliation_applications()
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.super_admin_review_organization_affiliation_application(uuid, text, text)
    FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.list_my_organization_affiliation_options()
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.search_my_organization_affiliation_targets(uuid, text)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_my_organization_affiliation_application(uuid, uuid, text, text, boolean)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_organization_affiliation_applications(uuid)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.respond_my_organization_affiliation_application(uuid, text, text)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.resubmit_my_organization_affiliation_application(uuid, text, text, boolean)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.withdraw_my_organization_affiliation_application(uuid, text)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.end_my_organization_affiliation(uuid, text)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.super_admin_list_organization_affiliation_applications()
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.super_admin_review_organization_affiliation_application(uuid, text, text)
    TO authenticated;

COMMENT ON TABLE private.organization_affiliation_applications IS
    'Private, consent-based requests for an organisation to join an existing church network as a directory-only affiliate. Source Owner, target Owner and Super Admin review are separate steps.';
COMMENT ON TABLE private.organization_affiliations IS
    'Approved directory-only links between organisations. Does not create a branch mapping or change church, member, role, subscription, billing, invoice, payment or accounting ownership.';
COMMENT ON FUNCTION public.create_my_organization_affiliation_application(uuid, uuid, text, text, boolean) IS
    'An active source Organisation Owner requests a directory-only affiliation and gives explicit source consent. An active target Owner must separately accept before Super Admin review.';
COMMENT ON FUNCTION public.super_admin_review_organization_affiliation_application(uuid, text, text) IS
    'Super Admin final review of an affiliation after both organisations have consented. Approval creates a directory-only relationship and does not transfer church or financial records.';

COMMIT;
