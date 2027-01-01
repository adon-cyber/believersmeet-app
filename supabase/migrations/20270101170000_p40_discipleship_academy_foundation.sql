-- P4.0-A: secure Discipleship Academy schema foundation.
-- Depends on the M2.3/M2.4 explicit organization and branch membership model,
-- plus P3.1 branch-role lifecycle. Candidate only; do not apply to Staging or
-- Production until the canonical migration manifest and release replay pass.
--
-- This tranche creates protected structures and authorization helpers only.
-- Member-facing catalogue, enrolment and progress RPCs are delivered in P4.1.
-- Curriculum administration UI/RPCs and cohorts are delivered in P4.2.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $p4_preflight$
BEGIN
    IF to_regclass('public.profiles') IS NULL
       OR to_regclass('public.church_organizations') IS NULL
       OR to_regclass('public.church_organization_branches') IS NULL
       OR to_regclass('public.organization_memberships') IS NULL
       OR to_regclass('public.branch_memberships') IS NULL
       OR to_regclass('public.organization_role_assignments') IS NULL
       OR to_regclass('public.branch_role_assignments') IS NULL
       OR to_regclass('private.organization_audit_log') IS NULL THEN
        RAISE EXCEPTION 'P4.0-A requires the M2 organization, membership and P3.1 audit/role foundations.';
    END IF;

    IF to_regprocedure('public.manage_my_branch_role_assignment(uuid,uuid,uuid,text,text,text)') IS NULL THEN
        RAISE EXCEPTION 'P4.0-A requires the P3.1 branch-role lifecycle RPC.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='organization_memberships'
          AND column_name='profile_status_snapshot'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema='public' AND table_name='branch_memberships'
          AND column_name='profile_status_snapshot'
    ) THEN
        RAISE EXCEPTION 'P4.0-A requires M2.4 account-eligibility membership snapshots.';
    END IF;
END;
$p4_preflight$;

-- Introduce one narrowly scoped branch responsibility. The existing P3.1
-- lifecycle RPC below remains the only grant/suspend/reactivate/revoke path.
ALTER TABLE public.branch_role_assignments
    DROP CONSTRAINT IF EXISTS branch_role_assignments_role_code_check;

ALTER TABLE public.branch_role_assignments
    ADD CONSTRAINT branch_role_assignments_role_code_check
    CHECK (role_code IN (
        'branch_admin',
        'pastor',
        'deacon',
        'group_leader',
        'event_manager',
        'discipleship_coordinator'
    ));

CREATE TABLE private.discipleship_curricula (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL
        REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    title text NOT NULL
        CHECK (pg_catalog.char_length(pg_catalog.btrim(title)) BETWEEN 2 AND 160),
    summary text
        CHECK (summary IS NULL OR pg_catalog.char_length(summary) <= 2000),
    curriculum_status text NOT NULL DEFAULT 'draft'
        CHECK (curriculum_status IN ('draft', 'active', 'archived')),
    created_by uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_curricula_org_id_id_key UNIQUE (organization_id, id)
);

CREATE TABLE private.discipleship_course_versions (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    curriculum_id uuid NOT NULL,
    version_number integer NOT NULL CHECK (version_number BETWEEN 1 AND 10000),
    course_title text NOT NULL
        CHECK (pg_catalog.char_length(pg_catalog.btrim(course_title)) BETWEEN 2 AND 160),
    course_summary text
        CHECK (course_summary IS NULL OR pg_catalog.char_length(course_summary) <= 4000),
    content jsonb NOT NULL,
    created_by uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_course_versions_content_object_chk
        CHECK (
            pg_catalog.jsonb_typeof(content) = 'object'
            AND pg_catalog.jsonb_typeof(content->'modules') = 'array'
            AND pg_catalog.jsonb_array_length(content->'modules') BETWEEN 1 AND 100
            AND pg_catalog.octet_length(content::text) <= 524288
        ),
    CONSTRAINT discipleship_course_versions_curriculum_fkey
        FOREIGN KEY (organization_id, curriculum_id)
        REFERENCES private.discipleship_curricula (organization_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_course_versions_org_curriculum_id_key
        UNIQUE (organization_id, curriculum_id, id),
    CONSTRAINT discipleship_course_versions_curriculum_version_key
        UNIQUE (organization_id, curriculum_id, version_number)
);

CREATE TABLE private.discipleship_branch_publications (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    curriculum_id uuid NOT NULL,
    course_version_id uuid NOT NULL,
    publication_status text NOT NULL DEFAULT 'draft'
        CHECK (publication_status IN ('draft', 'published', 'archived')),
    created_by uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE RESTRICT,
    published_by uuid
        REFERENCES public.profiles(id) ON DELETE RESTRICT,
    published_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_branch_publications_branch_fkey
        FOREIGN KEY (organization_id, church_id)
        REFERENCES public.church_organization_branches (organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_branch_publications_course_fkey
        FOREIGN KEY (organization_id, curriculum_id, course_version_id)
        REFERENCES private.discipleship_course_versions
            (organization_id, curriculum_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_branch_publications_org_branch_id_key
        UNIQUE (organization_id, church_id, id),
    CONSTRAINT discipleship_branch_publications_publish_state_chk
        CHECK (
            (publication_status = 'published' AND published_at IS NOT NULL AND published_by IS NOT NULL)
            OR publication_status IN ('draft', 'archived')
        )
);

-- A branch may publish only one version of a given curriculum at a time.
-- Historical archived publications remain available for existing enrolments.
CREATE UNIQUE INDEX discipleship_branch_publications_one_published_version_idx
    ON private.discipleship_branch_publications
       (organization_id, church_id, curriculum_id)
    WHERE publication_status = 'published';

CREATE TABLE private.discipleship_enrolments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    publication_id uuid NOT NULL,
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    learner_user_id uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE RESTRICT,
    enrolment_status text NOT NULL DEFAULT 'active'
        CHECK (enrolment_status IN ('active', 'completed', 'withdrawn')),
    enrolled_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    completed_at timestamptz,
    withdrawn_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_enrolments_publication_fkey
        FOREIGN KEY (organization_id, church_id, publication_id)
        REFERENCES private.discipleship_branch_publications
            (organization_id, church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_enrolments_publication_learner_key
        UNIQUE (publication_id, learner_user_id),
    CONSTRAINT discipleship_enrolments_id_org_branch_key
        UNIQUE (id, organization_id, church_id),
    CONSTRAINT discipleship_enrolments_lifecycle_chk
        CHECK (
            (enrolment_status = 'completed' AND completed_at IS NOT NULL AND withdrawn_at IS NULL)
            OR (enrolment_status = 'withdrawn' AND withdrawn_at IS NOT NULL AND completed_at IS NULL)
            OR (enrolment_status = 'active' AND completed_at IS NULL AND withdrawn_at IS NULL)
        )
);

CREATE TABLE private.discipleship_lesson_progress (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    enrolment_id uuid NOT NULL
        REFERENCES private.discipleship_enrolments(id) ON DELETE RESTRICT,
    lesson_key text NOT NULL
        CHECK (lesson_key ~ '^[a-zA-Z0-9][a-zA-Z0-9._:-]{0,127}$'),
    progress_status text NOT NULL DEFAULT 'in_progress'
        CHECK (progress_status IN ('in_progress', 'completed')),
    started_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    completed_at timestamptz,
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_lesson_progress_enrolment_lesson_key
        UNIQUE (enrolment_id, lesson_key),
    CONSTRAINT discipleship_lesson_progress_completed_at_chk
        CHECK (
            (progress_status = 'completed' AND completed_at IS NOT NULL)
            OR (progress_status = 'in_progress' AND completed_at IS NULL)
        )
);

CREATE TABLE private.discipleship_audit_events (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    organization_id uuid NOT NULL
        REFERENCES public.church_organizations(id) ON DELETE RESTRICT,
    church_id uuid,
    actor_user_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    target_user_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    curriculum_id uuid,
    publication_id uuid,
    enrolment_id uuid,
    action text NOT NULL CHECK (action IN (
        'coordinator_granted',
        'coordinator_suspended',
        'coordinator_reactivated',
        'coordinator_revoked',
        'curriculum_created',
        'course_version_created',
        'branch_publication_created',
        'branch_course_published',
        'branch_course_archived',
        'learner_enrolled',
        'lesson_completed',
        'enrolment_withdrawn',
        'mentor_assigned',
        'mentor_consent_granted',
        'mentor_consent_revoked',
        'certificate_issued',
        'certificate_revoked'
    )),
    details jsonb NOT NULL DEFAULT '{}'::jsonb
        CHECK (
            pg_catalog.jsonb_typeof(details) = 'object'
            AND pg_catalog.octet_length(details::text) <= 2048
        ),
    occurred_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_audit_events_branch_fkey
        FOREIGN KEY (organization_id, church_id)
        REFERENCES public.church_organization_branches (organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_audit_events_curriculum_fkey
        FOREIGN KEY (organization_id, curriculum_id)
        REFERENCES private.discipleship_curricula (organization_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_audit_events_publication_fkey
        FOREIGN KEY (organization_id, church_id, publication_id)
        REFERENCES private.discipleship_branch_publications
            (organization_id, church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_audit_events_enrolment_fkey
        FOREIGN KEY (enrolment_id, organization_id, church_id)
        REFERENCES private.discipleship_enrolments
            (id, organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_audit_events_publication_requires_branch_chk
        CHECK (publication_id IS NULL OR church_id IS NOT NULL),
    CONSTRAINT discipleship_audit_events_enrolment_requires_branch_chk
        CHECK (enrolment_id IS NULL OR church_id IS NOT NULL)
);

CREATE INDEX discipleship_curricula_org_status_idx
    ON private.discipleship_curricula (organization_id, curriculum_status, updated_at DESC);
CREATE INDEX discipleship_course_versions_curriculum_idx
    ON private.discipleship_course_versions (organization_id, curriculum_id, version_number DESC);
CREATE INDEX discipleship_branch_publications_branch_status_idx
    ON private.discipleship_branch_publications (organization_id, church_id, publication_status, published_at DESC);
CREATE INDEX discipleship_enrolments_learner_branch_idx
    ON private.discipleship_enrolments (learner_user_id, organization_id, church_id, enrolled_at DESC);
CREATE INDEX discipleship_enrolments_branch_status_idx
    ON private.discipleship_enrolments (organization_id, church_id, enrolment_status, enrolled_at DESC);
CREATE INDEX discipleship_lesson_progress_enrolment_idx
    ON private.discipleship_lesson_progress (enrolment_id, progress_status);
CREATE INDEX discipleship_audit_events_org_branch_time_idx
    ON private.discipleship_audit_events (organization_id, church_id, occurred_at DESC);

ALTER TABLE private.discipleship_curricula ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_course_versions ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_branch_publications ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_enrolments ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_lesson_progress ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_audit_events ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
    private.discipleship_curricula,
    private.discipleship_course_versions,
    private.discipleship_branch_publications,
    private.discipleship_enrolments,
    private.discipleship_lesson_progress,
    private.discipleship_audit_events
FROM PUBLIC, anon, authenticated, service_role;

-- Course versions are append-only. Editing published or draft version content
-- in place would change what an existing learner thinks they enrolled in.
CREATE OR REPLACE FUNCTION private.reject_discipleship_course_version_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Discipleship course versions are immutable; create a new version.'
        USING ERRCODE = '55000';
END;
$function$;

REVOKE ALL ON FUNCTION private.reject_discipleship_course_version_mutation()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER discipleship_course_versions_immutable
BEFORE UPDATE OR DELETE ON private.discipleship_course_versions
FOR EACH ROW EXECUTE FUNCTION private.reject_discipleship_course_version_mutation();

-- Administrative and learner audit events are append-only. Future correction
-- workflows must add compensating events rather than edit historical evidence.
CREATE OR REPLACE FUNCTION private.reject_discipleship_audit_event_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Discipleship audit events are immutable; append a compensating event.'
        USING ERRCODE = '55000';
END;
$function$;

REVOKE ALL ON FUNCTION private.reject_discipleship_audit_event_mutation()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER discipleship_audit_events_immutable
BEFORE UPDATE OR DELETE ON private.discipleship_audit_events
FOR EACH ROW EXECUTE FUNCTION private.reject_discipleship_audit_event_mutation();

-- Shared authorization primitive: never use profiles.church_id as the
-- tenancy boundary. Both explicit organization and exact branch membership,
-- account snapshots and current profile state must be active.
CREATE OR REPLACE FUNCTION private.discipleship_user_is_eligible_branch_member(
    p_user_id uuid,
    p_organization_id uuid,
    p_church_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT p_user_id IS NOT NULL
       AND p_organization_id IS NOT NULL
       AND p_church_id IS NOT NULL
       AND EXISTS (
            SELECT 1
            FROM public.profiles AS profile
            JOIN public.organization_memberships AS organization_membership
              ON organization_membership.user_id = profile.id
             AND organization_membership.organization_id = p_organization_id
            JOIN public.branch_memberships AS branch_membership
              ON branch_membership.organization_id = p_organization_id
             AND branch_membership.church_id = p_church_id
             AND branch_membership.user_id = profile.id
            JOIN public.church_organization_branches AS organization_branch
              ON organization_branch.organization_id = p_organization_id
             AND organization_branch.church_id = p_church_id
            JOIN public.church_organizations AS organization
              ON organization.id = organization_branch.organization_id
            WHERE profile.id = p_user_id
              AND profile.status = 'active'
              AND COALESCE(profile.is_blocked, false) IS FALSE
              AND organization.status = 'active'
              AND organization_branch.branch_status = 'approved'
              AND organization_membership.membership_status = 'active'
              AND organization_membership.profile_status_snapshot = 'active'
              AND organization_membership.profile_is_blocked_snapshot IS FALSE
              AND branch_membership.membership_status = 'active'
              AND branch_membership.is_approved IS TRUE
              AND branch_membership.profile_status_snapshot = 'active'
              AND branch_membership.profile_is_blocked_snapshot IS FALSE
       );
$function$;

CREATE OR REPLACE FUNCTION private.discipleship_user_can_manage_branch(
    p_user_id uuid,
    p_organization_id uuid,
    p_church_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT private.discipleship_user_is_eligible_branch_member(
               p_user_id, p_organization_id, p_church_id
           )
       AND EXISTS (
            SELECT 1
            FROM public.branch_role_assignments AS branch_role
            WHERE branch_role.organization_id = p_organization_id
              AND branch_role.church_id = p_church_id
              AND branch_role.user_id = p_user_id
              AND branch_role.role_code IN ('branch_admin', 'discipleship_coordinator')
              AND branch_role.assignment_status = 'active'
              AND branch_role.revoked_at IS NULL
       );
$function$;

CREATE OR REPLACE FUNCTION private.discipleship_user_can_manage_curriculum(
    p_user_id uuid,
    p_organization_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT p_user_id IS NOT NULL
       AND p_organization_id IS NOT NULL
       AND EXISTS (
            SELECT 1
            FROM public.profiles AS profile
            JOIN public.organization_memberships AS membership
              ON membership.user_id = profile.id
             AND membership.organization_id = p_organization_id
            JOIN public.church_organizations AS organization
              ON organization.id = membership.organization_id
            JOIN public.organization_role_assignments AS organization_role
              ON organization_role.organization_id = membership.organization_id
             AND organization_role.user_id = profile.id
            WHERE profile.id = p_user_id
              AND profile.status = 'active'
              AND COALESCE(profile.is_blocked, false) IS FALSE
              AND organization.status = 'active'
              AND membership.membership_status = 'active'
              AND membership.profile_status_snapshot = 'active'
              AND membership.profile_is_blocked_snapshot IS FALSE
              AND organization_role.role_code IN ('owner', 'administrator')
              AND organization_role.assignment_status = 'active'
              AND organization_role.revoked_at IS NULL
       );
$function$;

REVOKE ALL ON FUNCTION private.discipleship_user_is_eligible_branch_member(uuid,uuid,uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.discipleship_user_can_manage_branch(uuid,uuid,uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.discipleship_user_can_manage_curriculum(uuid,uuid)
    FROM PUBLIC, anon, authenticated, service_role;

-- Extend the established P3.1 branch-role lifecycle by exactly one new role.
-- All existing safeguards remain: current owner/admin eligibility, exact
-- approved branch mapping, target explicit membership, reason capture, and
-- owner-only delegation of Branch Admin.
CREATE OR REPLACE FUNCTION public.manage_my_branch_role_assignment(
    p_organization_id uuid,
    p_church_id uuid,
    p_target_user_id uuid,
    p_role_code text,
    p_action text,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_actor_is_owner boolean := false;
    v_actor_is_admin boolean := false;
    v_actor_has_branch_delegation boolean := false;
    v_target_is_eligible boolean := false;
    v_branch_status text;
    v_assignment_id uuid;
    v_assignment_status text;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to manage branch responsibilities.'
            USING ERRCODE = '42501';
    END IF;

    IF p_organization_id IS NULL
       OR p_church_id IS NULL
       OR p_target_user_id IS NULL
       OR p_role_code IS NULL
       OR p_action IS NULL THEN
        RAISE EXCEPTION 'Choose an organization, branch, person, role and action.'
            USING ERRCODE = '22023';
    END IF;

    IF p_role_code NOT IN (
        'branch_admin', 'pastor', 'deacon', 'group_leader',
        'event_manager', 'discipleship_coordinator'
    ) THEN
        RAISE EXCEPTION 'Choose a supported branch responsibility.'
            USING ERRCODE = '22023';
    END IF;

    IF p_action NOT IN ('grant', 'suspend', 'reactivate', 'revoke') THEN
        RAISE EXCEPTION 'Choose a supported branch role action.'
            USING ERRCODE = '22023';
    END IF;

    IF p_reason IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_reason)) < 10
       OR pg_catalog.char_length(pg_catalog.btrim(p_reason)) > 500 THEN
        RAISE EXCEPTION 'Enter a reason between 10 and 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    IF p_target_user_id = v_actor_id THEN
        RAISE EXCEPTION 'You cannot change your own branch responsibility.'
            USING ERRCODE = '42501';
    END IF;

    PERFORM organization.id
      FROM public.church_organizations AS organization
     WHERE organization.id = p_organization_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The organization could not be found.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.branch_status
      INTO v_branch_status
      FROM public.church_organization_branches AS branch
     WHERE branch.organization_id = p_organization_id
       AND branch.church_id = p_church_id
     FOR UPDATE;

    IF NOT FOUND OR v_branch_status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'The selected branch is not an approved branch of this organization.'
            USING ERRCODE = '42501';
    END IF;

    PERFORM profile.id
      FROM public.profiles AS profile
     WHERE profile.id = v_actor_id
     FOR UPDATE;

    SELECT
        COALESCE(pg_catalog.bool_or(role_assignment.role_code = 'owner'), false),
        COALESCE(pg_catalog.bool_or(role_assignment.role_code = 'administrator'), false)
      INTO v_actor_is_owner, v_actor_is_admin
      FROM public.profiles AS actor
      JOIN public.organization_memberships AS membership
        ON membership.user_id = actor.id
       AND membership.organization_id = p_organization_id
      JOIN public.organization_role_assignments AS role_assignment
        ON role_assignment.user_id = actor.id
       AND role_assignment.organization_id = p_organization_id
     WHERE actor.id = v_actor_id
       AND actor.status = 'active'
       AND COALESCE(actor.is_blocked, false) IS FALSE
       AND membership.membership_status = 'active'
       AND membership.profile_status_snapshot = 'active'
       AND membership.profile_is_blocked_snapshot IS FALSE
       AND role_assignment.role_code IN ('owner', 'administrator')
       AND role_assignment.assignment_status = 'active'
       AND role_assignment.revoked_at IS NULL;

    IF NOT v_actor_is_owner AND NOT v_actor_is_admin THEN
        RAISE EXCEPTION 'You do not have permission to manage branch responsibilities in this organization.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT v_actor_is_owner THEN
        IF p_role_code = 'branch_admin' THEN
            RAISE EXCEPTION 'Only an Organization Owner can grant, suspend, reactivate or revoke a Branch Admin assignment.'
                USING ERRCODE = '42501';
        END IF;

        SELECT EXISTS (
            SELECT 1
            FROM public.profiles AS actor
            JOIN public.organization_memberships AS organization_membership
              ON organization_membership.user_id = actor.id
             AND organization_membership.organization_id = p_organization_id
            JOIN public.branch_memberships AS branch_membership
              ON branch_membership.organization_id = p_organization_id
             AND branch_membership.church_id = p_church_id
             AND branch_membership.user_id = actor.id
            JOIN public.branch_role_assignments AS branch_role
              ON branch_role.organization_id = p_organization_id
             AND branch_role.church_id = p_church_id
             AND branch_role.user_id = actor.id
             AND branch_role.role_code = 'branch_admin'
            WHERE actor.id = v_actor_id
              AND actor.status = 'active'
              AND COALESCE(actor.is_blocked, false) IS FALSE
              AND organization_membership.membership_status = 'active'
              AND organization_membership.profile_status_snapshot = 'active'
              AND organization_membership.profile_is_blocked_snapshot IS FALSE
              AND branch_membership.membership_status = 'active'
              AND branch_membership.is_approved IS TRUE
              AND branch_membership.profile_status_snapshot = 'active'
              AND branch_membership.profile_is_blocked_snapshot IS FALSE
              AND branch_role.assignment_status = 'active'
              AND branch_role.revoked_at IS NULL
        )
          INTO v_actor_has_branch_delegation;

        IF NOT v_actor_has_branch_delegation THEN
            RAISE EXCEPTION 'Your Administrator role has not been delegated to manage this branch.'
                USING ERRCODE = '42501';
        END IF;
    END IF;

    SELECT
        profile.status = 'active'
        AND COALESCE(profile.is_blocked, false) IS FALSE
        AND organization_membership.membership_status = 'active'
        AND organization_membership.profile_status_snapshot = 'active'
        AND organization_membership.profile_is_blocked_snapshot IS FALSE
        AND branch_membership.membership_status = 'active'
        AND branch_membership.is_approved IS TRUE
        AND branch_membership.profile_status_snapshot = 'active'
        AND branch_membership.profile_is_blocked_snapshot IS FALSE
      INTO v_target_is_eligible
      FROM public.profiles AS profile
      JOIN public.organization_memberships AS organization_membership
        ON organization_membership.user_id = profile.id
       AND organization_membership.organization_id = p_organization_id
      JOIN public.branch_memberships AS branch_membership
        ON branch_membership.organization_id = p_organization_id
       AND branch_membership.church_id = p_church_id
       AND branch_membership.user_id = profile.id
     WHERE profile.id = p_target_user_id
     FOR UPDATE OF profile, organization_membership, branch_membership;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The selected person is not an explicit member of this branch and organization.'
            USING ERRCODE = '42501';
    END IF;

    IF p_action IN ('grant', 'reactivate')
       AND v_target_is_eligible IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'The selected person must have an active, approved and eligible membership in this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT assignment.id, assignment.assignment_status
      INTO v_assignment_id, v_assignment_status
      FROM public.branch_role_assignments AS assignment
     WHERE assignment.organization_id = p_organization_id
       AND assignment.church_id = p_church_id
       AND assignment.user_id = p_target_user_id
       AND assignment.role_code = p_role_code
       AND assignment.assignment_status IN ('active', 'suspended')
       AND assignment.revoked_at IS NULL
     ORDER BY assignment.granted_at DESC, assignment.id DESC
     LIMIT 1
     FOR UPDATE;

    IF p_action = 'grant' THEN
        IF v_assignment_id IS NOT NULL THEN
            IF v_assignment_status = 'active' THEN
                RETURN jsonb_build_object(
                    'status', 'already_assigned',
                    'message', 'This branch responsibility is already active.'
                );
            END IF;
            RAISE EXCEPTION 'This branch responsibility is suspended. Use the reactivate action instead of granting a duplicate.'
                USING ERRCODE = '23505';
        END IF;

        INSERT INTO public.branch_role_assignments (
            organization_id, church_id, user_id, role_code, assignment_status,
            assignment_source, granted_by, grant_reason
        )
        VALUES (
            p_organization_id, p_church_id, p_target_user_id, p_role_code, 'active',
            'administrator_assignment', v_actor_id, pg_catalog.btrim(p_reason)
        )
        RETURNING id INTO v_assignment_id;

    ELSIF p_action = 'suspend' THEN
        IF v_assignment_id IS NULL THEN
            RAISE EXCEPTION 'There is no active branch responsibility to suspend.'
                USING ERRCODE = 'P0002';
        END IF;
        IF v_assignment_status = 'suspended' THEN
            RETURN jsonb_build_object('status', 'already_suspended',
                'message', 'This branch responsibility is already suspended.');
        END IF;
        UPDATE public.branch_role_assignments
           SET assignment_status = 'suspended'
         WHERE id = v_assignment_id;

    ELSIF p_action = 'reactivate' THEN
        IF v_assignment_id IS NULL THEN
            RAISE EXCEPTION 'There is no suspended branch responsibility to reactivate. A revoked role requires a new grant.'
                USING ERRCODE = 'P0002';
        END IF;
        IF v_assignment_status = 'active' THEN
            RETURN jsonb_build_object('status', 'already_active',
                'message', 'This branch responsibility is already active.');
        END IF;
        UPDATE public.branch_role_assignments
           SET assignment_status = 'active'
         WHERE id = v_assignment_id;

    ELSIF p_action = 'revoke' THEN
        IF v_assignment_id IS NULL THEN
            RAISE EXCEPTION 'There is no active or suspended branch responsibility to revoke.'
                USING ERRCODE = 'P0002';
        END IF;
        UPDATE public.branch_role_assignments
           SET assignment_status = 'revoked',
               revoked_at = pg_catalog.statement_timestamp(),
               revoked_by = v_actor_id,
               revocation_reason = pg_catalog.btrim(p_reason)
         WHERE id = v_assignment_id;
    END IF;

    INSERT INTO private.organization_audit_log (
        organization_id, branch_church_id, actor_user_id, target_user_id, action, details
    )
    VALUES (
        p_organization_id, p_church_id, v_actor_id, p_target_user_id,
        'branch_role_' || p_action,
        jsonb_build_object('role_code', p_role_code, 'reason', pg_catalog.btrim(p_reason),
                           'assignment_id', v_assignment_id)
    );

    IF p_role_code = 'discipleship_coordinator' THEN
        INSERT INTO private.discipleship_audit_events (
            organization_id, church_id, actor_user_id, target_user_id, action, details
        )
        VALUES (
            p_organization_id, p_church_id, v_actor_id, p_target_user_id,
            'coordinator_' || CASE p_action
                WHEN 'grant' THEN 'granted'
                WHEN 'suspend' THEN 'suspended'
                WHEN 'reactivate' THEN 'reactivated'
                WHEN 'revoke' THEN 'revoked'
            END,
            jsonb_build_object('reason', pg_catalog.btrim(p_reason),
                               'assignment_id', v_assignment_id)
        );
    END IF;

    RETURN jsonb_build_object(
        'status', 'success',
        'message', 'The branch responsibility has been updated.',
        'role_code', p_role_code,
        'assignment_status', CASE
            WHEN p_action = 'revoke' THEN 'revoked'
            WHEN p_action = 'suspend' THEN 'suspended'
            ELSE 'active'
        END,
        'church_id', p_church_id
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.manage_my_branch_role_assignment(uuid,uuid,uuid,text,text,text)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.manage_my_branch_role_assignment(uuid,uuid,uuid,text,text,text)
    TO authenticated;

COMMENT ON FUNCTION public.manage_my_branch_role_assignment(uuid,uuid,uuid,text,text,text) IS
    'P3.1-D plus P4.0-A branch role lifecycle. Organization Owners can manage supported roles in approved organization branches; Organization Administrators require an active Branch Admin assignment in the exact branch and cannot change Branch Admin assignments. Target users require current organization and explicit active approved branch membership.';

COMMIT;
