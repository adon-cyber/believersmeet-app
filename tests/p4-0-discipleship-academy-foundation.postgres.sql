\set ON_ERROR_STOP on

-- P4.0-A PostgreSQL 17 acceptance. The prerequisite P3 chain creates only
-- disposable test objects in this local CI database; no live project is used.
\ir p3-release-migration-chain.postgres.sql
\ir ../supabase/migrations/20270101170000_p40_discipleship_academy_foundation.sql

DO $p4_runtime$
DECLARE
    v_org_id uuid;
    v_curriculum_id uuid := '60000000-0000-4000-8000-000000000001';
    v_version_one uuid := '61000000-0000-4000-8000-000000000001';
    v_version_two uuid := '61000000-0000-4000-8000-000000000002';
    v_publication_one uuid := '62000000-0000-4000-8000-000000000001';
    v_publication_two uuid := '62000000-0000-4000-8000-000000000002';
    v_enrolment_id uuid := '63000000-0000-4000-8000-000000000001';
    v_rejected boolean;
    v_audit_count integer;
    v_audit_event_id bigint;
BEGIN
    SELECT organization_id INTO v_org_id
      FROM public.church_organization_branches
     WHERE church_id = '10000000-0000-4000-8000-000000000001';

    IF v_org_id IS NULL THEN
        RAISE EXCEPTION 'P4.0 fixture is missing the existing primary-branch organization.';
    END IF;

    -- User 2 is explicitly active in branch 1, but their branch-2 membership
    -- was deliberately revoked by the M2 fixture. The legacy church_id pointer
    -- remains a branch-1 pointer and is not the authority for P4.
    IF NOT private.discipleship_user_is_eligible_branch_member(
        '20000000-0000-4000-8000-000000000002', v_org_id,
        '10000000-0000-4000-8000-000000000001'
    ) THEN
        RAISE EXCEPTION 'An active explicit branch member was not recognized.';
    END IF;

    IF private.discipleship_user_is_eligible_branch_member(
        '20000000-0000-4000-8000-000000000002', v_org_id,
        '10000000-0000-4000-8000-000000000003'
    ) THEN
        RAISE EXCEPTION 'A revoked membership in another branch was incorrectly accepted.';
    END IF;

    IF private.discipleship_user_can_manage_branch(
        '20000000-0000-4000-8000-000000000002', v_org_id,
        '10000000-0000-4000-8000-000000000001'
    ) THEN
        RAISE EXCEPTION 'A normal member unexpectedly received discipleship management access.';
    END IF;

    IF NOT private.discipleship_user_can_manage_curriculum(
        '20000000-0000-4000-8000-000000000001', v_org_id
    ) THEN
        RAISE EXCEPTION 'An eligible organization owner could not manage curriculum templates.';
    END IF;

    -- Exercise the actual audited P3.1 role lifecycle, now extended for the
    -- discipleship coordinator role. No direct role-table write is used here.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001', false);

    PERFORM public.manage_my_branch_role_assignment(
        v_org_id,
        '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000002',
        'discipleship_coordinator',
        'grant',
        'P4 coordinator grant test'
    );

    IF NOT private.discipleship_user_can_manage_branch(
        '20000000-0000-4000-8000-000000000002', v_org_id,
        '10000000-0000-4000-8000-000000000001'
    ) THEN
        RAISE EXCEPTION 'A granted coordinator was not authorized in the exact branch.';
    END IF;

    -- The same coordinator cannot manage another branch without membership
    -- and a role assignment in that branch.
    IF private.discipleship_user_can_manage_branch(
        '20000000-0000-4000-8000-000000000002', v_org_id,
        '10000000-0000-4000-8000-000000000003'
    ) THEN
        RAISE EXCEPTION 'Coordinator delegation leaked to a different branch.';
    END IF;

    PERFORM public.manage_my_branch_role_assignment(
        v_org_id,
        '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000002',
        'discipleship_coordinator',
        'suspend',
        'P4 coordinator suspend test'
    );
    IF private.discipleship_user_can_manage_branch(
        '20000000-0000-4000-8000-000000000002', v_org_id,
        '10000000-0000-4000-8000-000000000001'
    ) THEN
        RAISE EXCEPTION 'A suspended coordinator retained management access.';
    END IF;

    PERFORM public.manage_my_branch_role_assignment(
        v_org_id,
        '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000002',
        'discipleship_coordinator',
        'reactivate',
        'P4 coordinator reactivate test'
    );
    IF NOT private.discipleship_user_can_manage_branch(
        '20000000-0000-4000-8000-000000000002', v_org_id,
        '10000000-0000-4000-8000-000000000001'
    ) THEN
        RAISE EXCEPTION 'A reactivated coordinator did not regain exact-branch access.';
    END IF;

    PERFORM public.manage_my_branch_role_assignment(
        v_org_id,
        '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000002',
        'discipleship_coordinator',
        'revoke',
        'P4 coordinator revoke test'
    );
    IF private.discipleship_user_can_manage_branch(
        '20000000-0000-4000-8000-000000000002', v_org_id,
        '10000000-0000-4000-8000-000000000001'
    ) THEN
        RAISE EXCEPTION 'A revoked coordinator retained management access.';
    END IF;

    SELECT count(*)::integer INTO v_audit_count
      FROM private.discipleship_audit_events
     WHERE organization_id = v_org_id
       AND church_id = '10000000-0000-4000-8000-000000000001'
       AND target_user_id = '20000000-0000-4000-8000-000000000002'
       AND action IN (
           'coordinator_granted', 'coordinator_suspended',
           'coordinator_reactivated', 'coordinator_revoked'
       );
    IF v_audit_count <> 4 THEN
        RAISE EXCEPTION 'Coordinator lifecycle did not create four scoped audit events; found %.', v_audit_count;
    END IF;

    SELECT id INTO v_audit_event_id
      FROM private.discipleship_audit_events
     WHERE organization_id = v_org_id
       AND church_id = '10000000-0000-4000-8000-000000000001'
       AND action = 'coordinator_granted'
     ORDER BY id
     LIMIT 1;
    IF v_audit_event_id IS NULL THEN
        RAISE EXCEPTION 'The coordinator grant audit event could not be located for immutability testing.';
    END IF;

    v_rejected := false;
    BEGIN
        UPDATE private.discipleship_audit_events
           SET details = '{}'::jsonb
         WHERE id = v_audit_event_id;
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'A P4 audit event was mutable instead of append-only.';
    END IF;

    -- Current profile state overrides stale membership snapshots immediately.
    UPDATE public.profiles SET is_blocked = true
     WHERE id = '20000000-0000-4000-8000-000000000002';
    IF private.discipleship_user_is_eligible_branch_member(
        '20000000-0000-4000-8000-000000000002', v_org_id,
        '10000000-0000-4000-8000-000000000001'
    ) THEN
        RAISE EXCEPTION 'A blocked account retained Discipleship Academy membership eligibility.';
    END IF;
    UPDATE public.profiles SET is_blocked = false
     WHERE id = '20000000-0000-4000-8000-000000000002';

    -- Build sample curriculum records as a trusted database fixture. Direct
    -- browser table writes remain revoked; future P4.2 RPCs will own authoring.
    INSERT INTO private.discipleship_curricula (
        id, organization_id, title, summary, created_by
    ) VALUES (
        v_curriculum_id, v_org_id, 'Foundations of Faith',
        'A sample versioned discipleship curriculum.', '20000000-0000-4000-8000-000000000001'
    );

    INSERT INTO private.discipleship_course_versions (
        id, organization_id, curriculum_id, version_number, course_title,
        course_summary, content, created_by
    ) VALUES
    (
        v_version_one, v_org_id, v_curriculum_id, 1, 'Foundations of Faith',
        'Version one.',
        '{"modules":[{"id":"module-1","title":"Start here","lessons":[{"id":"lesson-1","title":"The Gospel"}]}]}'::jsonb,
        '20000000-0000-4000-8000-000000000001'
    ),
    (
        v_version_two, v_org_id, v_curriculum_id, 2, 'Foundations of Faith',
        'Version two.',
        '{"modules":[{"id":"module-1","title":"Start here","lessons":[{"id":"lesson-1","title":"The Gospel"},{"id":"lesson-2","title":"Prayer"}]}]}'::jsonb,
        '20000000-0000-4000-8000-000000000001'
    );

    INSERT INTO private.discipleship_branch_publications (
        id, organization_id, church_id, curriculum_id, course_version_id, created_by
    ) VALUES
    (
        v_publication_one, v_org_id, '10000000-0000-4000-8000-000000000001',
        v_curriculum_id, v_version_one, '20000000-0000-4000-8000-000000000001'
    ),
    (
        v_publication_two, v_org_id, '10000000-0000-4000-8000-000000000001',
        v_curriculum_id, v_version_two, '20000000-0000-4000-8000-000000000001'
    );

    UPDATE private.discipleship_branch_publications
       SET publication_status = 'published',
           published_by = '20000000-0000-4000-8000-000000000001',
           published_at = pg_catalog.statement_timestamp()
     WHERE id = v_publication_one;

    v_rejected := false;
    BEGIN
        UPDATE private.discipleship_branch_publications
           SET publication_status = 'published',
               published_by = '20000000-0000-4000-8000-000000000001',
               published_at = pg_catalog.statement_timestamp()
         WHERE id = v_publication_two;
    EXCEPTION WHEN unique_violation THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'A branch was allowed to publish two versions of the same curriculum simultaneously.';
    END IF;

    INSERT INTO private.discipleship_enrolments (
        id, publication_id, organization_id, church_id, learner_user_id
    ) VALUES (
        v_enrolment_id, v_publication_one, v_org_id,
        '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000002'
    );

    INSERT INTO private.discipleship_lesson_progress (
        enrolment_id, lesson_key, progress_status, completed_at
    ) VALUES (
        v_enrolment_id, 'lesson-1', 'completed', pg_catalog.statement_timestamp()
    );

    -- Course versions are append-only so existing enrolments cannot silently
    -- change learning content or completion rules when a new version is made.
    v_rejected := false;
    BEGIN
        UPDATE private.discipleship_course_versions
           SET course_title = 'Silently changed course'
         WHERE id = v_version_one;
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'An existing course version was mutable.';
    END IF;

    -- Anonymous, authenticated and service roles receive no direct access to
    -- protected P4 tables or private authorization helpers.
    IF has_table_privilege('anon', 'private.discipleship_curricula', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_curricula', 'SELECT')
       OR has_table_privilege('service_role', 'private.discipleship_curricula', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_enrolments', 'INSERT')
       OR has_function_privilege('authenticated',
            'private.discipleship_user_is_eligible_branch_member(uuid,uuid,uuid)', 'EXECUTE')
       OR has_function_privilege('anon',
            'public.manage_my_branch_role_assignment(uuid,uuid,uuid,text,text,text)', 'EXECUTE')
    THEN
        RAISE EXCEPTION 'P4.0 privacy boundary failed: a client role received direct protected access.';
    END IF;

    IF NOT has_function_privilege('authenticated',
            'public.manage_my_branch_role_assignment(uuid,uuid,uuid,text,text,text)', 'EXECUTE')
    THEN
        RAISE EXCEPTION 'P4.0 branch role lifecycle is not executable by authenticated users.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', false);
END;
$p4_runtime$;

SELECT 'P4.0-A Discipleship Academy foundation PostgreSQL 17 acceptance passed.' AS result;
