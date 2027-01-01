\set ON_ERROR_STOP on

-- P4.1 PostgreSQL 17 acceptance. The prerequisite M2/P3/P4.0 chain runs only
-- against this disposable GitHub Actions PostgreSQL service.
\ir p4-0-discipleship-academy-foundation.postgres.sql
\ir ../supabase/migrations/20270101180000_p41_discipleship_member_learning_journey.sql

UPDATE private.discipleship_curricula
   SET curriculum_status = 'active',
       updated_at = pg_catalog.statement_timestamp()
 WHERE id = '60000000-0000-4000-8000-000000000001';

DO $p41_runtime$
DECLARE
    v_org_id uuid;
    v_publication_id uuid := '62000000-0000-4000-8000-000000000001';
    v_original_enrolment_id uuid := '63000000-0000-4000-8000-000000000001';
    v_other_enrolment_id uuid := '63000000-0000-4000-8000-000000000002';
    v_new_enrolment_id uuid;
    v_courses jsonb;
    v_enrolments jsonb;
    v_detail jsonb;
    v_result jsonb;
    v_rejected boolean;
    v_audit_count integer;
BEGIN
    SELECT organization_id INTO v_org_id
      FROM public.church_organization_branches
     WHERE church_id = '10000000-0000-4000-8000-000000000001';

    IF v_org_id IS NULL THEN
        RAISE EXCEPTION 'P4.1 fixture is missing the active test organization.';
    END IF;

    -- Create a second learner-owned record so the signed-in member cannot
    -- enumerate or open another person's enrolment, even in the same branch.
    INSERT INTO private.discipleship_enrolments (
        id, publication_id, organization_id, church_id, learner_user_id
    ) VALUES (
        v_other_enrolment_id,
        v_publication_id,
        v_org_id,
        '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000001'
    );

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );

    -- Catalogue returns the published course for this branch only.
    v_courses := public.list_my_discipleship_courses(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_courses) <> 1
       OR v_courses->0->>'publication_id' <> v_publication_id::text
       OR v_courses->0->>'my_enrolment_status' <> 'active' THEN
        RAISE EXCEPTION 'P4.1 catalogue did not return the member''s published course and own enrolment.';
    END IF;

    -- The own-enrolment list must exclude the other learner's record.
    v_enrolments := public.get_my_discipleship_enrolments(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_enrolments) <> 1
       OR v_enrolments->0->>'enrolment_id' <> v_original_enrolment_id::text THEN
        RAISE EXCEPTION 'P4.1 returned an enrolment that did not belong to the signed-in learner.';
    END IF;

    v_detail := public.get_my_discipleship_enrolment(v_original_enrolment_id);
    IF v_detail->>'enrolment_status' <> 'active'
       OR v_detail->'course_content' IS NULL
       OR pg_catalog.jsonb_typeof(v_detail->'course_content') <> 'object'
       OR pg_catalog.jsonb_array_length(v_detail->'progress') <> 1 THEN
        RAISE EXCEPTION 'P4.1 did not return the learner''s own course content and progress.';
    END IF;

    -- A caller cannot open a different learner's record, even in the same branch.
    v_rejected := false;
    BEGIN
        PERFORM public.get_my_discipleship_enrolment(v_other_enrolment_id);
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.1 allowed a learner to open another account''s enrolment.';
    END IF;

    -- An approved branch in the same organization is still inaccessible when
    -- this learner's explicit membership there has been revoked.
    v_rejected := false;
    BEGIN
        PERFORM public.list_my_discipleship_courses(
            '10000000-0000-4000-8000-000000000003'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.1 allowed course access in a branch without current explicit membership.';
    END IF;

    -- Even if an organization-to-branch mapping remains marked approved, the
    -- underlying church itself must still be approved. Disable only the two
    -- M2 status-sync triggers in this disposable fixture to simulate stale
    -- mapping state and test the helper's independent church-status check.
    ALTER TABLE public.churches DISABLE TRIGGER m2_organization_branch_lifecycle_after_status;
    ALTER TABLE public.churches DISABLE TRIGGER m2_organization_registration_application_status_after_update;
    UPDATE public.churches
       SET status = 'suspended'
     WHERE id = '10000000-0000-4000-8000-000000000001';

    IF NOT EXISTS (
        SELECT 1
        FROM public.church_organization_branches
        WHERE church_id = '10000000-0000-4000-8000-000000000001'
          AND branch_status = 'approved'
    ) OR private.discipleship_user_is_eligible_branch_member(
        '20000000-0000-4000-8000-000000000002',
        v_org_id,
        '10000000-0000-4000-8000-000000000001'
    ) THEN
        RAISE EXCEPTION 'P4.1 allowed learning access when the underlying church was suspended but the branch mapping remained approved.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.list_my_discipleship_courses(
            '10000000-0000-4000-8000-000000000001'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.1 catalogue remained available after the underlying church was suspended.';
    END IF;

    UPDATE public.churches
       SET status = 'approved'
     WHERE id = '10000000-0000-4000-8000-000000000001';
    ALTER TABLE public.churches ENABLE TRIGGER m2_organization_branch_lifecycle_after_status;
    ALTER TABLE public.churches ENABLE TRIGGER m2_organization_registration_application_status_after_update;

    -- Enrolment is voluntary and idempotent while the member has an active
    -- attempt. It must not create a duplicate active/completed attempt.
    v_result := public.enrol_myself_in_discipleship_course(v_publication_id);
    IF v_result->>'status' <> 'already_enrolled'
       OR v_result->>'enrolment_id' <> v_original_enrolment_id::text THEN
        RAISE EXCEPTION 'P4.1 repeated enrolment did not return the existing active attempt.';
    END IF;

    -- Withdrawal retains the old row and progress evidence. The same member may
    -- later create a new attempt without overwriting the withdrawn record.
    v_result := public.withdraw_my_discipleship_enrolment(v_original_enrolment_id);
    IF v_result->>'status' <> 'withdrawn' THEN
        RAISE EXCEPTION 'P4.1 did not withdraw the learner''s active attempt.';
    END IF;

    v_detail := public.get_my_discipleship_enrolment(v_original_enrolment_id);
    IF v_detail->>'enrolment_status' <> 'withdrawn'
       OR v_detail->'course_content' IS DISTINCT FROM 'null'::jsonb THEN
        RAISE EXCEPTION 'P4.1 withdrawn records must retain history but not return lesson content.';
    END IF;

    v_result := public.enrol_myself_in_discipleship_course(v_publication_id);
    v_new_enrolment_id := (v_result->>'enrolment_id')::uuid;
    IF v_result->>'status' <> 'enrolled'
       OR v_new_enrolment_id IS NULL
       OR v_new_enrolment_id = v_original_enrolment_id THEN
        RAISE EXCEPTION 'P4.1 re-enrolment did not create a fresh learning attempt.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM private.discipleship_enrolments
        WHERE id = v_original_enrolment_id
          AND enrolment_status = 'withdrawn'
          AND withdrawn_at IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'P4.1 re-enrolment overwrote the original withdrawn record.';
    END IF;

    -- An already-enrolled member may finish the immutable course version even
    -- after its branch publication is archived.
    UPDATE private.discipleship_branch_publications
       SET publication_status = 'archived',
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = v_publication_id;

    v_detail := public.get_my_discipleship_enrolment(v_new_enrolment_id);
    IF v_detail->>'enrolment_status' <> 'active'
       OR v_detail->'course_content' IS NULL
       OR pg_catalog.jsonb_typeof(v_detail->'course_content') <> 'object' THEN
        RAISE EXCEPTION 'P4.1 archived publications removed access from an existing learner.';
    END IF;

    -- No new enrolment may start from an archived publication.
    v_rejected := false;
    BEGIN
        PERFORM public.enrol_myself_in_discipleship_course(v_publication_id);
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.1 allowed a new enrolment from an archived publication.';
    END IF;

    -- Only lesson IDs in the immutable course version may be completed.
    v_rejected := false;
    BEGIN
        PERFORM public.complete_my_discipleship_lesson(v_new_enrolment_id, 'not-a-real-lesson');
    EXCEPTION WHEN invalid_parameter_value THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.1 accepted a lesson key that is not in the enrolled course version.';
    END IF;

    v_result := public.complete_my_discipleship_lesson(v_new_enrolment_id, 'lesson-1');
    IF v_result->>'status' <> 'course_completed'
       OR v_result->>'enrolment_status' <> 'completed'
       OR v_result->>'completed_lessons' <> '1'
       OR v_result->>'total_lessons' <> '1' THEN
        RAISE EXCEPTION 'P4.1 did not complete a course when all its lessons were completed.';
    END IF;

    -- Retrying the same lesson-completion request must not duplicate progress,
    -- audit events or completion transitions.
    v_result := public.complete_my_discipleship_lesson(v_new_enrolment_id, 'lesson-1');
    IF v_result->>'status' <> 'already_completed'
       OR v_result->>'enrolment_status' <> 'completed' THEN
        RAISE EXCEPTION 'P4.1 lesson completion was not idempotent.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.withdraw_my_discipleship_enrolment(v_new_enrolment_id);
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.1 allowed a completed course to be withdrawn.';
    END IF;

    SELECT count(*)::integer INTO v_audit_count
      FROM private.discipleship_audit_events
     WHERE organization_id = v_org_id
       AND church_id = '10000000-0000-4000-8000-000000000001'
       AND target_user_id = '20000000-0000-4000-8000-000000000002'
       AND action IN ('learner_enrolled', 'lesson_completed', 'enrolment_withdrawn');
    IF v_audit_count <> 3 THEN
        RAISE EXCEPTION 'P4.1 expected one enrollment, one lesson completion and one withdrawal audit event; found %.', v_audit_count;
    END IF;

    -- Direct protected-table access remains closed; only authenticated RPCs
    -- receive execute permission.
    IF has_table_privilege('authenticated', 'private.discipleship_enrolments', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_lesson_progress', 'SELECT')
       OR has_function_privilege('anon', 'public.list_my_discipleship_courses(uuid)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.enrol_myself_in_discipleship_course(uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.list_my_discipleship_courses(uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.complete_my_discipleship_lesson(uuid,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'P4.1 RPC and private-table privilege boundaries are incorrect.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', false);
END;
$p41_runtime$;

-- Course content validation must reject malformed IDs and duplicate lessons
-- even when a trusted administrator inserts a new immutable version.
DO $p41_content_validation$
DECLARE
    v_org_id uuid;
    v_rejected boolean := false;
BEGIN
    SELECT organization_id INTO v_org_id
      FROM public.church_organization_branches
     WHERE church_id = '10000000-0000-4000-8000-000000000001';

    BEGIN
        INSERT INTO private.discipleship_course_versions (
            organization_id, curriculum_id, version_number, course_title,
            content, created_by
        )
        VALUES (
            v_org_id,
            '60000000-0000-4000-8000-000000000001',
            3,
            'Invalid duplicate lesson test',
            '{"modules":[{"id":"module-x","title":"Module X","lessons":[{"id":"same-lesson","title":"First"},{"id":"same-lesson","title":"Duplicate"}]}]}'::jsonb,
            '20000000-0000-4000-8000-000000000001'
        );
    EXCEPTION WHEN invalid_parameter_value THEN
        v_rejected := true;
    END;

    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.1 accepted duplicate lesson IDs in an immutable course version.';
    END IF;
END;
$p41_content_validation$;

SELECT 'P4.1 Member Discipleship Learning Journey PostgreSQL 17 acceptance passed.' AS result;
