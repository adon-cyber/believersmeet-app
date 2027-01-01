-- P4.2-A: organization curriculum administration and branch learning cohorts.
-- Depends on P4.0 secure Academy structures and P4.1 member learning RPCs.
-- Candidate only; do not apply to Staging or Production until the full
-- migration-source manifest and PostgreSQL 17 release replay are accepted.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

DO $p42_preflight$
BEGIN
    IF to_regclass('private.discipleship_curricula') IS NULL
       OR to_regclass('private.discipleship_course_versions') IS NULL
       OR to_regclass('private.discipleship_branch_publications') IS NULL
       OR to_regclass('private.discipleship_enrolments') IS NULL
       OR to_regclass('private.discipleship_audit_events') IS NULL
       OR to_regprocedure('private.discipleship_user_can_manage_curriculum(uuid,uuid)') IS NULL
       OR to_regprocedure('private.discipleship_user_can_manage_branch(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('private.discipleship_user_is_eligible_branch_member(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('private.discipleship_course_content_is_valid(jsonb)') IS NULL THEN
        RAISE EXCEPTION 'P4.2-A requires the P4.0 curriculum/branch helpers and P4.1 member learning foundation.';
    END IF;

    IF to_regclass('public.groups') IS NULL THEN
        RAISE EXCEPTION 'P4.2-A requires the existing BelieversMeet Small Groups module.';
    END IF;
END;
$p42_preflight$;

CREATE TABLE private.discipleship_cohorts (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    publication_id uuid NOT NULL,
    group_id uuid REFERENCES public.groups(id) ON DELETE SET NULL,
    name text NOT NULL
        CHECK (pg_catalog.char_length(pg_catalog.btrim(name)) BETWEEN 2 AND 120),
    description text
        CHECK (description IS NULL OR pg_catalog.char_length(description) <= 2000),
    cohort_status text NOT NULL DEFAULT 'draft'
        CHECK (cohort_status IN ('draft', 'open', 'closed', 'archived')),
    starts_at timestamptz,
    ends_at timestamptz,
    created_by uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_cohorts_branch_fkey
        FOREIGN KEY (organization_id, church_id)
        REFERENCES public.church_organization_branches (organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_cohorts_publication_fkey
        FOREIGN KEY (organization_id, church_id, publication_id)
        REFERENCES private.discipleship_branch_publications
            (organization_id, church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_cohorts_id_org_branch_key
        UNIQUE (id, organization_id, church_id),
    CONSTRAINT discipleship_cohorts_dates_chk
        CHECK (ends_at IS NULL OR starts_at IS NULL OR ends_at > starts_at)
);

CREATE INDEX discipleship_cohorts_branch_status_idx
    ON private.discipleship_cohorts
       (organization_id, church_id, cohort_status, starts_at DESC);

CREATE INDEX discipleship_cohorts_publication_idx
    ON private.discipleship_cohorts (publication_id, cohort_status);

-- A cohort may optionally be linked to an existing Small Group for meeting
-- context. It never creates or duplicates group_members or attendance rows.
CREATE OR REPLACE FUNCTION private.validate_discipleship_cohort_group_scope()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_group_church_id uuid;
BEGIN
    IF NEW.group_id IS NULL THEN
        RETURN NEW;
    END IF;

    SELECT group_record.church_id
      INTO v_group_church_id
      FROM public.groups AS group_record
     WHERE group_record.id = NEW.group_id;

    IF NOT FOUND OR v_group_church_id IS DISTINCT FROM NEW.church_id THEN
        RAISE EXCEPTION 'Choose a Small Group belonging to the same branch as this cohort.'
            USING ERRCODE = '42501';
    END IF;

    RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.validate_discipleship_cohort_group_scope()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER discipleship_cohorts_group_scope_guard
BEFORE INSERT OR UPDATE OF group_id, church_id
ON private.discipleship_cohorts
FOR EACH ROW
EXECUTE FUNCTION private.validate_discipleship_cohort_group_scope();

CREATE TABLE private.discipleship_cohort_facilitators (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    cohort_id uuid NOT NULL,
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    facilitator_user_id uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE RESTRICT,
    assignment_status text NOT NULL DEFAULT 'active'
        CHECK (assignment_status IN ('active', 'revoked')),
    assigned_by uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE RESTRICT,
    assigned_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    revoked_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    revoked_at timestamptz,
    CONSTRAINT discipleship_cohort_facilitators_cohort_fkey
        FOREIGN KEY (cohort_id, organization_id, church_id)
        REFERENCES private.discipleship_cohorts (id, organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_cohort_facilitators_revocation_chk
        CHECK ((assignment_status = 'revoked') = (revoked_at IS NOT NULL))
);

CREATE UNIQUE INDEX discipleship_cohort_facilitators_one_active_idx
    ON private.discipleship_cohort_facilitators (cohort_id, facilitator_user_id)
    WHERE assignment_status = 'active' AND revoked_at IS NULL;

CREATE INDEX discipleship_cohort_facilitators_user_idx
    ON private.discipleship_cohort_facilitators
       (facilitator_user_id, organization_id, church_id, assignment_status);

CREATE TABLE private.discipleship_cohort_enrolments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    cohort_id uuid NOT NULL,
    enrolment_id uuid NOT NULL,
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    membership_status text NOT NULL DEFAULT 'active'
        CHECK (membership_status IN ('active', 'removed')),
    added_by uuid NOT NULL
        REFERENCES public.profiles(id) ON DELETE RESTRICT,
    added_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    removed_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    removed_at timestamptz,
    CONSTRAINT discipleship_cohort_enrolments_cohort_fkey
        FOREIGN KEY (cohort_id, organization_id, church_id)
        REFERENCES private.discipleship_cohorts (id, organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_cohort_enrolments_enrolment_fkey
        FOREIGN KEY (enrolment_id, organization_id, church_id)
        REFERENCES private.discipleship_enrolments (id, organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_cohort_enrolments_cohort_learner_key
        UNIQUE (cohort_id, enrolment_id),
    CONSTRAINT discipleship_cohort_enrolments_removal_chk
        CHECK ((membership_status = 'removed') = (removed_at IS NOT NULL))
);

CREATE INDEX discipleship_cohort_enrolments_cohort_status_idx
    ON private.discipleship_cohort_enrolments (cohort_id, membership_status, added_at DESC);

CREATE INDEX discipleship_cohort_enrolments_enrolment_idx
    ON private.discipleship_cohort_enrolments (enrolment_id, membership_status);

ALTER TABLE private.discipleship_cohorts ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_cohort_facilitators ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_cohort_enrolments ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
    private.discipleship_cohorts,
    private.discipleship_cohort_facilitators,
    private.discipleship_cohort_enrolments
FROM PUBLIC, anon, authenticated, service_role;

-- Add the cohort reference and extend the immutable audit vocabulary. Existing
-- audit rows remain valid with cohort_id NULL.
ALTER TABLE private.discipleship_audit_events
    ADD COLUMN cohort_id uuid;

ALTER TABLE private.discipleship_audit_events
    ADD CONSTRAINT discipleship_audit_events_cohort_fkey
        FOREIGN KEY (cohort_id, organization_id, church_id)
        REFERENCES private.discipleship_cohorts (id, organization_id, church_id)
        ON DELETE RESTRICT;

ALTER TABLE private.discipleship_audit_events
    DROP CONSTRAINT discipleship_audit_events_action_check;

ALTER TABLE private.discipleship_audit_events
    ADD CONSTRAINT discipleship_audit_events_action_check
    CHECK (action IN (
        'coordinator_granted',
        'coordinator_suspended',
        'coordinator_reactivated',
        'coordinator_revoked',
        'curriculum_created',
        'course_version_created',
        'curriculum_status_changed',
        'branch_publication_created',
        'branch_course_published',
        'branch_course_archived',
        'cohort_created',
        'cohort_status_changed',
        'cohort_facilitator_assigned',
        'cohort_facilitator_revoked',
        'cohort_enrolment_added',
        'cohort_enrolment_removed',
        'learner_enrolled',
        'lesson_completed',
        'enrolment_withdrawn',
        'mentor_assigned',
        'mentor_consent_granted',
        'mentor_consent_revoked',
        'certificate_issued',
        'certificate_revoked'
    ));

CREATE INDEX discipleship_audit_events_cohort_time_idx
    ON private.discipleship_audit_events (cohort_id, occurred_at DESC)
    WHERE cohort_id IS NOT NULL;

CREATE OR REPLACE FUNCTION private.discipleship_user_can_access_cohort(
    p_user_id uuid,
    p_cohort_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT p_user_id IS NOT NULL
       AND p_cohort_id IS NOT NULL
       AND EXISTS (
            SELECT 1
            FROM private.discipleship_cohorts AS cohort
            WHERE cohort.id = p_cohort_id
              AND private.discipleship_user_is_eligible_branch_member(
                    p_user_id, cohort.organization_id, cohort.church_id
              )
              AND (
                    private.discipleship_user_can_manage_branch(
                        p_user_id, cohort.organization_id, cohort.church_id
                    )
                    OR EXISTS (
                        SELECT 1
                        FROM private.discipleship_cohort_facilitators AS facilitator
                        WHERE facilitator.cohort_id = cohort.id
                          AND facilitator.organization_id = cohort.organization_id
                          AND facilitator.church_id = cohort.church_id
                          AND facilitator.facilitator_user_id = p_user_id
                          AND facilitator.assignment_status = 'active'
                          AND facilitator.revoked_at IS NULL
                    )
              )
       );
$function$;

REVOKE ALL ON FUNCTION private.discipleship_user_can_access_cohort(uuid,uuid)
    FROM PUBLIC, anon, authenticated, service_role;

-- Return only the organizations where the caller can manage shared curriculum,
-- and branches where the caller has explicit Branch Admin/Coordinator delegation.
-- Member names and Small Groups are included only for those managed branches.
CREATE OR REPLACE FUNCTION public.list_my_discipleship_admin_options()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organizations jsonb;
    v_branches jsonb;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to manage Discipleship Academy.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'organization_id', organization.id,
                'organization_name', organization.name,
                'organization_status', organization.status,
                'primary_church_id', organization.primary_church_id
            )
            ORDER BY organization.name, organization.id
        ),
        '[]'::jsonb
    )
      INTO v_organizations
      FROM public.church_organizations AS organization
     WHERE private.discipleship_user_can_manage_curriculum(
        v_actor_id, organization.id
     );

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'organization_id', branch.organization_id,
                'branch_id', branch.church_id,
                'branch_name', church.name,
                'branch_roles', COALESCE((
                    SELECT pg_catalog.jsonb_agg(role_assignment.role_code ORDER BY role_assignment.role_code)
                    FROM public.branch_role_assignments AS role_assignment
                    WHERE role_assignment.organization_id = branch.organization_id
                      AND role_assignment.church_id = branch.church_id
                      AND role_assignment.user_id = v_actor_id
                      AND role_assignment.assignment_status = 'active'
                      AND role_assignment.revoked_at IS NULL
                ), '[]'::jsonb),
                'curricula', COALESCE((
                    SELECT pg_catalog.jsonb_agg(
                        pg_catalog.jsonb_build_object(
                            'curriculum_id', curriculum.id,
                            'title', curriculum.title,
                            'summary', curriculum.summary,
                            'status', curriculum.curriculum_status,
                            'versions', COALESCE((
                                SELECT pg_catalog.jsonb_agg(
                                    pg_catalog.jsonb_build_object(
                                        'course_version_id', version.id,
                                        'version_number', version.version_number,
                                        'course_title', version.course_title,
                                        'course_summary', version.course_summary
                                    )
                                    ORDER BY version.version_number DESC
                                )
                                FROM private.discipleship_course_versions AS version
                                WHERE version.organization_id = curriculum.organization_id
                                  AND version.curriculum_id = curriculum.id
                            ), '[]'::jsonb)
                        )
                        ORDER BY curriculum.title, curriculum.id
                    )
                    FROM private.discipleship_curricula AS curriculum
                    WHERE curriculum.organization_id = branch.organization_id
                      AND curriculum.curriculum_status = 'active'
                ), '[]'::jsonb),
                'groups', COALESCE((
                    SELECT pg_catalog.jsonb_agg(
                        pg_catalog.jsonb_build_object(
                            'id', group_record.id,
                            'name', group_record.name
                        )
                        ORDER BY group_record.name, group_record.id
                    )
                    FROM public.groups AS group_record
                    WHERE group_record.church_id = branch.church_id
                ), '[]'::jsonb),
                'facilitators', COALESCE((
                    SELECT pg_catalog.jsonb_agg(
                        pg_catalog.jsonb_build_object(
                            'user_id', profile.id,
                            'display_name', COALESCE(
                                NULLIF(pg_catalog.btrim(profile.display_name), ''),
                                NULLIF(pg_catalog.btrim(profile.full_name), ''),
                                'Member'
                            )
                        )
                        ORDER BY COALESCE(
                            NULLIF(pg_catalog.btrim(profile.display_name), ''),
                            NULLIF(pg_catalog.btrim(profile.full_name), ''),
                            'Member'
                        ), profile.id
                    )
                    FROM public.branch_memberships AS branch_membership
                    JOIN public.organization_memberships AS organization_membership
                      ON organization_membership.organization_id = branch_membership.organization_id
                     AND organization_membership.user_id = branch_membership.user_id
                    JOIN public.profiles AS profile
                      ON profile.id = branch_membership.user_id
                    WHERE branch_membership.organization_id = branch.organization_id
                      AND branch_membership.church_id = branch.church_id
                      AND branch_membership.membership_status = 'active'
                      AND branch_membership.is_approved IS TRUE
                      AND branch_membership.profile_status_snapshot = 'active'
                      AND branch_membership.profile_is_blocked_snapshot IS FALSE
                      AND organization_membership.membership_status = 'active'
                      AND organization_membership.profile_status_snapshot = 'active'
                      AND organization_membership.profile_is_blocked_snapshot IS FALSE
                      AND profile.status = 'active'
                      AND COALESCE(profile.is_blocked, false) IS FALSE
                      AND private.discipleship_user_is_eligible_branch_member(
                            profile.id, branch.organization_id, branch.church_id
                      )
                ), '[]'::jsonb)
            )
            ORDER BY church.name, branch.church_id
        ),
        '[]'::jsonb
    )
      INTO v_branches
      FROM public.church_organization_branches AS branch
      JOIN public.churches AS church
        ON church.id = branch.church_id
     WHERE private.discipleship_user_can_manage_branch(
        v_actor_id, branch.organization_id, branch.church_id
     );

    RETURN pg_catalog.jsonb_build_object(
        'organizations', v_organizations,
        'branches', v_branches
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_curricula(
    p_organization_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_result jsonb;
BEGIN
    IF v_actor_id IS NULL
       OR p_organization_id IS NULL
       OR NOT private.discipleship_user_can_manage_curriculum(v_actor_id, p_organization_id) THEN
        RAISE EXCEPTION 'You are not authorized to manage curriculum for this organization.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'curriculum_id', curriculum.id,
                'title', curriculum.title,
                'summary', curriculum.summary,
                'status', curriculum.curriculum_status,
                'created_at', curriculum.created_at,
                'updated_at', curriculum.updated_at,
                'versions', COALESCE((
                    SELECT pg_catalog.jsonb_agg(
                        pg_catalog.jsonb_build_object(
                            'course_version_id', version.id,
                            'version_number', version.version_number,
                            'course_title', version.course_title,
                            'course_summary', version.course_summary,
                            'created_at', version.created_at
                        )
                        ORDER BY version.version_number DESC
                    )
                    FROM private.discipleship_course_versions AS version
                    WHERE version.organization_id = curriculum.organization_id
                      AND version.curriculum_id = curriculum.id
                ), '[]'::jsonb)
            )
            ORDER BY curriculum.updated_at DESC, curriculum.title, curriculum.id
        ),
        '[]'::jsonb
    )
      INTO v_result
      FROM private.discipleship_curricula AS curriculum
     WHERE curriculum.organization_id = p_organization_id;

    RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_my_discipleship_curriculum(
    p_organization_id uuid,
    p_title text,
    p_summary text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_curriculum_id uuid;
BEGIN
    IF v_actor_id IS NULL
       OR p_organization_id IS NULL
       OR NOT private.discipleship_user_can_manage_curriculum(v_actor_id, p_organization_id) THEN
        RAISE EXCEPTION 'You are not authorized to create curriculum for this organization.'
            USING ERRCODE = '42501';
    END IF;

    IF p_title IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_title)) NOT BETWEEN 2 AND 160
       OR (p_summary IS NOT NULL AND pg_catalog.char_length(p_summary) > 2000) THEN
        RAISE EXCEPTION 'Enter a curriculum title between 2 and 160 characters and a summary of no more than 2,000 characters.'
            USING ERRCODE = '22023';
    END IF;

    INSERT INTO private.discipleship_curricula (
        organization_id, title, summary, curriculum_status, created_by
    )
    VALUES (
        p_organization_id, pg_catalog.btrim(p_title), NULLIF(pg_catalog.btrim(p_summary), ''),
        'draft', v_actor_id
    )
    RETURNING id INTO v_curriculum_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, actor_user_id, curriculum_id, action, details
    )
    VALUES (
        p_organization_id, v_actor_id, v_curriculum_id, 'curriculum_created',
        pg_catalog.jsonb_build_object('title', pg_catalog.btrim(p_title))
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'created',
        'curriculum_id', v_curriculum_id
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_my_discipleship_course_version(
    p_curriculum_id uuid,
    p_course_title text,
    p_course_summary text,
    p_content jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_curriculum_status text;
    v_version_number integer;
    v_version_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_curriculum_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose a curriculum.'
            USING ERRCODE = '42501';
    END IF;

    SELECT curriculum.organization_id, curriculum.curriculum_status
      INTO v_organization_id, v_curriculum_status
      FROM private.discipleship_curricula AS curriculum
     WHERE curriculum.id = p_curriculum_id
     FOR UPDATE;

    IF NOT FOUND
       OR NOT private.discipleship_user_can_manage_curriculum(v_actor_id, v_organization_id) THEN
        RAISE EXCEPTION 'You are not authorized to add a course version to this curriculum.'
            USING ERRCODE = '42501';
    END IF;

    IF v_curriculum_status = 'archived' THEN
        RAISE EXCEPTION 'Archived curriculum cannot receive new course versions.'
            USING ERRCODE = '55000';
    END IF;

    IF p_course_title IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_course_title)) NOT BETWEEN 2 AND 160
       OR (p_course_summary IS NOT NULL AND pg_catalog.char_length(p_course_summary) > 4000)
       OR NOT private.discipleship_course_content_is_valid(p_content) THEN
        RAISE EXCEPTION 'Enter a valid course title, summary and structured lesson content.'
            USING ERRCODE = '22023';
    END IF;

    SELECT COALESCE(pg_catalog.max(version.version_number), 0) + 1
      INTO v_version_number
      FROM private.discipleship_course_versions AS version
     WHERE version.organization_id = v_organization_id
       AND version.curriculum_id = p_curriculum_id;

    INSERT INTO private.discipleship_course_versions (
        organization_id, curriculum_id, version_number,
        course_title, course_summary, content, created_by
    )
    VALUES (
        v_organization_id, p_curriculum_id, v_version_number,
        pg_catalog.btrim(p_course_title), NULLIF(pg_catalog.btrim(p_course_summary), ''),
        p_content, v_actor_id
    )
    RETURNING id INTO v_version_id;

    UPDATE private.discipleship_curricula
       SET updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_curriculum_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, actor_user_id, curriculum_id, action, details
    )
    VALUES (
        v_organization_id, v_actor_id, p_curriculum_id, 'course_version_created',
        pg_catalog.jsonb_build_object(
            'course_version_id', v_version_id,
            'version_number', v_version_number,
            'course_title', pg_catalog.btrim(p_course_title)
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'created',
        'course_version_id', v_version_id,
        'version_number', v_version_number
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_my_discipleship_curriculum_status(
    p_curriculum_id uuid,
    p_curriculum_status text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_previous_status text;
BEGIN
    IF v_actor_id IS NULL
       OR p_curriculum_id IS NULL
       OR p_curriculum_status IS NULL
       OR p_curriculum_status NOT IN ('draft', 'active', 'archived') THEN
        RAISE EXCEPTION 'Choose a curriculum and a supported status.'
            USING ERRCODE = '22023';
    END IF;

    SELECT curriculum.organization_id, curriculum.curriculum_status
      INTO v_organization_id, v_previous_status
      FROM private.discipleship_curricula AS curriculum
     WHERE curriculum.id = p_curriculum_id
     FOR UPDATE;

    IF NOT FOUND
       OR NOT private.discipleship_user_can_manage_curriculum(v_actor_id, v_organization_id) THEN
        RAISE EXCEPTION 'You are not authorized to update this curriculum.'
            USING ERRCODE = '42501';
    END IF;

    IF v_previous_status = 'archived' AND p_curriculum_status <> 'archived' THEN
        RAISE EXCEPTION 'Archived curriculum cannot be reactivated; create a new curriculum instead.'
            USING ERRCODE = '55000';
    END IF;

    IF v_previous_status IS DISTINCT FROM p_curriculum_status THEN
        UPDATE private.discipleship_curricula
           SET curriculum_status = p_curriculum_status,
               updated_at = pg_catalog.statement_timestamp()
         WHERE id = p_curriculum_id;

        INSERT INTO private.discipleship_audit_events (
            organization_id, actor_user_id, curriculum_id, action, details
        )
        VALUES (
            v_organization_id, v_actor_id, p_curriculum_id, 'curriculum_status_changed',
            pg_catalog.jsonb_build_object(
                'from', v_previous_status,
                'to', p_curriculum_status
            )
        );
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'status', 'success',
        'curriculum_status', p_curriculum_status
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_branch_discipleship_courses(
    p_church_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_result jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose a branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS branch
     WHERE branch.church_id = p_church_id;

    IF NOT FOUND OR NOT private.discipleship_user_can_manage_branch(
        v_actor_id, v_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'You are not authorized to manage courses in this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'publication_id', publication.id,
                'curriculum_id', curriculum.id,
                'curriculum_title', curriculum.title,
                'curriculum_status', curriculum.curriculum_status,
                'course_version_id', version.id,
                'version_number', version.version_number,
                'course_title', version.course_title,
                'course_summary', version.course_summary,
                'publication_status', publication.publication_status,
                'created_at', publication.created_at,
                'published_at', publication.published_at
            )
            ORDER BY publication.created_at DESC, publication.id
        ),
        '[]'::jsonb
    )
      INTO v_result
      FROM private.discipleship_branch_publications AS publication
      JOIN private.discipleship_curricula AS curriculum
        ON curriculum.organization_id = publication.organization_id
       AND curriculum.id = publication.curriculum_id
      JOIN private.discipleship_course_versions AS version
        ON version.organization_id = publication.organization_id
       AND version.curriculum_id = publication.curriculum_id
       AND version.id = publication.course_version_id
     WHERE publication.organization_id = v_organization_id
       AND publication.church_id = p_church_id;

    RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_my_discipleship_branch_publication(
    p_church_id uuid,
    p_curriculum_id uuid,
    p_course_version_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_curriculum_status text;
    v_publication_id uuid;
BEGIN
    IF v_actor_id IS NULL
       OR p_church_id IS NULL
       OR p_curriculum_id IS NULL
       OR p_course_version_id IS NULL THEN
        RAISE EXCEPTION 'Choose a branch, curriculum and course version.'
            USING ERRCODE = '22023';
    END IF;

    SELECT branch.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS branch
     WHERE branch.church_id = p_church_id;

    IF NOT FOUND
       OR NOT private.discipleship_user_can_manage_branch(
            v_actor_id, v_organization_id, p_church_id
       ) THEN
        RAISE EXCEPTION 'You are not authorized to publish courses in this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT curriculum.curriculum_status
      INTO v_curriculum_status
      FROM private.discipleship_curricula AS curriculum
      JOIN private.discipleship_course_versions AS version
        ON version.organization_id = curriculum.organization_id
       AND version.curriculum_id = curriculum.id
     WHERE curriculum.organization_id = v_organization_id
       AND curriculum.id = p_curriculum_id
       AND version.id = p_course_version_id;

    IF NOT FOUND OR v_curriculum_status = 'archived' THEN
        RAISE EXCEPTION 'Choose a valid, non-archived course version in this organization.'
            USING ERRCODE = '22023';
    END IF;

    INSERT INTO private.discipleship_branch_publications (
        organization_id, church_id, curriculum_id, course_version_id, created_by
    )
    VALUES (
        v_organization_id, p_church_id, p_curriculum_id, p_course_version_id, v_actor_id
    )
    RETURNING id INTO v_publication_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, curriculum_id, publication_id,
        action, details
    )
    VALUES (
        v_organization_id, p_church_id, v_actor_id, p_curriculum_id, v_publication_id,
        'branch_publication_created',
        pg_catalog.jsonb_build_object('course_version_id', p_course_version_id)
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'created',
        'publication_id', v_publication_id
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.publish_my_discipleship_branch_course(
    p_publication_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_publication record;
BEGIN
    IF v_actor_id IS NULL OR p_publication_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose a branch course.'
            USING ERRCODE = '42501';
    END IF;

    SELECT publication.id, publication.organization_id, publication.church_id,
           publication.curriculum_id, publication.publication_status,
           curriculum.curriculum_status, version.course_title
      INTO v_publication
      FROM private.discipleship_branch_publications AS publication
      JOIN private.discipleship_curricula AS curriculum
        ON curriculum.organization_id = publication.organization_id
       AND curriculum.id = publication.curriculum_id
      JOIN private.discipleship_course_versions AS version
        ON version.organization_id = publication.organization_id
       AND version.curriculum_id = publication.curriculum_id
       AND version.id = publication.course_version_id
     WHERE publication.id = p_publication_id
     FOR UPDATE OF publication;

    IF NOT FOUND
       OR NOT private.discipleship_user_can_manage_branch(
            v_actor_id, v_publication.organization_id, v_publication.church_id
       ) THEN
        RAISE EXCEPTION 'You are not authorized to publish this branch course.'
            USING ERRCODE = '42501';
    END IF;

    IF v_publication.publication_status = 'published' THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_published',
            'publication_id', p_publication_id
        );
    END IF;

    IF v_publication.publication_status <> 'draft'
       OR v_publication.curriculum_status <> 'active' THEN
        RAISE EXCEPTION 'Only a draft publication from an active curriculum can be published.'
            USING ERRCODE = '55000';
    END IF;

    BEGIN
        UPDATE private.discipleship_branch_publications
           SET publication_status = 'published',
               published_by = v_actor_id,
               published_at = pg_catalog.statement_timestamp(),
               updated_at = pg_catalog.statement_timestamp()
         WHERE id = p_publication_id;
    EXCEPTION WHEN unique_violation THEN
        RAISE EXCEPTION 'This branch already has a published version of this curriculum. Archive it before publishing another version.'
            USING ERRCODE = '23505';
    END;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, curriculum_id, publication_id,
        action, details
    )
    VALUES (
        v_publication.organization_id, v_publication.church_id, v_actor_id,
        v_publication.curriculum_id, p_publication_id, 'branch_course_published',
        pg_catalog.jsonb_build_object('course_title', v_publication.course_title)
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'published',
        'publication_id', p_publication_id
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.archive_my_discipleship_branch_course(
    p_publication_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_publication record;
BEGIN
    IF v_actor_id IS NULL OR p_publication_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose a branch course.'
            USING ERRCODE = '42501';
    END IF;

    SELECT publication.id, publication.organization_id, publication.church_id,
           publication.curriculum_id, publication.publication_status, version.course_title
      INTO v_publication
      FROM private.discipleship_branch_publications AS publication
      JOIN private.discipleship_course_versions AS version
        ON version.organization_id = publication.organization_id
       AND version.curriculum_id = publication.curriculum_id
       AND version.id = publication.course_version_id
     WHERE publication.id = p_publication_id
     FOR UPDATE OF publication;

    IF NOT FOUND
       OR NOT private.discipleship_user_can_manage_branch(
            v_actor_id, v_publication.organization_id, v_publication.church_id
       ) THEN
        RAISE EXCEPTION 'You are not authorized to archive this branch course.'
            USING ERRCODE = '42501';
    END IF;

    IF v_publication.publication_status = 'archived' THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_archived',
            'publication_id', p_publication_id
        );
    END IF;

    UPDATE private.discipleship_branch_publications
       SET publication_status = 'archived',
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_publication_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, curriculum_id, publication_id,
        action, details
    )
    VALUES (
        v_publication.organization_id, v_publication.church_id, v_actor_id,
        v_publication.curriculum_id, p_publication_id, 'branch_course_archived',
        pg_catalog.jsonb_build_object('course_title', v_publication.course_title)
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'archived',
        'publication_id', p_publication_id
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_my_discipleship_cohort(
    p_publication_id uuid,
    p_name text,
    p_description text DEFAULT NULL,
    p_group_id uuid DEFAULT NULL,
    p_starts_at timestamptz DEFAULT NULL,
    p_ends_at timestamptz DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_publication record;
    v_cohort_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_publication_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose a published course.'
            USING ERRCODE = '42501';
    END IF;

    IF p_name IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_name)) NOT BETWEEN 2 AND 120
       OR (p_description IS NOT NULL AND pg_catalog.char_length(p_description) > 2000)
       OR (p_ends_at IS NOT NULL AND p_starts_at IS NOT NULL AND p_ends_at <= p_starts_at) THEN
        RAISE EXCEPTION 'Enter a cohort name, a description of no more than 2,000 characters and a valid date range.'
            USING ERRCODE = '22023';
    END IF;

    SELECT publication.id, publication.organization_id, publication.church_id,
           publication.curriculum_id, publication.publication_status,
           curriculum.curriculum_status
      INTO v_publication
      FROM private.discipleship_branch_publications AS publication
      JOIN private.discipleship_curricula AS curriculum
        ON curriculum.organization_id = publication.organization_id
       AND curriculum.id = publication.curriculum_id
     WHERE publication.id = p_publication_id
     FOR SHARE OF publication;

    IF NOT FOUND
       OR v_publication.publication_status <> 'published'
       OR v_publication.curriculum_status <> 'active'
       OR NOT private.discipleship_user_can_manage_branch(
            v_actor_id, v_publication.organization_id, v_publication.church_id
       ) THEN
        RAISE EXCEPTION 'A cohort requires a published course in a branch you manage.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.discipleship_cohorts (
        organization_id, church_id, publication_id, group_id,
        name, description, starts_at, ends_at, created_by
    )
    VALUES (
        v_publication.organization_id, v_publication.church_id, p_publication_id, p_group_id,
        pg_catalog.btrim(p_name), NULLIF(pg_catalog.btrim(p_description), ''),
        p_starts_at, p_ends_at, v_actor_id
    )
    RETURNING id INTO v_cohort_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, curriculum_id,
        publication_id, cohort_id, action, details
    )
    VALUES (
        v_publication.organization_id, v_publication.church_id, v_actor_id,
        v_publication.curriculum_id, p_publication_id, v_cohort_id,
        'cohort_created',
        pg_catalog.jsonb_build_object('name', pg_catalog.btrim(p_name), 'group_id', p_group_id)
    );

    RETURN pg_catalog.jsonb_build_object('status', 'created', 'cohort_id', v_cohort_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.set_my_discipleship_cohort_status(
    p_cohort_id uuid,
    p_cohort_status text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_cohort record;
BEGIN
    IF v_actor_id IS NULL
       OR p_cohort_id IS NULL
       OR p_cohort_status IS NULL
       OR p_cohort_status NOT IN ('draft', 'open', 'closed', 'archived') THEN
        RAISE EXCEPTION 'Choose a cohort and supported status.'
            USING ERRCODE = '22023';
    END IF;

    SELECT cohort.id, cohort.organization_id, cohort.church_id,
           cohort.publication_id, cohort.cohort_status
      INTO v_cohort
      FROM private.discipleship_cohorts AS cohort
     WHERE cohort.id = p_cohort_id
     FOR UPDATE;

    IF NOT FOUND
       OR NOT private.discipleship_user_can_manage_branch(
            v_actor_id, v_cohort.organization_id, v_cohort.church_id
       ) THEN
        RAISE EXCEPTION 'You are not authorized to manage this cohort.'
            USING ERRCODE = '42501';
    END IF;

    IF v_cohort.cohort_status = 'archived' AND p_cohort_status <> 'archived' THEN
        RAISE EXCEPTION 'Archived cohorts cannot be re-opened.'
            USING ERRCODE = '55000';
    END IF;

    IF p_cohort_status = 'open' AND NOT EXISTS (
        SELECT 1
          FROM private.discipleship_branch_publications AS publication
          JOIN private.discipleship_curricula AS curriculum
            ON curriculum.organization_id = publication.organization_id
           AND curriculum.id = publication.curriculum_id
         WHERE publication.id = v_cohort.publication_id
           AND publication.publication_status = 'published'
           AND curriculum.curriculum_status = 'active'
    ) THEN
        RAISE EXCEPTION 'Only a cohort attached to a published course in an active curriculum can be opened.'
            USING ERRCODE = '55000';
    END IF;

    IF v_cohort.cohort_status IS DISTINCT FROM p_cohort_status THEN
        UPDATE private.discipleship_cohorts
           SET cohort_status = p_cohort_status,
               updated_at = pg_catalog.statement_timestamp()
         WHERE id = p_cohort_id;

        INSERT INTO private.discipleship_audit_events (
            organization_id, church_id, actor_user_id, publication_id,
            cohort_id, action, details
        )
        VALUES (
            v_cohort.organization_id, v_cohort.church_id, v_actor_id,
            v_cohort.publication_id, p_cohort_id, 'cohort_status_changed',
            pg_catalog.jsonb_build_object('from', v_cohort.cohort_status, 'to', p_cohort_status)
        );
    END IF;

    RETURN pg_catalog.jsonb_build_object('status', 'success', 'cohort_status', p_cohort_status);
END;
$function$;

CREATE OR REPLACE FUNCTION public.assign_my_discipleship_cohort_facilitator(
    p_cohort_id uuid,
    p_facilitator_user_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_cohort record;
    v_assignment_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_cohort_id IS NULL OR p_facilitator_user_id IS NULL THEN
        RAISE EXCEPTION 'Choose a cohort and facilitator.'
            USING ERRCODE = '22023';
    END IF;

    SELECT cohort.id, cohort.organization_id, cohort.church_id
      INTO v_cohort
      FROM private.discipleship_cohorts AS cohort
     WHERE cohort.id = p_cohort_id
     FOR UPDATE;

    IF NOT FOUND
       OR NOT private.discipleship_user_can_manage_branch(
            v_actor_id, v_cohort.organization_id, v_cohort.church_id
       ) THEN
        RAISE EXCEPTION 'You are not authorized to assign cohort facilitators.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT private.discipleship_user_is_eligible_branch_member(
        p_facilitator_user_id, v_cohort.organization_id, v_cohort.church_id
    ) THEN
        RAISE EXCEPTION 'A facilitator must be an active, approved member of this exact branch.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.discipleship_cohort_facilitators (
        cohort_id, organization_id, church_id, facilitator_user_id, assigned_by
    )
    VALUES (
        p_cohort_id, v_cohort.organization_id, v_cohort.church_id,
        p_facilitator_user_id, v_actor_id
    )
    ON CONFLICT (cohort_id, facilitator_user_id)
        WHERE assignment_status = 'active' AND revoked_at IS NULL
    DO NOTHING
    RETURNING id INTO v_assignment_id;

    IF v_assignment_id IS NOT NULL THEN
        INSERT INTO private.discipleship_audit_events (
            organization_id, church_id, actor_user_id, target_user_id,
            cohort_id, action, details
        )
        VALUES (
            v_cohort.organization_id, v_cohort.church_id, v_actor_id,
            p_facilitator_user_id, p_cohort_id, 'cohort_facilitator_assigned',
            pg_catalog.jsonb_build_object('assignment_id', v_assignment_id)
        );
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'status', CASE WHEN v_assignment_id IS NULL THEN 'already_assigned' ELSE 'assigned' END,
        'assignment_id', v_assignment_id
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.revoke_my_discipleship_cohort_facilitator(
    p_cohort_id uuid,
    p_facilitator_user_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_cohort record;
    v_assignment_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_cohort_id IS NULL OR p_facilitator_user_id IS NULL THEN
        RAISE EXCEPTION 'Choose a cohort and facilitator.'
            USING ERRCODE = '22023';
    END IF;

    SELECT cohort.id, cohort.organization_id, cohort.church_id
      INTO v_cohort
      FROM private.discipleship_cohorts AS cohort
     WHERE cohort.id = p_cohort_id
     FOR UPDATE;

    IF NOT FOUND
       OR NOT private.discipleship_user_can_manage_branch(
            v_actor_id, v_cohort.organization_id, v_cohort.church_id
       ) THEN
        RAISE EXCEPTION 'You are not authorized to revoke this facilitator.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE private.discipleship_cohort_facilitators AS facilitator
       SET assignment_status = 'revoked',
           revoked_by = v_actor_id,
           revoked_at = pg_catalog.statement_timestamp()
     WHERE facilitator.cohort_id = p_cohort_id
       AND facilitator.facilitator_user_id = p_facilitator_user_id
       AND facilitator.assignment_status = 'active'
       AND facilitator.revoked_at IS NULL
    RETURNING facilitator.id INTO v_assignment_id;

    IF v_assignment_id IS NOT NULL THEN
        INSERT INTO private.discipleship_audit_events (
            organization_id, church_id, actor_user_id, target_user_id,
            cohort_id, action, details
        )
        VALUES (
            v_cohort.organization_id, v_cohort.church_id, v_actor_id,
            p_facilitator_user_id, p_cohort_id, 'cohort_facilitator_revoked',
            pg_catalog.jsonb_build_object('assignment_id', v_assignment_id)
        );
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'status', CASE WHEN v_assignment_id IS NULL THEN 'not_assigned' ELSE 'revoked' END
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_branch_discipleship_enrolment_candidates(
    p_cohort_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_cohort record;
    v_candidates jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_cohort_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose a cohort.'
            USING ERRCODE = '42501';
    END IF;

    SELECT cohort.id, cohort.organization_id, cohort.church_id,
           cohort.publication_id, cohort.cohort_status
      INTO v_cohort
      FROM private.discipleship_cohorts AS cohort
     WHERE cohort.id = p_cohort_id;

    IF NOT FOUND
       OR v_cohort.cohort_status NOT IN ('draft', 'open')
       OR NOT private.discipleship_user_can_manage_branch(
            v_actor_id, v_cohort.organization_id, v_cohort.church_id
       ) THEN
        RAISE EXCEPTION 'You are not authorized to manage this cohort roster or the cohort is closed.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'enrolment_id', enrolment.id,
                'learner_user_id', enrolment.learner_user_id,
                'display_name', COALESCE(
                    NULLIF(pg_catalog.btrim(profile.display_name), ''),
                    NULLIF(pg_catalog.btrim(profile.full_name), ''),
                    'Member'
                ),
                'enrolment_status', enrolment.enrolment_status,
                'enrolled_at', enrolment.enrolled_at
            )
            ORDER BY COALESCE(
                NULLIF(pg_catalog.btrim(profile.display_name), ''),
                NULLIF(pg_catalog.btrim(profile.full_name), ''),
                'Member'
            ), enrolment.enrolled_at
        ),
        '[]'::jsonb
    )
      INTO v_candidates
      FROM private.discipleship_enrolments AS enrolment
      JOIN public.profiles AS profile
        ON profile.id = enrolment.learner_user_id
     WHERE enrolment.organization_id = v_cohort.organization_id
       AND enrolment.church_id = v_cohort.church_id
       AND enrolment.publication_id = v_cohort.publication_id
       AND enrolment.enrolment_status IN ('active', 'completed')
       AND profile.status = 'active'
       AND COALESCE(profile.is_blocked, false) IS FALSE
       AND private.discipleship_user_is_eligible_branch_member(
            enrolment.learner_user_id, v_cohort.organization_id, v_cohort.church_id
       )
       AND NOT EXISTS (
            SELECT 1
            FROM private.discipleship_cohort_enrolments AS current_link
            WHERE current_link.cohort_id = p_cohort_id
              AND current_link.enrolment_id = enrolment.id
              AND current_link.membership_status = 'active'
       );

    RETURN v_candidates;
END;
$function$;

CREATE OR REPLACE FUNCTION public.add_my_discipleship_cohort_enrolment(
    p_cohort_id uuid,
    p_enrolment_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_cohort record;
    v_enrolment record;
    v_link_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_cohort_id IS NULL OR p_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'Choose a cohort and a learner enrolment.'
            USING ERRCODE = '22023';
    END IF;

    SELECT cohort.id, cohort.organization_id, cohort.church_id, cohort.publication_id,
           cohort.cohort_status
      INTO v_cohort
      FROM private.discipleship_cohorts AS cohort
     WHERE cohort.id = p_cohort_id
     FOR UPDATE;

    IF NOT FOUND
       OR NOT private.discipleship_user_can_manage_branch(
            v_actor_id, v_cohort.organization_id, v_cohort.church_id
       ) THEN
        RAISE EXCEPTION 'You are not authorized to add learners to this cohort.'
            USING ERRCODE = '42501';
    END IF;

    IF v_cohort.cohort_status NOT IN ('draft', 'open') THEN
        RAISE EXCEPTION 'Learners can be added only to a draft or open cohort.'
            USING ERRCODE = '55000';
    END IF;

    SELECT enrolment.id, enrolment.organization_id, enrolment.church_id,
           enrolment.publication_id, enrolment.learner_user_id, enrolment.enrolment_status
      INTO v_enrolment
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.id = p_enrolment_id
       AND enrolment.organization_id = v_cohort.organization_id
       AND enrolment.church_id = v_cohort.church_id
       AND enrolment.publication_id = v_cohort.publication_id
     FOR UPDATE;

    IF NOT FOUND
       OR v_enrolment.enrolment_status NOT IN ('active', 'completed')
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_enrolment.learner_user_id, v_cohort.organization_id, v_cohort.church_id
       ) THEN
        RAISE EXCEPTION 'Choose an active or completed enrolment belonging to this course and branch.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.discipleship_cohort_enrolments (
        cohort_id, enrolment_id, organization_id, church_id, membership_status, added_by
    )
    VALUES (
        p_cohort_id, p_enrolment_id, v_cohort.organization_id, v_cohort.church_id, 'active', v_actor_id
    )
    ON CONFLICT (cohort_id, enrolment_id)
    DO UPDATE SET membership_status = 'active',
                  added_by = EXCLUDED.added_by,
                  added_at = pg_catalog.statement_timestamp(),
                  removed_by = NULL,
                  removed_at = NULL
        WHERE private.discipleship_cohort_enrolments.membership_status = 'removed'
    RETURNING id INTO v_link_id;

    IF v_link_id IS NULL THEN
        SELECT link.id INTO v_link_id
          FROM private.discipleship_cohort_enrolments AS link
         WHERE link.cohort_id = p_cohort_id
           AND link.enrolment_id = p_enrolment_id
           AND link.membership_status = 'active';

        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_added',
            'cohort_enrolment_id', v_link_id
        );
    END IF;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        publication_id, cohort_id, enrolment_id, action, details
    )
    VALUES (
        v_cohort.organization_id, v_cohort.church_id, v_actor_id,
        v_enrolment.learner_user_id, v_cohort.publication_id, p_cohort_id,
        p_enrolment_id, 'cohort_enrolment_added', '{}'::jsonb
    );

    RETURN pg_catalog.jsonb_build_object('status', 'added', 'cohort_enrolment_id', v_link_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.remove_my_discipleship_cohort_enrolment(
    p_cohort_id uuid,
    p_enrolment_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_cohort record;
    v_learner_user_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_cohort_id IS NULL OR p_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'Choose a cohort and learner enrolment.'
            USING ERRCODE = '22023';
    END IF;

    SELECT cohort.id, cohort.organization_id, cohort.church_id, cohort.publication_id
      INTO v_cohort
      FROM private.discipleship_cohorts AS cohort
     WHERE cohort.id = p_cohort_id
     FOR UPDATE;

    IF NOT FOUND
       OR NOT private.discipleship_user_can_manage_branch(
            v_actor_id, v_cohort.organization_id, v_cohort.church_id
       ) THEN
        RAISE EXCEPTION 'You are not authorized to remove learners from this cohort.'
            USING ERRCODE = '42501';
    END IF;

    SELECT enrolment.learner_user_id
      INTO v_learner_user_id
      FROM private.discipleship_cohort_enrolments AS link
      JOIN private.discipleship_enrolments AS enrolment
        ON enrolment.id = link.enrolment_id
       AND enrolment.organization_id = link.organization_id
       AND enrolment.church_id = link.church_id
     WHERE link.cohort_id = p_cohort_id
       AND link.enrolment_id = p_enrolment_id
       AND link.organization_id = v_cohort.organization_id
       AND link.church_id = v_cohort.church_id
       AND link.membership_status = 'active'
     FOR UPDATE OF link, enrolment;

    IF NOT FOUND THEN
        RETURN pg_catalog.jsonb_build_object('status', 'not_enrolled');
    END IF;

    UPDATE private.discipleship_cohort_enrolments
       SET membership_status = 'removed',
           removed_by = v_actor_id,
           removed_at = pg_catalog.statement_timestamp()
     WHERE cohort_id = p_cohort_id
       AND enrolment_id = p_enrolment_id
       AND membership_status = 'active';

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        publication_id, cohort_id, enrolment_id, action, details
    )
    VALUES (
        v_cohort.organization_id, v_cohort.church_id, v_actor_id,
        v_learner_user_id, v_cohort.publication_id, p_cohort_id,
        p_enrolment_id, 'cohort_enrolment_removed', '{}'::jsonb
    );

    RETURN pg_catalog.jsonb_build_object('status', 'removed');
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_cohorts(
    p_church_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_is_manager boolean;
    v_result jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose a branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS branch
     WHERE branch.church_id = p_church_id;

    IF NOT FOUND OR NOT private.discipleship_user_is_eligible_branch_member(
        v_actor_id, v_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'You are not an eligible member of this branch.'
            USING ERRCODE = '42501';
    END IF;

    v_is_manager := private.discipleship_user_can_manage_branch(
        v_actor_id, v_organization_id, p_church_id
    );

    IF NOT v_is_manager AND NOT EXISTS (
        SELECT 1
        FROM private.discipleship_cohort_facilitators AS facilitator
        JOIN private.discipleship_cohorts AS cohort
          ON cohort.id = facilitator.cohort_id
         AND cohort.organization_id = facilitator.organization_id
         AND cohort.church_id = facilitator.church_id
        WHERE facilitator.facilitator_user_id = v_actor_id
          AND facilitator.organization_id = v_organization_id
          AND facilitator.church_id = p_church_id
          AND facilitator.assignment_status = 'active'
          AND facilitator.revoked_at IS NULL
    ) THEN
        RAISE EXCEPTION 'You are not assigned to facilitate a cohort in this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'cohort_id', cohort.id,
                'name', cohort.name,
                'description', cohort.description,
                'status', cohort.cohort_status,
                'publication_id', publication.id,
                'course_title', version.course_title,
                'version_number', version.version_number,
                'group_id', cohort.group_id,
                'group_name', group_record.name,
                'starts_at', cohort.starts_at,
                'ends_at', cohort.ends_at,
                'active_learner_count', (
                    SELECT pg_catalog.count(*)::integer
                    FROM private.discipleship_cohort_enrolments AS link
                    JOIN private.discipleship_enrolments AS enrolment
                      ON enrolment.id = link.enrolment_id
                     AND enrolment.organization_id = link.organization_id
                     AND enrolment.church_id = link.church_id
                    WHERE link.cohort_id = cohort.id
                      AND link.membership_status = 'active'
                      AND enrolment.enrolment_status IN ('active', 'completed')
                      AND private.discipleship_user_is_eligible_branch_member(
                            enrolment.learner_user_id, cohort.organization_id, cohort.church_id
                      )
                ),
                'active_facilitator_count', (
                    SELECT pg_catalog.count(*)::integer
                    FROM private.discipleship_cohort_facilitators AS facilitator
                    WHERE facilitator.cohort_id = cohort.id
                      AND facilitator.assignment_status = 'active'
                      AND facilitator.revoked_at IS NULL
                      AND private.discipleship_user_is_eligible_branch_member(
                            facilitator.facilitator_user_id, cohort.organization_id, cohort.church_id
                      )
                )
            )
            ORDER BY cohort.starts_at NULLS LAST, cohort.name, cohort.id
        ),
        '[]'::jsonb
    )
      INTO v_result
      FROM private.discipleship_cohorts AS cohort
      JOIN private.discipleship_branch_publications AS publication
        ON publication.id = cohort.publication_id
       AND publication.organization_id = cohort.organization_id
       AND publication.church_id = cohort.church_id
      JOIN private.discipleship_course_versions AS version
        ON version.id = publication.course_version_id
       AND version.organization_id = publication.organization_id
       AND version.curriculum_id = publication.curriculum_id
      LEFT JOIN public.groups AS group_record
        ON group_record.id = cohort.group_id
       AND group_record.church_id = cohort.church_id
     WHERE cohort.organization_id = v_organization_id
       AND cohort.church_id = p_church_id
       AND (
            v_is_manager
            OR EXISTS (
                SELECT 1
                FROM private.discipleship_cohort_facilitators AS facilitator
                WHERE facilitator.cohort_id = cohort.id
                  AND facilitator.facilitator_user_id = v_actor_id
                  AND facilitator.assignment_status = 'active'
                  AND facilitator.revoked_at IS NULL
            )
       );

    RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_my_discipleship_cohort(
    p_cohort_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_cohort record;
    v_result jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_cohort_id IS NULL
       OR NOT private.discipleship_user_can_access_cohort(v_actor_id, p_cohort_id) THEN
        RAISE EXCEPTION 'You are not authorized to view this cohort.'
            USING ERRCODE = '42501';
    END IF;

    SELECT cohort.id, cohort.organization_id, cohort.church_id, cohort.publication_id,
           cohort.name, cohort.description, cohort.cohort_status, cohort.group_id,
           cohort.starts_at, cohort.ends_at, publication.curriculum_id,
           version.course_title, version.version_number, version.content
      INTO v_cohort
      FROM private.discipleship_cohorts AS cohort
      JOIN private.discipleship_branch_publications AS publication
        ON publication.id = cohort.publication_id
       AND publication.organization_id = cohort.organization_id
       AND publication.church_id = cohort.church_id
      JOIN private.discipleship_course_versions AS version
        ON version.id = publication.course_version_id
       AND version.organization_id = publication.organization_id
       AND version.curriculum_id = publication.curriculum_id
     WHERE cohort.id = p_cohort_id;

    SELECT pg_catalog.jsonb_build_object(
        'cohort_id', v_cohort.id,
        'organization_id', v_cohort.organization_id,
        'church_id', v_cohort.church_id,
        'publication_id', v_cohort.publication_id,
        'name', v_cohort.name,
        'description', v_cohort.description,
        'status', v_cohort.cohort_status,
        'group_id', v_cohort.group_id,
        'starts_at', v_cohort.starts_at,
        'ends_at', v_cohort.ends_at,
        'course_title', v_cohort.course_title,
        'version_number', v_cohort.version_number,
        'modules', v_cohort.content->'modules',
        'facilitators', COALESCE((
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'user_id', facilitator.facilitator_user_id,
                    'display_name', COALESCE(
                        NULLIF(pg_catalog.btrim(profile.display_name), ''),
                        NULLIF(pg_catalog.btrim(profile.full_name), ''),
                        'Member'
                    )
                )
                ORDER BY COALESCE(
                    NULLIF(pg_catalog.btrim(profile.display_name), ''),
                    NULLIF(pg_catalog.btrim(profile.full_name), ''),
                    'Member'
                )
            )
            FROM private.discipleship_cohort_facilitators AS facilitator
            JOIN public.profiles AS profile
              ON profile.id = facilitator.facilitator_user_id
            WHERE facilitator.cohort_id = v_cohort.id
              AND facilitator.assignment_status = 'active'
              AND facilitator.revoked_at IS NULL
              AND private.discipleship_user_is_eligible_branch_member(
                    facilitator.facilitator_user_id, v_cohort.organization_id, v_cohort.church_id
              )
        ), '[]'::jsonb),
        'learners', COALESCE((
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'enrolment_id', enrolment.id,
                    'user_id', enrolment.learner_user_id,
                    'display_name', COALESCE(
                        NULLIF(pg_catalog.btrim(profile.display_name), ''),
                        NULLIF(pg_catalog.btrim(profile.full_name), ''),
                        'Member'
                    ),
                    'enrolment_status', enrolment.enrolment_status,
                    'completed_lesson_count', progress.completed_count,
                    'lesson_count', lesson_total.lesson_count,
                    'progress_percent', CASE
                        WHEN lesson_total.lesson_count = 0 THEN 0
                        ELSE pg_catalog.floor(100.0 * progress.completed_count / lesson_total.lesson_count)::integer
                    END
                )
                ORDER BY COALESCE(
                    NULLIF(pg_catalog.btrim(profile.display_name), ''),
                    NULLIF(pg_catalog.btrim(profile.full_name), ''),
                    'Member'
                )
            )
            FROM private.discipleship_cohort_enrolments AS link
            JOIN private.discipleship_enrolments AS enrolment
              ON enrolment.id = link.enrolment_id
             AND enrolment.organization_id = link.organization_id
             AND enrolment.church_id = link.church_id
            JOIN public.profiles AS profile
              ON profile.id = enrolment.learner_user_id
            CROSS JOIN LATERAL (
                SELECT (
                    SELECT pg_catalog.count(*)::integer
                    FROM pg_catalog.jsonb_array_elements(v_cohort.content->'modules') AS module(value)
                    CROSS JOIN LATERAL pg_catalog.jsonb_array_elements(module.value->'lessons') AS lesson(value)
                ) AS lesson_count
            ) AS lesson_total
            CROSS JOIN LATERAL (
                SELECT pg_catalog.count(*)::integer AS completed_count
                FROM private.discipleship_lesson_progress AS progress
                WHERE progress.enrolment_id = enrolment.id
                  AND progress.progress_status = 'completed'
            ) AS progress
            WHERE link.cohort_id = v_cohort.id
              AND link.membership_status = 'active'
              AND enrolment.enrolment_status IN ('active', 'completed')
              AND profile.status = 'active'
              AND COALESCE(profile.is_blocked, false) IS FALSE
              AND private.discipleship_user_is_eligible_branch_member(
                    enrolment.learner_user_id, v_cohort.organization_id, v_cohort.church_id
              )
        ), '[]'::jsonb)
    )
      INTO v_result;

    RETURN v_result;
END;
$function$;

-- Expose only the narrowly scoped RPCs; all underlying tables/helpers remain
-- private and ungranted to browser roles.
ALTER FUNCTION public.list_my_discipleship_admin_options() OWNER TO postgres;
ALTER FUNCTION public.list_my_discipleship_curricula(uuid) OWNER TO postgres;
ALTER FUNCTION public.create_my_discipleship_curriculum(uuid,text,text) OWNER TO postgres;
ALTER FUNCTION public.create_my_discipleship_course_version(uuid,text,text,jsonb) OWNER TO postgres;
ALTER FUNCTION public.set_my_discipleship_curriculum_status(uuid,text) OWNER TO postgres;
ALTER FUNCTION public.list_my_branch_discipleship_courses(uuid) OWNER TO postgres;
ALTER FUNCTION public.create_my_discipleship_branch_publication(uuid,uuid,uuid) OWNER TO postgres;
ALTER FUNCTION public.publish_my_discipleship_branch_course(uuid) OWNER TO postgres;
ALTER FUNCTION public.archive_my_discipleship_branch_course(uuid) OWNER TO postgres;
ALTER FUNCTION public.create_my_discipleship_cohort(uuid,text,text,uuid,timestamptz,timestamptz) OWNER TO postgres;
ALTER FUNCTION public.set_my_discipleship_cohort_status(uuid,text) OWNER TO postgres;
ALTER FUNCTION public.assign_my_discipleship_cohort_facilitator(uuid,uuid) OWNER TO postgres;
ALTER FUNCTION public.revoke_my_discipleship_cohort_facilitator(uuid,uuid) OWNER TO postgres;
ALTER FUNCTION public.list_my_branch_discipleship_enrolment_candidates(uuid) OWNER TO postgres;
ALTER FUNCTION public.add_my_discipleship_cohort_enrolment(uuid,uuid) OWNER TO postgres;
ALTER FUNCTION public.remove_my_discipleship_cohort_enrolment(uuid,uuid) OWNER TO postgres;
ALTER FUNCTION public.list_my_discipleship_cohorts(uuid) OWNER TO postgres;
ALTER FUNCTION public.get_my_discipleship_cohort(uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.list_my_discipleship_admin_options()
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.list_my_discipleship_curricula(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.create_my_discipleship_curriculum(uuid,text,text)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.create_my_discipleship_course_version(uuid,text,text,jsonb)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.set_my_discipleship_curriculum_status(uuid,text)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.list_my_branch_discipleship_courses(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.create_my_discipleship_branch_publication(uuid,uuid,uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.publish_my_discipleship_branch_course(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.archive_my_discipleship_branch_course(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.create_my_discipleship_cohort(uuid,text,text,uuid,timestamptz,timestamptz)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.set_my_discipleship_cohort_status(uuid,text)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.assign_my_discipleship_cohort_facilitator(uuid,uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.revoke_my_discipleship_cohort_facilitator(uuid,uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.list_my_branch_discipleship_enrolment_candidates(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.add_my_discipleship_cohort_enrolment(uuid,uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.remove_my_discipleship_cohort_enrolment(uuid,uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.list_my_discipleship_cohorts(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.get_my_discipleship_cohort(uuid)
    FROM PUBLIC, anon, service_role;

GRANT EXECUTE ON FUNCTION public.list_my_discipleship_admin_options() TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_curricula(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_my_discipleship_curriculum(uuid,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_my_discipleship_course_version(uuid,text,text,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_my_discipleship_curriculum_status(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_branch_discipleship_courses(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_my_discipleship_branch_publication(uuid,uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.publish_my_discipleship_branch_course(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.archive_my_discipleship_branch_course(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_my_discipleship_cohort(uuid,text,text,uuid,timestamptz,timestamptz) TO authenticated;
GRANT EXECUTE ON FUNCTION public.set_my_discipleship_cohort_status(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.assign_my_discipleship_cohort_facilitator(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.revoke_my_discipleship_cohort_facilitator(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_branch_discipleship_enrolment_candidates(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.add_my_discipleship_cohort_enrolment(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.remove_my_discipleship_cohort_enrolment(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_cohorts(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_discipleship_cohort(uuid) TO authenticated;

COMMENT ON FUNCTION public.list_my_discipleship_admin_options() IS
    'P4.2 returns organization curriculum scopes and explicitly delegated branch administration scopes only; exposes basic member names for eligible facilitator assignment, not emails or private member records.';
COMMENT ON FUNCTION public.list_my_discipleship_curricula(uuid) IS
    'P4.2 organization Owner/Administrator curriculum catalogue; learner records are not included.';
COMMENT ON FUNCTION public.create_my_discipleship_curriculum(uuid,text,text) IS
    'P4.2 creates an organization-owned curriculum template through current Owner/Administrator membership and appends audit evidence.';
COMMENT ON FUNCTION public.create_my_discipleship_course_version(uuid,text,text,jsonb) IS
    'P4.2 appends an immutable validated course version to an organization curriculum.';
COMMENT ON FUNCTION public.create_my_discipleship_branch_publication(uuid,uuid,uuid) IS
    'P4.2 creates a draft branch publication only for an exact branch managed by an active Branch Admin or Discipleship Coordinator.';
COMMENT ON FUNCTION public.create_my_discipleship_cohort(uuid,text,text,uuid,timestamptz,timestamptz) IS
    'P4.2 creates a branch-scoped cohort attached to a published course; optional Small Group linkage is validated against the same branch.';
COMMENT ON FUNCTION public.get_my_discipleship_cohort(uuid) IS
    'P4.2 returns cohort details and only the learners explicitly linked to an accessible cohort. Facilitators see only cohorts assigned to them and only the minimum learner roster/progress needed to facilitate.';

COMMIT;
