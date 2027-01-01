-- P4.3-B: immutable course knowledge assessments and learner-owned attempts.
-- Definitions bind to one exact immutable course version. Answer keys remain
-- in private tables and are never returned by learner-facing RPCs.
-- Candidate only; do not apply to Staging or Production before release review.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

DO $p43b_preflight$
BEGIN
    IF to_regclass('private.discipleship_course_versions') IS NULL
       OR to_regclass('private.discipleship_branch_publications') IS NULL
       OR to_regclass('private.discipleship_enrolments') IS NULL
       OR to_regclass('private.discipleship_audit_events') IS NULL
       OR to_regclass('private.discipleship_cohorts') IS NULL
       OR to_regclass('private.discipleship_cohort_participants') IS NULL
       OR to_regclass('private.discipleship_cohort_facilitator_assignments') IS NULL
       OR to_regprocedure('private.discipleship_user_is_eligible_branch_member(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('private.discipleship_user_can_manage_curriculum(uuid,uuid)') IS NULL
       OR to_regprocedure('private.discipleship_user_can_manage_branch(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('private.discipleship_user_is_eligible_cohort_participant(uuid,uuid)') IS NULL
       OR to_regprocedure('private.discipleship_user_is_eligible_cohort_facilitator(uuid,uuid)') IS NULL
       OR to_regprocedure('private.discipleship_course_lesson_count(jsonb)') IS NULL THEN
        RAISE EXCEPTION 'P4.3-B requires the complete M2/P3/P4.0/P4.1/P4.2/P4.3-A foundation.';
    END IF;
END;
$p43b_preflight$;

CREATE TABLE private.discipleship_assessment_definitions (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    curriculum_id uuid NOT NULL,
    course_version_id uuid NOT NULL,
    title text NOT NULL
        CHECK (pg_catalog.char_length(pg_catalog.btrim(title)) BETWEEN 3 AND 160),
    instructions text
        CHECK (instructions IS NULL OR pg_catalog.char_length(instructions) <= 2000),
    questions jsonb NOT NULL,
    pass_percentage integer NOT NULL DEFAULT 70
        CHECK (pass_percentage BETWEEN 0 AND 100),
    max_attempts integer NOT NULL DEFAULT 3
        CHECK (max_attempts BETWEEN 1 AND 10),
    created_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_assessment_definitions_course_fkey
        FOREIGN KEY (organization_id, curriculum_id, course_version_id)
        REFERENCES private.discipleship_course_versions
            (organization_id, curriculum_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_assessment_definitions_org_course_id_key
        UNIQUE (organization_id, curriculum_id, course_version_id, id),
    CONSTRAINT discipleship_assessment_definitions_one_per_version_key
        UNIQUE (organization_id, curriculum_id, course_version_id)
);

CREATE TABLE private.discipleship_assessment_attempts (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    curriculum_id uuid NOT NULL,
    course_version_id uuid NOT NULL,
    church_id uuid NOT NULL,
    publication_id uuid NOT NULL,
    enrolment_id uuid NOT NULL,
    assessment_definition_id uuid NOT NULL,
    learner_user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
    attempt_number integer NOT NULL CHECK (attempt_number BETWEEN 1 AND 10),
    attempt_status text NOT NULL DEFAULT 'in_progress'
        CHECK (attempt_status IN ('in_progress', 'submitted')),
    question_count integer NOT NULL CHECK (question_count BETWEEN 1 AND 30),
    score_percentage integer CHECK (score_percentage BETWEEN 0 AND 100),
    passed boolean,
    started_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    submitted_at timestamptz,
    CONSTRAINT discipleship_assessment_attempts_definition_fkey
        FOREIGN KEY (
            organization_id, curriculum_id, course_version_id, assessment_definition_id
        )
        REFERENCES private.discipleship_assessment_definitions
            (organization_id, curriculum_id, course_version_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_assessment_attempts_publication_fkey
        FOREIGN KEY (organization_id, church_id, publication_id)
        REFERENCES private.discipleship_branch_publications
            (organization_id, church_id, id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_assessment_attempts_enrolment_fkey
        FOREIGN KEY (enrolment_id, organization_id, church_id)
        REFERENCES private.discipleship_enrolments
            (id, organization_id, church_id)
        ON DELETE RESTRICT,
    CONSTRAINT discipleship_assessment_attempts_lifecycle_chk
        CHECK (
            (
                attempt_status = 'in_progress'
                AND submitted_at IS NULL
                AND score_percentage IS NULL
                AND passed IS NULL
            )
            OR
            (
                attempt_status = 'submitted'
                AND submitted_at IS NOT NULL
                AND score_percentage IS NOT NULL
                AND passed IS NOT NULL
            )
        ),
    CONSTRAINT discipleship_assessment_attempts_number_key
        UNIQUE (assessment_definition_id, enrolment_id, attempt_number)
);

CREATE UNIQUE INDEX discipleship_assessment_attempts_one_in_progress_idx
    ON private.discipleship_assessment_attempts (assessment_definition_id, enrolment_id)
    WHERE attempt_status = 'in_progress';

CREATE INDEX discipleship_assessment_attempts_learner_history_idx
    ON private.discipleship_assessment_attempts
        (learner_user_id, enrolment_id, started_at DESC);

CREATE INDEX discipleship_assessment_attempts_branch_definition_idx
    ON private.discipleship_assessment_attempts
        (organization_id, church_id, assessment_definition_id, attempt_status);

CREATE TABLE private.discipleship_assessment_attempt_answers (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    attempt_id uuid NOT NULL
        REFERENCES private.discipleship_assessment_attempts(id) ON DELETE RESTRICT,
    question_key text NOT NULL
        CHECK (question_key ~ '^[a-zA-Z0-9][a-zA-Z0-9._:-]{0,63}$'),
    selected_option_key text NOT NULL
        CHECK (selected_option_key ~ '^[a-zA-Z0-9][a-zA-Z0-9._:-]{0,63}$'),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.statement_timestamp(),
    CONSTRAINT discipleship_assessment_attempt_answers_attempt_question_key
        UNIQUE (attempt_id, question_key)
);

CREATE INDEX discipleship_assessment_answers_attempt_idx
    ON private.discipleship_assessment_attempt_answers (attempt_id, question_key);

ALTER TABLE private.discipleship_assessment_definitions ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_assessment_attempts ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.discipleship_assessment_attempt_answers ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
    private.discipleship_assessment_definitions,
    private.discipleship_assessment_attempts,
    private.discipleship_assessment_attempt_answers
FROM PUBLIC, anon, authenticated, service_role;

-- Question blueprints accept only bounded, structured single-choice / true-false
-- questions. Extra keys, duplicate IDs, unknown correct choices and oversized
-- content fail closed. The browser renders all strings with textContent.
CREATE OR REPLACE FUNCTION private.validate_discipleship_assessment_definition()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_question jsonb;
    v_option jsonb;
    v_question_key text;
    v_question_type text;
    v_correct_key text;
    v_option_keys text[];
    v_question_keys text[] := ARRAY[]::text[];
    v_option_count integer;
    v_question_count integer;
BEGIN
    IF pg_catalog.jsonb_typeof(NEW.questions) IS DISTINCT FROM 'array'
       OR pg_catalog.octet_length(NEW.questions::text) > 65536 THEN
        RAISE EXCEPTION 'Assessment questions must be a bounded JSON array.'
            USING ERRCODE = '22023';
    END IF;

    v_question_count := pg_catalog.jsonb_array_length(NEW.questions);
    IF v_question_count NOT BETWEEN 1 AND 30 THEN
        RAISE EXCEPTION 'An assessment must contain between 1 and 30 questions.'
            USING ERRCODE = '22023';
    END IF;

    FOR v_question IN
        SELECT question.value
          FROM pg_catalog.jsonb_array_elements(NEW.questions) AS question(value)
    LOOP
        IF pg_catalog.jsonb_typeof(v_question) IS DISTINCT FROM 'object'
           OR v_question - ARRAY[
                'question_key', 'question_type', 'prompt', 'options', 'correct_option_key'
           ]::text[] <> '{}'::jsonb THEN
            RAISE EXCEPTION 'Each question must contain only the supported question fields.'
                USING ERRCODE = '22023';
        END IF;

        v_question_key := v_question->>'question_key';
        v_question_type := v_question->>'question_type';
        v_correct_key := v_question->>'correct_option_key';

        IF v_question_key IS NULL
           OR v_question_key !~ '^[a-zA-Z0-9][a-zA-Z0-9._:-]{0,63}$'
           OR v_question_key = ANY(v_question_keys)
           OR v_question_type IS NULL
           OR v_question_type NOT IN ('single_choice', 'true_false')
           OR pg_catalog.char_length(pg_catalog.btrim(COALESCE(v_question->>'prompt', ''))) NOT BETWEEN 5 AND 1000
           OR pg_catalog.jsonb_typeof(v_question->'options') IS DISTINCT FROM 'array' THEN
            RAISE EXCEPTION 'A question has an invalid key, type, prompt or options array.'
                USING ERRCODE = '22023';
        END IF;

        v_question_keys := pg_catalog.array_append(v_question_keys, v_question_key);
        v_option_count := pg_catalog.jsonb_array_length(v_question->'options');

        IF v_option_count NOT BETWEEN 2 AND 5
           OR (v_question_type = 'true_false' AND v_option_count <> 2) THEN
            RAISE EXCEPTION 'Single-choice questions need 2–5 options; true/false questions need exactly two.'
                USING ERRCODE = '22023';
        END IF;

        v_option_keys := ARRAY[]::text[];
        FOR v_option IN
            SELECT option.value
              FROM pg_catalog.jsonb_array_elements(v_question->'options') AS option(value)
        LOOP
            IF pg_catalog.jsonb_typeof(v_option) IS DISTINCT FROM 'object'
               OR v_option - ARRAY['option_key', 'label']::text[] <> '{}'::jsonb THEN
                RAISE EXCEPTION 'Each answer option must contain only an option key and label.'
                    USING ERRCODE = '22023';
            END IF;

            IF v_option->>'option_key' IS NULL
               OR (v_option->>'option_key') !~ '^[a-zA-Z0-9][a-zA-Z0-9._:-]{0,63}$'
               OR (v_option->>'option_key') = ANY(v_option_keys)
               OR pg_catalog.char_length(pg_catalog.btrim(COALESCE(v_option->>'label', ''))) NOT BETWEEN 1 AND 250 THEN
                RAISE EXCEPTION 'An answer option has an invalid or duplicate key/label.'
                    USING ERRCODE = '22023';
            END IF;

            v_option_keys := pg_catalog.array_append(v_option_keys, v_option->>'option_key');
        END LOOP;

        IF v_correct_key IS NULL OR NOT (v_correct_key = ANY(v_option_keys)) THEN
            RAISE EXCEPTION 'The correct option must match one of the question options.'
                USING ERRCODE = '22023';
        END IF;
    END LOOP;

    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.prevent_discipleship_assessment_definition_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Assessment definitions are immutable; create a new course version to change assessment content.'
        USING ERRCODE = '55000';
END;
$function$;

CREATE OR REPLACE FUNCTION private.guard_discipleship_assessment_attempt_update()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'Assessment attempt history cannot be deleted.'
            USING ERRCODE = '55000';
    END IF;

    IF OLD.attempt_status <> 'in_progress'
       OR NEW.attempt_status <> 'submitted'
       OR NEW.id IS DISTINCT FROM OLD.id
       OR NEW.organization_id IS DISTINCT FROM OLD.organization_id
       OR NEW.curriculum_id IS DISTINCT FROM OLD.curriculum_id
       OR NEW.course_version_id IS DISTINCT FROM OLD.course_version_id
       OR NEW.church_id IS DISTINCT FROM OLD.church_id
       OR NEW.publication_id IS DISTINCT FROM OLD.publication_id
       OR NEW.enrolment_id IS DISTINCT FROM OLD.enrolment_id
       OR NEW.assessment_definition_id IS DISTINCT FROM OLD.assessment_definition_id
       OR NEW.learner_user_id IS DISTINCT FROM OLD.learner_user_id
       OR NEW.attempt_number IS DISTINCT FROM OLD.attempt_number
       OR NEW.question_count IS DISTINCT FROM OLD.question_count
       OR NEW.started_at IS DISTINCT FROM OLD.started_at
       OR NEW.submitted_at IS NULL
       OR NEW.score_percentage IS NULL
       OR NEW.passed IS NULL THEN
        RAISE EXCEPTION 'An assessment attempt may be submitted once; its identity and submitted result are immutable.'
            USING ERRCODE = '55000';
    END IF;

    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.guard_discipleship_assessment_answer_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_attempt_id uuid;
BEGIN
    IF TG_OP IN ('UPDATE', 'DELETE') THEN
        RAISE EXCEPTION 'Submitted assessment answer records cannot be modified or deleted.'
            USING ERRCODE = '55000';
    END IF;

    v_attempt_id := NEW.attempt_id;
    IF NOT EXISTS (
        SELECT 1
          FROM private.discipleship_assessment_attempts AS attempt
         WHERE attempt.id = v_attempt_id
           AND attempt.attempt_status = 'in_progress'
    ) THEN
        RAISE EXCEPTION 'Answers may be recorded only while an assessment attempt is in progress.'
            USING ERRCODE = '55000';
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.validate_discipleship_assessment_definition() OWNER TO postgres;
ALTER FUNCTION private.prevent_discipleship_assessment_definition_mutation() OWNER TO postgres;
ALTER FUNCTION private.guard_discipleship_assessment_attempt_update() OWNER TO postgres;
ALTER FUNCTION private.guard_discipleship_assessment_answer_mutation() OWNER TO postgres;

REVOKE ALL ON FUNCTION private.validate_discipleship_assessment_definition()
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.prevent_discipleship_assessment_definition_mutation()
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.guard_discipleship_assessment_attempt_update()
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.guard_discipleship_assessment_answer_mutation()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER discipleship_assessment_definitions_validate
BEFORE INSERT ON private.discipleship_assessment_definitions
FOR EACH ROW EXECUTE FUNCTION private.validate_discipleship_assessment_definition();

CREATE TRIGGER discipleship_assessment_definitions_immutable
BEFORE UPDATE OR DELETE ON private.discipleship_assessment_definitions
FOR EACH ROW EXECUTE FUNCTION private.prevent_discipleship_assessment_definition_mutation();

CREATE TRIGGER discipleship_assessment_attempts_guard_update
BEFORE UPDATE OR DELETE ON private.discipleship_assessment_attempts
FOR EACH ROW EXECUTE FUNCTION private.guard_discipleship_assessment_attempt_update();

CREATE TRIGGER discipleship_assessment_answers_guard_mutation
BEFORE INSERT OR UPDATE OR DELETE ON private.discipleship_assessment_attempt_answers
FOR EACH ROW EXECUTE FUNCTION private.guard_discipleship_assessment_answer_mutation();

-- Preserve the complete P4.0–P4.3-A audit vocabulary and add assessment events.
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
        'cohort_group_unlinked',
        'assessment_definition_created',
        'assessment_attempt_started',
        'assessment_attempt_submitted'
    ));

CREATE OR REPLACE FUNCTION public.list_my_discipleship_assessment_course_versions(
    p_organization_id uuid
)
RETURNS TABLE(
    course_version_id uuid,
    curriculum_id uuid,
    curriculum_title text,
    course_title text,
    version_number integer,
    has_assessment boolean
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
BEGIN
    IF v_actor_id IS NULL OR p_organization_id IS NULL
       OR NOT private.discipleship_user_can_manage_curriculum(
            v_actor_id, p_organization_id
       ) THEN
        RAISE EXCEPTION 'Only an eligible organization curriculum manager can prepare assessments.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT version.id,
           version.curriculum_id,
           curriculum.title,
           version.course_title,
           version.version_number,
           EXISTS (
               SELECT 1
                 FROM private.discipleship_assessment_definitions AS definition
                WHERE definition.organization_id = version.organization_id
                  AND definition.curriculum_id = version.curriculum_id
                  AND definition.course_version_id = version.id
           ) AS has_assessment
      FROM private.discipleship_course_versions AS version
      JOIN private.discipleship_curricula AS curriculum
        ON curriculum.organization_id = version.organization_id
       AND curriculum.id = version.curriculum_id
     WHERE version.organization_id = p_organization_id
       AND curriculum.curriculum_status = 'active'
     ORDER BY curriculum.title, version.course_title, version.version_number DESC;
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_assessment_definitions(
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
    v_definitions jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_organization_id IS NULL
       OR NOT private.discipleship_user_can_manage_curriculum(
            v_actor_id, p_organization_id
       ) THEN
        RAISE EXCEPTION 'Only an eligible organization curriculum manager can review assessment definitions.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'assessment_id', definition.id,
                'curriculum_id', definition.curriculum_id,
                'course_version_id', definition.course_version_id,
                'curriculum_title', curriculum.title,
                'course_title', version.course_title,
                'version_number', version.version_number,
                'assessment_title', definition.title,
                'instructions', definition.instructions,
                'question_count', pg_catalog.jsonb_array_length(definition.questions),
                'pass_percentage', definition.pass_percentage,
                'max_attempts', definition.max_attempts,
                'created_at', definition.created_at
            )
            ORDER BY curriculum.title, version.course_title, version.version_number DESC
        ),
        '[]'::jsonb
    )
      INTO v_definitions
      FROM private.discipleship_assessment_definitions AS definition
      JOIN private.discipleship_curricula AS curriculum
        ON curriculum.organization_id = definition.organization_id
       AND curriculum.id = definition.curriculum_id
      JOIN private.discipleship_course_versions AS version
        ON version.organization_id = definition.organization_id
       AND version.curriculum_id = definition.curriculum_id
       AND version.id = definition.course_version_id
     WHERE definition.organization_id = p_organization_id;

    RETURN v_definitions;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_my_discipleship_assessment_definition(
    p_organization_id uuid,
    p_course_version_id uuid,
    p_title text,
    p_instructions text,
    p_questions jsonb,
    p_pass_percentage integer,
    p_max_attempts integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_curriculum_id uuid;
    v_assessment_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_organization_id IS NULL
       OR p_course_version_id IS NULL
       OR p_title IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_title)) NOT BETWEEN 3 AND 160
       OR (p_instructions IS NOT NULL AND pg_catalog.char_length(p_instructions) > 2000)
       OR p_pass_percentage NOT BETWEEN 0 AND 100
       OR p_max_attempts NOT BETWEEN 1 AND 10
       OR pg_catalog.jsonb_typeof(p_questions) IS DISTINCT FROM 'array' THEN
        RAISE EXCEPTION 'Provide a valid course version, title, bounded question set, pass threshold and attempt limit.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT private.discipleship_user_can_manage_curriculum(
        v_actor_id, p_organization_id
    ) THEN
        RAISE EXCEPTION 'Only an eligible organization Owner or Administrator can author an assessment.'
            USING ERRCODE = '42501';
    END IF;

    SELECT version.curriculum_id
      INTO v_curriculum_id
      FROM private.discipleship_course_versions AS version
      JOIN private.discipleship_curricula AS curriculum
        ON curriculum.organization_id = version.organization_id
       AND curriculum.id = version.curriculum_id
     WHERE version.id = p_course_version_id
       AND version.organization_id = p_organization_id
       AND curriculum.curriculum_status = 'active'
     FOR SHARE OF curriculum;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The selected immutable course version is not available in this active organization curriculum.'
            USING ERRCODE = '55000';
    END IF;

    INSERT INTO private.discipleship_assessment_definitions (
        organization_id, curriculum_id, course_version_id,
        title, instructions, questions, pass_percentage, max_attempts, created_by
    )
    VALUES (
        p_organization_id, v_curriculum_id, p_course_version_id,
        pg_catalog.btrim(p_title),
        NULLIF(pg_catalog.btrim(COALESCE(p_instructions, '')), ''),
        p_questions, p_pass_percentage, p_max_attempts, v_actor_id
    )
    RETURNING id INTO v_assessment_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, actor_user_id, curriculum_id, action, details
    )
    VALUES (
        p_organization_id, v_actor_id, v_curriculum_id,
        'assessment_definition_created',
        pg_catalog.jsonb_build_object(
            'assessment_id', v_assessment_id,
            'course_version_id', p_course_version_id,
            'question_count', pg_catalog.jsonb_array_length(p_questions),
            'pass_percentage', p_pass_percentage,
            'max_attempts', p_max_attempts
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'created',
        'assessment_id', v_assessment_id,
        'course_version_id', p_course_version_id
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_assessments(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_organization_id uuid;
    v_assessments jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select an active branch to view your assessments.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS branch
      JOIN public.churches AS church
        ON church.id = branch.church_id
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
                'assessment_id', definition.id,
                'enrolment_id', enrolment.id,
                'publication_id', publication.id,
                'course_title', version.course_title,
                'version_number', version.version_number,
                'assessment_title', definition.title,
                'instructions', definition.instructions,
                'question_count', pg_catalog.jsonb_array_length(definition.questions),
                'pass_percentage', definition.pass_percentage,
                'max_attempts', definition.max_attempts,
                'attempts_used', COALESCE(attempts.attempts_used, 0),
                'remaining_attempts', GREATEST(
                    definition.max_attempts - COALESCE(attempts.attempts_used, 0), 0
                ),
                'in_progress_attempt_id', attempts.in_progress_attempt_id,
                'latest_score_percentage', attempts.latest_score_percentage,
                'latest_passed', attempts.latest_passed
            )
            ORDER BY version.course_title, definition.title
        ),
        '[]'::jsonb
    )
      INTO v_assessments
      FROM private.discipleship_enrolments AS enrolment
      JOIN private.discipleship_branch_publications AS publication
        ON publication.organization_id = enrolment.organization_id
       AND publication.church_id = enrolment.church_id
       AND publication.id = enrolment.publication_id
      JOIN private.discipleship_course_versions AS version
        ON version.organization_id = publication.organization_id
       AND version.curriculum_id = publication.curriculum_id
       AND version.id = publication.course_version_id
      JOIN private.discipleship_assessment_definitions AS definition
        ON definition.organization_id = version.organization_id
       AND definition.curriculum_id = version.curriculum_id
       AND definition.course_version_id = version.id
      LEFT JOIN LATERAL (
          SELECT (
                     SELECT pg_catalog.count(*)::integer
                       FROM private.discipleship_assessment_attempts AS counted
                      WHERE counted.assessment_definition_id = definition.id
                        AND counted.enrolment_id = enrolment.id
                 ) AS attempts_used,
                 (
                     SELECT in_progress.id
                       FROM private.discipleship_assessment_attempts AS in_progress
                      WHERE in_progress.assessment_definition_id = definition.id
                        AND in_progress.enrolment_id = enrolment.id
                        AND in_progress.attempt_status = 'in_progress'
                      ORDER BY in_progress.attempt_number DESC
                      LIMIT 1
                 ) AS in_progress_attempt_id,
                 (
                     SELECT submitted.score_percentage
                       FROM private.discipleship_assessment_attempts AS submitted
                      WHERE submitted.assessment_definition_id = definition.id
                        AND submitted.enrolment_id = enrolment.id
                        AND submitted.attempt_status = 'submitted'
                      ORDER BY submitted.attempt_number DESC
                      LIMIT 1
                 ) AS latest_score_percentage,
                 (
                     SELECT submitted.passed
                       FROM private.discipleship_assessment_attempts AS submitted
                      WHERE submitted.assessment_definition_id = definition.id
                        AND submitted.enrolment_id = enrolment.id
                        AND submitted.attempt_status = 'submitted'
                      ORDER BY submitted.attempt_number DESC
                      LIMIT 1
                 ) AS latest_passed
      ) AS attempts ON true
     WHERE enrolment.organization_id = v_organization_id
       AND enrolment.church_id = p_church_id
       AND enrolment.learner_user_id = v_actor_id
       AND enrolment.enrolment_status IN ('active', 'completed');

    RETURN v_assessments;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_my_discipleship_assessment(p_enrolment_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_assessment record;
    v_questions jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to open your course assessment.'
            USING ERRCODE = '42501';
    END IF;

    SELECT enrolment.id AS enrolment_id,
           enrolment.organization_id,
           enrolment.church_id,
           enrolment.enrolment_status,
           publication.id AS publication_id,
           version.id AS course_version_id,
           version.course_title,
           version.version_number,
           definition.id AS assessment_id,
           definition.title AS assessment_title,
           definition.instructions,
           definition.pass_percentage,
           definition.max_attempts,
           definition.questions
      INTO v_assessment
      FROM private.discipleship_enrolments AS enrolment
      JOIN private.discipleship_branch_publications AS publication
        ON publication.organization_id = enrolment.organization_id
       AND publication.church_id = enrolment.church_id
       AND publication.id = enrolment.publication_id
      JOIN private.discipleship_course_versions AS version
        ON version.organization_id = publication.organization_id
       AND version.curriculum_id = publication.curriculum_id
       AND version.id = publication.course_version_id
      JOIN private.discipleship_assessment_definitions AS definition
        ON definition.organization_id = version.organization_id
       AND definition.curriculum_id = version.curriculum_id
       AND definition.course_version_id = version.id
     WHERE enrolment.id = p_enrolment_id
       AND enrolment.learner_user_id = v_actor_id
       AND enrolment.enrolment_status IN ('active', 'completed');

    IF NOT FOUND OR NOT private.discipleship_user_is_eligible_branch_member(
        v_actor_id, v_assessment.organization_id, v_assessment.church_id
    ) THEN
        RAISE EXCEPTION 'This assessment is unavailable.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            question.value - 'correct_option_key'
            ORDER BY question.ordinality
        ),
        '[]'::jsonb
    )
      INTO v_questions
      FROM pg_catalog.jsonb_array_elements(v_assessment.questions)
           WITH ORDINALITY AS question(value, ordinality);

    RETURN pg_catalog.jsonb_build_object(
        'assessment_id', v_assessment.assessment_id,
        'enrolment_id', v_assessment.enrolment_id,
        'course_version_id', v_assessment.course_version_id,
        'course_title', v_assessment.course_title,
        'version_number', v_assessment.version_number,
        'assessment_title', v_assessment.assessment_title,
        'instructions', v_assessment.instructions,
        'pass_percentage', v_assessment.pass_percentage,
        'max_attempts', v_assessment.max_attempts,
        'questions', v_questions
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.start_my_discipleship_assessment(p_enrolment_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_enrolment record;
    v_definition private.discipleship_assessment_definitions%ROWTYPE;
    v_attempt_id uuid;
    v_attempt_number integer;
    v_attempt_status text;
    v_attempts_used integer;
BEGIN
    IF v_actor_id IS NULL OR p_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to start your assessment.'
            USING ERRCODE = '42501';
    END IF;

    SELECT enrolment.id,
           enrolment.organization_id,
           enrolment.church_id,
           enrolment.publication_id,
           enrolment.learner_user_id,
           enrolment.enrolment_status,
           publication.curriculum_id,
           publication.course_version_id
      INTO v_enrolment
      FROM private.discipleship_enrolments AS enrolment
      JOIN private.discipleship_branch_publications AS publication
        ON publication.organization_id = enrolment.organization_id
       AND publication.church_id = enrolment.church_id
       AND publication.id = enrolment.publication_id
     WHERE enrolment.id = p_enrolment_id
       AND enrolment.learner_user_id = v_actor_id
       AND enrolment.enrolment_status IN ('active', 'completed')
     FOR UPDATE OF enrolment;

    IF NOT FOUND OR NOT private.discipleship_user_is_eligible_branch_member(
        v_actor_id, v_enrolment.organization_id, v_enrolment.church_id
    ) THEN
        RAISE EXCEPTION 'This course enrolment is unavailable for assessment.'
            USING ERRCODE = '42501';
    END IF;

    SELECT definition.*
      INTO v_definition
      FROM private.discipleship_assessment_definitions AS definition
     WHERE definition.organization_id = v_enrolment.organization_id
       AND definition.curriculum_id = v_enrolment.curriculum_id
       AND definition.course_version_id = v_enrolment.course_version_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'No assessment is available for this exact course version.'
            USING ERRCODE = '55000';
    END IF;

    SELECT attempt.id, attempt.attempt_number, attempt.attempt_status
      INTO v_attempt_id, v_attempt_number, v_attempt_status
      FROM private.discipleship_assessment_attempts AS attempt
     WHERE attempt.assessment_definition_id = v_definition.id
       AND attempt.enrolment_id = v_enrolment.id
       AND attempt.attempt_status = 'in_progress'
     ORDER BY attempt.attempt_number DESC
     LIMIT 1;

    IF FOUND THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_in_progress',
            'attempt_id', v_attempt_id,
            'attempt_number', v_attempt_number,
            'question_count', pg_catalog.jsonb_array_length(v_definition.questions)
        );
    END IF;

    SELECT pg_catalog.count(*)::integer
      INTO v_attempts_used
      FROM private.discipleship_assessment_attempts AS attempt
     WHERE attempt.assessment_definition_id = v_definition.id
       AND attempt.enrolment_id = v_enrolment.id;

    IF v_attempts_used >= v_definition.max_attempts THEN
        RAISE EXCEPTION 'You have used the maximum number of attempts for this assessment.'
            USING ERRCODE = '55000';
    END IF;

    v_attempt_number := v_attempts_used + 1;

    INSERT INTO private.discipleship_assessment_attempts (
        organization_id, curriculum_id, course_version_id, church_id,
        publication_id, enrolment_id, assessment_definition_id,
        learner_user_id, attempt_number, question_count
    )
    VALUES (
        v_enrolment.organization_id, v_enrolment.curriculum_id,
        v_enrolment.course_version_id, v_enrolment.church_id,
        v_enrolment.publication_id, v_enrolment.id, v_definition.id,
        v_actor_id, v_attempt_number,
        pg_catalog.jsonb_array_length(v_definition.questions)
    )
    RETURNING id INTO v_attempt_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        curriculum_id, publication_id, enrolment_id, action, details
    )
    VALUES (
        v_enrolment.organization_id, v_enrolment.church_id,
        v_actor_id, v_actor_id, v_enrolment.curriculum_id,
        v_enrolment.publication_id, v_enrolment.id,
        'assessment_attempt_started',
        pg_catalog.jsonb_build_object(
            'assessment_id', v_definition.id,
            'attempt_id', v_attempt_id,
            'attempt_number', v_attempt_number
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'started',
        'attempt_id', v_attempt_id,
        'attempt_number', v_attempt_number,
        'question_count', pg_catalog.jsonb_array_length(v_definition.questions)
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.submit_my_discipleship_assessment(
    p_attempt_id uuid,
    p_answers jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_attempt private.discipleship_assessment_attempts%ROWTYPE;
    v_enrolment_status text;
    v_questions jsonb;
    v_question_count integer;
    v_answer_count integer;
    v_distinct_answer_count integer;
    v_correct_count integer;
    v_score integer;
    v_pass_percentage integer;
    v_passed boolean;
BEGIN
    IF v_actor_id IS NULL OR p_attempt_id IS NULL
       OR pg_catalog.jsonb_typeof(p_answers) IS DISTINCT FROM 'array' THEN
        RAISE EXCEPTION 'Submit a complete set of assessment answers.'
            USING ERRCODE = '22023';
    END IF;

    SELECT attempt.*
      INTO v_attempt
      FROM private.discipleship_assessment_attempts AS attempt
     WHERE attempt.id = p_attempt_id
       AND attempt.learner_user_id = v_actor_id
     FOR UPDATE;

    IF NOT FOUND OR NOT private.discipleship_user_is_eligible_branch_member(
        v_actor_id, v_attempt.organization_id, v_attempt.church_id
    ) THEN
        RAISE EXCEPTION 'This assessment attempt is unavailable.'
            USING ERRCODE = '42501';
    END IF;

    -- A network retry after a successful submission returns the immutable
    -- result; it never inserts answers again or changes the score.
    IF v_attempt.attempt_status = 'submitted' THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_submitted',
            'attempt_id', v_attempt.id,
            'attempt_number', v_attempt.attempt_number,
            'score_percentage', v_attempt.score_percentage,
            'passed', v_attempt.passed,
            'question_count', v_attempt.question_count,
            'submitted_at', v_attempt.submitted_at
        );
    END IF;

    SELECT enrolment.enrolment_status
      INTO v_enrolment_status
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.id = v_attempt.enrolment_id
       AND enrolment.learner_user_id = v_actor_id;

    IF NOT FOUND OR v_enrolment_status NOT IN ('active', 'completed') THEN
        RAISE EXCEPTION 'A withdrawn course enrolment cannot submit a new assessment attempt.'
            USING ERRCODE = '55000';
    END IF;

    SELECT definition.questions, definition.pass_percentage
      INTO v_questions, v_pass_percentage
      FROM private.discipleship_assessment_definitions AS definition
     WHERE definition.id = v_attempt.assessment_definition_id
       AND definition.organization_id = v_attempt.organization_id
       AND definition.curriculum_id = v_attempt.curriculum_id
       AND definition.course_version_id = v_attempt.course_version_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The immutable assessment definition is unavailable.'
            USING ERRCODE = '55000';
    END IF;

    v_question_count := pg_catalog.jsonb_array_length(v_questions);
    v_answer_count := pg_catalog.jsonb_array_length(p_answers);

    IF v_answer_count <> v_question_count
       OR v_answer_count <> v_attempt.question_count THEN
        RAISE EXCEPTION 'Submit exactly one answer for every assessment question.'
            USING ERRCODE = '22023';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_catalog.jsonb_array_elements(p_answers) AS answer(value)
         WHERE pg_catalog.jsonb_typeof(answer.value) IS DISTINCT FROM 'object'
            OR answer.value - ARRAY['question_key', 'option_key']::text[] <> '{}'::jsonb
            OR answer.value->>'question_key' IS NULL
            OR answer.value->>'option_key' IS NULL
            OR (answer.value->>'question_key') !~ '^[a-zA-Z0-9][a-zA-Z0-9._:-]{0,63}$'
            OR (answer.value->>'option_key') !~ '^[a-zA-Z0-9][a-zA-Z0-9._:-]{0,63}$'
    ) THEN
        RAISE EXCEPTION 'Each answer must contain only a valid question key and option key.'
            USING ERRCODE = '22023';
    END IF;

    SELECT pg_catalog.count(*)::integer,
           pg_catalog.count(DISTINCT answer.value->>'question_key')::integer
      INTO v_answer_count, v_distinct_answer_count
      FROM pg_catalog.jsonb_array_elements(p_answers) AS answer(value);

    IF v_answer_count <> v_question_count
       OR v_distinct_answer_count <> v_question_count THEN
        RAISE EXCEPTION 'Each assessment question must be answered exactly once.'
            USING ERRCODE = '22023';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM pg_catalog.jsonb_array_elements(p_answers) AS answer(value)
         WHERE NOT EXISTS (
             SELECT 1
               FROM pg_catalog.jsonb_array_elements(v_questions) AS question(value)
              WHERE question.value->>'question_key' = answer.value->>'question_key'
                AND EXISTS (
                    SELECT 1
                      FROM pg_catalog.jsonb_array_elements(question.value->'options') AS option(value)
                     WHERE option.value->>'option_key' = answer.value->>'option_key'
                )
         )
    ) THEN
        RAISE EXCEPTION 'An answer references an unknown question or option.'
            USING ERRCODE = '22023';
    END IF;

    SELECT pg_catalog.count(*) FILTER (
               WHERE answer.value->>'option_key' = question.value->>'correct_option_key'
           )::integer
      INTO v_correct_count
      FROM pg_catalog.jsonb_array_elements(v_questions) AS question(value)
      JOIN pg_catalog.jsonb_array_elements(p_answers) AS answer(value)
        ON answer.value->>'question_key' = question.value->>'question_key';

    v_score := pg_catalog.floor((v_correct_count::numeric * 100) / v_question_count)::integer;
    v_passed := v_score >= v_pass_percentage;

    INSERT INTO private.discipleship_assessment_attempt_answers (
        attempt_id, question_key, selected_option_key
    )
    SELECT p_attempt_id,
           answer.value->>'question_key',
           answer.value->>'option_key'
      FROM pg_catalog.jsonb_array_elements(p_answers) AS answer(value);

    UPDATE private.discipleship_assessment_attempts
       SET attempt_status = 'submitted',
           score_percentage = v_score,
           passed = v_passed,
           submitted_at = pg_catalog.statement_timestamp()
     WHERE id = p_attempt_id
       AND attempt_status = 'in_progress';

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        curriculum_id, publication_id, enrolment_id, action, details
    )
    VALUES (
        v_attempt.organization_id, v_attempt.church_id,
        v_actor_id, v_actor_id, v_attempt.curriculum_id,
        v_attempt.publication_id, v_attempt.enrolment_id,
        'assessment_attempt_submitted',
        pg_catalog.jsonb_build_object(
            'assessment_id', v_attempt.assessment_definition_id,
            'attempt_id', v_attempt.id,
            'attempt_number', v_attempt.attempt_number,
            'score_percentage', v_score,
            'passed', v_passed
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'submitted',
        'attempt_id', p_attempt_id,
        'attempt_number', v_attempt.attempt_number,
        'score_percentage', v_score,
        'passed', v_passed,
        'question_count', v_question_count
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_assessment_attempts(
    p_enrolment_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_enrolment record;
    v_attempts jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to view your assessment history.'
            USING ERRCODE = '42501';
    END IF;

    SELECT enrolment.organization_id, enrolment.church_id, enrolment.id
      INTO v_enrolment
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.id = p_enrolment_id
       AND enrolment.learner_user_id = v_actor_id;

    IF NOT FOUND OR NOT private.discipleship_user_is_eligible_branch_member(
        v_actor_id, v_enrolment.organization_id, v_enrolment.church_id
    ) THEN
        RAISE EXCEPTION 'This assessment history is unavailable.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'attempt_id', attempt.id,
                'assessment_id', attempt.assessment_definition_id,
                'attempt_number', attempt.attempt_number,
                'attempt_status', attempt.attempt_status,
                'question_count', attempt.question_count,
                'score_percentage', attempt.score_percentage,
                'passed', attempt.passed,
                'started_at', attempt.started_at,
                'submitted_at', attempt.submitted_at
            )
            ORDER BY attempt.attempt_number DESC
        ),
        '[]'::jsonb
    )
      INTO v_attempts
      FROM private.discipleship_assessment_attempts AS attempt
     WHERE attempt.enrolment_id = p_enrolment_id
       AND attempt.learner_user_id = v_actor_id;

    RETURN v_attempts;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_my_discipleship_assessment_attempt(p_attempt_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_attempt record;
    v_answers jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_attempt_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to view your assessment attempt.'
            USING ERRCODE = '42501';
    END IF;

    SELECT attempt.*,
           definition.title AS assessment_title,
           definition.questions
      INTO v_attempt
      FROM private.discipleship_assessment_attempts AS attempt
      JOIN private.discipleship_assessment_definitions AS definition
        ON definition.id = attempt.assessment_definition_id
       AND definition.organization_id = attempt.organization_id
       AND definition.curriculum_id = attempt.curriculum_id
       AND definition.course_version_id = attempt.course_version_id
     WHERE attempt.id = p_attempt_id
       AND attempt.learner_user_id = v_actor_id;

    IF NOT FOUND OR NOT private.discipleship_user_is_eligible_branch_member(
        v_actor_id, v_attempt.organization_id, v_attempt.church_id
    ) THEN
        RAISE EXCEPTION 'This assessment attempt is unavailable.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'question_key', question.value->>'question_key',
                'prompt', question.value->>'prompt',
                'selected_option_key', answer.selected_option_key,
                'selected_option_label', selected_option.value->>'label'
            )
            ORDER BY question.ordinality
        ),
        '[]'::jsonb
    )
      INTO v_answers
      FROM pg_catalog.jsonb_array_elements(v_attempt.questions)
           WITH ORDINALITY AS question(value, ordinality)
      LEFT JOIN private.discipleship_assessment_attempt_answers AS answer
        ON answer.attempt_id = v_attempt.id
       AND answer.question_key = question.value->>'question_key'
      LEFT JOIN LATERAL pg_catalog.jsonb_array_elements(question.value->'options')
           AS selected_option(value)
        ON selected_option.value->>'option_key' = answer.selected_option_key;

    RETURN pg_catalog.jsonb_build_object(
        'attempt_id', v_attempt.id,
        'assessment_id', v_attempt.assessment_definition_id,
        'assessment_title', v_attempt.assessment_title,
        'attempt_number', v_attempt.attempt_number,
        'attempt_status', v_attempt.attempt_status,
        'question_count', v_attempt.question_count,
        'score_percentage', v_attempt.score_percentage,
        'passed', v_attempt.passed,
        'started_at', v_attempt.started_at,
        'submitted_at', v_attempt.submitted_at,
        'answers', v_answers
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_cohort_assessment_summaries(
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
    v_summaries jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select an active branch to view cohort assessment summaries.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS branch
      JOIN public.churches AS church
        ON church.id = branch.church_id
     WHERE branch.church_id = p_church_id
       AND branch.branch_status = 'approved'
       AND church.status = 'approved';

    IF NOT FOUND OR NOT private.discipleship_user_is_eligible_branch_member(
        v_actor_id, v_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'You are not an eligible member of this branch.'
            USING ERRCODE = '42501';
    END IF;

    WITH accessible_cohorts AS (
        SELECT cohort.id AS cohort_id,
               cohort.organization_id,
               cohort.church_id,
               cohort.publication_id,
               cohort.title AS cohort_title,
               version.course_title,
               definition.id AS assessment_id
          FROM private.discipleship_cohorts AS cohort
          JOIN private.discipleship_branch_publications AS publication
            ON publication.id = cohort.publication_id
           AND publication.organization_id = cohort.organization_id
           AND publication.church_id = cohort.church_id
          JOIN private.discipleship_course_versions AS version
            ON version.id = publication.course_version_id
           AND version.organization_id = publication.organization_id
           AND version.curriculum_id = publication.curriculum_id
          JOIN private.discipleship_assessment_definitions AS definition
            ON definition.organization_id = version.organization_id
           AND definition.curriculum_id = version.curriculum_id
           AND definition.course_version_id = version.id
         WHERE cohort.organization_id = v_organization_id
           AND cohort.church_id = p_church_id
           AND cohort.cohort_status = 'open'
           AND (
                private.discipleship_user_can_manage_branch(
                    v_actor_id, v_organization_id, p_church_id
                )
                OR private.discipleship_user_is_eligible_cohort_facilitator(
                    v_actor_id, cohort.id
                )
           )
    ),
    eligible_learners AS (
        SELECT DISTINCT cohort.cohort_id,
               participant.participant_user_id
          FROM accessible_cohorts AS cohort
          JOIN private.discipleship_cohort_participants AS participant
            ON participant.organization_id = cohort.organization_id
           AND participant.church_id = cohort.church_id
           AND participant.cohort_id = cohort.cohort_id
           AND participant.participant_status = 'active'
          JOIN private.discipleship_enrolments AS enrolment
            ON enrolment.organization_id = cohort.organization_id
           AND enrolment.church_id = cohort.church_id
           AND enrolment.publication_id = cohort.publication_id
           AND enrolment.learner_user_id = participant.participant_user_id
           AND enrolment.enrolment_status IN ('active', 'completed')
         WHERE private.discipleship_user_is_eligible_cohort_participant(
            participant.participant_user_id, cohort.cohort_id
         )
    ),
    latest_attempts AS (
        SELECT eligible.cohort_id,
               eligible.participant_user_id,
               attempt.score_percentage,
               attempt.passed,
               pg_catalog.row_number() OVER (
                   PARTITION BY eligible.cohort_id, eligible.participant_user_id
                   ORDER BY attempt.attempt_number DESC, attempt.submitted_at DESC
               ) AS attempt_rank
          FROM eligible_learners AS eligible
          JOIN accessible_cohorts AS cohort
            ON cohort.cohort_id = eligible.cohort_id
          JOIN private.discipleship_enrolments AS enrolment
            ON enrolment.organization_id = cohort.organization_id
           AND enrolment.church_id = cohort.church_id
           AND enrolment.publication_id = cohort.publication_id
           AND enrolment.learner_user_id = eligible.participant_user_id
           AND enrolment.enrolment_status IN ('active', 'completed')
          JOIN private.discipleship_assessment_definitions AS definition
            ON definition.id = cohort.assessment_id
           AND definition.organization_id = cohort.organization_id
          JOIN private.discipleship_assessment_attempts AS attempt
            ON attempt.assessment_definition_id = definition.id
           AND attempt.enrolment_id = enrolment.id
           AND attempt.learner_user_id = eligible.participant_user_id
           AND attempt.attempt_status = 'submitted'
    ),
    cohort_metrics AS (
        SELECT cohort.cohort_id,
               cohort.cohort_title,
               cohort.course_title,
               pg_catalog.count(DISTINCT eligible.participant_user_id)::integer AS eligible_count,
               pg_catalog.count(DISTINCT latest.participant_user_id)
                   FILTER (WHERE latest.attempt_rank = 1)::integer AS assessed_count,
               pg_catalog.count(DISTINCT latest.participant_user_id)
                   FILTER (WHERE latest.attempt_rank = 1 AND latest.passed IS TRUE)::integer AS passed_count,
               pg_catalog.round(
                   pg_catalog.avg(latest.score_percentage::numeric)
                       FILTER (WHERE latest.attempt_rank = 1),
                   1
               ) AS average_score
          FROM accessible_cohorts AS cohort
          LEFT JOIN eligible_learners AS eligible
            ON eligible.cohort_id = cohort.cohort_id
          LEFT JOIN latest_attempts AS latest
            ON latest.cohort_id = cohort.cohort_id
           AND latest.participant_user_id = eligible.participant_user_id
         GROUP BY cohort.cohort_id, cohort.cohort_title, cohort.course_title
    )
    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            CASE
                WHEN metric.eligible_count < 10 THEN
                    pg_catalog.jsonb_build_object(
                        'cohort_id', metric.cohort_id,
                        'cohort_title', metric.cohort_title,
                        'course_title', metric.course_title,
                        'suppressed', true,
                        'minimum_eligible_learners', 10
                    )
                ELSE
                    pg_catalog.jsonb_build_object(
                        'cohort_id', metric.cohort_id,
                        'cohort_title', metric.cohort_title,
                        'course_title', metric.course_title,
                        'suppressed', false,
                        'minimum_eligible_learners', 10,
                        'eligible_learners', metric.eligible_count,
                        'assessed_learners', metric.assessed_count,
                        'passed_learners', metric.passed_count,
                        'pass_rate_percentage', CASE
                            WHEN metric.assessed_count = 0 THEN NULL
                            ELSE pg_catalog.round(
                                metric.passed_count::numeric * 100 / metric.assessed_count,
                                1
                            )
                        END,
                        'average_score_percentage', metric.average_score
                    )
            END
            ORDER BY metric.cohort_title, metric.cohort_id
        ),
        '[]'::jsonb
    )
      INTO v_summaries
      FROM cohort_metrics AS metric;

    RETURN v_summaries;
END;
$function$;

-- Explicit least-privilege grants. All learner data goes through auth.uid()
-- and is scoped to the caller's exact active branch/enrolment.
ALTER FUNCTION private.validate_discipleship_assessment_definition() OWNER TO postgres;
ALTER FUNCTION private.prevent_discipleship_assessment_definition_mutation() OWNER TO postgres;
ALTER FUNCTION private.guard_discipleship_assessment_attempt_update() OWNER TO postgres;
ALTER FUNCTION private.guard_discipleship_assessment_answer_mutation() OWNER TO postgres;

REVOKE ALL ON FUNCTION public.list_my_discipleship_assessment_course_versions(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_my_discipleship_assessment_definitions(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.create_my_discipleship_assessment_definition(uuid,uuid,text,text,jsonb,integer,integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_my_discipleship_assessments(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_my_discipleship_assessment(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.start_my_discipleship_assessment(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.submit_my_discipleship_assessment(uuid,jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_my_discipleship_assessment_attempts(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.get_my_discipleship_assessment_attempt(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_my_discipleship_cohort_assessment_summaries(uuid) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.list_my_discipleship_assessment_course_versions(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_assessment_definitions(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_my_discipleship_assessment_definition(uuid,uuid,text,text,jsonb,integer,integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_assessments(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_discipleship_assessment(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.start_my_discipleship_assessment(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.submit_my_discipleship_assessment(uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_assessment_attempts(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_discipleship_assessment_attempt(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_cohort_assessment_summaries(uuid) TO authenticated;

COMMIT;
