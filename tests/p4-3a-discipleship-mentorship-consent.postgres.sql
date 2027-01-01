\set ON_ERROR_STOP on

-- P4.3-A replay: M2 → P3 → P4.0 → P4.1 → P4.2-A → P4.2-B → P4.3-A.
\ir p4-2b-discipleship-cohorts-small-groups.postgres.sql
\ir ../supabase/migrations/20270101210000_p43a_discipleship_mentorship_consent.sql

DO $p43a_runtime$
DECLARE
    v_org_id uuid;
    v_publication_id uuid := '64200000-0000-4000-8000-000000000001';
    v_first_assignment uuid;
    v_second_assignment uuid;
    v_result jsonb;
    v_items jsonb;
    v_admin jsonb;
    v_mentor_view jsonb;
    v_rejected boolean := false;
    v_count integer;
BEGIN
    SELECT organization_id INTO v_org_id
      FROM public.church_organization_branches
     WHERE church_id = '10000000-0000-4000-8000-000000000001';

    IF v_org_id IS NULL THEN
        RAISE EXCEPTION 'Missing approved primary-branch organization.';
    END IF;

    -- User 2 retains the audited exact-branch Discipleship Coordinator role
    -- and an active course enrolment from the P4.2-B acceptance fixture.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002', false);

    IF NOT EXISTS (
        SELECT 1 FROM public.list_my_discipleship_mentor_candidates(
            '10000000-0000-4000-8000-000000000001'
        ) candidate
        WHERE candidate.user_id = '20000000-0000-4000-8000-000000000001'
    ) THEN
        RAISE EXCEPTION 'Eligible exact-branch mentor was not returned to the Academy manager.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.list_my_discipleship_mentor_course_options(
            '10000000-0000-4000-8000-000000000001'
        ) course
        WHERE course.publication_id = v_publication_id
          AND course.course_title = 'Learning Together'
    ) THEN
        RAISE EXCEPTION 'Mentor manager course options omitted the learner-enrolled publication.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.list_my_discipleship_mentor_learner_candidates(v_publication_id) candidate
        WHERE candidate.user_id = '20000000-0000-4000-8000-000000000002'
    ) THEN
        RAISE EXCEPTION 'Course-scoped learner candidates omitted the active course learner.';
    END IF;

    v_result := public.propose_my_discipleship_mentorship(
        '10000000-0000-4000-8000-000000000001',
        v_publication_id,
        '20000000-0000-4000-8000-000000000002',
        '20000000-0000-4000-8000-000000000001',
        'The learner requested structured support during this exact Academy course.'
    );
    v_first_assignment := (v_result->>'assignment_id')::uuid;
    IF v_result->>'status' <> 'proposed' OR v_first_assignment IS NULL THEN
        RAISE EXCEPTION 'Mentorship proposal was not created.';
    END IF;

    v_admin := public.list_my_discipleship_mentor_admin_workspace(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_admin->'assignments') <> 1
       OR v_admin->'assignments'->0->>'assignment_status' <> 'proposed' THEN
        RAISE EXCEPTION 'Branch manager could not read assignment administration metadata.';
    END IF;

    -- Proposed mentor can see only their own invitation; data view stays empty.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001', false);
    v_items := public.list_my_discipleship_mentorships(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_items) <> 1
       OR v_items->0->>'my_role' <> 'mentor'
       OR v_items->0->>'assignment_status' <> 'proposed' THEN
        RAISE EXCEPTION 'Mentor did not see their own pending invitation.';
    END IF;

    v_mentor_view := public.list_my_discipleship_mentored_learners(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_mentor_view) <> 0 THEN
        RAISE EXCEPTION 'Mentor read learner data before acceptance and consent.';
    END IF;

    -- Acceptance is possible only for the named mentor and does not itself
    -- unlock any learner data.
    v_result := public.accept_my_discipleship_mentorship(v_first_assignment);
    IF v_result->>'status' <> 'mentor_accepted' THEN
        RAISE EXCEPTION 'Named mentor could not accept the proposal.';
    END IF;

    v_mentor_view := public.list_my_discipleship_mentored_learners(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_mentor_view) <> 0 THEN
        RAISE EXCEPTION 'Mentor read learner data after acceptance but before learner consent.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000003', false);
    v_rejected := false;
    BEGIN
        PERFORM public.accept_my_discipleship_mentorship(v_first_assignment);
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'An unrelated blocked account accepted another member''s assignment.';
    END IF;

    -- Learner consent is scope-limited; pastoral/reflection scopes are rejected.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002', false);
    v_rejected := false;
    BEGIN
        PERFORM public.grant_my_discipleship_mentorship_consent(
            v_first_assignment, ARRAY['course_summary', 'pastoral_notes']::text[]
        );
    EXCEPTION WHEN invalid_parameter_value THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Sensitive unsupported consent scope was accepted.';
    END IF;

    v_result := public.grant_my_discipleship_mentorship_consent(
        v_first_assignment,
        ARRAY['course_summary', 'lesson_progress_summary']::text[]
    );
    IF v_result->>'status' <> 'active'
       OR v_result->>'consent_version' <> '1' THEN
        RAISE EXCEPTION 'Explicit learner consent did not activate the assignment.';
    END IF;

    v_items := public.list_my_discipleship_mentorships(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_items) <> 1
       OR v_items->0->>'my_role' <> 'learner'
       OR v_items->0->>'assignment_status' <> 'active'
       OR pg_catalog.jsonb_array_length(v_items->0->'consent_scopes') <> 2 THEN
        RAISE EXCEPTION 'Learner could not see their own active consent.';
    END IF;

    -- After both acceptance and consent, the mentor receives only the named
    -- learner's course summary and aggregate lesson progress.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001', false);
    v_mentor_view := public.list_my_discipleship_mentored_learners(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_mentor_view) <> 1
       OR v_mentor_view->0->>'learner_display_name' IS NULL
       OR pg_catalog.jsonb_array_length(v_mentor_view->0->'courses') <> 1
       OR v_mentor_view::text LIKE '%learner_user_id%'
       OR v_mentor_view::text LIKE '%participant_user_id%'
       OR v_mentor_view::text LIKE '%reflection%' THEN
        RAISE EXCEPTION 'Mentor read returned data outside the consented learner summary.';
    END IF;

    IF v_mentor_view->0->'courses'->0->'lesson_progress'->>'total_lessons' IS NULL
       OR v_mentor_view->0->'courses'->0->'lesson_progress'->>'completed_lessons' IS NULL THEN
        RAISE EXCEPTION 'Consented lesson-progress summary was not returned.';
    END IF;

    -- A cross-branch user cannot enumerate candidates in another branch.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000006', false);
    v_rejected := false;
    BEGIN
        PERFORM public.list_my_discipleship_mentor_candidates(
            '10000000-0000-4000-8000-000000000001'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Cross-branch user enumerated mentorship candidates.';
    END IF;

    -- Only the learner may revoke consent; access disappears immediately.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001', false);
    v_rejected := false;
    BEGIN
        PERFORM public.revoke_my_discipleship_mentorship_consent(
            v_first_assignment, 'A mentor cannot revoke learner-owned consent.'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Mentor revoked learner-owned consent.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002', false);
    v_result := public.revoke_my_discipleship_mentorship_consent(
        v_first_assignment, 'Learner chose to revoke mentorship consent in the acceptance test.'
    );
    IF v_result->>'status' <> 'revoked' THEN
        RAISE EXCEPTION 'Learner consent was not revoked.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001', false);
    v_mentor_view := public.list_my_discipleship_mentored_learners(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_mentor_view) <> 0 THEN
        RAISE EXCEPTION 'Mentor retained access after consent revocation.';
    END IF;

    SELECT pg_catalog.count(*)::integer INTO v_count
      FROM private.discipleship_mentor_consent_events
     WHERE assignment_id = v_first_assignment;
    IF v_count <> 2 THEN
        RAISE EXCEPTION 'Original consent grant and revocation were not both retained.';
    END IF;

    v_rejected := false;
    BEGIN
        UPDATE private.discipleship_mentor_consent_events
           SET reason = 'tampered'
         WHERE assignment_id = v_first_assignment
           AND event_type = 'granted';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Consent evidence was mutable.';
    END IF;

    -- A closed assignment does not block a new proposal. The proposed mentor
    -- can decline, producing a distinct terminal state.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002', false);
    v_result := public.propose_my_discipleship_mentorship(
        '10000000-0000-4000-8000-000000000001',
        v_publication_id,
        '20000000-0000-4000-8000-000000000002',
        '20000000-0000-4000-8000-000000000001',
        'A new proposal after the learner revoked the earlier consent.'
    );
    v_second_assignment := (v_result->>'assignment_id')::uuid;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001', false);
    v_result := public.decline_my_discipleship_mentorship(v_second_assignment);
    IF v_result->>'status' <> 'declined' THEN
        RAISE EXCEPTION 'Mentor could not decline a new mentorship proposal.';
    END IF;

    -- Authorized branch manager sees assignment metadata only; blocked non-
    -- managers cannot read this administrative view.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002', false);
    v_admin := public.list_my_discipleship_mentor_admin_workspace(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_admin->'assignments') <> 2
       OR v_admin::text LIKE '%course_content%'
       OR v_admin::text LIKE '%lesson_progress%' THEN
        RAISE EXCEPTION 'Mentor admin view exposed data beyond assignment metadata.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000003', false);
    v_rejected := false;
    BEGIN
        PERFORM public.list_my_discipleship_mentor_admin_workspace(
            '10000000-0000-4000-8000-000000000001'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'Blocked non-manager accessed mentorship administration.';
    END IF;

    IF has_table_privilege('anon', 'private.discipleship_mentor_assignments', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_mentor_assignments', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_mentor_consent_events', 'INSERT')
       OR has_function_privilege('anon', 'public.list_my_discipleship_mentored_learners(uuid)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.grant_my_discipleship_mentorship_consent(uuid,text[])', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.list_my_discipleship_mentored_learners(uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.revoke_my_discipleship_mentorship_consent(uuid,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'P4.3-A private table or RPC grants are incorrect.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM private.discipleship_audit_events
         WHERE organization_id = v_org_id
           AND action = 'mentor_assigned'
           AND details->>'assignment_id' = v_first_assignment::text
    ) OR NOT EXISTS (
        SELECT 1 FROM private.discipleship_audit_events
         WHERE organization_id = v_org_id
           AND action = 'mentor_consent_granted'
           AND details->>'assignment_id' = v_first_assignment::text
    ) OR NOT EXISTS (
        SELECT 1 FROM private.discipleship_audit_events
         WHERE organization_id = v_org_id
           AND action = 'mentor_consent_revoked'
           AND details->>'assignment_id' = v_first_assignment::text
    ) THEN
        RAISE EXCEPTION 'Mentorship proposal, consent and revocation audit evidence is incomplete.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', false);
END;
$p43a_runtime$;

SELECT 'P4.3-A Mentorship Consent Foundation PostgreSQL 17 acceptance passed.' AS result;
