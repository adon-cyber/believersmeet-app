-- P4.3-A: consent-gated, assignment-scoped discipleship mentorship.
-- No mentor can read learner information before mentor acceptance AND
-- explicit learner consent. All reads recheck both parties' current branch
-- eligibility and the exact active consent record.
-- Candidate only; do not apply to Staging or Production before release review.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $p43a_preflight$
BEGIN
    IF to_regclass('private.discipleship_enrolments') IS NULL
       OR to_regclass('private.discipleship_course_versions') IS NULL
       OR to_regclass('private.discipleship_lesson_progress') IS NULL
       OR to_regclass('private.discipleship_audit_events') IS NULL
       OR to_regprocedure('private.discipleship_user_is_eligible_branch_member(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('private.discipleship_user_can_manage_branch(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('private.discipleship_course_lesson_count(jsonb)') IS NULL THEN
        RAISE EXCEPTION 'P4.3-A requires the complete M2/P3/P4.0–P4.2 Academy foundation.';
    END IF;
END;
$p43a_preflight$;

CREATE TABLE private.discipleship_mentor_assignments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    publication_id uuid NOT NULL,
    learner_user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    mentor_user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    assignment_status text NOT NULL DEFAULT 'proposed'
        CHECK (assignment_status IN (
            'proposed', 'mentor_accepted', 'active', 'declined', 'ended', 'revoked'
        )),
    proposed_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    proposal_reason text NOT NULL
        CHECK (pg_catalog.char_length(pg_catalog.btrim(proposal_reason)) BETWEEN 10 AND 500),
    proposed_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    accepted_at timestamptz,
    consented_at timestamptz,
    consent_version integer NOT NULL DEFAULT 0
        CHECK (consent_version IN (0, 1)),
    closed_at timestamptz,
    closed_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    close_reason text
        CHECK (close_reason IS NULL OR pg_catalog.char_length(close_reason) <= 500),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_mentor_assignments_branch_fkey
        FOREIGN KEY (organization_id, church_id)
        REFERENCES public.church_organization_branches (organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_mentor_assignments_publication_fkey
        FOREIGN KEY (organization_id, church_id, publication_id)
        REFERENCES private.discipleship_branch_publications (organization_id, church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_mentor_assignments_org_branch_id_key
        UNIQUE (organization_id, church_id, id),
    CONSTRAINT discipleship_mentor_assignments_distinct_people_chk
        CHECK (learner_user_id <> mentor_user_id),
    CONSTRAINT discipleship_mentor_assignments_lifecycle_chk
        CHECK (
            (
                assignment_status = 'proposed'
                AND accepted_at IS NULL
                AND consented_at IS NULL
                AND consent_version = 0
                AND closed_at IS NULL
            )
            OR (
                assignment_status = 'mentor_accepted'
                AND accepted_at IS NOT NULL
                AND consented_at IS NULL
                AND consent_version = 0
                AND closed_at IS NULL
            )
            OR (
                assignment_status = 'active'
                AND accepted_at IS NOT NULL
                AND consented_at IS NOT NULL
                AND consent_version = 1
                AND closed_at IS NULL
            )
            OR (
                assignment_status IN ('declined', 'ended', 'revoked')
                AND closed_at IS NOT NULL
            )
        )
);

CREATE UNIQUE INDEX discipleship_mentor_assignments_one_open_pair_idx
    ON private.discipleship_mentor_assignments
        (organization_id, church_id, publication_id, learner_user_id, mentor_user_id)
    WHERE assignment_status IN ('proposed', 'mentor_accepted', 'active');

CREATE INDEX discipleship_mentor_assignments_learner_idx
    ON private.discipleship_mentor_assignments
        (learner_user_id, church_id, assignment_status, proposed_at DESC);

CREATE INDEX discipleship_mentor_assignments_mentor_idx
    ON private.discipleship_mentor_assignments
        (mentor_user_id, church_id, assignment_status, proposed_at DESC);

CREATE TABLE private.discipleship_mentor_consent_events (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    assignment_id uuid NOT NULL,
    actor_user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    consent_version integer NOT NULL CHECK (consent_version = 1),
    event_type text NOT NULL CHECK (event_type IN ('granted', 'revoked')),
    scopes text[] NOT NULL DEFAULT ARRAY[]::text[],
    reason text
        CHECK (reason IS NULL OR pg_catalog.char_length(reason) <= 500),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_mentor_consent_events_assignment_fkey
        FOREIGN KEY (organization_id, church_id, assignment_id)
        REFERENCES private.discipleship_mentor_assignments
            (organization_id, church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_mentor_consent_events_scopes_chk
        CHECK (
            (
                event_type = 'granted'
                AND pg_catalog.cardinality(scopes) BETWEEN 1 AND 2
                AND scopes <@ ARRAY['course_summary', 'lesson_progress_summary']::text[]
            )
            OR (event_type = 'revoked' AND pg_catalog.cardinality(scopes) = 0)
        )
);

CREATE UNIQUE INDEX discipleship_mentor_consent_one_grant_idx
    ON private.discipleship_mentor_consent_events (assignment_id)
    WHERE event_type = 'granted';

CREATE UNIQUE INDEX discipleship_mentor_consent_one_revoke_idx
    ON private.discipleship_mentor_consent_events (assignment_id)
    WHERE event_type = 'revoked';

CREATE INDEX discipleship_mentor_consent_assignment_created_idx
    ON private.discipleship_mentor_consent_events
        (organization_id, church_id, assignment_id, created_at DESC);

ALTER TABLE private.discipleship_mentor_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_mentor_consent_events ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
    private.discipleship_mentor_assignments,
    private.discipleship_mentor_consent_events
FROM PUBLIC, anon, authenticated, service_role;

-- Consent evidence is append-only. Revocation is a new event, never an edit
-- or deletion of the learner's original grant.
CREATE OR REPLACE FUNCTION private.prevent_discipleship_mentor_consent_event_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Mentorship consent evidence is append-only; record a new event instead.'
        USING ERRCODE = '55000';
END;
$function$;

ALTER FUNCTION private.prevent_discipleship_mentor_consent_event_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.prevent_discipleship_mentor_consent_event_mutation()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER discipleship_mentor_consent_events_immutable
BEFORE UPDATE OR DELETE ON private.discipleship_mentor_consent_events
FOR EACH ROW
EXECUTE FUNCTION private.prevent_discipleship_mentor_consent_event_mutation();

-- Expand the action constraint while preserving every P4.0–P4.2-B action.
ALTER TABLE private.discipleship_audit_events
    DROP CONSTRAINT IF EXISTS discipleship_audit_events_action_check;

ALTER TABLE private.discipleship_audit_events
    ADD CONSTRAINT discipleship_audit_events_action_check
    CHECK (action IN (
        'coordinator_granted',
        'coordinator_suspended',
        'coordinator_reactivated',
        'coordinator_revoked',
        'curriculum_created',
        'curriculum_activated',
        'curriculum_archived',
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
        'mentor_assignment_ended',
        'certificate_issued',
        'certificate_revoked',
        'cohort_created',
        'cohort_closed',
        'cohort_facilitator_assigned',
        'cohort_facilitator_revoked',
        'cohort_joined',
        'cohort_left',
        'cohort_group_unlinked'
    ));

CREATE OR REPLACE FUNCTION private.discipleship_mentor_assignment_has_current_consent(
    p_assignment_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT EXISTS (
        SELECT 1
          FROM private.discipleship_mentor_consent_events AS consent
         WHERE consent.assignment_id = p_assignment_id
           AND consent.event_type = 'granted'
           AND NOT EXISTS (
                SELECT 1
                  FROM private.discipleship_mentor_consent_events AS revoked
                 WHERE revoked.assignment_id = consent.assignment_id
                   AND revoked.event_type = 'revoked'
           )
    );
$function$;

CREATE OR REPLACE FUNCTION private.discipleship_user_can_view_mentored_learner(
    p_mentor_user_id uuid,
    p_assignment_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT p_mentor_user_id IS NOT NULL
       AND p_assignment_id IS NOT NULL
       AND EXISTS (
            SELECT 1
              FROM private.discipleship_mentor_assignments AS assignment
              JOIN private.discipleship_mentor_consent_events AS consent
                ON consent.organization_id = assignment.organization_id
               AND consent.church_id = assignment.church_id
               AND consent.assignment_id = assignment.id
               AND consent.event_type = 'granted'
             WHERE assignment.id = p_assignment_id
               AND assignment.mentor_user_id = p_mentor_user_id
               AND assignment.assignment_status = 'active'
               AND NOT EXISTS (
                    SELECT 1
                      FROM private.discipleship_mentor_consent_events AS revoked
                     WHERE revoked.assignment_id = assignment.id
                       AND revoked.event_type = 'revoked'
               )
               AND consent.scopes @> ARRAY['course_summary']::text[]
               AND private.discipleship_user_is_eligible_branch_member(
                    assignment.mentor_user_id,
                    assignment.organization_id,
                    assignment.church_id
               )
               AND private.discipleship_user_is_eligible_branch_member(
                    assignment.learner_user_id,
                    assignment.organization_id,
                    assignment.church_id
               )
       );
$function$;

ALTER FUNCTION private.discipleship_mentor_assignment_has_current_consent(uuid) OWNER TO postgres;
ALTER FUNCTION private.discipleship_user_can_view_mentored_learner(uuid,uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION private.discipleship_mentor_assignment_has_current_consent(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.discipleship_user_can_view_mentored_learner(uuid,uuid)
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_mentor_candidates(p_church_id uuid)
RETURNS TABLE(user_id uuid, display_name text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select an active branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS branch
      JOIN public.churches AS church ON church.id = branch.church_id
     WHERE branch.church_id = p_church_id
       AND branch.branch_status = 'approved'
       AND church.status = 'approved';

    IF NOT FOUND OR NOT private.discipleship_user_can_manage_branch(
        v_actor_id, v_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'Only an authorized Academy manager may propose mentorship in this branch.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT profile.id,
           COALESCE(
               NULLIF(profile.display_name, ''),
               NULLIF(profile.full_name, ''),
               'Member'
           ) AS display_name
      FROM public.profiles AS profile
     WHERE profile.role IS DISTINCT FROM 'super_admin'
       AND private.discipleship_user_is_eligible_branch_member(
            profile.id, v_organization_id, p_church_id
       )
     ORDER BY display_name, profile.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_mentor_course_options(p_church_id uuid)
RETURNS TABLE(publication_id uuid, course_title text, version_number integer)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select an active branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.organization_id INTO v_organization_id
      FROM public.church_organization_branches AS branch
      JOIN public.churches AS church ON church.id = branch.church_id
     WHERE branch.church_id = p_church_id
       AND branch.branch_status = 'approved'
       AND church.status = 'approved';

    IF NOT FOUND OR NOT private.discipleship_user_can_manage_branch(
        v_actor_id, v_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'Only an authorized Academy manager can propose course-specific mentorship in this branch.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT DISTINCT publication.id,
           course_version.course_title,
           course_version.version_number
      FROM private.discipleship_enrolments AS enrolment
      JOIN private.discipleship_branch_publications AS publication
        ON publication.id = enrolment.publication_id
       AND publication.organization_id = enrolment.organization_id
       AND publication.church_id = enrolment.church_id
      JOIN private.discipleship_course_versions AS course_version
        ON course_version.id = publication.course_version_id
       AND course_version.organization_id = publication.organization_id
       AND course_version.curriculum_id = publication.curriculum_id
     WHERE enrolment.organization_id = v_organization_id
       AND enrolment.church_id = p_church_id
       AND enrolment.enrolment_status IN ('active', 'completed')
     ORDER BY course_version.course_title, course_version.version_number DESC, publication.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_mentor_learner_candidates(p_publication_id uuid)
RETURNS TABLE(user_id uuid, display_name text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_publication private.discipleship_branch_publications%ROWTYPE;
BEGIN
    SELECT publication.* INTO v_publication
      FROM private.discipleship_branch_publications AS publication
     WHERE publication.id = p_publication_id;

    IF NOT FOUND OR v_actor_id IS NULL
       OR NOT private.discipleship_user_can_manage_branch(
            v_actor_id, v_publication.organization_id, v_publication.church_id
       ) THEN
        RAISE EXCEPTION 'You are not authorized to select mentorship learners for this course.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT DISTINCT learner.id,
           COALESCE(NULLIF(learner.display_name, ''),
                    NULLIF(learner.full_name, ''), 'Member') AS display_name
      FROM private.discipleship_enrolments AS enrolment
      JOIN public.profiles AS learner ON learner.id = enrolment.learner_user_id
     WHERE enrolment.organization_id = v_publication.organization_id
       AND enrolment.church_id = v_publication.church_id
       AND enrolment.publication_id = p_publication_id
       AND enrolment.enrolment_status IN ('active', 'completed')
       AND private.discipleship_user_is_eligible_branch_member(
            learner.id, v_publication.organization_id, v_publication.church_id
       )
     ORDER BY display_name, learner.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.propose_my_discipleship_mentorship(
    p_church_id uuid,
    p_publication_id uuid,
    p_learner_user_id uuid,
    p_mentor_user_id uuid,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_assignment_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL OR p_publication_id IS NULL
       OR p_learner_user_id IS NULL OR p_mentor_user_id IS NULL
       OR p_reason IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_reason)) NOT BETWEEN 10 AND 500
       OR p_learner_user_id = p_mentor_user_id THEN
        RAISE EXCEPTION 'Choose two different people and provide a reason of 10 to 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT branch.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS branch
      JOIN public.churches AS church ON church.id = branch.church_id
     WHERE branch.church_id = p_church_id
       AND branch.branch_status = 'approved'
       AND church.status = 'approved';

    IF NOT FOUND OR NOT private.discipleship_user_can_manage_branch(
        v_actor_id, v_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'Only an authorized Academy manager may propose mentorship in this branch.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT private.discipleship_user_is_eligible_branch_member(
            p_learner_user_id, v_organization_id, p_church_id
       )
       OR NOT private.discipleship_user_is_eligible_branch_member(
            p_mentor_user_id, v_organization_id, p_church_id
       ) THEN
        RAISE EXCEPTION 'The learner and proposed mentor must both be current eligible members of this exact branch.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM private.discipleship_enrolments AS enrolment
          JOIN private.discipleship_branch_publications AS publication
            ON publication.id = enrolment.publication_id
           AND publication.organization_id = enrolment.organization_id
           AND publication.church_id = enrolment.church_id
         WHERE enrolment.organization_id = v_organization_id
           AND enrolment.church_id = p_church_id
           AND enrolment.publication_id = p_publication_id
           AND enrolment.learner_user_id = p_learner_user_id
           AND enrolment.enrolment_status IN ('active', 'completed')
    ) THEN
        RAISE EXCEPTION 'The selected learner must have an active or completed enrolment in this exact published course version.'
            USING ERRCODE = '55000';
    END IF;

    INSERT INTO private.discipleship_mentor_assignments (
        organization_id, church_id, publication_id, learner_user_id, mentor_user_id,
        proposed_by, proposal_reason
    )
    VALUES (
        v_organization_id, p_church_id, p_publication_id, p_learner_user_id,
        p_mentor_user_id, v_actor_id, pg_catalog.btrim(p_reason)
    )
    RETURNING id INTO v_assignment_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        action, details
    )
    VALUES (
        v_organization_id, p_church_id, v_actor_id, p_mentor_user_id,
        'mentor_assigned',
        pg_catalog.jsonb_build_object(
            'assignment_id', v_assignment_id,
            'learner_user_id', p_learner_user_id,
            'publication_id', p_publication_id,
            'proposal_reason', pg_catalog.btrim(p_reason),
            'consent_required', true
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'proposed',
        'assignment_id', v_assignment_id
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.accept_my_discipleship_mentorship(p_assignment_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_assignment private.discipleship_mentor_assignments%ROWTYPE;
BEGIN
    IF v_actor_id IS NULL OR p_assignment_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to accept a mentorship proposal.'
            USING ERRCODE = '42501';
    END IF;

    SELECT assignment.* INTO v_assignment
      FROM private.discipleship_mentor_assignments AS assignment
     WHERE assignment.id = p_assignment_id
     FOR UPDATE;

    IF NOT FOUND OR v_assignment.mentor_user_id <> v_actor_id
       OR v_assignment.assignment_status <> 'proposed'
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_assignment.mentor_user_id,
            v_assignment.organization_id,
            v_assignment.church_id
       )
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_assignment.learner_user_id,
            v_assignment.organization_id,
            v_assignment.church_id
       ) THEN
        RAISE EXCEPTION 'This mentorship proposal is unavailable or no longer eligible.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE private.discipleship_mentor_assignments
       SET assignment_status = 'mentor_accepted',
           accepted_at = pg_catalog.statement_timestamp(),
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_assignment_id;

    RETURN pg_catalog.jsonb_build_object('status', 'mentor_accepted');
END;
$function$;

CREATE OR REPLACE FUNCTION public.decline_my_discipleship_mentorship(p_assignment_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_assignment private.discipleship_mentor_assignments%ROWTYPE;
BEGIN
    IF v_actor_id IS NULL OR p_assignment_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to decline a mentorship proposal.'
            USING ERRCODE = '42501';
    END IF;

    SELECT assignment.* INTO v_assignment
      FROM private.discipleship_mentor_assignments AS assignment
     WHERE assignment.id = p_assignment_id
     FOR UPDATE;

    IF NOT FOUND OR v_assignment.mentor_user_id <> v_actor_id
       OR v_assignment.assignment_status <> 'proposed' THEN
        RAISE EXCEPTION 'This mentorship proposal is not available to your account.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE private.discipleship_mentor_assignments
       SET assignment_status = 'declined',
           closed_at = pg_catalog.statement_timestamp(),
           closed_by = v_actor_id,
           close_reason = 'Declined by proposed mentor.',
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_assignment_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        action, details
    )
    VALUES (
        v_assignment.organization_id, v_assignment.church_id,
        v_actor_id, v_assignment.learner_user_id,
        'mentor_assignment_ended',
        pg_catalog.jsonb_build_object(
            'assignment_id', p_assignment_id,
            'outcome', 'declined'
        )
    );

    RETURN pg_catalog.jsonb_build_object('status', 'declined');
END;
$function$;

CREATE OR REPLACE FUNCTION public.grant_my_discipleship_mentorship_consent(
    p_assignment_id uuid,
    p_scopes text[]
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_assignment private.discipleship_mentor_assignments%ROWTYPE;
    v_scope_count integer;
BEGIN
    IF v_actor_id IS NULL OR p_assignment_id IS NULL OR p_scopes IS NULL
       OR pg_catalog.cardinality(p_scopes) NOT BETWEEN 1 AND 2
       OR NOT (p_scopes <@ ARRAY['course_summary', 'lesson_progress_summary']::text[])
       OR NOT ('course_summary' = ANY(p_scopes))
       OR EXISTS (
            SELECT 1
              FROM pg_catalog.unnest(p_scopes) AS scope(value)
             GROUP BY scope.value
            HAVING pg_catalog.count(*) > 1
       ) THEN
        RAISE EXCEPTION 'Choose course summary and, optionally, lesson progress summary.'
            USING ERRCODE = '22023';
    END IF;

    SELECT assignment.* INTO v_assignment
      FROM private.discipleship_mentor_assignments AS assignment
     WHERE assignment.id = p_assignment_id
     FOR UPDATE;

    IF NOT FOUND OR v_assignment.learner_user_id <> v_actor_id
       OR v_assignment.assignment_status <> 'mentor_accepted'
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_assignment.learner_user_id,
            v_assignment.organization_id,
            v_assignment.church_id
       )
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_assignment.mentor_user_id,
            v_assignment.organization_id,
            v_assignment.church_id
       ) THEN
        RAISE EXCEPTION 'This mentorship proposal is unavailable or no longer eligible for consent.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.discipleship_mentor_consent_events (
        organization_id, church_id, assignment_id, actor_user_id,
        consent_version, event_type, scopes
    )
    VALUES (
        v_assignment.organization_id, v_assignment.church_id,
        v_assignment.id, v_actor_id, 1, 'granted', p_scopes
    );

    UPDATE private.discipleship_mentor_assignments
       SET assignment_status = 'active',
           consent_version = 1,
           consented_at = pg_catalog.statement_timestamp(),
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_assignment_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        action, details
    )
    VALUES (
        v_assignment.organization_id, v_assignment.church_id,
        v_actor_id, v_assignment.mentor_user_id,
        'mentor_consent_granted',
        pg_catalog.jsonb_build_object(
            'assignment_id', v_assignment.id,
            'consent_version', 1,
            'scopes', p_scopes
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'active',
        'consent_version', 1
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.revoke_my_discipleship_mentorship_consent(
    p_assignment_id uuid,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_assignment private.discipleship_mentor_assignments%ROWTYPE;
BEGIN
    IF v_actor_id IS NULL OR p_assignment_id IS NULL
       OR p_reason IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_reason)) NOT BETWEEN 5 AND 500 THEN
        RAISE EXCEPTION 'Provide a reason of 5 to 500 characters to revoke mentorship consent.'
            USING ERRCODE = '22023';
    END IF;

    SELECT assignment.* INTO v_assignment
      FROM private.discipleship_mentor_assignments AS assignment
     WHERE assignment.id = p_assignment_id
     FOR UPDATE;

    IF NOT FOUND OR v_assignment.learner_user_id <> v_actor_id
       OR v_assignment.assignment_status <> 'active' THEN
        RAISE EXCEPTION 'Only the learner can revoke consent for their active mentorship.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.discipleship_mentor_consent_events (
        organization_id, church_id, assignment_id, actor_user_id,
        consent_version, event_type, scopes, reason
    )
    VALUES (
        v_assignment.organization_id, v_assignment.church_id,
        v_assignment.id, v_actor_id, v_assignment.consent_version,
        'revoked', ARRAY[]::text[], pg_catalog.btrim(p_reason)
    );

    UPDATE private.discipleship_mentor_assignments
       SET assignment_status = 'revoked',
           closed_at = pg_catalog.statement_timestamp(),
           closed_by = v_actor_id,
           close_reason = pg_catalog.btrim(p_reason),
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_assignment_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        action, details
    )
    VALUES (
        v_assignment.organization_id, v_assignment.church_id,
        v_actor_id, v_assignment.mentor_user_id,
        'mentor_consent_revoked',
        pg_catalog.jsonb_build_object(
            'assignment_id', v_assignment.id,
            'consent_version', v_assignment.consent_version,
            'reason', pg_catalog.btrim(p_reason)
        )
    );

    RETURN pg_catalog.jsonb_build_object('status', 'revoked');
END;
$function$;

CREATE OR REPLACE FUNCTION public.end_my_discipleship_mentorship(
    p_assignment_id uuid,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_assignment private.discipleship_mentor_assignments%ROWTYPE;
BEGIN
    IF v_actor_id IS NULL OR p_assignment_id IS NULL
       OR p_reason IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_reason)) NOT BETWEEN 5 AND 500 THEN
        RAISE EXCEPTION 'Provide a reason of 5 to 500 characters to end a mentorship.'
            USING ERRCODE = '22023';
    END IF;

    SELECT assignment.* INTO v_assignment
      FROM private.discipleship_mentor_assignments AS assignment
     WHERE assignment.id = p_assignment_id
     FOR UPDATE;

    IF NOT FOUND
       OR (v_assignment.learner_user_id <> v_actor_id
           AND v_assignment.mentor_user_id <> v_actor_id)
       OR v_assignment.assignment_status NOT IN ('proposed', 'mentor_accepted', 'active') THEN
        RAISE EXCEPTION 'This mentorship is not available to your account.'
            USING ERRCODE = '42501';
    END IF;

    IF v_assignment.assignment_status = 'active' THEN
        INSERT INTO private.discipleship_mentor_consent_events (
            organization_id, church_id, assignment_id, actor_user_id,
            consent_version, event_type, scopes, reason
        )
        VALUES (
            v_assignment.organization_id, v_assignment.church_id,
            v_assignment.id, v_actor_id, v_assignment.consent_version,
            'revoked', ARRAY[]::text[], pg_catalog.btrim(p_reason)
        );
    END IF;

    UPDATE private.discipleship_mentor_assignments
       SET assignment_status = 'ended',
           closed_at = pg_catalog.statement_timestamp(),
           closed_by = v_actor_id,
           close_reason = pg_catalog.btrim(p_reason),
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_assignment_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        action, details
    )
    VALUES (
        v_assignment.organization_id, v_assignment.church_id,
        v_actor_id,
        CASE WHEN v_actor_id = v_assignment.learner_user_id
             THEN v_assignment.mentor_user_id ELSE v_assignment.learner_user_id END,
        'mentor_assignment_ended',
        pg_catalog.jsonb_build_object(
            'assignment_id', v_assignment.id,
            'reason', pg_catalog.btrim(p_reason)
        )
    );

    RETURN pg_catalog.jsonb_build_object('status', 'ended');
END;
$function$;

CREATE OR REPLACE FUNCTION public.end_my_discipleship_mentor_assignment(
    p_assignment_id uuid,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_assignment private.discipleship_mentor_assignments%ROWTYPE;
BEGIN
    IF v_actor_id IS NULL OR p_assignment_id IS NULL
       OR p_reason IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_reason)) NOT BETWEEN 5 AND 500 THEN
        RAISE EXCEPTION 'Provide a reason of 5 to 500 characters to end a mentorship assignment.'
            USING ERRCODE = '22023';
    END IF;

    SELECT assignment.* INTO v_assignment
      FROM private.discipleship_mentor_assignments AS assignment
     WHERE assignment.id = p_assignment_id
     FOR UPDATE;

    IF NOT FOUND OR NOT private.discipleship_user_can_manage_branch(
        v_actor_id, v_assignment.organization_id, v_assignment.church_id
    ) OR v_assignment.assignment_status NOT IN ('proposed', 'mentor_accepted', 'active') THEN
        RAISE EXCEPTION 'You are not authorized to end this mentorship assignment.'
            USING ERRCODE = '42501';
    END IF;

    IF v_assignment.assignment_status = 'active' THEN
        INSERT INTO private.discipleship_mentor_consent_events (
            organization_id, church_id, assignment_id, actor_user_id,
            consent_version, event_type, scopes, reason
        )
        VALUES (
            v_assignment.organization_id, v_assignment.church_id,
            v_assignment.id, v_actor_id, v_assignment.consent_version,
            'revoked', ARRAY[]::text[], pg_catalog.btrim(p_reason)
        );
    END IF;

    UPDATE private.discipleship_mentor_assignments
       SET assignment_status = 'ended',
           closed_at = pg_catalog.statement_timestamp(),
           closed_by = v_actor_id,
           close_reason = pg_catalog.btrim(p_reason),
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_assignment_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        action, details
    )
    VALUES (
        v_assignment.organization_id, v_assignment.church_id,
        v_actor_id, v_assignment.learner_user_id,
        'mentor_assignment_ended',
        pg_catalog.jsonb_build_object(
            'assignment_id', v_assignment.id,
            'reason', pg_catalog.btrim(p_reason),
            'ended_by_branch_manager', true
        )
    );

    RETURN pg_catalog.jsonb_build_object('status', 'ended');
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_mentorships(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_items jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select a branch to view your mentorship history.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'assignment_id', assignment.id,
                'my_role', CASE WHEN assignment.learner_user_id = v_actor_id
                                THEN 'learner' ELSE 'mentor' END,
                'other_person_name', COALESCE(
                    NULLIF(other_profile.display_name, ''),
                    NULLIF(other_profile.full_name, ''),
                    'Member'
                ),
                'assignment_status', assignment.assignment_status,
                'publication_id', assignment.publication_id,
                'course_title', (
                    SELECT course_version.course_title
                      FROM private.discipleship_branch_publications AS publication
                      JOIN private.discipleship_course_versions AS course_version
                        ON course_version.id = publication.course_version_id
                       AND course_version.organization_id = publication.organization_id
                       AND course_version.curriculum_id = publication.curriculum_id
                     WHERE publication.id = assignment.publication_id
                       AND publication.organization_id = assignment.organization_id
                       AND publication.church_id = assignment.church_id
                ),
                'proposed_at', assignment.proposed_at,
                'accepted_at', assignment.accepted_at,
                'consented_at', assignment.consented_at,
                'closed_at', assignment.closed_at,
                'close_reason', CASE
                    WHEN assignment.learner_user_id = v_actor_id
                      OR assignment.mentor_user_id = v_actor_id
                    THEN assignment.close_reason
                    ELSE NULL
                END,
                'has_current_access', (
                    assignment.assignment_status = 'active'
                    AND private.discipleship_user_is_eligible_branch_member(
                        assignment.learner_user_id,
                        assignment.organization_id,
                        assignment.church_id
                    )
                    AND private.discipleship_user_is_eligible_branch_member(
                        assignment.mentor_user_id,
                        assignment.organization_id,
                        assignment.church_id
                    )
                    AND private.discipleship_mentor_assignment_has_current_consent(assignment.id)
                ),
                'consent_scopes', CASE
                    WHEN assignment.learner_user_id = v_actor_id
                      OR (
                          assignment.mentor_user_id = v_actor_id
                          AND assignment.assignment_status = 'active'
                      )
                    THEN COALESCE((
                        SELECT consent.scopes
                          FROM private.discipleship_mentor_consent_events AS consent
                         WHERE consent.assignment_id = assignment.id
                           AND consent.event_type = 'granted'
                         ORDER BY consent.created_at DESC, consent.id DESC
                         LIMIT 1
                    ), ARRAY[]::text[])
                    ELSE ARRAY[]::text[]
                END
            )
            ORDER BY assignment.proposed_at DESC, assignment.id
        ),
        '[]'::jsonb
    )
      INTO v_items
      FROM private.discipleship_mentor_assignments AS assignment
      JOIN public.profiles AS other_profile
        ON other_profile.id = CASE
            WHEN assignment.learner_user_id = v_actor_id
            THEN assignment.mentor_user_id
            ELSE assignment.learner_user_id
        END
     WHERE assignment.church_id = p_church_id
       AND (assignment.learner_user_id = v_actor_id
            OR assignment.mentor_user_id = v_actor_id);

    RETURN v_items;
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_mentor_admin_workspace(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_assignments jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select an active branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS branch
      JOIN public.churches AS church ON church.id = branch.church_id
     WHERE branch.church_id = p_church_id
       AND branch.branch_status = 'approved'
       AND church.status = 'approved';

    IF NOT FOUND OR NOT private.discipleship_user_can_manage_branch(
        v_actor_id, v_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'You are not authorized to manage mentorship assignments in this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'assignment_id', assignment.id,
                'learner_user_id', assignment.learner_user_id,
                'learner_name', COALESCE(
                    NULLIF(learner.display_name, ''),
                    NULLIF(learner.full_name, ''),
                    'Member'
                ),
                'mentor_user_id', assignment.mentor_user_id,
                'mentor_name', COALESCE(
                    NULLIF(mentor.display_name, ''),
                    NULLIF(mentor.full_name, ''),
                    'Member'
                ),
                'assignment_status', assignment.assignment_status,
                'publication_id', assignment.publication_id,
                'course_title', course_version.course_title,
                'proposed_at', assignment.proposed_at,
                'accepted_at', assignment.accepted_at,
                'consented_at', assignment.consented_at,
                'has_current_eligibility', (
                    private.discipleship_user_is_eligible_branch_member(
                        assignment.learner_user_id, v_organization_id, p_church_id
                    )
                    AND private.discipleship_user_is_eligible_branch_member(
                        assignment.mentor_user_id, v_organization_id, p_church_id
                    )
                )
            )
            ORDER BY assignment.proposed_at DESC, assignment.id
        ),
        '[]'::jsonb
    )
      INTO v_assignments
      FROM private.discipleship_mentor_assignments AS assignment
      JOIN public.profiles AS learner ON learner.id = assignment.learner_user_id
      JOIN public.profiles AS mentor ON mentor.id = assignment.mentor_user_id
      JOIN private.discipleship_branch_publications AS publication
        ON publication.id = assignment.publication_id
       AND publication.organization_id = assignment.organization_id
       AND publication.church_id = assignment.church_id
      JOIN private.discipleship_course_versions AS course_version
        ON course_version.id = publication.course_version_id
       AND course_version.organization_id = publication.organization_id
       AND course_version.curriculum_id = publication.curriculum_id
     WHERE assignment.organization_id = v_organization_id
       AND assignment.church_id = p_church_id;

    RETURN pg_catalog.jsonb_build_object(
        'organization_id', v_organization_id,
        'branch_id', p_church_id,
        'assignments', v_assignments
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_mentored_learners(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_learners jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select an active branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS branch
      JOIN public.churches AS church ON church.id = branch.church_id
     WHERE branch.church_id = p_church_id
       AND branch.branch_status = 'approved'
       AND church.status = 'approved';

    IF NOT FOUND OR NOT private.discipleship_user_is_eligible_branch_member(
        v_actor_id, v_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'You are not an eligible member of this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            learner_summary.data ORDER BY learner_summary.learner_name,
                                             learner_summary.assignment_id
        ),
        '[]'::jsonb
    )
      INTO v_learners
      FROM (
            SELECT assignment.id AS assignment_id,
                   COALESCE(NULLIF(learner.display_name, ''),
                            NULLIF(learner.full_name, ''), 'Member') AS learner_name,
                   pg_catalog.jsonb_build_object(
                       'assignment_id', assignment.id,
                       'learner_display_name', COALESCE(
                           NULLIF(learner.display_name, ''),
                           NULLIF(learner.full_name, ''),
                           'Member'
                       ),
                       'consent_scopes', consent.scopes,
                       'courses', COALESCE((
                           SELECT pg_catalog.jsonb_agg(
                               pg_catalog.jsonb_build_object(
                                   'course_title', course_version.course_title,
                                   'enrolment_status', enrolment.enrolment_status,
                                   'enrolled_at', enrolment.enrolled_at,
                                   'lesson_progress', CASE
                                       WHEN consent.scopes @> ARRAY['lesson_progress_summary']::text[]
                                       THEN pg_catalog.jsonb_build_object(
                                           'total_lessons', private.discipleship_course_lesson_count(
                                               course_version.content
                                           ),
                                           'completed_lessons', (
                                               SELECT pg_catalog.count(*)::integer
                                                 FROM private.discipleship_lesson_progress AS progress
                                                WHERE progress.enrolment_id = enrolment.id
                                                  AND progress.progress_status = 'completed'
                                           )
                                       )
                                       ELSE NULL
                                   END
                               )
                               ORDER BY enrolment.enrolled_at DESC, course_version.course_title
                           )
                             FROM private.discipleship_enrolments AS enrolment
                             JOIN private.discipleship_branch_publications AS publication
                               ON publication.id = enrolment.publication_id
                              AND publication.organization_id = enrolment.organization_id
                              AND publication.church_id = enrolment.church_id
                             JOIN private.discipleship_course_versions AS course_version
                               ON course_version.id = publication.course_version_id
                              AND course_version.organization_id = publication.organization_id
                              AND course_version.curriculum_id = publication.curriculum_id
                            WHERE enrolment.organization_id = assignment.organization_id
                              AND enrolment.church_id = assignment.church_id
                              AND enrolment.learner_user_id = assignment.learner_user_id
                              AND enrolment.publication_id = assignment.publication_id
                              AND enrolment.enrolment_status IN ('active', 'completed')
                       ), '[]'::jsonb)
                   ) AS data
              FROM private.discipleship_mentor_assignments AS assignment
              JOIN public.profiles AS learner
                ON learner.id = assignment.learner_user_id
              JOIN LATERAL (
                    SELECT consent.scopes
                      FROM private.discipleship_mentor_consent_events AS consent
                     WHERE consent.organization_id = assignment.organization_id
                       AND consent.church_id = assignment.church_id
                       AND consent.assignment_id = assignment.id
                       AND consent.event_type = 'granted'
                     ORDER BY consent.created_at DESC, consent.id DESC
                     LIMIT 1
              ) AS consent ON true
             WHERE assignment.organization_id = v_organization_id
               AND assignment.church_id = p_church_id
               AND assignment.mentor_user_id = v_actor_id
               AND assignment.assignment_status = 'active'
               AND private.discipleship_user_can_view_mentored_learner(
                    v_actor_id, assignment.id
               )
      ) AS learner_summary;

    RETURN v_learners;
END;
$function$;

-- Narrow RPC surface; all browser access goes through auth.uid() and current
-- branch/consent checks. No service_role or direct private table grants.
REVOKE ALL ON FUNCTION public.list_my_discipleship_mentor_candidates(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_my_discipleship_mentor_course_options(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_my_discipleship_mentor_learner_candidates(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.propose_my_discipleship_mentorship(uuid,uuid,uuid,uuid,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.accept_my_discipleship_mentorship(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.decline_my_discipleship_mentorship(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.grant_my_discipleship_mentorship_consent(uuid,text[]) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.revoke_my_discipleship_mentorship_consent(uuid,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.end_my_discipleship_mentorship(uuid,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.end_my_discipleship_mentor_assignment(uuid,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_my_discipleship_mentorships(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_my_discipleship_mentor_admin_workspace(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_my_discipleship_mentored_learners(uuid) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.list_my_discipleship_mentor_candidates(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_mentor_course_options(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_mentor_learner_candidates(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.propose_my_discipleship_mentorship(uuid,uuid,uuid,uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.accept_my_discipleship_mentorship(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.decline_my_discipleship_mentorship(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.grant_my_discipleship_mentorship_consent(uuid,text[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.revoke_my_discipleship_mentorship_consent(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.end_my_discipleship_mentorship(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.end_my_discipleship_mentor_assignment(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_mentorships(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_mentor_admin_workspace(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_mentored_learners(uuid) TO authenticated;

COMMIT;
