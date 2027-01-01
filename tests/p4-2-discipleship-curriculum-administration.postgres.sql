\set ON_ERROR_STOP on

-- P4.2 PostgreSQL 17 acceptance replays the complete M2/P3/P4.0/P4.1
-- dependency chain only in the disposable CI database.
\ir p4-1-discipleship-member-learning-journey.postgres.sql
\ir ../supabase/migrations/20270101190000_p42_discipleship_curriculum_administration.sql

DO $p42_runtime$
DECLARE
    v_org_id uuid;
    v_curriculum_id uuid;
    v_version_one uuid;
    v_version_two uuid;
    v_publication_one uuid;
    v_publication_two uuid;
    v_result jsonb;
    v_workspace jsonb;
    v_curriculum jsonb;
    v_version jsonb;
    v_rejected boolean := false;
    v_audit_count integer;
BEGIN
    SELECT organization_id INTO v_org_id
      FROM public.church_organization_branches
     WHERE church_id = '10000000-0000-4000-8000-000000000001';

    IF v_org_id IS NULL THEN
        RAISE EXCEPTION 'P4.2 fixture is missing the active primary-branch organization.';
    END IF;

    -- Organization owner authors a new curriculum template and its first
    -- immutable course version. Draft curricula are not branch-publishable.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );

    v_result := public.create_my_discipleship_curriculum(
        v_org_id, 'New Believers Pathway', 'A branch-ready first steps course.'
    );
    v_curriculum_id := (v_result->>'curriculum_id')::uuid;
    IF v_result->>'status' <> 'created'
       OR v_result->>'curriculum_status' <> 'draft'
       OR v_curriculum_id IS NULL THEN
        RAISE EXCEPTION 'P4.2 did not create a draft curriculum under organization owner authority.';
    END IF;

    v_result := public.create_my_discipleship_course_version(
        v_org_id,
        v_curriculum_id,
        'First Steps',
        'An immutable introduction to following Jesus.',
        '{"modules":[{"id":"module-one","title":"Beginning","lessons":[{"id":"lesson-one","title":"The Gospel","body":"An introduction to the good news."}]}]}'::jsonb
    );
    v_version_one := (v_result->>'course_version_id')::uuid;
    IF v_result->>'version_number' <> '1' OR v_version_one IS NULL THEN
        RAISE EXCEPTION 'P4.2 did not create the first immutable course version.';
    END IF;

    v_result := public.activate_my_discipleship_curriculum(v_org_id, v_curriculum_id);
    IF v_result->>'status' <> 'active' THEN
        RAISE EXCEPTION 'P4.2 did not activate a curriculum with a valid course version.';
    END IF;

    -- A normal member cannot create organization templates or prepare
    -- branch offerings before receiving the exact-branch coordinator role.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );

    v_result := public.can_manage_my_discipleship_workspace(
        v_org_id, '10000000-0000-4000-8000-000000000001'
    );
    IF (v_result->>'can_manage')::boolean IS TRUE THEN
        RAISE EXCEPTION 'P4.2 granted Academy administration to a normal member.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.create_my_discipleship_curriculum(
            v_org_id, 'Unauthorized curriculum', NULL
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.2 allowed a normal member to create an organization curriculum.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.create_my_discipleship_branch_publication(
            v_org_id,
            '10000000-0000-4000-8000-000000000001',
            v_curriculum_id,
            v_version_one
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.2 allowed a member without an exact-branch responsibility to prepare a course.';
    END IF;

    -- The owner grants the coordinator through the established audited P3.1
    -- lifecycle; no direct branch-role table write is used.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );
    PERFORM public.manage_my_branch_role_assignment(
        v_org_id,
        '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000002',
        'discipleship_coordinator',
        'grant',
        'P4.2 exact branch coordinator grant'
    );

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );

    v_result := public.can_manage_my_discipleship_workspace(
        v_org_id, '10000000-0000-4000-8000-000000000001'
    );
    IF (v_result->>'can_manage')::boolean IS NOT TRUE
       OR (v_result->>'can_manage_branch')::boolean IS NOT TRUE
       OR (v_result->>'can_manage_curriculum')::boolean IS TRUE THEN
        RAISE EXCEPTION 'P4.2 coordinator workspace authorization is incorrect.';
    END IF;

    v_result := public.create_my_discipleship_branch_publication(
        v_org_id,
        '10000000-0000-4000-8000-000000000001',
        v_curriculum_id,
        v_version_one
    );
    v_publication_one := (v_result->>'publication_id')::uuid;
    IF v_result->>'status' <> 'draft_created'
       OR v_result->>'publication_status' <> 'draft'
       OR v_publication_one IS NULL THEN
        RAISE EXCEPTION 'P4.2 coordinator could not prepare an exact-branch draft publication.';
    END IF;

    -- The branch manager's read model contains no lesson body/content and no
    -- personal learner identifiers, but it does return aggregate reporting.
    v_workspace := public.list_my_discipleship_admin_workspace(
        v_org_id, '10000000-0000-4000-8000-000000000001'
    );
    IF (v_workspace->>'can_manage_branch')::boolean IS NOT TRUE
       OR (v_workspace->>'can_manage_curriculum')::boolean IS TRUE THEN
        RAISE EXCEPTION 'P4.2 branch manager read model returned incorrect permissions.';
    END IF;

    SELECT curriculum.value INTO v_curriculum
      FROM pg_catalog.jsonb_array_elements(v_workspace->'curricula') AS curriculum(value)
     WHERE curriculum.value->>'curriculum_id' = v_curriculum_id::text;
    IF v_curriculum IS NULL THEN
        RAISE EXCEPTION 'P4.2 branch manager could not see the organization curriculum metadata.';
    END IF;

    SELECT version.value INTO v_version
      FROM pg_catalog.jsonb_array_elements(v_curriculum->'versions') AS version(value)
     WHERE version.value->>'course_version_id' = v_version_one::text;
    IF v_version IS NULL
       OR v_version->'content' IS DISTINCT FROM 'null'::jsonb
       OR v_version->>'publication_status' <> 'draft' THEN
        RAISE EXCEPTION 'P4.2 exposed private lesson content or omitted the prepared publication state.';
    END IF;

    v_result := public.publish_my_discipleship_branch_course(
        v_org_id,
        '10000000-0000-4000-8000-000000000001',
        v_publication_one
    );
    IF v_result->>'status' <> 'published' THEN
        RAISE EXCEPTION 'P4.2 did not publish the prepared course for the delegated branch.';
    END IF;

    -- A normal member is not allowed to see the administration read model.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000003',
        false
    );
    v_rejected := false;
    BEGIN
        PERFORM public.list_my_discipleship_admin_workspace(
            v_org_id, '10000000-0000-4000-8000-000000000001'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.2 exposed branch administration data to a non-manager.';
    END IF;

    -- Organization owner creates version two. The coordinator can prepare it,
    -- but the one-published-version-per-curriculum/branch rule is preserved.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );
    v_result := public.create_my_discipleship_course_version(
        v_org_id,
        v_curriculum_id,
        'First Steps — Revised',
        'A later immutable edition.',
        '{"modules":[{"id":"module-one","title":"Beginning","lessons":[{"id":"lesson-one","title":"The Gospel","body":"Revised teaching."},{"id":"lesson-two","title":"Prayer","body":"A second lesson."}]}]}'::jsonb
    );
    v_version_two := (v_result->>'course_version_id')::uuid;
    IF v_result->>'version_number' <> '2' OR v_version_two IS NULL THEN
        RAISE EXCEPTION 'P4.2 did not append the next immutable course version.';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );
    v_result := public.create_my_discipleship_branch_publication(
        v_org_id,
        '10000000-0000-4000-8000-000000000001',
        v_curriculum_id,
        v_version_two
    );
    v_publication_two := (v_result->>'publication_id')::uuid;
    IF v_result->>'status' <> 'draft_created' OR v_publication_two IS NULL THEN
        RAISE EXCEPTION 'P4.2 did not prepare the second course version for the branch.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.publish_my_discipleship_branch_course(
            v_org_id,
            '10000000-0000-4000-8000-000000000001',
            v_publication_two
        );
    EXCEPTION WHEN unique_violation THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.2 allowed two versions of the same curriculum to be published simultaneously in one branch.';
    END IF;

    -- Archiving the old branch offering frees the publication slot but keeps
    -- the old version and any existing enrolments intact.
    v_result := public.archive_my_discipleship_branch_course(
        v_org_id,
        '10000000-0000-4000-8000-000000000001',
        v_publication_one
    );
    IF v_result->>'status' <> 'archived' THEN
        RAISE EXCEPTION 'P4.2 did not archive the previous branch publication.';
    END IF;

    v_result := public.publish_my_discipleship_branch_course(
        v_org_id,
        '10000000-0000-4000-8000-000000000001',
        v_publication_two
    );
    IF v_result->>'status' <> 'published' THEN
        RAISE EXCEPTION 'P4.2 could not publish a new immutable version after archiving the prior offering.';
    END IF;

    -- Exercise aggregate branch reporting without exposing any learner IDs.
    INSERT INTO private.discipleship_enrolments (
        publication_id, organization_id, church_id, learner_user_id
    )
    VALUES (
        v_publication_two, v_org_id, '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000002'
    );

    v_workspace := public.list_my_discipleship_admin_workspace(
        v_org_id, '10000000-0000-4000-8000-000000000001'
    );
    SELECT version.value INTO v_version
      FROM pg_catalog.jsonb_array_elements(
          (SELECT curriculum.value->'versions'
             FROM pg_catalog.jsonb_array_elements(v_workspace->'curricula') AS curriculum(value)
            WHERE curriculum.value->>'curriculum_id' = v_curriculum_id::text)
      ) AS version(value)
     WHERE version.value->>'course_version_id' = v_version_two::text;
    IF v_version->>'publication_status' <> 'published'
       OR v_version->>'active_enrolments' <> '1'
       OR v_version->>'unique_learners' <> '1'
       OR v_version ? 'learner_user_id' THEN
        RAISE EXCEPTION 'P4.2 branch-level report did not return aggregate-only learner totals.';
    END IF;

    -- Course versions remain immutable, including after a newer version is
    -- authored and published.
    v_rejected := false;
    BEGIN
        UPDATE private.discipleship_course_versions
           SET course_title = 'Mutated old version'
         WHERE id = v_version_one;
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.2 modified an existing immutable course version.';
    END IF;

    -- Curriculum archive prevents new branch publications. Existing published
    -- learner content continues through the P4.1 enrolment-detail RPC.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );
    v_result := public.archive_my_discipleship_curriculum(v_org_id, v_curriculum_id);
    IF v_result->>'status' <> 'archived' THEN
        RAISE EXCEPTION 'P4.2 did not archive the curriculum template.';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );
    v_rejected := false;
    BEGIN
        PERFORM public.create_my_discipleship_branch_publication(
            v_org_id,
            '10000000-0000-4000-8000-000000000001',
            v_curriculum_id,
            v_version_two
        );
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.2 allowed a new branch publication from an archived curriculum.';
    END IF;

    -- Only a narrow authenticated RPC surface is exposed; protected P4 tables
    -- stay private and cannot be queried or modified directly from the browser.
    IF has_table_privilege('anon', 'private.discipleship_curricula', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_curricula', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_course_versions', 'INSERT')
       OR has_table_privilege('authenticated', 'private.discipleship_branch_publications', 'UPDATE')
       OR has_function_privilege('anon', 'public.list_my_discipleship_admin_workspace(uuid,uuid)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.create_my_discipleship_curriculum(uuid,text,text)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.list_my_discipleship_admin_workspace(uuid,uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.publish_my_discipleship_branch_course(uuid,uuid,uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'P4.2 private-data or authenticated RPC privilege boundaries are incorrect.';
    END IF;

    SELECT pg_catalog.count(*)::integer INTO v_audit_count
      FROM private.discipleship_audit_events
     WHERE organization_id = v_org_id
       AND curriculum_id = v_curriculum_id
       AND action IN (
           'curriculum_created', 'curriculum_activated', 'curriculum_archived',
           'course_version_created', 'branch_publication_created',
           'branch_course_published', 'branch_course_archived'
       );
    IF v_audit_count < 8 THEN
        RAISE EXCEPTION 'P4.2 expected a complete immutable authoring and publication audit trail; found % events.', v_audit_count;
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', false);
END;
$p42_runtime$;

SELECT 'P4.2 Church Curriculum Administration PostgreSQL 17 acceptance passed.' AS result;
