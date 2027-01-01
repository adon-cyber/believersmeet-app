-- P4.3-C: learner-owned certificates, minimal public verification,
-- controlled replacement and branch-scoped revocation.
-- Verification uses an opaque random UUID token, never a certificate row ID.
-- Candidate only; do not apply to Staging or Production before release review.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

DO $p43c_preflight$
BEGIN
    IF to_regclass('private.discipleship_course_versions') IS NULL
       OR to_regclass('private.discipleship_branch_publications') IS NULL
       OR to_regclass('private.discipleship_enrolments') IS NULL
       OR to_regclass('private.discipleship_lesson_progress') IS NULL
       OR to_regclass('private.discipleship_audit_events') IS NULL
       OR to_regclass('private.discipleship_assessment_definitions') IS NULL
       OR to_regclass('private.discipleship_assessment_attempts') IS NULL
       OR to_regprocedure('private.discipleship_user_is_eligible_branch_member(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('private.discipleship_user_can_manage_branch(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('private.discipleship_course_lesson_count(jsonb)') IS NULL THEN
        RAISE EXCEPTION 'P4.3-C requires the complete M2/P3/P4.0–P4.3-B foundation.';
    END IF;
END;
$p43c_preflight$;

-- Composite keys prevent a trusted service path from combining an enrolment,
-- publication, course version or assessment attempt from different records.
ALTER TABLE private.discipleship_branch_publications
    ADD CONSTRAINT discipleship_branch_publications_certificate_scope_key
    UNIQUE (organization_id, church_id, id, curriculum_id, course_version_id);

ALTER TABLE private.discipleship_enrolments
    ADD CONSTRAINT discipleship_enrolments_certificate_scope_key
    UNIQUE (id, organization_id, church_id, publication_id, learner_user_id);

ALTER TABLE private.discipleship_assessment_attempts
    ADD CONSTRAINT discipleship_assessment_attempts_certificate_scope_key
    UNIQUE (id, assessment_definition_id, enrolment_id, learner_user_id);

CREATE TABLE private.discipleship_certificates (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    publication_id uuid NOT NULL,
    enrolment_id uuid NOT NULL,
    curriculum_id uuid NOT NULL,
    course_version_id uuid NOT NULL,
    assessment_definition_id uuid,
    assessment_attempt_id uuid,
    learner_user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    learner_display_name text NOT NULL
        CHECK (pg_catalog.char_length(pg_catalog.btrim(learner_display_name)) BETWEEN 1 AND 160),
    course_title text NOT NULL
        CHECK (pg_catalog.char_length(pg_catalog.btrim(course_title)) BETWEEN 2 AND 160),
    course_version_number integer NOT NULL CHECK (course_version_number BETWEEN 1 AND 10000),
    issuing_church_name text NOT NULL
        CHECK (pg_catalog.char_length(pg_catalog.btrim(issuing_church_name)) BETWEEN 1 AND 200),
    verification_token uuid NOT NULL DEFAULT gen_random_uuid(),
    certificate_status text NOT NULL DEFAULT 'issued'
        CHECK (certificate_status IN ('issued', 'revoked', 'replaced')),
    issued_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    issued_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    closed_at timestamptz,
    closed_by uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
    closure_reason text
        CHECK (closure_reason IS NULL OR pg_catalog.char_length(closure_reason) <= 500),
    replaces_certificate_id uuid,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_certificates_branch_fkey
        FOREIGN KEY (organization_id, church_id)
        REFERENCES public.church_organization_branches (organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_certificates_publication_fkey
        FOREIGN KEY (organization_id, church_id, publication_id)
        REFERENCES private.discipleship_branch_publications
            (organization_id, church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_certificates_enrolment_fkey
        FOREIGN KEY (enrolment_id, organization_id, church_id)
        REFERENCES private.discipleship_enrolments
            (id, organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_certificates_course_version_fkey
        FOREIGN KEY (organization_id, curriculum_id, course_version_id)
        REFERENCES private.discipleship_course_versions
            (organization_id, curriculum_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_certificates_assessment_definition_fkey
        FOREIGN KEY (
            organization_id, curriculum_id, course_version_id, assessment_definition_id
        )
        REFERENCES private.discipleship_assessment_definitions
            (organization_id, curriculum_id, course_version_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_certificates_assessment_attempt_fkey
        FOREIGN KEY (assessment_attempt_id)
        REFERENCES private.discipleship_assessment_attempts(id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_certificates_replaces_fkey
        FOREIGN KEY (replaces_certificate_id)
        REFERENCES private.discipleship_certificates(id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_certificates_exact_publication_course_fkey
        FOREIGN KEY (
            organization_id, church_id, publication_id, curriculum_id, course_version_id
        )
        REFERENCES private.discipleship_branch_publications
            (organization_id, church_id, id, curriculum_id, course_version_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_certificates_exact_enrolment_fkey
        FOREIGN KEY (
            enrolment_id, organization_id, church_id, publication_id, learner_user_id
        )
        REFERENCES private.discipleship_enrolments
            (id, organization_id, church_id, publication_id, learner_user_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_certificates_exact_assessment_attempt_fkey
        FOREIGN KEY (
            assessment_attempt_id, assessment_definition_id, enrolment_id, learner_user_id
        )
        REFERENCES private.discipleship_assessment_attempts
            (id, assessment_definition_id, enrolment_id, learner_user_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_certificates_assessment_pair_chk
        CHECK (
            (assessment_definition_id IS NULL AND assessment_attempt_id IS NULL)
            OR (assessment_definition_id IS NOT NULL AND assessment_attempt_id IS NOT NULL)
        ),
    CONSTRAINT discipleship_certificates_lifecycle_chk
        CHECK (
            (
                certificate_status = 'issued'
                AND closed_at IS NULL
                AND closed_by IS NULL
                AND closure_reason IS NULL
            )
            OR
            (
                certificate_status IN ('revoked', 'replaced')
                AND closed_at IS NOT NULL
                AND closed_by IS NOT NULL
                AND closure_reason IS NOT NULL
            )
        ),
    CONSTRAINT discipleship_certificates_id_org_branch_key
        UNIQUE (id, organization_id, church_id)
);

CREATE UNIQUE INDEX discipleship_certificates_verification_token_key
    ON private.discipleship_certificates (verification_token);

CREATE UNIQUE INDEX discipleship_certificates_one_current_per_enrolment_idx
    ON private.discipleship_certificates (enrolment_id)
    WHERE certificate_status = 'issued';

CREATE UNIQUE INDEX discipleship_certificates_one_replacement_idx
    ON private.discipleship_certificates (replaces_certificate_id)
    WHERE replaces_certificate_id IS NOT NULL;

CREATE INDEX discipleship_certificates_learner_history_idx
    ON private.discipleship_certificates (learner_user_id, issued_at DESC);

CREATE INDEX discipleship_certificates_branch_status_idx
    ON private.discipleship_certificates
        (organization_id, church_id, certificate_status, issued_at DESC);

CREATE TABLE private.discipleship_certificate_events (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    certificate_id uuid NOT NULL,
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    actor_user_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
    event_type text NOT NULL
        CHECK (event_type IN (
            'issued', 'revoked', 'replaced',
            'replacement_requested', 'replacement_approved', 'replacement_declined'
        )),
    reason text
        CHECK (reason IS NULL OR pg_catalog.char_length(reason) <= 500),
    details jsonb NOT NULL DEFAULT '{}'::jsonb
        CHECK (pg_catalog.jsonb_typeof(details) = 'object'),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_certificate_events_certificate_fkey
        FOREIGN KEY (certificate_id, organization_id, church_id)
        REFERENCES private.discipleship_certificates
            (id, organization_id, church_id)
        ON DELETE RESTRICT
);

CREATE INDEX discipleship_certificate_events_certificate_idx
    ON private.discipleship_certificate_events (certificate_id, created_at DESC);

CREATE TABLE private.discipleship_certificate_replacement_requests (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    certificate_id uuid NOT NULL,
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    learner_user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    request_reason text NOT NULL
        CHECK (pg_catalog.char_length(pg_catalog.btrim(request_reason)) BETWEEN 5 AND 500),
    request_status text NOT NULL DEFAULT 'pending'
        CHECK (request_status IN ('pending', 'approved', 'declined')),
    requested_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    reviewed_by uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
    reviewed_at timestamptz,
    review_reason text
        CHECK (review_reason IS NULL OR pg_catalog.char_length(review_reason) <= 500),
    replacement_certificate_id uuid
        REFERENCES private.discipleship_certificates(id) ON DELETE RESTRICT,
    CONSTRAINT discipleship_certificate_replacement_requests_certificate_fkey
        FOREIGN KEY (certificate_id, organization_id, church_id)
        REFERENCES private.discipleship_certificates
            (id, organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_certificate_replacement_requests_lifecycle_chk
        CHECK (
            (
                request_status = 'pending'
                AND reviewed_by IS NULL
                AND reviewed_at IS NULL
                AND review_reason IS NULL
                AND replacement_certificate_id IS NULL
            )
            OR
            (
                request_status = 'approved'
                AND reviewed_by IS NOT NULL
                AND reviewed_at IS NOT NULL
                AND review_reason IS NOT NULL
                AND replacement_certificate_id IS NOT NULL
            )
            OR
            (
                request_status = 'declined'
                AND reviewed_by IS NOT NULL
                AND reviewed_at IS NOT NULL
                AND review_reason IS NOT NULL
                AND replacement_certificate_id IS NULL
            )
        )
);

CREATE UNIQUE INDEX discipleship_certificate_replacement_one_pending_idx
    ON private.discipleship_certificate_replacement_requests (certificate_id)
    WHERE request_status = 'pending';

CREATE INDEX discipleship_certificate_replacement_branch_status_idx
    ON private.discipleship_certificate_replacement_requests
        (organization_id, church_id, request_status, requested_at DESC);

-- Rolling per-client request window for the intentionally public verifier.
-- It stores a pseudonymous client-key digest and a counter, not request tokens.
CREATE TABLE private.discipleship_certificate_verification_rate_limits (
    client_key text PRIMARY KEY
        CHECK (client_key ~ '^[0-9a-f]{32}$'),
    window_started_at timestamptz NOT NULL,
    request_count integer NOT NULL CHECK (request_count BETWEEN 1 AND 1000),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp()
);

ALTER TABLE private.discipleship_certificates ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_certificate_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_certificate_replacement_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_certificate_verification_rate_limits ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
    private.discipleship_certificates,
    private.discipleship_certificate_events,
    private.discipleship_certificate_replacement_requests,
    private.discipleship_certificate_verification_rate_limits
FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION private.validate_discipleship_certificate_replacement_link()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_original private.discipleship_certificates%ROWTYPE;
BEGIN
    IF NEW.replaces_certificate_id IS NULL THEN
        RETURN NEW;
    END IF;

    SELECT certificate.*
      INTO v_original
      FROM private.discipleship_certificates AS certificate
     WHERE certificate.id = NEW.replaces_certificate_id
     FOR SHARE;

    IF NOT FOUND
       OR v_original.certificate_status <> 'replaced'
       OR v_original.organization_id IS DISTINCT FROM NEW.organization_id
       OR v_original.church_id IS DISTINCT FROM NEW.church_id
       OR v_original.enrolment_id IS DISTINCT FROM NEW.enrolment_id
       OR v_original.learner_user_id IS DISTINCT FROM NEW.learner_user_id
       OR v_original.curriculum_id IS DISTINCT FROM NEW.curriculum_id
       OR v_original.course_version_id IS DISTINCT FROM NEW.course_version_id
       OR v_original.assessment_definition_id IS DISTINCT FROM NEW.assessment_definition_id
       OR v_original.assessment_attempt_id IS DISTINCT FROM NEW.assessment_attempt_id
       OR NEW.certificate_status <> 'issued' THEN
        RAISE EXCEPTION 'A replacement certificate must preserve the original learner, branch, course version and assessment basis.'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.prevent_discipleship_certificate_event_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Certificate event evidence is append-only.'
        USING ERRCODE = '55000';
END;
$function$;

CREATE OR REPLACE FUNCTION private.guard_discipleship_certificate_transition()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'Issued certificate records cannot be deleted.'
            USING ERRCODE = '55000';
    END IF;

    IF OLD.certificate_status <> 'issued'
       OR NEW.certificate_status NOT IN ('revoked', 'replaced')
       OR NEW.id IS DISTINCT FROM OLD.id
       OR NEW.organization_id IS DISTINCT FROM OLD.organization_id
       OR NEW.church_id IS DISTINCT FROM OLD.church_id
       OR NEW.publication_id IS DISTINCT FROM OLD.publication_id
       OR NEW.enrolment_id IS DISTINCT FROM OLD.enrolment_id
       OR NEW.curriculum_id IS DISTINCT FROM OLD.curriculum_id
       OR NEW.course_version_id IS DISTINCT FROM OLD.course_version_id
       OR NEW.assessment_definition_id IS DISTINCT FROM OLD.assessment_definition_id
       OR NEW.assessment_attempt_id IS DISTINCT FROM OLD.assessment_attempt_id
       OR NEW.learner_user_id IS DISTINCT FROM OLD.learner_user_id
       OR NEW.learner_display_name IS DISTINCT FROM OLD.learner_display_name
       OR NEW.course_title IS DISTINCT FROM OLD.course_title
       OR NEW.course_version_number IS DISTINCT FROM OLD.course_version_number
       OR NEW.issuing_church_name IS DISTINCT FROM OLD.issuing_church_name
       OR NEW.verification_token IS DISTINCT FROM OLD.verification_token
       OR NEW.issued_at IS DISTINCT FROM OLD.issued_at
       OR NEW.issued_by IS DISTINCT FROM OLD.issued_by
       OR NEW.replaces_certificate_id IS DISTINCT FROM OLD.replaces_certificate_id
       OR NEW.closed_at IS NULL
       OR NEW.closed_by IS NULL
       OR NEW.closure_reason IS NULL THEN
        RAISE EXCEPTION 'Certificate snapshots are immutable; only one audited revoke/replace transition is allowed.'
            USING ERRCODE = '55000';
    END IF;

    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.guard_discipleship_certificate_replacement_request()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'Certificate replacement requests cannot be deleted.'
            USING ERRCODE = '55000';
    END IF;

    IF OLD.request_status <> 'pending'
       OR NEW.request_status NOT IN ('approved', 'declined')
       OR NEW.id IS DISTINCT FROM OLD.id
       OR NEW.certificate_id IS DISTINCT FROM OLD.certificate_id
       OR NEW.organization_id IS DISTINCT FROM OLD.organization_id
       OR NEW.church_id IS DISTINCT FROM OLD.church_id
       OR NEW.learner_user_id IS DISTINCT FROM OLD.learner_user_id
       OR NEW.request_reason IS DISTINCT FROM OLD.request_reason
       OR NEW.requested_at IS DISTINCT FROM OLD.requested_at
       OR NEW.reviewed_by IS NULL
       OR NEW.reviewed_at IS NULL
       OR NEW.review_reason IS NULL
       OR (NEW.request_status = 'approved' AND NEW.replacement_certificate_id IS NULL)
       OR (NEW.request_status = 'declined' AND NEW.replacement_certificate_id IS NOT NULL) THEN
        RAISE EXCEPTION 'A certificate replacement request can only move once from pending to an audited decision.'
            USING ERRCODE = '55000';
    END IF;

    IF NEW.request_status = 'approved'
       AND NOT EXISTS (
            SELECT 1
              FROM private.discipleship_certificates AS original
              JOIN private.discipleship_certificates AS replacement
                ON replacement.id = NEW.replacement_certificate_id
             WHERE original.id = NEW.certificate_id
               AND original.organization_id = NEW.organization_id
               AND original.church_id = NEW.church_id
               AND original.learner_user_id = NEW.learner_user_id
               AND original.certificate_status = 'replaced'
               AND replacement.organization_id = NEW.organization_id
               AND replacement.church_id = NEW.church_id
               AND replacement.learner_user_id = NEW.learner_user_id
               AND replacement.enrolment_id = original.enrolment_id
               AND replacement.course_version_id = original.course_version_id
               AND replacement.assessment_definition_id IS NOT DISTINCT FROM original.assessment_definition_id
               AND replacement.assessment_attempt_id IS NOT DISTINCT FROM original.assessment_attempt_id
               AND replacement.replaces_certificate_id = original.id
               AND replacement.certificate_status = 'issued'
       ) THEN
        RAISE EXCEPTION 'An approved request must point to the matching issued replacement certificate.'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.validate_discipleship_certificate_replacement_link() OWNER TO postgres;
ALTER FUNCTION private.prevent_discipleship_certificate_event_mutation() OWNER TO postgres;
ALTER FUNCTION private.guard_discipleship_certificate_transition() OWNER TO postgres;
ALTER FUNCTION private.guard_discipleship_certificate_replacement_request() OWNER TO postgres;

REVOKE ALL ON FUNCTION private.validate_discipleship_certificate_replacement_link()
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.prevent_discipleship_certificate_event_mutation()
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.guard_discipleship_certificate_transition()
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.guard_discipleship_certificate_replacement_request()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER discipleship_certificates_validate_replacement_link
BEFORE INSERT ON private.discipleship_certificates
FOR EACH ROW EXECUTE FUNCTION private.validate_discipleship_certificate_replacement_link();

CREATE TRIGGER discipleship_certificate_events_immutable
BEFORE UPDATE OR DELETE ON private.discipleship_certificate_events
FOR EACH ROW EXECUTE FUNCTION private.prevent_discipleship_certificate_event_mutation();

CREATE TRIGGER discipleship_certificates_guard_transition
BEFORE UPDATE OR DELETE ON private.discipleship_certificates
FOR EACH ROW EXECUTE FUNCTION private.guard_discipleship_certificate_transition();

CREATE TRIGGER discipleship_certificate_replacement_requests_guard_transition
BEFORE UPDATE OR DELETE ON private.discipleship_certificate_replacement_requests
FOR EACH ROW EXECUTE FUNCTION private.guard_discipleship_certificate_replacement_request();

-- Preserve all P4.0–P4.3-B audit actions and add certificate replacement events.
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
        'certificate_replacement_requested',
        'certificate_replaced',
        'certificate_replacement_declined',
        'cohort_created',
        'cohort_closed',
        'cohort_facilitator_assigned',
        'cohort_facilitator_revoked',
        'cohort_joined',
        'cohort_left',
        'cohort_group_unlinked',
        'assessment_definition_created',
        'assessment_attempt_started',
        'assessment_attempt_submitted'
    ));

CREATE OR REPLACE FUNCTION public.list_my_discipleship_certificate_eligibility(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_eligibility jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select a branch to review certificate eligibility.'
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
            pg_catalog.jsonb_build_object(
                'enrolment_id', enrolment.id,
                'publication_id', publication.id,
                'course_title', version.course_title,
                'version_number', version.version_number,
                'enrolment_status', enrolment.enrolment_status,
                'completed_lessons', (
                    SELECT pg_catalog.count(*)::integer
                      FROM private.discipleship_lesson_progress AS progress
                     WHERE progress.enrolment_id = enrolment.id
                       AND progress.progress_status = 'completed'
                ),
                'total_lessons', private.discipleship_course_lesson_count(version.content),
                'assessment_required', definition.id IS NOT NULL,
                'latest_assessment_passed', latest_assessment.passed,
                'certificate_status', current_certificate.certificate_status,
                'certificate_id', current_certificate.id,
                'eligible', (
                    enrolment.enrolment_status = 'completed'
                    AND private.discipleship_course_lesson_count(version.content) > 0
                    AND (
                        SELECT pg_catalog.count(*)::integer
                          FROM private.discipleship_lesson_progress AS progress
                         WHERE progress.enrolment_id = enrolment.id
                           AND progress.progress_status = 'completed'
                    ) = private.discipleship_course_lesson_count(version.content)
                    AND (
                        definition.id IS NULL
                        OR latest_assessment.passed IS TRUE
                    )
                    AND current_certificate.id IS NULL
                )
            )
            ORDER BY enrolment.completed_at DESC NULLS LAST, version.course_title
        ),
        '[]'::jsonb
    )
      INTO v_eligibility
      FROM private.discipleship_enrolments AS enrolment
      JOIN private.discipleship_branch_publications AS publication
        ON publication.id = enrolment.publication_id
       AND publication.organization_id = enrolment.organization_id
       AND publication.church_id = enrolment.church_id
      JOIN private.discipleship_course_versions AS version
        ON version.id = publication.course_version_id
       AND version.organization_id = publication.organization_id
       AND version.curriculum_id = publication.curriculum_id
      LEFT JOIN private.discipleship_assessment_definitions AS definition
        ON definition.organization_id = version.organization_id
       AND definition.curriculum_id = version.curriculum_id
       AND definition.course_version_id = version.id
      LEFT JOIN LATERAL (
          SELECT attempt.id, attempt.passed
            FROM private.discipleship_assessment_attempts AS attempt
           WHERE attempt.assessment_definition_id = definition.id
             AND attempt.enrolment_id = enrolment.id
             AND attempt.attempt_status = 'submitted'
           ORDER BY attempt.attempt_number DESC, attempt.submitted_at DESC
           LIMIT 1
      ) AS latest_assessment ON true
      LEFT JOIN LATERAL (
          SELECT certificate.id, certificate.certificate_status
            FROM private.discipleship_certificates AS certificate
           WHERE certificate.enrolment_id = enrolment.id
           ORDER BY certificate.issued_at DESC, certificate.id DESC
           LIMIT 1
      ) AS current_certificate ON true
     WHERE enrolment.organization_id = v_organization_id
       AND enrolment.church_id = p_church_id
       AND enrolment.learner_user_id = v_actor_id
       AND enrolment.enrolment_status = 'completed';

    RETURN v_eligibility;
END;
$function$;

CREATE OR REPLACE FUNCTION public.issue_my_discipleship_certificate(p_enrolment_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_enrolment record;
    v_total_lessons integer;
    v_completed_lessons integer;
    v_assessment_id uuid;
    v_assessment_attempt_id uuid;
    v_assessment_passed boolean;
    v_existing private.discipleship_certificates%ROWTYPE;
    v_certificate_id uuid;
    v_token uuid;
    v_issued_at timestamptz;
    v_learner_name text;
BEGIN
    IF v_actor_id IS NULL OR p_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to issue your course certificate.'
            USING ERRCODE = '42501';
    END IF;

    SELECT enrolment.id,
           enrolment.organization_id,
           enrolment.church_id,
           enrolment.publication_id,
           enrolment.learner_user_id,
           enrolment.enrolment_status,
           publication.curriculum_id,
           publication.course_version_id,
           version.course_title,
           version.version_number,
           version.content,
           church.name AS church_name
      INTO v_enrolment
      FROM private.discipleship_enrolments AS enrolment
      JOIN private.discipleship_branch_publications AS publication
        ON publication.id = enrolment.publication_id
       AND publication.organization_id = enrolment.organization_id
       AND publication.church_id = enrolment.church_id
      JOIN private.discipleship_course_versions AS version
        ON version.id = publication.course_version_id
       AND version.organization_id = publication.organization_id
       AND version.curriculum_id = publication.curriculum_id
      JOIN public.churches AS church
        ON church.id = enrolment.church_id
     WHERE enrolment.id = p_enrolment_id
       AND enrolment.learner_user_id = v_actor_id
     FOR UPDATE OF enrolment;

    IF NOT FOUND OR v_enrolment.enrolment_status <> 'completed'
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_actor_id, v_enrolment.organization_id, v_enrolment.church_id
       ) THEN
        RAISE EXCEPTION 'A certificate is available only for your completed course in an eligible approved branch.'
            USING ERRCODE = '42501';
    END IF;

    v_total_lessons := private.discipleship_course_lesson_count(v_enrolment.content);

    SELECT pg_catalog.count(*)::integer
      INTO v_completed_lessons
      FROM private.discipleship_lesson_progress AS progress
     WHERE progress.enrolment_id = v_enrolment.id
       AND progress.progress_status = 'completed';

    IF v_total_lessons < 1 OR v_completed_lessons <> v_total_lessons THEN
        RAISE EXCEPTION 'Every required lesson must be completed before a course certificate can be issued.'
            USING ERRCODE = '55000';
    END IF;

    SELECT definition.id
      INTO v_assessment_id
      FROM private.discipleship_assessment_definitions AS definition
     WHERE definition.organization_id = v_enrolment.organization_id
       AND definition.curriculum_id = v_enrolment.curriculum_id
       AND definition.course_version_id = v_enrolment.course_version_id;

    IF FOUND THEN
        SELECT attempt.id, attempt.passed
          INTO v_assessment_attempt_id, v_assessment_passed
          FROM private.discipleship_assessment_attempts AS attempt
         WHERE attempt.assessment_definition_id = v_assessment_id
           AND attempt.enrolment_id = v_enrolment.id
           AND attempt.learner_user_id = v_actor_id
           AND attempt.attempt_status = 'submitted'
         ORDER BY attempt.attempt_number DESC, attempt.submitted_at DESC
         LIMIT 1;

        IF NOT FOUND OR v_assessment_passed IS NOT TRUE THEN
            RAISE EXCEPTION 'The latest submitted course knowledge assessment must be passed before certificate issuance.'
                USING ERRCODE = '55000';
        END IF;
    ELSE
        v_assessment_attempt_id := NULL;
    END IF;

    SELECT certificate.*
      INTO v_existing
      FROM private.discipleship_certificates AS certificate
     WHERE certificate.enrolment_id = v_enrolment.id
     ORDER BY certificate.issued_at DESC, certificate.id DESC
     LIMIT 1
     FOR UPDATE;

    IF FOUND THEN
        IF v_existing.certificate_status = 'issued' THEN
            RETURN pg_catalog.jsonb_build_object(
                'status', 'already_issued',
                'certificate_id', v_existing.id,
                'verification_token', v_existing.verification_token::text,
                'issued_at', v_existing.issued_at
            );
        END IF;

        RAISE EXCEPTION 'This course already has a closed certificate record. Submit a replacement request for review.'
            USING ERRCODE = '55000';
    END IF;

    SELECT COALESCE(
               NULLIF(profile.display_name, ''),
               NULLIF(profile.full_name, ''),
               'Member'
           )
      INTO v_learner_name
      FROM public.profiles AS profile
     WHERE profile.id = v_actor_id;

    INSERT INTO private.discipleship_certificates (
        organization_id, church_id, publication_id, enrolment_id,
        curriculum_id, course_version_id, assessment_definition_id,
        assessment_attempt_id, learner_user_id, learner_display_name,
        course_title, course_version_number, issuing_church_name,
        certificate_status, issued_by
    )
    VALUES (
        v_enrolment.organization_id, v_enrolment.church_id,
        v_enrolment.publication_id, v_enrolment.id,
        v_enrolment.curriculum_id, v_enrolment.course_version_id,
        v_assessment_id, v_assessment_attempt_id, v_actor_id,
        v_learner_name, v_enrolment.course_title,
        v_enrolment.version_number, v_enrolment.church_name,
        'issued', v_actor_id
    )
    RETURNING id, verification_token, issued_at
         INTO v_certificate_id, v_token, v_issued_at;

    INSERT INTO private.discipleship_certificate_events (
        certificate_id, organization_id, church_id, actor_user_id,
        event_type, details
    )
    VALUES (
        v_certificate_id, v_enrolment.organization_id, v_enrolment.church_id,
        v_actor_id, 'issued',
        pg_catalog.jsonb_build_object(
            'enrolment_id', v_enrolment.id,
            'course_version_id', v_enrolment.course_version_id,
            'assessment_attempt_id', v_assessment_attempt_id
        )
    );

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        curriculum_id, publication_id, enrolment_id, action, details
    )
    VALUES (
        v_enrolment.organization_id, v_enrolment.church_id,
        v_actor_id, v_actor_id, v_enrolment.curriculum_id,
        v_enrolment.publication_id, v_enrolment.id,
        'certificate_issued',
        pg_catalog.jsonb_build_object(
            'certificate_id', v_certificate_id,
            'course_version_id', v_enrolment.course_version_id,
            'assessment_attempt_id', v_assessment_attempt_id
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'issued',
        'certificate_id', v_certificate_id,
        'verification_token', v_token::text,
        'issued_at', v_issued_at,
        'learner_display_name', v_learner_name,
        'course_title', v_enrolment.course_title,
        'course_version_number', v_enrolment.version_number,
        'issuing_church_name', v_enrolment.church_name
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_certificates()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_certificates jsonb;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to view your certificates.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'certificate_id', certificate.id,
                'certificate_status', certificate.certificate_status,
                'learner_display_name', certificate.learner_display_name,
                'course_title', certificate.course_title,
                'course_version_number', certificate.course_version_number,
                'issuing_church_name', certificate.issuing_church_name,
                'issued_at', certificate.issued_at,
                'verification_token', CASE
                    WHEN certificate.certificate_status = 'issued'
                    THEN certificate.verification_token::text
                    ELSE NULL
                END
            )
            ORDER BY certificate.issued_at DESC, certificate.id DESC
        ),
        '[]'::jsonb
    )
      INTO v_certificates
      FROM private.discipleship_certificates AS certificate
     WHERE certificate.learner_user_id = v_actor_id;

    RETURN v_certificates;
END;
$function$;

CREATE OR REPLACE FUNCTION public.request_my_discipleship_certificate_replacement(
    p_certificate_id uuid,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_certificate private.discipleship_certificates%ROWTYPE;
    v_request_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_certificate_id IS NULL
       OR p_reason IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_reason)) NOT BETWEEN 5 AND 500 THEN
        RAISE EXCEPTION 'Provide a replacement request reason of 5 to 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT certificate.*
      INTO v_certificate
      FROM private.discipleship_certificates AS certificate
     WHERE certificate.id = p_certificate_id
       AND certificate.learner_user_id = v_actor_id
     FOR UPDATE;

    IF NOT FOUND OR v_certificate.certificate_status <> 'issued' THEN
        RAISE EXCEPTION 'Only your currently issued certificate can be submitted for replacement.'
            USING ERRCODE = '42501';
    END IF;

    SELECT request.id
      INTO v_request_id
      FROM private.discipleship_certificate_replacement_requests AS request
     WHERE request.certificate_id = v_certificate.id
       AND request.request_status = 'pending'
     LIMIT 1;

    IF FOUND THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_requested',
            'request_id', v_request_id
        );
    END IF;

    INSERT INTO private.discipleship_certificate_replacement_requests (
        certificate_id, organization_id, church_id, learner_user_id, request_reason
    )
    VALUES (
        v_certificate.id, v_certificate.organization_id, v_certificate.church_id,
        v_actor_id, pg_catalog.btrim(p_reason)
    )
    RETURNING id INTO v_request_id;

    INSERT INTO private.discipleship_certificate_events (
        certificate_id, organization_id, church_id, actor_user_id,
        event_type, reason, details
    )
    VALUES (
        v_certificate.id, v_certificate.organization_id, v_certificate.church_id,
        v_actor_id, 'replacement_requested', pg_catalog.btrim(p_reason),
        pg_catalog.jsonb_build_object('request_id', v_request_id)
    );

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        curriculum_id, publication_id, enrolment_id, action, details
    )
    VALUES (
        v_certificate.organization_id, v_certificate.church_id,
        v_actor_id, v_actor_id, v_certificate.curriculum_id,
        v_certificate.publication_id, v_certificate.enrolment_id,
        'certificate_replacement_requested',
        pg_catalog.jsonb_build_object(
            'certificate_id', v_certificate.id,
            'request_id', v_request_id,
            'reason', pg_catalog.btrim(p_reason)
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'requested',
        'request_id', v_request_id
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_certificate_admin_workspace(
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
    v_certificates jsonb;
    v_requests jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select a branch to administer certificates.'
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
        RAISE EXCEPTION 'Only an authorized Academy Branch Admin or Discipleship Coordinator can administer certificates.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'certificate_id', certificate.id,
                'learner_display_name', certificate.learner_display_name,
                'course_title', certificate.course_title,
                'course_version_number', certificate.course_version_number,
                'issuing_church_name', certificate.issuing_church_name,
                'certificate_status', certificate.certificate_status,
                'issued_at', certificate.issued_at
            )
            ORDER BY certificate.issued_at DESC, certificate.id
        ),
        '[]'::jsonb
    )
      INTO v_certificates
      FROM private.discipleship_certificates AS certificate
     WHERE certificate.organization_id = v_organization_id
       AND certificate.church_id = p_church_id
       AND certificate.certificate_status = 'issued';

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'request_id', request.id,
                'certificate_id', certificate.id,
                'learner_display_name', certificate.learner_display_name,
                'course_title', certificate.course_title,
                'request_reason', request.request_reason,
                'requested_at', request.requested_at
            )
            ORDER BY request.requested_at, request.id
        ),
        '[]'::jsonb
    )
      INTO v_requests
      FROM private.discipleship_certificate_replacement_requests AS request
      JOIN private.discipleship_certificates AS certificate
        ON certificate.id = request.certificate_id
       AND certificate.organization_id = request.organization_id
       AND certificate.church_id = request.church_id
     WHERE request.organization_id = v_organization_id
       AND request.church_id = p_church_id
       AND request.request_status = 'pending';

    RETURN pg_catalog.jsonb_build_object(
        'organization_id', v_organization_id,
        'branch_id', p_church_id,
        'certificates', v_certificates,
        'pending_replacement_requests', v_requests
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.review_my_discipleship_certificate_replacement(
    p_request_id uuid,
    p_decision text,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_request private.discipleship_certificate_replacement_requests%ROWTYPE;
    v_certificate private.discipleship_certificates%ROWTYPE;
    v_enrolment record;
    v_total_lessons integer;
    v_completed_lessons integer;
    v_assessment_attempt_id uuid;
    v_assessment_passed boolean;
    v_new_certificate_id uuid;
    v_new_token uuid;
    v_learner_name text;
BEGIN
    IF v_actor_id IS NULL OR p_request_id IS NULL
       OR p_decision IS NULL
       OR p_decision NOT IN ('approve', 'decline')
       OR p_reason IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_reason)) NOT BETWEEN 5 AND 500 THEN
        RAISE EXCEPTION 'Choose approve or decline and provide a decision reason of 5 to 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT request.*
      INTO v_request
      FROM private.discipleship_certificate_replacement_requests AS request
     WHERE request.id = p_request_id
     FOR UPDATE;

    IF NOT FOUND OR NOT private.discipleship_user_can_manage_branch(
        v_actor_id, v_request.organization_id, v_request.church_id
    ) OR v_request.request_status <> 'pending' THEN
        RAISE EXCEPTION 'This replacement request is unavailable or you are not authorized to review it.'
            USING ERRCODE = '42501';
    END IF;

    SELECT certificate.*
      INTO v_certificate
      FROM private.discipleship_certificates AS certificate
     WHERE certificate.id = v_request.certificate_id
       AND certificate.organization_id = v_request.organization_id
       AND certificate.church_id = v_request.church_id
     FOR UPDATE;

    IF NOT FOUND OR v_certificate.certificate_status <> 'issued' THEN
        RAISE EXCEPTION 'The original certificate is no longer eligible for replacement.'
            USING ERRCODE = '55000';
    END IF;

    IF p_decision = 'decline' THEN
        UPDATE private.discipleship_certificate_replacement_requests
           SET request_status = 'declined',
               reviewed_by = v_actor_id,
               reviewed_at = pg_catalog.statement_timestamp(),
               review_reason = pg_catalog.btrim(p_reason)
         WHERE id = p_request_id;

        INSERT INTO private.discipleship_certificate_events (
            certificate_id, organization_id, church_id, actor_user_id,
            event_type, reason, details
        )
        VALUES (
            v_certificate.id, v_certificate.organization_id, v_certificate.church_id,
            v_actor_id, 'replacement_declined', pg_catalog.btrim(p_reason),
            pg_catalog.jsonb_build_object('request_id', p_request_id)
        );

        INSERT INTO private.discipleship_audit_events (
            organization_id, church_id, actor_user_id, target_user_id,
            curriculum_id, publication_id, enrolment_id, action, details
        )
        VALUES (
            v_certificate.organization_id, v_certificate.church_id,
            v_actor_id, v_certificate.learner_user_id, v_certificate.curriculum_id,
            v_certificate.publication_id, v_certificate.enrolment_id,
            'certificate_replacement_declined',
            pg_catalog.jsonb_build_object(
                'certificate_id', v_certificate.id,
                'request_id', p_request_id,
                'reason', pg_catalog.btrim(p_reason)
            )
        );

        RETURN pg_catalog.jsonb_build_object('status', 'declined');
    END IF;

    SELECT enrolment.id,
           enrolment.learner_user_id,
           enrolment.enrolment_status,
           version.content,
           version.course_title,
           version.version_number,
           church.name AS church_name
      INTO v_enrolment
      FROM private.discipleship_enrolments AS enrolment
      JOIN private.discipleship_branch_publications AS publication
        ON publication.id = enrolment.publication_id
       AND publication.organization_id = enrolment.organization_id
       AND publication.church_id = enrolment.church_id
      JOIN private.discipleship_course_versions AS version
        ON version.id = publication.course_version_id
       AND version.organization_id = publication.organization_id
       AND version.curriculum_id = publication.curriculum_id
      JOIN public.churches AS church
        ON church.id = enrolment.church_id
     WHERE enrolment.id = v_certificate.enrolment_id;

    IF NOT FOUND OR v_enrolment.enrolment_status <> 'completed'
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_certificate.learner_user_id,
            v_certificate.organization_id,
            v_certificate.church_id
       ) THEN
        RAISE EXCEPTION 'The learner must remain eligible in the approved branch and the original course must remain completed.'
            USING ERRCODE = '55000';
    END IF;

    v_total_lessons := private.discipleship_course_lesson_count(v_enrolment.content);

    SELECT pg_catalog.count(*)::integer
      INTO v_completed_lessons
      FROM private.discipleship_lesson_progress AS progress
     WHERE progress.enrolment_id = v_enrolment.id
       AND progress.progress_status = 'completed';

    IF v_total_lessons < 1 OR v_completed_lessons <> v_total_lessons THEN
        RAISE EXCEPTION 'The learner must still satisfy the original course completion rule.'
            USING ERRCODE = '55000';
    END IF;

    IF v_certificate.assessment_definition_id IS NOT NULL THEN
        SELECT attempt.id, attempt.passed
          INTO v_assessment_attempt_id, v_assessment_passed
          FROM private.discipleship_assessment_attempts AS attempt
         WHERE attempt.id = v_certificate.assessment_attempt_id
           AND attempt.assessment_definition_id = v_certificate.assessment_definition_id
           AND attempt.enrolment_id = v_enrolment.id
           AND attempt.learner_user_id = v_certificate.learner_user_id
           AND attempt.attempt_status = 'submitted';

        IF NOT FOUND
           OR v_assessment_passed IS NOT TRUE
           OR v_assessment_attempt_id IS DISTINCT FROM v_certificate.assessment_attempt_id THEN
            RAISE EXCEPTION 'The original certificate assessment attempt must remain a passing submitted result.'
                USING ERRCODE = '55000';
        END IF;
    END IF;

    SELECT COALESCE(
               NULLIF(profile.display_name, ''),
               NULLIF(profile.full_name, ''),
               'Member'
           )
      INTO v_learner_name
      FROM public.profiles AS profile
     WHERE profile.id = v_certificate.learner_user_id;

    -- Close the old certificate first to satisfy the one-current-certificate
    -- per enrolment index. The whole replacement is one transaction.
    UPDATE private.discipleship_certificates
       SET certificate_status = 'replaced',
           closed_at = pg_catalog.statement_timestamp(),
           closed_by = v_actor_id,
           closure_reason = pg_catalog.btrim(p_reason)
     WHERE id = v_certificate.id
       AND certificate_status = 'issued';

    INSERT INTO private.discipleship_certificates (
        organization_id, church_id, publication_id, enrolment_id,
        curriculum_id, course_version_id, assessment_definition_id,
        assessment_attempt_id, learner_user_id, learner_display_name,
        course_title, course_version_number, issuing_church_name,
        certificate_status, issued_by, replaces_certificate_id
    )
    VALUES (
        v_certificate.organization_id, v_certificate.church_id,
        v_certificate.publication_id, v_certificate.enrolment_id,
        v_certificate.curriculum_id, v_certificate.course_version_id,
        v_certificate.assessment_definition_id, v_assessment_attempt_id,
        v_certificate.learner_user_id, v_learner_name,
        v_enrolment.course_title, v_enrolment.version_number,
        v_enrolment.church_name, 'issued', v_actor_id, v_certificate.id
    )
    RETURNING id, verification_token
         INTO v_new_certificate_id, v_new_token;

    UPDATE private.discipleship_certificate_replacement_requests
       SET request_status = 'approved',
           reviewed_by = v_actor_id,
           reviewed_at = pg_catalog.statement_timestamp(),
           review_reason = pg_catalog.btrim(p_reason),
           replacement_certificate_id = v_new_certificate_id
     WHERE id = p_request_id;

    INSERT INTO private.discipleship_certificate_events (
        certificate_id, organization_id, church_id, actor_user_id,
        event_type, reason, details
    )
    VALUES
    (
        v_certificate.id, v_certificate.organization_id, v_certificate.church_id,
        v_actor_id, 'replaced', pg_catalog.btrim(p_reason),
        pg_catalog.jsonb_build_object(
            'request_id', p_request_id,
            'replacement_certificate_id', v_new_certificate_id
        )
    ),
    (
        v_certificate.id, v_certificate.organization_id, v_certificate.church_id,
        v_actor_id, 'replacement_approved', pg_catalog.btrim(p_reason),
        pg_catalog.jsonb_build_object(
            'request_id', p_request_id,
            'replacement_certificate_id', v_new_certificate_id
        )
    ),
    (
        v_new_certificate_id, v_certificate.organization_id, v_certificate.church_id,
        v_actor_id, 'issued', 'Replacement certificate issued.',
        pg_catalog.jsonb_build_object(
            'replaces_certificate_id', v_certificate.id,
            'request_id', p_request_id
        )
    );

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        curriculum_id, publication_id, enrolment_id, action, details
    )
    VALUES
    (
        v_certificate.organization_id, v_certificate.church_id,
        v_actor_id, v_certificate.learner_user_id, v_certificate.curriculum_id,
        v_certificate.publication_id, v_certificate.enrolment_id,
        'certificate_replaced',
        pg_catalog.jsonb_build_object(
            'old_certificate_id', v_certificate.id,
            'new_certificate_id', v_new_certificate_id,
            'request_id', p_request_id,
            'reason', pg_catalog.btrim(p_reason)
        )
    ),
    (
        v_certificate.organization_id, v_certificate.church_id,
        v_actor_id, v_certificate.learner_user_id, v_certificate.curriculum_id,
        v_certificate.publication_id, v_certificate.enrolment_id,
        'certificate_issued',
        pg_catalog.jsonb_build_object(
            'certificate_id', v_new_certificate_id,
            'replaces_certificate_id', v_certificate.id,
            'request_id', p_request_id
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'approved',
        'replacement_certificate_id', v_new_certificate_id,
        'verification_token', v_new_token::text
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.revoke_my_discipleship_certificate(
    p_certificate_id uuid,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_certificate private.discipleship_certificates%ROWTYPE;
BEGIN
    IF v_actor_id IS NULL OR p_certificate_id IS NULL
       OR p_reason IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_reason)) NOT BETWEEN 5 AND 500 THEN
        RAISE EXCEPTION 'Provide a reason of 5 to 500 characters to revoke a certificate.'
            USING ERRCODE = '22023';
    END IF;

    SELECT certificate.*
      INTO v_certificate
      FROM private.discipleship_certificates AS certificate
     WHERE certificate.id = p_certificate_id
     FOR UPDATE;

    IF NOT FOUND OR NOT private.discipleship_user_can_manage_branch(
        v_actor_id, v_certificate.organization_id, v_certificate.church_id
    ) OR v_certificate.certificate_status <> 'issued' THEN
        RAISE EXCEPTION 'You are not authorized to revoke this issued certificate.'
            USING ERRCODE = '42501';
    END IF;

    UPDATE private.discipleship_certificates
       SET certificate_status = 'revoked',
           closed_at = pg_catalog.statement_timestamp(),
           closed_by = v_actor_id,
           closure_reason = pg_catalog.btrim(p_reason)
     WHERE id = p_certificate_id;

    INSERT INTO private.discipleship_certificate_events (
        certificate_id, organization_id, church_id, actor_user_id,
        event_type, reason
    )
    VALUES (
        v_certificate.id, v_certificate.organization_id, v_certificate.church_id,
        v_actor_id, 'revoked', pg_catalog.btrim(p_reason)
    );

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        curriculum_id, publication_id, enrolment_id, action, details
    )
    VALUES (
        v_certificate.organization_id, v_certificate.church_id,
        v_actor_id, v_certificate.learner_user_id, v_certificate.curriculum_id,
        v_certificate.publication_id, v_certificate.enrolment_id,
        'certificate_revoked',
        pg_catalog.jsonb_build_object(
            'certificate_id', v_certificate.id,
            'reason', pg_catalog.btrim(p_reason)
        )
    );

    RETURN pg_catalog.jsonb_build_object('status', 'revoked');
END;
$function$;

CREATE OR REPLACE FUNCTION public.verify_discipleship_certificate(
    p_verification_token uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_headers jsonb := '{}'::jsonb;
    v_client_label text;
    v_client_key text;
    v_request_count integer;
    v_certificate private.discipleship_certificates%ROWTYPE;
BEGIN
    BEGIN
        v_headers := COALESCE(
            NULLIF(pg_catalog.current_setting('request.headers', true), '')::jsonb,
            '{}'::jsonb
        );
    EXCEPTION WHEN OTHERS THEN
        v_headers := '{}'::jsonb;
    END;

    v_client_label := COALESCE(
        NULLIF(v_headers->>'cf-connecting-ip', ''),
        NULLIF(pg_catalog.split_part(COALESCE(v_headers->>'x-forwarded-for', ''), ',', 1), ''),
        NULLIF(v_headers->>'x-real-ip', ''),
        'unknown'
    );
    v_client_key := pg_catalog.md5(v_client_label);

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtext(v_client_key)::bigint
    );

    INSERT INTO private.discipleship_certificate_verification_rate_limits AS current_limit (
        client_key, window_started_at, request_count
    )
    VALUES (
        v_client_key, pg_catalog.statement_timestamp(), 1
    )
    ON CONFLICT (client_key)
    DO UPDATE
       SET window_started_at = CASE
               WHEN current_limit.window_started_at <= pg_catalog.statement_timestamp() - interval '10 minutes'
               THEN pg_catalog.statement_timestamp()
               ELSE current_limit.window_started_at
           END,
           request_count = CASE
               WHEN current_limit.window_started_at <= pg_catalog.statement_timestamp() - interval '10 minutes'
               THEN 1
               ELSE LEAST(current_limit.request_count + 1, 31)
           END,
           updated_at = pg_catalog.statement_timestamp()
    RETURNING request_count INTO v_request_count;

    IF v_request_count > 30 THEN
        RETURN pg_catalog.jsonb_build_object('status', 'rate_limited');
    END IF;

    IF p_verification_token IS NULL THEN
        RETURN pg_catalog.jsonb_build_object('status', 'not_found');
    END IF;

    SELECT certificate.*
      INTO v_certificate
      FROM private.discipleship_certificates AS certificate
     WHERE certificate.verification_token = p_verification_token;

    IF NOT FOUND THEN
        RETURN pg_catalog.jsonb_build_object('status', 'not_found');
    END IF;

    IF v_certificate.certificate_status = 'revoked' THEN
        RETURN pg_catalog.jsonb_build_object('status', 'revoked');
    END IF;

    IF v_certificate.certificate_status = 'replaced' THEN
        RETURN pg_catalog.jsonb_build_object('status', 'replaced');
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'status', 'valid',
        'learner_display_name', v_certificate.learner_display_name,
        'course_title', v_certificate.course_title,
        'course_version_number', v_certificate.course_version_number,
        'issuing_church_name', v_certificate.issuing_church_name,
        'issued_at', v_certificate.issued_at
    );
END;
$function$;

-- All certificate lifecycle functions use current identity and explicit
-- ownership/branch checks. Only the minimal verifier is intentionally public.
REVOKE ALL ON FUNCTION public.list_my_discipleship_certificate_eligibility(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.issue_my_discipleship_certificate(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_my_discipleship_certificates() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.request_my_discipleship_certificate_replacement(uuid,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_my_discipleship_certificate_admin_workspace(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.review_my_discipleship_certificate_replacement(uuid,text,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.revoke_my_discipleship_certificate(uuid,text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.verify_discipleship_certificate(uuid) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.list_my_discipleship_certificate_eligibility(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.issue_my_discipleship_certificate(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_certificates() TO authenticated;
GRANT EXECUTE ON FUNCTION public.request_my_discipleship_certificate_replacement(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_certificate_admin_workspace(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.review_my_discipleship_certificate_replacement(uuid,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.revoke_my_discipleship_certificate(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.verify_discipleship_certificate(uuid) TO anon, authenticated;

COMMIT;
