\set ON_ERROR_STOP on
\ir p4-3c-discipleship-certificates-verification.postgres.sql
\ir ../supabase/migrations/20270101235000_p43s_discipleship_adult_safeguarding.sql
\ir ../supabase/migrations/20270102000000_p44_discipleship_pathways_progression.sql

DO $p44_pathway_acceptance$
DECLARE
    v_org_id uuid;
    v_existing_curriculum_id uuid;
    v_existing_course_version_id uuid;
    v_curriculum_two uuid := gen_random_uuid();
    v_curriculum_three uuid := gen_random_uuid();
    v_course_version_two uuid := gen_random_uuid();
    v_course_version_three uuid := gen_random_uuid();
    v_course_publication_two uuid;
    v_course_publication_three uuid;
    v_pathway_result jsonb;
    v_pathway_id uuid;
    v_pathway_version_id uuid;
    v_pathway_publication_id uuid;
    v_pathway_enrolment_id uuid;
    v_course_enrolment_two uuid;
    v_course_enrolment_three uuid;
    v_result jsonb;
    v_pathway_list jsonb;
    v_pathway_item jsonb;
    v_pathway_status text;
    v_steps jsonb;
    v_rejected boolean := false;
    v_count integer;
BEGIN
    SELECT branch.organization_id INTO v_org_id
      FROM public.church_organization_branches AS branch
     WHERE branch.church_id = '10000000-0000-4000-8000-000000000001';

    SELECT publication.curriculum_id, publication.course_version_id
      INTO v_existing_curriculum_id, v_existing_course_version_id
      FROM private.discipleship_branch_publications AS publication
     WHERE publication.id = '64200000-0000-4000-8000-000000000001'
       AND publication.publication_status = 'published';

    IF v_org_id IS NULL OR v_existing_curriculum_id IS NULL
       OR v_existing_course_version_id IS NULL THEN
        RAISE EXCEPTION 'P4.4 requires the existing P4.3-C exact branch course fixture.';
    END IF;

    INSERT INTO private.discipleship_curricula (
        id, organization_id, title, summary, curriculum_status, created_by
    )
    VALUES
    (
        v_curriculum_two, v_org_id, 'P4.4 Milestone Two',
        'A test course for the second pathway milestone.', 'active',
        '20000000-0000-4000-8000-000000000001'
    ),
    (
        v_curriculum_three, v_org_id, 'P4.4 Milestone Three',
        'A test course for the third pathway milestone.', 'active',
        '20000000-0000-4000-8000-000000000001'
    );

    INSERT INTO private.discipleship_course_versions (
        id, organization_id, curriculum_id, version_number,
        course_title, course_summary, content, created_by
    )
    VALUES
    (
        v_course_version_two, v_org_id, v_curriculum_two, 1,
        'Serving Together', 'A short course on serving together.',
        '{"modules":[{"id":"module-two","title":"Serve","lessons":[{"id":"lesson-two","title":"Serve faithfully"}]}]}'::jsonb,
        '20000000-0000-4000-8000-000000000001'
    ),
    (
        v_course_version_three, v_org_id, v_curriculum_three, 1,
        'Growing Together', 'A short course on growing together.',
        '{"modules":[{"id":"module-three","title":"Grow","lessons":[{"id":"lesson-three","title":"Grow faithfully"}]}]}'::jsonb,
        '20000000-0000-4000-8000-000000000001'
    );

    INSERT INTO private.discipleship_branch_publications (
        organization_id, church_id, curriculum_id, course_version_id, created_by
    )
    VALUES (
        v_org_id, '10000000-0000-4000-8000-000000000001',
        v_curriculum_two, v_course_version_two,
        '20000000-0000-4000-8000-000000000002'
    )
    RETURNING id INTO v_course_publication_two;

    INSERT INTO private.discipleship_branch_publications (
        organization_id, church_id, curriculum_id, course_version_id, created_by
    )
    VALUES (
        v_org_id, '10000000-0000-4000-8000-000000000001',
        v_curriculum_three, v_course_version_three,
        '20000000-0000-4000-8000-000000000002'
    )
    RETURNING id INTO v_course_publication_three;

    UPDATE private.discipleship_branch_publications
       SET publication_status = 'published',
           published_by = '20000000-0000-4000-8000-000000000002',
           published_at = pg_catalog.statement_timestamp()
     WHERE id IN (v_course_publication_two, v_course_publication_three);

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );

    IF NOT EXISTS (
        SELECT 1
          FROM pg_catalog.jsonb_array_elements(
              public.list_my_discipleship_pathway_course_options(v_org_id)
          ) AS option(value)
         WHERE option.value->>'course_version_id' = v_existing_course_version_id::text
    ) THEN
        RAISE EXCEPTION 'P4.4 organization course options did not include the exact existing course version.';
    END IF;

    v_steps := pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object(
            'curriculum_id', v_existing_curriculum_id,
            'course_version_id', v_existing_course_version_id,
            'step_title', 'Foundations milestone'
        ),
        pg_catalog.jsonb_build_object(
            'curriculum_id', v_curriculum_two,
            'course_version_id', v_course_version_two,
            'step_title', 'Serving milestone'
        ),
        pg_catalog.jsonb_build_object(
            'curriculum_id', v_curriculum_three,
            'course_version_id', v_course_version_three,
            'step_title', 'Growth milestone'
        )
    );

    v_pathway_result := public.create_my_discipleship_pathway_version(
        v_org_id, NULL, 'A Journey of Discipleship',
        'A structured path through three exact course versions.', v_steps
    );

    v_pathway_id := (v_pathway_result->>'pathway_id')::uuid;
    v_pathway_version_id := (v_pathway_result->>'pathway_version_id')::uuid;

    IF v_pathway_result->>'status' <> 'created'
       OR v_pathway_result->>'version_number' <> '1'
       OR v_pathway_result->>'milestone_count' <> '3'
       OR v_pathway_id IS NULL
       OR v_pathway_version_id IS NULL THEN
        RAISE EXCEPTION 'P4.4 did not create the immutable three-step pathway version.';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );

    v_rejected := false;
    BEGIN
        PERFORM public.create_my_discipleship_pathway_version(
            v_org_id, v_pathway_id, 'Unauthorized update', NULL, v_steps
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.4 allowed a branch coordinator to author an organization-wide pathway version.';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000003',
        false
    );
    v_rejected := false;
    BEGIN
        PERFORM public.publish_my_discipleship_pathway(
            v_pathway_version_id, '10000000-0000-4000-8000-000000000001'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.4 allowed a blocked account to publish a pathway to a branch.';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );

    v_pathway_result := public.publish_my_discipleship_pathway(
        v_pathway_version_id, '10000000-0000-4000-8000-000000000001'
    );
    v_pathway_publication_id := (v_pathway_result->>'pathway_publication_id')::uuid;

    IF v_pathway_result->>'status' <> 'published'
       OR v_pathway_result->>'milestone_count' <> '3'
       OR v_pathway_publication_id IS NULL THEN
        RAISE EXCEPTION 'P4.4 branch manager could not publish the complete pathway.';
    END IF;

    SELECT pg_catalog.count(*)::integer INTO v_count
      FROM private.discipleship_pathway_branch_publication_items AS item
     WHERE item.pathway_publication_id = v_pathway_publication_id;

    IF v_count <> 3
       OR NOT EXISTS (
            SELECT 1
              FROM private.discipleship_pathway_branch_publication_items AS item
             WHERE item.pathway_publication_id = v_pathway_publication_id
               AND item.step_number = 1
               AND item.course_publication_id = '64200000-0000-4000-8000-000000000001'
       ) THEN
        RAISE EXCEPTION 'P4.4 did not preserve the exact course-version order and branch publication links.';
    END IF;

    v_pathway_list := public.list_my_discipleship_pathways(
        '10000000-0000-4000-8000-000000000001'
    );

    SELECT item.value INTO v_pathway_item
      FROM pg_catalog.jsonb_array_elements(v_pathway_list) AS item(value)
     WHERE item.value->>'pathway_publication_id' = v_pathway_publication_id::text;

    IF v_pathway_item IS NULL
       OR v_pathway_item->>'total_milestones' <> '3'
       OR v_pathway_item->>'completed_milestones' <> '1'
       OR pg_catalog.jsonb_array_length(v_pathway_item->'steps') <> 3
       OR (v_pathway_item->'steps'->2->>'prerequisites_met') <> 'false' THEN
        RAISE EXCEPTION 'P4.4 learner progression did not expose correct private milestone completion and prerequisite state.';
    END IF;

    v_result := public.enrol_myself_in_discipleship_pathway(v_pathway_publication_id);
    v_pathway_enrolment_id := (v_result->>'pathway_enrolment_id')::uuid;

    IF v_result->>'status' <> 'enrolled'
       OR v_result->>'enrolment_status' <> 'active'
       OR v_pathway_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'P4.4 learner could not self-enrol in a published pathway.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.start_my_discipleship_pathway_step(v_pathway_enrolment_id, 3);
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.4 allowed a learner to bypass an incomplete prerequisite milestone.';
    END IF;

    v_result := public.start_my_discipleship_pathway_step(v_pathway_enrolment_id, 2);
    v_course_enrolment_two := (v_result->>'course_enrolment_id')::uuid;

    IF v_result->>'course_enrolment_status' <> 'active'
       OR v_course_enrolment_two IS NULL THEN
        RAISE EXCEPTION 'P4.4 did not start the second milestone through the existing course-enrolment foundation.';
    END IF;

    v_result := public.complete_my_discipleship_lesson(
        v_course_enrolment_two, 'lesson-two'
    );
    IF v_result->>'enrolment_status' <> 'completed' THEN
        RAISE EXCEPTION 'P4.4 second milestone course did not complete through the existing lesson workflow.';
    END IF;

    v_pathway_list := public.list_my_discipleship_pathways(
        '10000000-0000-4000-8000-000000000001'
    );
    SELECT item.value INTO v_pathway_item
      FROM pg_catalog.jsonb_array_elements(v_pathway_list) AS item(value)
     WHERE item.value->>'pathway_publication_id' = v_pathway_publication_id::text;

    IF v_pathway_item->>'completed_milestones' <> '2'
       OR (v_pathway_item->'steps'->2->>'prerequisites_met') <> 'true' THEN
        RAISE EXCEPTION 'P4.4 did not unlock the third milestone after the second course completion.';
    END IF;

    v_result := public.start_my_discipleship_pathway_step(v_pathway_enrolment_id, 3);
    v_course_enrolment_three := (v_result->>'course_enrolment_id')::uuid;

    IF v_course_enrolment_three IS NULL
       OR v_result->>'course_enrolment_status' <> 'active' THEN
        RAISE EXCEPTION 'P4.4 learner could not start the third unlocked milestone.';
    END IF;

    v_result := public.complete_my_discipleship_lesson(
        v_course_enrolment_three, 'lesson-three'
    );

    SELECT enrolment.enrolment_status INTO v_pathway_status
      FROM private.discipleship_pathway_enrolments AS enrolment
     WHERE enrolment.id = v_pathway_enrolment_id;

    IF v_pathway_status <> 'completed' THEN
        RAISE EXCEPTION 'P4.4 did not automatically complete the pathway after every milestone was satisfied.';
    END IF;

    SELECT pg_catalog.count(*)::integer INTO v_count
      FROM private.discipleship_pathway_achievements AS achievement
     WHERE achievement.pathway_enrolment_id = v_pathway_enrolment_id
       AND achievement.learner_user_id = '20000000-0000-4000-8000-000000000002'
       AND achievement.pathway_title = 'A Journey of Discipleship'
       AND achievement.pathway_version_number = 1;

    IF v_count <> 1 THEN
        RAISE EXCEPTION 'P4.4 did not create exactly one learner-owned pathway achievement snapshot.';
    END IF;

    IF pg_catalog.jsonb_array_length(public.list_my_discipleship_certificates()) <> 2
       OR NOT EXISTS (
            SELECT 1
              FROM private.discipleship_pathway_achievements AS achievement
             WHERE achievement.pathway_enrolment_id = v_pathway_enrolment_id
       ) THEN
        RAISE EXCEPTION 'P4.4 duplicated course certificates instead of creating a distinct pathway achievement.';
    END IF;

    v_result := public.enrol_myself_in_discipleship_pathway(v_pathway_publication_id);
    IF v_result->>'status' <> 'already_completed'
       OR (v_result->>'pathway_enrolment_id')::uuid <> v_pathway_enrolment_id THEN
        RAISE EXCEPTION 'P4.4 repeated pathway enrolment was not idempotent after completion.';
    END IF;

    SELECT pg_catalog.count(*)::integer INTO v_count
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.learner_user_id = '20000000-0000-4000-8000-000000000002'
       AND enrolment.publication_id IN (
            '64200000-0000-4000-8000-000000000001',
            v_course_publication_two,
            v_course_publication_three
       );

    IF v_count <> 3 THEN
        RAISE EXCEPTION 'P4.4 created duplicate course enrolments instead of reusing the existing learner course records.';
    END IF;

    v_rejected := false;
    BEGIN
        UPDATE private.discipleship_pathway_versions
           SET pathway_title = 'Tampered pathway'
         WHERE id = v_pathway_version_id;
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.4 allowed a published pathway version to be changed.';
    END IF;

    v_rejected := false;
    BEGIN
        UPDATE private.discipleship_pathway_achievements
           SET pathway_title = 'Tampered achievement'
         WHERE pathway_enrolment_id = v_pathway_enrolment_id;
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.4 allowed a pathway achievement snapshot to be changed.';
    END IF;

    IF has_table_privilege('anon', 'private.discipleship_pathway_enrolments', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_pathway_achievements', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_pathway_events', 'INSERT')
       OR has_function_privilege('anon', 'public.list_my_discipleship_pathways(uuid)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.enrol_myself_in_discipleship_pathway(uuid)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.start_my_discipleship_pathway_step(uuid,integer)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.list_my_discipleship_pathways(uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.start_my_discipleship_pathway_step(uuid,integer)', 'EXECUTE') THEN
        RAISE EXCEPTION 'P4.4 private tables or authenticated RPC privileges are incorrect.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', false);
END;
$p44_pathway_acceptance$;

SELECT 'P4.4 Discipleship Pathways, Progression and Achievements PostgreSQL 17 acceptance passed.' AS result;
