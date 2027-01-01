\set ON_ERROR_STOP on

-- P4.2 PostgreSQL 17 acceptance. Replays disposable M2 -> P3 -> P4.0 -> P4.1
-- then tests curriculum administration, branch publishing and cohort boundaries.
\ir p4-1-discipleship-member-learning-journey.postgres.sql
\ir ../supabase/migrations/20270101190000_p42_discipleship_curriculum_cohorts.sql

DO $p42_runtime$
DECLARE
    v_org_id uuid;
    v_curriculum_id uuid;
    v_version_one uuid;
    v_version_two uuid;
    v_publication_one uuid;
    v_publication_two uuid;
    v_cohort_id uuid;
    v_enrolment_id uuid;
    v_options jsonb;
    v_curricula jsonb;
    v_result jsonb;
    v_cohort jsonb;
    v_rejected boolean := false;
    v_audit_count integer;
BEGIN
    SELECT branch.organization_id
      INTO v_org_id
      FROM public.church_organization_branches AS branch
     WHERE branch.church_id = '10000000-0000-4000-8000-000000000001';

    IF v_org_id IS NULL THEN
        RAISE EXCEPTION 'P4.2 fixture has no primary branch organization.';
    END IF;

    -- Create an organization Owner who has no explicit branch membership
    -- and no branch role. Organization ownership alone must not grant branch
    -- cohort/publishing administration.
    INSERT INTO public.profiles (
        id, username, full_name, display_name, email, role, status, is_blocked
    ) VALUES (
        '20000000-0000-4000-8000-000000000012',
        'owner-without-branch',
        'Owner Without Branch',
        'Owner Without Branch',
        'owner-without-branch@example.test',
        'member',
        'active',
        false
    );

    INSERT INTO public.organization_memberships (
        organization_id, user_id, membership_status, membership_source,
        profile_status_snapshot, profile_is_blocked_snapshot
    ) VALUES (
        v_org_id,
        '20000000-0000-4000-8000-000000000012',
        'active',
        'administrator_assignment',
        'active',
        false
    );

    INSERT INTO public.organization_role_assignments (
        organization_id, user_id, role_code, assignment_status,
        assignment_source, grant_reason
    ) VALUES (
        v_org_id,
        '20000000-0000-4000-8000-000000000012',
        'owner',
        'active',
        'administrator_assignment',
        'P4.2 isolated organization owner fixture'
    );

    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000012', false);

    v_options := public.list_my_discipleship_admin_options();
    IF pg_catalog.jsonb_array_length(v_options->'organizations') <> 1
       OR pg_catalog.jsonb_array_length(v_options->'branches') <> 0 THEN
        RAISE EXCEPTION 'P4.2 owner without branch membership unexpectedly received branch administration options: %', v_options;
    END IF;

    -- The original owner account has the existing branch administration mirror
    -- needed for the curriculum authoring workflow fixture.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001', false);

    v_result := public.create_my_discipleship_curriculum(
        v_org_id,
        'P4.2 Foundations Programme',
        'A new reusable organization curriculum template.'
    );
    v_curriculum_id := (v_result->>'curriculum_id')::uuid;
    IF v_result->>'status' <> 'created' OR v_curriculum_id IS NULL THEN
        RAISE EXCEPTION 'P4.2 organization curriculum creation failed.';
    END IF;

    v_result := public.create_my_discipleship_course_version(
        v_curriculum_id,
        'Growing in Faith',
        'Version one of the discipleship course.',
        '{"modules":[{"id":"module-1","title":"Foundations","lessons":[{"id":"lesson-1","title":"The Gospel","body":"An introduction to the good news."}]}],"learning_objectives":["Understand the central message of the Gospel."]}'::jsonb
    );
    v_version_one := (v_result->>'course_version_id')::uuid;
    IF v_result->>'status' <> 'created' OR (v_result->>'version_number')::integer <> 1 THEN
        RAISE EXCEPTION 'P4.2 first immutable course version was not created.';
    END IF;

    v_result := public.create_my_discipleship_course_version(
        v_curriculum_id,
        'Growing in Faith',
        'Version two adds a second lesson.',
        '{"modules":[{"id":"module-1","title":"Foundations","lessons":[{"id":"lesson-1","title":"The Gospel"},{"id":"lesson-2","title":"Prayer"}]}]}'::jsonb
    );
    v_version_two := (v_result->>'course_version_id')::uuid;
    IF v_result->>'status' <> 'created' OR (v_result->>'version_number')::integer <> 2 THEN
        RAISE EXCEPTION 'P4.2 second immutable course version did not increment correctly.';
    END IF;

    PERFORM public.set_my_discipleship_curriculum_status(v_curriculum_id, 'active');
    v_curricula := public.list_my_discipleship_curricula(v_org_id);
    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.jsonb_array_elements(v_curricula) AS curriculum(value)
        WHERE curriculum.value->>'curriculum_id' = v_curriculum_id::text
          AND curriculum.value->>'status' = 'active'
          AND pg_catalog.jsonb_array_length(curriculum.value->'versions') = 2
    ) THEN
        RAISE EXCEPTION 'P4.2 owner curriculum list did not return the active template and two immutable versions.';
    END IF;

    -- A normal member cannot manage organization curriculum.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000010', false);
    v_rejected := false;
    BEGIN
        PERFORM public.list_my_discipleship_curricula(v_org_id);
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.2 allowed an ordinary member to read the organization curriculum administration list.';
    END IF;

    -- The Organization Owner explicitly delegates branch administration to
    -- the existing eligible primary-branch member through the audited P3.1 role RPC.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001', false);
    PERFORM public.manage_my_branch_role_assignment(
        v_org_id,
        '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000002',
        'discipleship_coordinator',
        'grant',
        'P4.2 cohort administration'
    );

    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002', false);
    v_options := public.list_my_discipleship_admin_options();
    IF pg_catalog.jsonb_array_length(v_options->'branches') <> 1
       OR v_options->'branches'->0->>'branch_id' <> '10000000-0000-4000-8000-000000000001'
       OR pg_catalog.jsonb_array_length(v_options->'facilitators') = 0
       OR NOT EXISTS (
            SELECT 1
            FROM pg_catalog.jsonb_array_elements(v_options->'branches'->0->'curricula') AS curriculum(value)
            WHERE curriculum.value->>'curriculum_id' = v_curriculum_id::text
              AND pg_catalog.jsonb_array_length(curriculum.value->'versions') = 2
       ) THEN
        RAISE EXCEPTION 'P4.2 coordinator did not receive only their managed branch, eligible facilitators and the new shared curriculum with its versions: %', v_options;
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.create_my_discipleship_curriculum(
            v_org_id, 'Unauthorized Template', NULL
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.2 branch coordinator unexpectedly received organization curriculum ownership rights.';
    END IF;

    v_result := public.create_my_discipleship_branch_publication(
        '10000000-0000-4000-8000-000000000001',
        v_curriculum_id,
        v_version_one
    );
    v_publication_one := (v_result->>'publication_id')::uuid;
    IF v_result->>'status' <> 'created' OR v_publication_one IS NULL THEN
        RAISE EXCEPTION 'P4.2 branch coordinator could not create a draft publication.';
    END IF;

    v_result := public.create_my_discipleship_branch_publication(
        '10000000-0000-4000-8000-000000000001',
        v_curriculum_id,
        v_version_two
    );
    v_publication_two := (v_result->>'publication_id')::uuid;
    IF v_result->>'status' <> 'created' OR v_publication_two IS NULL THEN
        RAISE EXCEPTION 'P4.2 branch coordinator could not create the next draft publication.';
    END IF;

    v_result := public.publish_my_discipleship_branch_course(v_publication_one);
    IF v_result->>'status' <> 'published' THEN
        RAISE EXCEPTION 'P4.2 branch coordinator could not publish the first course version.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.publish_my_discipleship_branch_course(v_publication_two);
    EXCEPTION WHEN unique_violation THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.2 allowed two simultaneously published versions of the same curriculum in one branch.';
    END IF;

    PERFORM public.archive_my_discipleship_branch_course(v_publication_one);
    v_result := public.publish_my_discipleship_branch_course(v_publication_two);
    IF v_result->>'status' <> 'published' THEN
        RAISE EXCEPTION 'P4.2 did not allow publishing the new version after archiving the previous publication.';
    END IF;

    -- Archived curriculum cannot be republished or used for new cohorts.
    v_rejected := false;
    BEGIN
        PERFORM public.set_my_discipleship_curriculum_status(v_curriculum_id, 'archived');
        PERFORM public.create_my_discipleship_cohort(
            v_publication_two, 'Should Not Be Created', NULL, NULL, NULL, NULL
        );
    EXCEPTION WHEN insufficient_privilege OR object_not_in_prerequisite_state THEN
        v_rejected := true;
    END;
    -- Restore active state is intentionally not allowed after archiving, so use
    -- a second curriculum for the positive cohort path below if this guard worked.
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.2 permitted cohort creation after the curriculum was archived.';
    END IF;

    -- Create a second active curriculum/version for the cohort lifecycle.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001', false);
    v_result := public.create_my_discipleship_curriculum(
        v_org_id, 'P4.2 Cohort Programme', 'Cohort test curriculum.'
    );
    v_curriculum_id := (v_result->>'curriculum_id')::uuid;
    v_result := public.create_my_discipleship_course_version(
        v_curriculum_id, 'Cohort Learning', NULL,
        '{"modules":[{"id":"cohort-module","title":"Learning","lessons":[{"id":"cohort-lesson","title":"Lesson one"}]}]}'::jsonb
    );
    v_version_one := (v_result->>'course_version_id')::uuid;
    PERFORM public.set_my_discipleship_curriculum_status(v_curriculum_id, 'active');

    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002', false);
    v_result := public.create_my_discipleship_branch_publication(
        '10000000-0000-4000-8000-000000000001',
        v_curriculum_id,
        v_version_one
    );
    v_publication_one := (v_result->>'publication_id')::uuid;
    PERFORM public.publish_my_discipleship_branch_course(v_publication_one);

    v_result := public.create_my_discipleship_cohort(
        v_publication_one,
        'Foundations Cohort',
        'A branch-scoped facilitated cohort.',
        NULL,
        pg_catalog.statement_timestamp(),
        pg_catalog.statement_timestamp() + interval '30 days'
    );
    v_cohort_id := (v_result->>'cohort_id')::uuid;
    IF v_result->>'status' <> 'created' OR v_cohort_id IS NULL THEN
        RAISE EXCEPTION 'P4.2 branch coordinator could not create a cohort.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.create_my_discipleship_cohort(
            v_publication_one, 'Invalid Group Link', NULL,
            '70000000-0000-4000-8000-000000000099', NULL, NULL
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.2 allowed a cohort to link to a non-existent or other-branch Small Group.';
    END IF;

    PERFORM public.set_my_discipleship_cohort_status(v_cohort_id, 'open');

    -- A new explicit branch member voluntarily enrols in the published course.
    INSERT INTO public.profiles (
        id, church_id, role, status, is_blocked, is_approved
    ) VALUES (
        '20000000-0000-4000-8000-000000000011',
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
    VALUES (
        v_org_id, '20000000-0000-4000-8000-000000000011',
        'active', 'administrator_assignment', 'active', false
    );

    INSERT INTO public.branch_memberships (
        organization_id, church_id, user_id, membership_status, membership_source,
        is_approved, is_billable_member, profile_status_snapshot, profile_is_blocked_snapshot
    )
    VALUES (
        v_org_id, '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000011',
        'active', 'administrator_assignment', true, false, 'active', false
    );

    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000011', false);
    v_result := public.enrol_myself_in_discipleship_course(v_publication_one);
    v_enrolment_id := (v_result->>'enrolment_id')::uuid;
    IF v_result->>'status' <> 'enrolled' OR v_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'P4.2 cohort learner could not voluntarily enrol in the published course.';
    END IF;

    -- The coordinator links the already-enrolled learner to the cohort.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002', false);
    v_result := public.add_my_discipleship_cohort_enrolment(v_cohort_id, v_enrolment_id);
    IF v_result->>'status' <> 'added' THEN
        RAISE EXCEPTION 'P4.2 coordinator could not add the existing course enrolment to the cohort.';
    END IF;

    v_result := public.add_my_discipleship_cohort_enrolment(v_cohort_id, v_enrolment_id);
    IF v_result->>'status' <> 'already_added' THEN
        RAISE EXCEPTION 'P4.2 duplicate cohort enrolment was not idempotent.';
    END IF;

    v_result := public.list_my_branch_discipleship_enrolment_candidates(v_cohort_id);
    IF pg_catalog.jsonb_array_length(v_result) <> 0 THEN
        RAISE EXCEPTION 'P4.2 cohort candidate list still included a learner already enrolled in the cohort.';
    END IF;

    -- User 10 is an active explicit member of this branch (created by P4.1)
    -- and may facilitate only the cohort they are assigned to.
    PERFORM public.assign_my_discipleship_cohort_facilitator(
        v_cohort_id, '20000000-0000-4000-8000-000000000010'
    );
    IF NOT private.discipleship_user_can_access_cohort(
        '20000000-0000-4000-8000-000000000010', v_cohort_id
    ) THEN
        RAISE EXCEPTION 'P4.2 assigned facilitator did not receive their cohort access.';
    END IF;
    IF private.discipleship_user_can_access_cohort(
        '20000000-0000-4000-8000-000000000011', v_cohort_id
    ) THEN
        RAISE EXCEPTION 'P4.2 learner without a facilitator assignment unexpectedly received cohort administration access.';
    END IF;

    -- Facilitator can view this assigned cohort and minimum learner progress,
    -- but a different unassigned member cannot read the cohort RPC.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000010', false);
    v_cohort := public.get_my_discipleship_cohort(v_cohort_id);
    IF v_cohort->>'cohort_id' <> v_cohort_id::text
       OR pg_catalog.jsonb_array_length(v_cohort->'learners') <> 1
       OR v_cohort->'learners'->0->>'user_id' <> '20000000-0000-4000-8000-000000000011'
       OR (v_cohort->'learners'->0->>'progress_percent')::integer <> 0
       OR (v_cohort->'learners'->0) ? 'email' THEN
        RAISE EXCEPTION 'P4.2 facilitator cohort view returned incorrect or excessive learner information: %', v_cohort;
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000011', false);
    v_rejected := false;
    BEGIN
        PERFORM public.get_my_discipleship_cohort(v_cohort_id);
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.2 learner without a facilitator/manager assignment could read a cohort roster.';
    END IF;

    -- Revocation removes cohort access immediately. A blocked/departed facilitator
    -- is also filtered from subsequent cohort details by live branch eligibility.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002', false);
    PERFORM public.remove_my_discipleship_cohort_enrolment(v_cohort_id, v_enrolment_id);
    PERFORM public.revoke_my_discipleship_cohort_facilitator(
        v_cohort_id, '20000000-0000-4000-8000-000000000010'
    );

    IF private.discipleship_user_can_access_cohort(
        '20000000-0000-4000-8000-000000000010', v_cohort_id
    ) THEN
        RAISE EXCEPTION 'P4.2 revoked facilitator retained cohort access.';
    END IF;

    v_result := public.list_my_branch_discipleship_enrolment_candidates(v_cohort_id);
    IF pg_catalog.jsonb_array_length(v_result) <> 1 THEN
        RAISE EXCEPTION 'P4.2 removed learner was not available for a later cohort assignment.';
    END IF;

    -- A branch manager cannot list cohorts from a branch where their explicit
    -- membership has been revoked, even inside the same organization.
    v_rejected := false;
    BEGIN
        PERFORM public.list_my_discipleship_cohorts(
            '10000000-0000-4000-8000-000000000003'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.2 cohort listing leaked into a branch without current membership.';
    END IF;

    SELECT count(*)::integer INTO v_audit_count
      FROM private.discipleship_audit_events AS audit_event
     WHERE audit_event.organization_id = v_org_id
       AND audit_event.church_id = '10000000-0000-4000-8000-000000000001'
       AND audit_event.cohort_id = v_cohort_id
       AND audit_event.action IN (
           'cohort_created', 'cohort_status_changed',
           'cohort_facilitator_assigned', 'cohort_enrolment_added',
           'cohort_enrolment_removed', 'cohort_facilitator_revoked'
       );
    IF v_audit_count < 6 THEN
        RAISE EXCEPTION 'P4.2 cohort lifecycle audit is incomplete; expected six events, found %.', v_audit_count;
    END IF;

    IF has_table_privilege('anon', 'private.discipleship_cohorts', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_cohorts', 'SELECT')
       OR has_table_privilege('service_role', 'private.discipleship_cohort_enrolments', 'INSERT')
       OR has_function_privilege('anon', 'public.get_my_discipleship_cohort(uuid)', 'EXECUTE')
       OR has_function_privilege('authenticated', 'private.discipleship_user_can_access_cohort(uuid,uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.get_my_discipleship_cohort(uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.create_my_discipleship_curriculum(uuid,text,text)', 'EXECUTE')
    THEN
        RAISE EXCEPTION 'P4.2 table or function access does not match the private/authenticated-only contract.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', false);
END;
$p42_runtime$;

SELECT 'P4.2-A curriculum and cohort administration PostgreSQL 17 acceptance passed.' AS result;
