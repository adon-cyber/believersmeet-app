\set ON_ERROR_STOP on

-- P4.2-B PostgreSQL 17 acceptance replays the complete M2/P3/P4 dependency
-- chain only in a disposable CI database.
\ir p4-2-discipleship-curriculum-administration.postgres.sql
\ir ../supabase/migrations/20270101200000_p42b_discipleship_cohorts_small_groups.sql

DO $p42b_runtime$
DECLARE
    v_org_id uuid;
    v_publication_id uuid := '64200000-0000-4000-8000-000000000001';
    v_curriculum_id uuid := '64000000-0000-4000-8000-000000000001';
    v_course_version_id uuid := '64100000-0000-4000-8000-000000000001';
    v_group_id uuid := '64300000-0000-4000-8000-000000000001';
    v_cross_group_id uuid := '64300000-0000-4000-8000-000000000002';
    v_cohort_id uuid;
    v_unlinked_cohort_id uuid;
    v_participation_id uuid;
    v_facilitator_assignment_id uuid;
    v_enrolment_id uuid;
    v_result jsonb;
    v_candidate_id uuid;
    v_cohorts jsonb;
    v_admin jsonb;
    v_facilitated jsonb;
    v_count integer;
    v_rejected boolean := false;
BEGIN
    SELECT organization_id INTO v_org_id
      FROM public.church_organization_branches
     WHERE church_id = '10000000-0000-4000-8000-000000000001';

    IF v_org_id IS NULL THEN
        RAISE EXCEPTION 'P4.2-B fixture is missing the approved primary-branch organization.';
    END IF;

    -- Create a fresh active curriculum/publication after the P4.2-A acceptance
    -- has archived its own sample curriculum.
    INSERT INTO private.discipleship_curricula (
        id, organization_id, title, summary, curriculum_status, created_by
    )
    VALUES (
        v_curriculum_id, v_org_id, 'Cohort Integration Test',
        'Fresh active curriculum for P4.2-B cohort runtime coverage.',
        'active', '20000000-0000-4000-8000-000000000001'
    );

    INSERT INTO private.discipleship_course_versions (
        id, organization_id, curriculum_id, version_number,
        course_title, course_summary, content, created_by
    )
    VALUES (
        v_course_version_id, v_org_id, v_curriculum_id, 1,
        'Learning Together', 'A cohort-linked course.',
        '{"modules":[{"id":"module-cohort","title":"Learning together","lessons":[{"id":"lesson-cohort","title":"Shared foundations","body":"Study the foundations together while keeping personal progress private."}]}]}'::jsonb,
        '20000000-0000-4000-8000-000000000001'
    );

    INSERT INTO private.discipleship_branch_publications (
        id, organization_id, church_id, curriculum_id, course_version_id,
        publication_status, created_by, published_by, published_at
    )
    VALUES (
        v_publication_id, v_org_id, '10000000-0000-4000-8000-000000000001',
        v_curriculum_id, v_course_version_id,
        'published',
        '20000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000001',
        pg_catalog.statement_timestamp()
    );

    -- The test member enrols through the same voluntary P4.1 RPC used by the UI.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );
    v_result := public.enrol_myself_in_discipleship_course(v_publication_id);
    IF v_result->>'status' <> 'enrolled' THEN
        RAISE EXCEPTION 'P4.2-B test learner could not voluntarily enrol in the published course: %', v_result;
    END IF;
    v_enrolment_id := (v_result->>'enrolment_id')::uuid;

    -- Reuse the canonical public.groups / group_members source. User 1 is the
    -- designated group creator/leader; user 2 is an approved member.
    INSERT INTO public.groups (
        id, church_id, name, created_by, leader_user_id, group_admin_user_id
    )
    VALUES (
        v_group_id,
        '10000000-0000-4000-8000-000000000001',
        'Academy Test Small Group',
        '20000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000001',
        NULL
    );

    INSERT INTO public.groups (
        id, church_id, name, created_by
    )
    VALUES (
        v_cross_group_id,
        '10000000-0000-4000-8000-000000000003',
        'Different Branch Group',
        '20000000-0000-4000-8000-000000000006'
    );

    INSERT INTO public.group_members (group_id, user_id, status)
    VALUES (v_group_id, '20000000-0000-4000-8000-000000000002', 'pending');

    -- A pending group request is not sufficient to discover or join a linked cohort.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );

    v_result := public.create_my_discipleship_cohort(
        v_org_id,
        '10000000-0000-4000-8000-000000000001',
        v_publication_id,
        v_group_id,
        'Foundations Learning Circle',
        'A voluntary cohort linked to the approved Small Group.',
        NULL,
        NULL
    );
    v_cohort_id := (v_result->>'cohort_id')::uuid;
    IF v_result->>'status' <> 'created' OR v_cohort_id IS NULL THEN
        RAISE EXCEPTION 'P4.2-B did not create a branch cohort from a published course.';
    END IF;

    v_cohorts := public.list_my_discipleship_cohorts(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_cohorts) <> 0 THEN
        RAISE EXCEPTION 'A pending Small Group request incorrectly exposed a linked cohort.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.join_my_discipleship_cohort(v_cohort_id);
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'A member with only pending Small Group membership joined a linked cohort.';
    END IF;

    -- The same linked cohort cannot be attached to a group in another branch.
    v_rejected := false;
    BEGIN
        PERFORM public.create_my_discipleship_cohort(
            v_org_id,
            '10000000-0000-4000-8000-000000000001',
            v_publication_id,
            v_cross_group_id,
            'Cross Branch Cohort',
            NULL,
            NULL,
            NULL
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.2-B allowed a cohort to reference a Small Group in another branch.';
    END IF;

    UPDATE public.group_members
       SET status = 'approved'
     WHERE group_id = v_group_id
       AND user_id = '20000000-0000-4000-8000-000000000002';

    v_cohorts := public.list_my_discipleship_cohorts(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_cohorts) <> 1
       OR v_cohorts->0->>'has_course_enrolment' <> 'true'
       OR v_cohorts->0->>'course_title' <> 'Learning Together' THEN
        RAISE EXCEPTION 'An approved group member with a course enrolment could not see the linked cohort.';
    END IF;

    v_result := public.join_my_discipleship_cohort(v_cohort_id);
    v_participation_id := (v_result->>'participation_id')::uuid;
    IF v_result->>'status' <> 'joined' OR v_participation_id IS NULL THEN
        RAISE EXCEPTION 'An eligible learner could not voluntarily join the cohort.';
    END IF;

    IF (public.join_my_discipleship_cohort(v_cohort_id)->>'status') <> 'already_joined' THEN
        RAISE EXCEPTION 'Cohort join was not idempotent.';
    END IF;

    SELECT pg_catalog.count(*)::integer INTO v_count
      FROM public.group_members
     WHERE group_id = v_group_id;
    IF v_count <> 1 THEN
        RAISE EXCEPTION 'P4.2-B copied or duplicated the canonical Small Group roster.';
    END IF;

    -- An ordinary member cannot read facilitator candidates or administer cohorts.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000003',
        false
    );
    v_rejected := false;
    BEGIN
        PERFORM public.list_my_discipleship_cohort_admin_workspace(
            v_org_id, '10000000-0000-4000-8000-000000000001'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.2-B exposed the cohort administration workspace to a blocked non-manager.';
    END IF;

    -- The exact-branch coordinator can select and explicitly assign the
    -- designated Group Leader. Leadership by itself does not grant access.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );

    SELECT candidate.user_id INTO v_candidate_id
      FROM public.list_my_discipleship_cohort_facilitator_candidates(v_cohort_id) AS candidate
     WHERE candidate.user_id = '20000000-0000-4000-8000-000000000001';
    IF v_candidate_id IS NULL THEN
        RAISE EXCEPTION 'An active branch Group Leader was not eligible to be explicitly assigned as a facilitator.';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );
    v_facilitated := public.list_my_discipleship_facilitated_cohorts(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_facilitated) <> 0 THEN
        RAISE EXCEPTION 'Group leadership automatically granted Academy facilitator access without an assignment.';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );
    v_result := public.assign_my_discipleship_cohort_facilitator(
        v_cohort_id,
        '20000000-0000-4000-8000-000000000001',
        'Designated group leader explicitly assigned for this cohort.'
    );
    v_facilitator_assignment_id := (v_result->>'assignment_id')::uuid;
    IF v_result->>'status' <> 'assigned' OR v_facilitator_assignment_id IS NULL THEN
        RAISE EXCEPTION 'P4.2-B did not create an explicit cohort facilitator assignment.';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );
    v_facilitated := public.list_my_discipleship_facilitated_cohorts(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_facilitated) <> 1
       OR v_facilitated->0->>'active_participants' <> '1'
       OR v_facilitated::text LIKE '%participant_user_id%'
       OR v_facilitated::text LIKE '%20000000-0000-4000-8000-000000000002%' THEN
        RAISE EXCEPTION 'Facilitator access did not return only aggregate cohort information.';
    END IF;

    -- The coordinator administration read model can manage facilitators and
    -- see aggregate counts, but it does not return individual participants.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );
    v_admin := public.list_my_discipleship_cohort_admin_workspace(
        v_org_id, '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_admin->'cohorts') <> 1
       OR v_admin->'cohorts'->0->>'active_participants' <> '1'
       OR v_admin::text LIKE '%participant_user_id%'
       OR v_admin::text LIKE '%20000000-0000-4000-8000-000000000002%' THEN
        RAISE EXCEPTION 'Branch Academy administration exposed a learner identity or omitted aggregate counts.';
    END IF;

    -- Group membership is rechecked on every read. Removing the approved
    -- group membership immediately removes this cohort from the learner view,
    -- while the course enrolment and historical participation remain intact.
    DELETE FROM public.group_members
     WHERE group_id = v_group_id
       AND user_id = '20000000-0000-4000-8000-000000000002';

    v_cohorts := public.list_my_discipleship_cohorts(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_cohorts) <> 0 THEN
        RAISE EXCEPTION 'Removing Small Group membership did not immediately revoke cohort access.';
    END IF;

    v_cohorts := public.get_my_discipleship_cohort_participations(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_cohorts) <> 1
       OR v_cohorts->0->>'participant_status' <> 'active'
       OR v_cohorts->0->>'has_current_access' <> 'false' THEN
        RAISE EXCEPTION 'The learner could not see their own active participation with access revoked after group removal.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM private.discipleship_cohort_participants AS participant
         WHERE participant.id = v_participation_id
           AND participant.participant_status = 'active'
    ) OR NOT EXISTS (
        SELECT 1
          FROM private.discipleship_enrolments AS enrolment
         WHERE enrolment.id = v_enrolment_id
           AND enrolment.enrolment_status = 'active'
    ) THEN
        RAISE EXCEPTION 'Small Group removal incorrectly deleted Academy participation history or course progress.';
    END IF;

    -- A learner can still leave their own cohort after their group membership
    -- is revoked; leaving does not require renewed branch/group access.
    v_result := public.leave_my_discipleship_cohort(v_participation_id);
    IF v_result->>'status' <> 'left' THEN
        RAISE EXCEPTION 'A learner could not leave their own cohort after losing Small Group membership.';
    END IF;

    -- Facilitator revocation immediately removes the facilitator's cohort read.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );
    v_result := public.revoke_my_discipleship_cohort_facilitator(
        v_facilitator_assignment_id,
        'Facilitator assignment ended for the acceptance test.'
    );
    IF v_result->>'status' <> 'revoked' THEN
        RAISE EXCEPTION 'P4.2-B did not revoke the facilitator assignment.';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );
    v_facilitated := public.list_my_discipleship_facilitated_cohorts(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_facilitated) <> 0 THEN
        RAISE EXCEPTION 'A revoked facilitator retained cohort access.';
    END IF;

    -- Group deletion closes/unlinks a linked cohort and preserves its group
    -- reference snapshot. It does not erase participant or course history.
    DELETE FROM public.groups WHERE id = v_group_id;

    IF NOT EXISTS (
        SELECT 1
          FROM private.discipleship_cohorts AS cohort
         WHERE cohort.id = v_cohort_id
           AND cohort.cohort_status = 'closed'
           AND cohort.group_id IS NULL
           AND cohort.group_id_snapshot = v_group_id
           AND cohort.group_link_required IS TRUE
           AND cohort.closed_at IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'Deleting the linked Small Group did not close/unlink the cohort while preserving its historical reference.';
    END IF;

    -- A cohort without a group link can be created, and archiving the branch
    -- publication closes it while preserving the learner's P4.1 course.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );
    v_result := public.create_my_discipleship_cohort(
        v_org_id,
        '10000000-0000-4000-8000-000000000001',
        v_publication_id,
        NULL,
        'Open Branch Learning Circle',
        'A branch-wide cohort without a Small Group link.',
        NULL,
        NULL
    );
    v_unlinked_cohort_id := (v_result->>'cohort_id')::uuid;

    UPDATE private.discipleship_branch_publications
       SET publication_status = 'archived',
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = v_publication_id;

    IF NOT EXISTS (
        SELECT 1 FROM private.discipleship_cohorts
         WHERE id = v_unlinked_cohort_id
           AND cohort_status = 'closed'
           AND closed_at IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'Archiving a branch publication did not close its active cohorts.';
    END IF;

    -- The existing learner still has access to the immutable course version
    -- after publication archive, even though new cohort participation is closed.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );
    v_result := public.get_my_discipleship_enrolment(v_enrolment_id);
    IF v_result->>'enrolment_status' <> 'active'
       OR v_result->'course_content' IS NULL THEN
        RAISE EXCEPTION 'P4.2-B publication archiving interrupted an existing P4.1 learner journey.';
    END IF;

    -- Append-only audit evidence and least-privilege access boundaries.
    IF NOT EXISTS (
        SELECT 1 FROM private.discipleship_audit_events
         WHERE organization_id = v_org_id
           AND action = 'cohort_created'
           AND details->>'cohort_id' = v_cohort_id::text
    ) OR NOT EXISTS (
        SELECT 1 FROM private.discipleship_audit_events
         WHERE organization_id = v_org_id
           AND action = 'cohort_group_unlinked'
           AND details->>'group_id' = v_group_id::text
    ) OR NOT EXISTS (
        SELECT 1 FROM private.discipleship_audit_events
         WHERE organization_id = v_org_id
           AND action = 'cohort_facilitator_revoked'
           AND details->>'assignment_id' = v_facilitator_assignment_id::text
    ) THEN
        RAISE EXCEPTION 'P4.2-B did not record the cohort, group-unlink and facilitator-revocation audit lifecycle.';
    END IF;

    IF has_table_privilege('anon', 'private.discipleship_cohorts', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_cohorts', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_cohort_participants', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_cohort_facilitator_assignments', 'UPDATE')
       OR has_function_privilege('anon', 'public.list_my_discipleship_cohorts(uuid)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.join_my_discipleship_cohort(uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.list_my_discipleship_cohorts(uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.assign_my_discipleship_cohort_facilitator(uuid,uuid,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'P4.2-B private table/RPC privilege boundaries are incorrect.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', false);
END;
$p42b_runtime$;

SELECT 'P4.2-B Facilitators and Small Groups PostgreSQL 17 acceptance passed.' AS result;
