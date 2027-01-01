\set ON_ERROR_STOP on

-- P4.3-B replays M2 → P3 → P4.0 → P4.1 → P4.2-A → P4.2-B → P4.3-A → P4.3-B.
\ir p4-3a-discipleship-mentorship-consent.postgres.sql
\ir ../supabase/migrations/20270101220000_p43b_discipleship_course_knowledge_assessments.sql

DO $p43b_runtime$
DECLARE
    v_org_id uuid;
    v_publication_id uuid := '64200000-0000-4000-8000-000000000001';
    v_course_version_id uuid := '64100000-0000-4000-8000-000000000001';
    v_enrolment_id uuid;
    v_assessment_id uuid;
    v_attempt_one uuid;
    v_attempt_two uuid;
    v_cohort_id uuid;
    v_mentor_assignment_id uuid;
    v_result jsonb;
    v_assessments jsonb;
    v_questions jsonb;
    v_history jsonb;
    v_attempt_detail jsonb;
    v_definitions jsonb;
    v_mentor_view jsonb;
    v_summaries jsonb;
    v_rejected boolean := false;
    v_score integer;
    v_enrolment_status text;
BEGIN
    SELECT organization_id INTO v_org_id
      FROM public.church_organization_branches
     WHERE church_id = '10000000-0000-4000-8000-000000000001';

    SELECT id INTO v_enrolment_id
      FROM private.discipleship_enrolments
     WHERE publication_id = v_publication_id
       AND learner_user_id = '20000000-0000-4000-8000-000000000002'
       AND enrolment_status = 'active'
     ORDER BY enrolled_at DESC, id DESC
     LIMIT 1;

    IF v_org_id IS NULL OR v_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'P4.3-B acceptance fixture is missing its organization or learner enrolment.';
    END IF;

    -- Organization Owner authors one immutable assessment for the exact
    -- course-version ID used by the P4.2-B/ P4.3-A fixture.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );

    IF NOT EXISTS (
        SELECT 1
          FROM public.list_my_discipleship_assessment_course_versions(v_org_id) AS course
         WHERE course.course_version_id = v_course_version_id
           AND course.course_title = 'Learning Together'
           AND course.has_assessment IS FALSE
    ) THEN
        RAISE EXCEPTION 'P4.3-B course-version authoring options omitted the exact immutable course version.';
    END IF;

    v_result := public.create_my_discipleship_assessment_definition(
        v_org_id,
        v_course_version_id,
        'Learning Together Knowledge Check',
        'A low-stakes check of the course content. This is not an assessment of faith or spiritual maturity.',
        '[
          {
            "question_key": "foundation",
            "question_type": "single_choice",
            "prompt": "Which statement best describes the foundation taught in this lesson?",
            "options": [
              {"option_key": "a", "label": "A personal achievement score."},
              {"option_key": "b", "label": "The course lesson''s central teaching."},
              {"option_key": "c", "label": "A church attendance ranking."}
            ],
            "correct_option_key": "b"
          },
          {
            "question_key": "practice",
            "question_type": "true_false",
            "prompt": "A learner should be able to review their own learning progress.",
            "options": [
              {"option_key": "true", "label": "True"},
              {"option_key": "false", "label": "False"}
            ],
            "correct_option_key": "true"
          },
          {
            "question_key": "version",
            "question_type": "single_choice",
            "prompt": "What does an immutable course version preserve?",
            "options": [
              {"option_key": "a", "label": "The exact published lesson content."},
              {"option_key": "b", "label": "A learner''s pastoral records."},
              {"option_key": "c", "label": "A public list of assessment answers."}
            ],
            "correct_option_key": "a"
          }
        ]'::jsonb,
        67,
        2
    );
    v_assessment_id := (v_result->>'assessment_id')::uuid;

    IF v_result->>'status' <> 'created' OR v_assessment_id IS NULL THEN
        RAISE EXCEPTION 'P4.3-B assessment definition was not created.';
    END IF;

    -- Owner-facing definition list must not return assessment questions or
    -- answer keys, even though the owner authored the definition.
    v_definitions := public.list_my_discipleship_assessment_definitions(v_org_id);
    IF pg_catalog.jsonb_array_length(v_definitions) <> 1
       OR v_definitions::text LIKE '%correct_option_key%'
       OR v_definitions::text LIKE '%option_key%' THEN
        RAISE EXCEPTION 'P4.3-B curriculum manager definition metadata exposed assessment answer keys.';
    END IF;

    -- A duplicate definition for the same immutable course version is denied.
    v_rejected := false;
    BEGIN
        PERFORM public.create_my_discipleship_assessment_definition(
            v_org_id, v_course_version_id, 'Second Assessment', NULL,
            '[
              {"question_key":"one","question_type":"true_false","prompt":"A valid true or false question.",
               "options":[{"option_key":"yes","label":"Yes"},{"option_key":"no","label":"No"}],
               "correct_option_key":"yes"}
            ]'::jsonb,
            50, 1
        );
    EXCEPTION WHEN unique_violation THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-B allowed more than one assessment definition for one course version.';
    END IF;

    -- Malformed definitions (including duplicate question keys) fail at the
    -- database validation trigger, not merely in the browser.
    v_rejected := false;
    BEGIN
        INSERT INTO private.discipleship_assessment_definitions (
            organization_id, curriculum_id, course_version_id, title,
            questions, pass_percentage, max_attempts, created_by
        )
        VALUES (
            v_org_id,
            (SELECT curriculum_id FROM private.discipleship_course_versions WHERE id = v_course_version_id),
            v_course_version_id,
            'Invalid Duplicate Question Test',
            '[
              {"question_key":"dup","question_type":"true_false","prompt":"Question one has enough text.",
               "options":[{"option_key":"a","label":"A"},{"option_key":"b","label":"B"}],"correct_option_key":"a"},
              {"question_key":"dup","question_type":"true_false","prompt":"Question two has enough text.",
               "options":[{"option_key":"a","label":"A"},{"option_key":"b","label":"B"}],"correct_option_key":"a"}
            ]'::jsonb,
            50, 1, '20000000-0000-4000-8000-000000000001'
        );
    EXCEPTION WHEN invalid_parameter_value THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-B accepted duplicate question keys in an assessment definition.';
    END IF;

    v_rejected := false;
    BEGIN
        INSERT INTO private.discipleship_assessment_definitions (
            organization_id, curriculum_id, course_version_id, title,
            questions, pass_percentage, max_attempts, created_by
        )
        VALUES (
            v_org_id,
            (SELECT curriculum_id FROM private.discipleship_course_versions WHERE id = v_course_version_id),
            v_course_version_id,
            'Invalid Correct Option Test',
            '[
              {"question_key":"bad","question_type":"true_false","prompt":"Question prompt has enough text.",
               "options":[{"option_key":"a","label":"A"},{"option_key":"b","label":"B"}],
               "correct_option_key":"unknown"}
            ]'::jsonb,
            50, 1, '20000000-0000-4000-8000-000000000001'
        );
    EXCEPTION WHEN invalid_parameter_value THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-B accepted a correct answer key that did not belong to the question options.';
    END IF;

    -- Assessment definition updates/deletes are rejected even at the table
    -- boundary. A correction requires a new immutable course version.
    v_rejected := false;
    BEGIN
        UPDATE private.discipleship_assessment_definitions
           SET title = 'Mutated assessment'
         WHERE id = v_assessment_id;
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-B allowed an immutable assessment definition to be updated.';
    END IF;

    -- A branch member can see only assessments for their own exact active or
    -- completed enrolments. The sanitized question RPC must omit every key.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );

    v_assessments := public.list_my_discipleship_assessments(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_assessments) <> 1
       OR v_assessments->0->>'enrolment_id' <> v_enrolment_id::text
       OR v_assessments->0->>'assessment_id' <> v_assessment_id::text
       OR v_assessments->0->>'remaining_attempts' <> '2' THEN
        RAISE EXCEPTION 'P4.3-B learner assessment catalogue did not return only the learner''s enrolled course assessment.';
    END IF;

    v_questions := public.get_my_discipleship_assessment(v_enrolment_id);
    IF pg_catalog.jsonb_array_length(v_questions->'questions') <> 3
       OR v_questions::text LIKE '%correct_option_key%'
       OR v_questions::text LIKE '%"correct_option"%'
       OR v_questions::text LIKE '%"answer_key"%' THEN
        RAISE EXCEPTION 'P4.3-B learner question read exposed the server-side correct answer key.';
    END IF;

    -- Starting twice is idempotent and returns the same in-progress attempt.
    v_result := public.start_my_discipleship_assessment(v_enrolment_id);
    v_attempt_one := (v_result->>'attempt_id')::uuid;
    IF v_result->>'status' <> 'started'
       OR v_result->>'attempt_number' <> '1'
       OR v_attempt_one IS NULL THEN
        RAISE EXCEPTION 'P4.3-B did not start learner assessment attempt one.';
    END IF;

    v_result := public.start_my_discipleship_assessment(v_enrolment_id);
    IF v_result->>'status' <> 'already_in_progress'
       OR (v_result->>'attempt_id')::uuid <> v_attempt_one THEN
        RAISE EXCEPTION 'P4.3-B start retry created a duplicate in-progress attempt.';
    END IF;

    -- An organization owner who is not the enrolment owner cannot open or
    -- start the learner's assessment using the learner's enrolment identifier.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );
    v_rejected := false;
    BEGIN
        PERFORM public.get_my_discipleship_assessment(v_enrolment_id);
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-B allowed an organization owner to read another learner''s assessment questions.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.start_my_discipleship_assessment(v_enrolment_id);
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-B allowed an organization owner to start another learner''s assessment.';
    END IF;

    -- Learner submits incomplete and duplicate answer sets; both are rejected.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );
    v_rejected := false;
    BEGIN
        PERFORM public.submit_my_discipleship_assessment(
            v_attempt_one,
            '[{"question_key":"foundation","option_key":"b"}]'::jsonb
        );
    EXCEPTION WHEN invalid_parameter_value THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-B accepted an incomplete answer set.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.submit_my_discipleship_assessment(
            v_attempt_one,
            '[
              {"question_key":"foundation","option_key":"b"},
              {"question_key":"foundation","option_key":"a"},
              {"question_key":"version","option_key":"a"}
            ]'::jsonb
        );
    EXCEPTION WHEN invalid_parameter_value THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-B accepted duplicate question answers.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.submit_my_discipleship_assessment(
            v_attempt_one,
            '[
              {"question_key":"foundation","option_key":"b"},
              {"question_key":"practice","option_key":"true"},
              {"question_key":"version","option_key":"unknown"}
            ]'::jsonb
        );
    EXCEPTION WHEN invalid_parameter_value THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-B accepted an unknown answer option.';
    END IF;

    -- One correct and two incorrect responses yields floor(100/3)=33 and a
    -- failed knowledge check. Failure does not alter the enrolment lifecycle.
    v_result := public.submit_my_discipleship_assessment(
        v_attempt_one,
        '[
          {"question_key":"foundation","option_key":"b"},
          {"question_key":"practice","option_key":"false"},
          {"question_key":"version","option_key":"b"}
        ]'::jsonb
    );
    IF v_result->>'status' <> 'submitted'
       OR v_result->>'score_percentage' <> '33'
       OR v_result->>'passed' <> 'false' THEN
        RAISE EXCEPTION 'P4.3-B did not calculate the expected server-side score and fail result.';
    END IF;

    -- Replaying with different answers cannot rewrite the submitted score.
    v_result := public.submit_my_discipleship_assessment(
        v_attempt_one,
        '[
          {"question_key":"foundation","option_key":"b"},
          {"question_key":"practice","option_key":"true"},
          {"question_key":"version","option_key":"a"}
        ]'::jsonb
    );
    IF v_result->>'status' <> 'already_submitted'
       OR v_result->>'score_percentage' <> '33'
       OR v_result->>'passed' <> 'false' THEN
        RAISE EXCEPTION 'P4.3-B replay changed a submitted attempt result.';
    END IF;

    v_attempt_detail := public.get_my_discipleship_assessment_attempt(v_attempt_one);
    IF v_attempt_detail->>'score_percentage' <> '33'
       OR pg_catalog.jsonb_array_length(v_attempt_detail->'answers') <> 3
       OR v_attempt_detail::text LIKE '%correct_option_key%' THEN
        RAISE EXCEPTION 'P4.3-B learner-owned attempt review is missing answers or exposes the correct answer key.';
    END IF;

    -- A second and final attempt is allowed; all correct answers produce 100%.
    v_result := public.start_my_discipleship_assessment(v_enrolment_id);
    v_attempt_two := (v_result->>'attempt_id')::uuid;
    IF v_result->>'attempt_number' <> '2' OR v_attempt_two IS NULL THEN
        RAISE EXCEPTION 'P4.3-B did not permit the second configured attempt.';
    END IF;

    v_result := public.submit_my_discipleship_assessment(
        v_attempt_two,
        '[
          {"question_key":"foundation","option_key":"b"},
          {"question_key":"practice","option_key":"true"},
          {"question_key":"version","option_key":"a"}
        ]'::jsonb
    );
    IF v_result->>'score_percentage' <> '100'
       OR v_result->>'passed' <> 'true' THEN
        RAISE EXCEPTION 'P4.3-B did not calculate the expected full-score passing result.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.start_my_discipleship_assessment(v_enrolment_id);
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-B exceeded the configured maximum attempt count.';
    END IF;

    v_history := public.list_my_discipleship_assessment_attempts(v_enrolment_id);
    IF pg_catalog.jsonb_array_length(v_history) <> 2
       OR v_history->0->>'attempt_number' <> '2'
       OR v_history->0->>'passed' <> 'true'
       OR v_history->1->>'score_percentage' <> '33' THEN
        RAISE EXCEPTION 'P4.3-B learner assessment history did not preserve both immutable attempts.';
    END IF;

    SELECT enrolment.enrolment_status
      INTO v_enrolment_status
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.id = v_enrolment_id;
    IF v_enrolment_status <> 'active' THEN
        RAISE EXCEPTION 'P4.3-B assessment failure or success changed the P4.1 course enrolment state.';
    END IF;

    -- A different eligible account cannot access the original learner's
    -- attempt, despite knowing its UUID.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000006',
        false
    );
    v_rejected := false;
    BEGIN
        PERFORM public.get_my_discipleship_assessment_attempt(v_attempt_one);
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-B allowed another branch member to read a learner''s assessment answers.';
    END IF;

    -- P4.3-A mentor course-summary consent must not reveal assessment attempts,
    -- scores or answers. The active assignment is re-created for this assertion.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );
    v_result := public.propose_my_discipleship_mentorship(
        '10000000-0000-4000-8000-000000000001',
        v_publication_id,
        '20000000-0000-4000-8000-000000000002',
        '20000000-0000-4000-8000-000000000001',
        'A specific course mentorship to verify assessment privacy boundaries.'
    );
    v_mentor_assignment_id := (v_result->>'assignment_id')::uuid;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );
    PERFORM public.accept_my_discipleship_mentorship(v_mentor_assignment_id);

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );
    PERFORM public.grant_my_discipleship_mentorship_consent(
        v_mentor_assignment_id,
        ARRAY['course_summary', 'lesson_progress_summary']::text[]
    );

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );
    v_mentor_view := public.list_my_discipleship_mentored_learners(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_mentor_view) <> 1
       OR v_mentor_view::text LIKE '%assessment%'
       OR v_mentor_view::text LIKE '%score_percentage%'
       OR v_mentor_view::text LIKE '%selected_option_key%' THEN
        RAISE EXCEPTION 'P4.3-A mentor consent inherited access to assessment results or answer details.';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );
    PERFORM public.revoke_my_discipleship_mentorship_consent(
        v_mentor_assignment_id,
        'Learner revoked mentorship consent after the assessment privacy check.'
    );

    -- Create a fresh open cohort for the archived-but-still-valid learner
    -- publication. One eligible learner must receive no aggregate counts.
    UPDATE private.discipleship_branch_publications
       SET publication_status = 'published',
           published_by = '20000000-0000-4000-8000-000000000001',
           published_at = pg_catalog.statement_timestamp(),
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = v_publication_id
       AND publication_status = 'archived';

    v_result := public.create_my_discipleship_cohort(
        v_org_id,
        '10000000-0000-4000-8000-000000000001',
        v_publication_id,
        NULL,
        'Assessment Privacy Test Cohort',
        'One eligible member to verify small-cohort suppression.',
        NULL,
        NULL
    );
    v_cohort_id := (v_result->>'cohort_id')::uuid;

    v_result := public.join_my_discipleship_cohort(v_cohort_id);
    IF v_result->>'status' <> 'joined' THEN
        RAISE EXCEPTION 'P4.3-B fixture learner could not join the assessment-report cohort.';
    END IF;

    v_summaries := public.list_my_discipleship_cohort_assessment_summaries(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_summaries) <> 1
       OR v_summaries->0->>'suppressed' <> 'true'
       OR v_summaries->0 ? 'eligible_learners'
       OR v_summaries->0 ? 'assessed_learners'
       OR v_summaries->0 ? 'passed_learners'
       OR v_summaries->0 ? 'pass_rate_percentage'
       OR v_summaries->0 ? 'average_score_percentage'
       OR v_summaries::text LIKE '%20000000-0000-4000-8000-000000000002%' THEN
        RAISE EXCEPTION 'P4.3-B small-cohort assessment reporting exposed a learner count or identity below the ten-person threshold.';
    END IF;

    -- Definition, attempts and answer rows are not directly readable/writable
    -- by browser roles. Anonymous RPC access is also denied.
    IF has_table_privilege('anon', 'private.discipleship_assessment_definitions', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_assessment_definitions', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_assessment_attempts', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_assessment_attempt_answers', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_assessment_attempt_answers', 'INSERT')
       OR has_function_privilege('anon', 'public.get_my_discipleship_assessment(uuid)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.submit_my_discipleship_assessment(uuid,jsonb)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.get_my_discipleship_assessment(uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.submit_my_discipleship_assessment(uuid,jsonb)', 'EXECUTE') THEN
        RAISE EXCEPTION 'P4.3-B private table/RPC privilege boundaries are incorrect.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM private.discipleship_audit_events
         WHERE organization_id = v_org_id
           AND action = 'assessment_definition_created'
           AND details->>'assessment_id' = v_assessment_id::text
    ) OR NOT EXISTS (
        SELECT 1 FROM private.discipleship_audit_events
         WHERE organization_id = v_org_id
           AND action = 'assessment_attempt_started'
           AND details->>'attempt_id' = v_attempt_one::text
    ) OR NOT EXISTS (
        SELECT 1 FROM private.discipleship_audit_events
         WHERE organization_id = v_org_id
           AND action = 'assessment_attempt_submitted'
           AND details->>'attempt_id' = v_attempt_two::text
    ) THEN
        RAISE EXCEPTION 'P4.3-B definition and attempt audit events are incomplete.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', false);
END;
$p43b_runtime$;

SELECT 'P4.3-B Course Knowledge Assessments PostgreSQL 17 acceptance passed.' AS result;
