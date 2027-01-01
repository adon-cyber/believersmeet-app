\set ON_ERROR_STOP on

-- P4.1 PostgreSQL 17 acceptance. Replays the disposable M2 -> P3 -> P4.0
-- chain before testing authenticated member catalogue and learning RPCs.
\ir p4-0-discipleship-academy-foundation.postgres.sql
\ir ../supabase/migrations/20270101180000_p41_discipleship_member_learning_journey.sql

DO $p41_runtime$
DECLARE
    v_catalog jsonb;
    v_course jsonb;
    v_learning jsonb;
    v_action jsonb;
    v_enrolment_id uuid;
    v_rejected boolean := false;
    v_audit_count integer;
    v_existing_status text;
BEGIN
    -- P4.0 test fixture already has one completed lesson. P4.1 must reconcile
    -- that record into a completed enrolment rather than display 100% active.
    SELECT enrolment_status INTO v_existing_status
      FROM private.discipleship_enrolments
     WHERE id = '63000000-0000-4000-8000-000000000001';
    IF v_existing_status IS DISTINCT FROM 'completed' THEN
        RAISE EXCEPTION 'P4.1 completion backfill did not recognize already-completed course progress.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM private.discipleship_audit_events AS audit_event
        WHERE audit_event.enrolment_id = '63000000-0000-4000-8000-000000000001'
          AND audit_event.action = 'lesson_completed'
          AND audit_event.details->>'completion_backfill' = 'true'
          AND audit_event.actor_user_id IS NULL
          AND audit_event.target_user_id = '20000000-0000-4000-8000-000000000002'
    ) THEN
        RAISE EXCEPTION 'P4.1 completion backfill audit must identify the affected learner without attributing the migration action to them.';
    END IF;

    -- P4.0 sample curriculum is draft by default. Activate this trusted
    -- test curriculum so P4.1 can exercise the published-course catalogue.
    UPDATE private.discipleship_curricula
       SET curriculum_status = 'active'
     WHERE id = '60000000-0000-4000-8000-000000000001';

    -- Existing member 2 is eligible in the primary branch only. The catalogue
    -- returns published course metadata and only that caller's own enrolment.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002', false);

    v_catalog := public.list_my_available_discipleship_courses(
        '10000000-0000-4000-8000-000000000001', 'Foundations'
    );
    IF pg_catalog.jsonb_array_length(v_catalog) <> 1
       OR v_catalog->0->>'course_title' <> 'Foundations of Faith'
       OR v_catalog->0->>'enrolment_status' <> 'completed'
       OR v_catalog->0->>'is_enrolled' <> 'true' THEN
        RAISE EXCEPTION 'P4.1 catalogue did not return the published course and caller-owned enrolment state. Actual result: %', v_catalog;
    END IF;

    v_course := public.get_my_discipleship_course(
        '62000000-0000-4000-8000-000000000001'
    );
    IF v_course->>'course_title' <> 'Foundations of Faith'
       OR v_course->'enrolment'->>'status' <> 'completed'
       OR v_course->'progress'->0->>'lesson_key' <> 'lesson-1'
       OR v_course->'progress'->0->>'status' <> 'completed' THEN
        RAISE EXCEPTION 'P4.1 course detail did not return the learner''s own course and progress.';
    END IF;

    v_learning := public.get_my_discipleship_learning(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_learning) <> 1
       OR v_learning->0->>'enrolment_status' <> 'completed'
       OR (v_learning->0->>'progress_percent')::integer <> 100 THEN
        RAISE EXCEPTION 'P4.1 My Learning did not return the caller''s completed course.';
    END IF;

    -- User 2's branch-2 membership was revoked by the M2 fixture. A browser
    -- supplied branch ID must not bypass the exact-branch check.
    v_rejected := false;
    BEGIN
        PERFORM public.list_my_available_discipleship_courses(
            '10000000-0000-4000-8000-000000000003', NULL
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'A revoked branch membership was allowed to read another branch catalogue.';
    END IF;

    -- Create a fresh ordinary member with explicit organization and primary
    -- branch membership. No Branch Admin or Discipleship Coordinator role is added.
    INSERT INTO public.profiles (
        id, church_id, role, status, is_blocked, is_approved
    ) VALUES (
        '20000000-0000-4000-8000-000000000010',
        NULL,
        'member',
        'active',
        false,
        true
    );

    INSERT INTO public.organization_memberships (
        organization_id, user_id, membership_status, membership_source,
        profile_status_snapshot, profile_is_blocked_snapshot
    )
    SELECT branch.organization_id,
           '20000000-0000-4000-8000-000000000010',
           'active',
           'administrator_assignment',
           'active',
           false
      FROM public.church_organization_branches AS branch
     WHERE branch.church_id = '10000000-0000-4000-8000-000000000001';

    INSERT INTO public.branch_memberships (
        organization_id, church_id, user_id, membership_status, membership_source,
        is_approved, is_billable_member, profile_status_snapshot, profile_is_blocked_snapshot
    )
    SELECT branch.organization_id,
           branch.church_id,
           '20000000-0000-4000-8000-000000000010',
           'active',
           'administrator_assignment',
           true,
           false,
           'active',
           false
      FROM public.church_organization_branches AS branch
     WHERE branch.church_id = '10000000-0000-4000-8000-000000000001';

    -- A fresh ordinary member, without a ministry role, can enrol and track
    -- their own personal learning journey in the explicit primary branch.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000010', false);

    v_catalog := public.list_my_available_discipleship_courses(
        '10000000-0000-4000-8000-000000000001', NULL
    );
    IF pg_catalog.jsonb_array_length(v_catalog) <> 1
       OR v_catalog->0->>'is_enrolled' <> 'false' THEN
        RAISE EXCEPTION 'A normal active branch member could not browse the published course.';
    END IF;

    v_action := public.enrol_myself_in_discipleship_course(
        '62000000-0000-4000-8000-000000000001'
    );
    v_enrolment_id := (v_action->>'enrolment_id')::uuid;
    IF v_action->>'status' <> 'enrolled' OR v_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'P4.1 voluntary self-enrolment did not create a learner-owned enrolment.';
    END IF;

    v_action := public.enrol_myself_in_discipleship_course(
        '62000000-0000-4000-8000-000000000001'
    );
    IF v_action->>'status' <> 'already_enrolled'
       OR (v_action->>'enrolment_id')::uuid <> v_enrolment_id THEN
        RAISE EXCEPTION 'P4.1 self-enrolment was not idempotent.';
    END IF;

    -- Lesson progress is validated against the immutable course version.
    v_action := public.record_my_discipleship_lesson_progress(
        v_enrolment_id, 'lesson-1', 'in_progress'
    );
    IF v_action->>'lesson_status' <> 'in_progress'
       OR v_action->>'course_completed' <> 'false' THEN
        RAISE EXCEPTION 'P4.1 lesson start did not record in-progress state.';
    END IF;

    v_learning := public.get_my_discipleship_learning(
        '10000000-0000-4000-8000-000000000001'
    );
    IF v_learning->0->>'enrolment_status' <> 'active'
       OR (v_learning->0->>'progress_percent')::integer <> 0 THEN
        RAISE EXCEPTION 'P4.1 My Learning did not show the started course as active.';
    END IF;

    v_action := public.record_my_discipleship_lesson_progress(
        v_enrolment_id, 'lesson-1', 'completed'
    );
    IF v_action->>'lesson_status' <> 'completed'
       OR v_action->>'course_completed' <> 'true' THEN
        RAISE EXCEPTION 'P4.1 last lesson completion did not complete the course.';
    END IF;

    v_action := public.record_my_discipleship_lesson_progress(
        v_enrolment_id, 'lesson-1', 'completed'
    );
    IF v_action->>'course_completed' <> 'true' THEN
        RAISE EXCEPTION 'P4.1 repeated completion was not idempotent.';
    END IF;

    v_learning := public.get_my_discipleship_learning(
        '10000000-0000-4000-8000-000000000001'
    );
    IF v_learning->0->>'enrolment_status' <> 'completed'
       OR (v_learning->0->>'progress_percent')::integer <> 100 THEN
        RAISE EXCEPTION 'P4.1 completed learning journey was not reflected in My Learning.';
    END IF;

    v_action := public.withdraw_my_discipleship_enrolment(v_enrolment_id);
    IF v_action->>'status' <> 'already_completed' THEN
        RAISE EXCEPTION 'P4.1 should preserve course completion instead of withdrawing a completed course.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.record_my_discipleship_lesson_progress(
            v_enrolment_id, 'lesson-not-in-course', 'completed'
        );
    EXCEPTION WHEN invalid_parameter_value THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.1 accepted a lesson key which does not exist in the enrolled course version.';
    END IF;

    -- Publish version two after archiving version one, then exercise voluntary
    -- withdrawal and the closed-record write guard for an active learner.
    UPDATE private.discipleship_branch_publications
       SET publication_status = 'archived',
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = '62000000-0000-4000-8000-000000000001';

    UPDATE private.discipleship_branch_publications
       SET publication_status = 'published',
           published_by = '20000000-0000-4000-8000-000000000001',
           published_at = pg_catalog.statement_timestamp(),
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = '62000000-0000-4000-8000-000000000002';

    v_action := public.enrol_myself_in_discipleship_course(
        '62000000-0000-4000-8000-000000000002'
    );
    v_enrolment_id := (v_action->>'enrolment_id')::uuid;
    IF v_action->>'status' <> 'enrolled' OR v_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'P4.1 member could not enrol in the next published course version.';
    END IF;

    PERFORM public.record_my_discipleship_lesson_progress(
        v_enrolment_id, 'lesson-1', 'in_progress'
    );

    v_action := public.withdraw_my_discipleship_enrolment(v_enrolment_id);
    IF v_action->>'status' <> 'withdrawn' THEN
        RAISE EXCEPTION 'P4.1 learner could not withdraw their own active enrolment.';
    END IF;

    v_action := public.withdraw_my_discipleship_enrolment(v_enrolment_id);
    IF v_action->>'status' <> 'already_withdrawn' THEN
        RAISE EXCEPTION 'P4.1 repeated withdrawal was not idempotent.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.record_my_discipleship_lesson_progress(
            v_enrolment_id, 'lesson-2', 'completed'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.1 allowed lesson progress to change after enrolment withdrawal.';
    END IF;

    SELECT count(*)::integer INTO v_audit_count
      FROM private.discipleship_audit_events
     WHERE target_user_id = '20000000-0000-4000-8000-000000000010'
       AND action IN ('learner_enrolled', 'lesson_completed', 'enrolment_withdrawn');
    IF v_audit_count < 4 THEN
        RAISE EXCEPTION 'P4.1 learner lifecycle actions were not recorded in the immutable audit trail.';
    END IF;

    -- New course versions with duplicate lesson keys are rejected.
    v_rejected := false;
    BEGIN
        INSERT INTO private.discipleship_course_versions (
            organization_id, curriculum_id, version_number, course_title,
            course_summary, content, created_by
        )
        SELECT
            curriculum.organization_id,
            curriculum.id,
            3,
            'Invalid course version',
            'Duplicate lesson identifiers.',
            '{"modules":[{"id":"module-a","title":"A","lessons":[{"id":"duplicate","title":"One"}]},{"id":"module-b","title":"B","lessons":[{"id":"duplicate","title":"Two"}]}]}'::jsonb,
            '20000000-0000-4000-8000-000000000001'
        FROM private.discipleship_curricula AS curriculum
        WHERE curriculum.id = '60000000-0000-4000-8000-000000000001';
    EXCEPTION WHEN check_violation THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.1 course-content validator allowed duplicate lesson identifiers.';
    END IF;

    -- RPCs are authenticated-only; private data and internal helpers remain closed.
    IF has_function_privilege('anon',
           'public.list_my_available_discipleship_courses(uuid,text)', 'EXECUTE')
       OR has_function_privilege('anon',
           'public.enrol_myself_in_discipleship_course(uuid)', 'EXECUTE')
       OR has_function_privilege('anon',
           'public.record_my_discipleship_lesson_progress(uuid,text,text)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated',
           'public.list_my_available_discipleship_courses(uuid,text)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated',
           'public.enrol_myself_in_discipleship_course(uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated',
           'public.record_my_discipleship_lesson_progress(uuid,text,text)', 'EXECUTE')
       OR has_function_privilege('authenticated',
           'private.discipleship_course_content_is_valid(jsonb)', 'EXECUTE')
    THEN
        RAISE EXCEPTION 'P4.1 RPC or helper execute privileges do not match the authenticated-only contract.';
    END IF;

    IF has_table_privilege('authenticated', 'private.discipleship_enrolments', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_lesson_progress', 'INSERT')
       OR has_table_privilege('anon', 'private.discipleship_curricula', 'SELECT') THEN
        RAISE EXCEPTION 'P4.1 exposed a private Academy table to a browser role.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', false);
END;
$p41_runtime$;

SELECT 'P4.1-A Discipleship Member Learning Journey PostgreSQL 17 acceptance passed.' AS result;
