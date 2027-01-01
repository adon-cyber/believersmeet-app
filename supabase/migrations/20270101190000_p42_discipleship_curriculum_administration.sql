-- P4.2-A: secure church curriculum authoring and branch publication administration.
-- Depends on the M2/P3 foundations, P4.0 private data model and P4.1 member journey.
-- Candidate only. Do not apply to Staging or Production before release reconciliation.
--
-- Organization owners/administrators create curriculum templates and immutable
-- versions. Exact-branch Branch Admins and Discipleship Coordinators prepare,
-- publish and archive branch offerings. Branch reports are aggregate-only.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $p42_preflight$
BEGIN
    IF to_regclass('private.discipleship_curricula') IS NULL
       OR to_regclass('private.discipleship_course_versions') IS NULL
       OR to_regclass('private.discipleship_branch_publications') IS NULL
       OR to_regclass('private.discipleship_enrolments') IS NULL
       OR to_regclass('private.discipleship_audit_events') IS NULL
       OR to_regprocedure('private.discipleship_user_can_manage_curriculum(uuid,uuid)') IS NULL
       OR to_regprocedure('private.discipleship_user_can_manage_branch(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('private.discipleship_user_is_eligible_branch_member(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('public.list_my_discipleship_courses(uuid)') IS NULL
       OR to_regprocedure('public.enrol_myself_in_discipleship_course(uuid)') IS NULL THEN
        RAISE EXCEPTION 'P4.2 requires the M2, P3, P4.0 and P4.1 Discipleship Academy foundations.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_trigger
        WHERE tgrelid = 'private.discipleship_course_versions'::regclass
          AND tgname = 'discipleship_course_versions_immutable'
          AND NOT tgisinternal
    ) OR NOT EXISTS (
        SELECT 1
        FROM pg_catalog.pg_trigger
        WHERE tgrelid = 'private.discipleship_course_versions'::regclass
          AND tgname = 'discipleship_course_versions_validate_content'
          AND NOT tgisinternal
    ) THEN
        RAISE EXCEPTION 'P4.2 requires immutable course versions and the P4.1 structured-content validator.';
    END IF;
END;
$p42_preflight$;

-- Add explicit curriculum lifecycle audit actions without changing the
-- append-only behavior of existing audit events.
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
        'certificate_issued',
        'certificate_revoked'
    ));

-- One live draft/publication for each exact course version in a branch.
-- Archived publication history remains intact and a later draft may be made.
CREATE UNIQUE INDEX IF NOT EXISTS discipleship_branch_publications_one_open_version_idx
    ON private.discipleship_branch_publications
        (organization_id, church_id, course_version_id)
    WHERE publication_status IN ('draft', 'published');

CREATE INDEX IF NOT EXISTS discipleship_curricula_org_status_created_idx
    ON private.discipleship_curricula
        (organization_id, curriculum_status, created_at DESC);

CREATE INDEX IF NOT EXISTS discipleship_course_versions_curriculum_created_idx
    ON private.discipleship_course_versions
        (organization_id, curriculum_id, version_number DESC);

CREATE INDEX IF NOT EXISTS discipleship_branch_publications_branch_status_updated_idx
    ON private.discipleship_branch_publications
        (organization_id, church_id, publication_status, updated_at DESC);

CREATE OR REPLACE FUNCTION public.can_manage_my_discipleship_workspace(
    p_organization_id uuid,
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
    v_branch_is_current boolean := false;
    v_can_manage_curriculum boolean := false;
    v_can_manage_branch boolean := false;
BEGIN
    IF v_actor_id IS NULL OR p_organization_id IS NULL OR p_church_id IS NULL THEN
        RETURN pg_catalog.jsonb_build_object(
            'can_manage', false,
            'can_manage_curriculum', false,
            'can_manage_branch', false
        );
    END IF;

    SELECT EXISTS (
        SELECT 1
        FROM public.church_organization_branches AS branch
        JOIN public.churches AS church
          ON church.id = branch.church_id
        WHERE branch.organization_id = p_organization_id
          AND branch.church_id = p_church_id
          AND branch.branch_status = 'approved'
          AND church.status = 'approved'
    )
    INTO v_branch_is_current;

    IF NOT v_branch_is_current THEN
        RETURN pg_catalog.jsonb_build_object(
            'can_manage', false,
            'can_manage_curriculum', false,
            'can_manage_branch', false
        );
    END IF;

    v_can_manage_curriculum :=
        private.discipleship_user_can_manage_curriculum(v_actor_id, p_organization_id);

    v_can_manage_branch :=
        private.discipleship_user_can_manage_branch(
            v_actor_id, p_organization_id, p_church_id
        );

    RETURN pg_catalog.jsonb_build_object(
        'can_manage', v_can_manage_curriculum OR v_can_manage_branch,
        'can_manage_curriculum', v_can_manage_curriculum,
        'can_manage_branch', v_can_manage_branch
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_admin_workspace(
    p_organization_id uuid,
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
    v_branch_is_current boolean := false;
    v_can_manage_curriculum boolean := false;
    v_can_manage_branch boolean := false;
    v_curricula jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_organization_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose an active organization branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT EXISTS (
        SELECT 1
        FROM public.church_organization_branches AS branch
        JOIN public.churches AS church
          ON church.id = branch.church_id
        WHERE branch.organization_id = p_organization_id
          AND branch.church_id = p_church_id
          AND branch.branch_status = 'approved'
          AND church.status = 'approved'
    )
    INTO v_branch_is_current;

    IF NOT v_branch_is_current THEN
        RAISE EXCEPTION 'The selected branch is not currently approved.'
            USING ERRCODE = '42501';
    END IF;

    v_can_manage_curriculum :=
        private.discipleship_user_can_manage_curriculum(v_actor_id, p_organization_id);
    v_can_manage_branch :=
        private.discipleship_user_can_manage_branch(
            v_actor_id, p_organization_id, p_church_id
        );

    IF NOT v_can_manage_curriculum AND NOT v_can_manage_branch THEN
        RAISE EXCEPTION 'You do not have permission to administer Discipleship Academy in this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'curriculum_id', curriculum.id,
                'title', curriculum.title,
                'summary', curriculum.summary,
                'curriculum_status', curriculum.curriculum_status,
                'created_at', curriculum.created_at,
                'versions', COALESCE((
                    SELECT pg_catalog.jsonb_agg(
                        pg_catalog.jsonb_build_object(
                            'course_version_id', course_version.id,
                            'version_number', course_version.version_number,
                            'course_title', course_version.course_title,
                            'course_summary', course_version.course_summary,
                            'created_at', course_version.created_at,
                            'content', CASE
                                WHEN v_can_manage_curriculum THEN course_version.content
                                ELSE NULL
                            END,
                            'publication_id', publication.id,
                            'publication_status', publication.publication_status,
                            'published_at', publication.published_at,
                            'active_enrolments', COALESCE(report.active_enrolments, 0),
                            'completed_enrolments', COALESCE(report.completed_enrolments, 0),
                            'withdrawn_enrolments', COALESCE(report.withdrawn_enrolments, 0),
                            'unique_learners', COALESCE(report.unique_learners, 0)
                        )
                        ORDER BY course_version.version_number DESC
                    )
                    FROM private.discipleship_course_versions AS course_version
                    LEFT JOIN LATERAL (
                        SELECT
                            branch_publication.id,
                            branch_publication.publication_status,
                            branch_publication.published_at
                        FROM private.discipleship_branch_publications AS branch_publication
                        WHERE branch_publication.organization_id = p_organization_id
                          AND branch_publication.church_id = p_church_id
                          AND branch_publication.curriculum_id = curriculum.id
                          AND branch_publication.course_version_id = course_version.id
                        ORDER BY branch_publication.created_at DESC
                        LIMIT 1
                    ) AS publication ON true
                    LEFT JOIN LATERAL (
                        SELECT
                            pg_catalog.count(*) FILTER (
                                WHERE enrolment.enrolment_status = 'active'
                            )::integer AS active_enrolments,
                            pg_catalog.count(*) FILTER (
                                WHERE enrolment.enrolment_status = 'completed'
                            )::integer AS completed_enrolments,
                            pg_catalog.count(*) FILTER (
                                WHERE enrolment.enrolment_status = 'withdrawn'
                            )::integer AS withdrawn_enrolments,
                            pg_catalog.count(DISTINCT enrolment.learner_user_id)::integer
                                AS unique_learners
                        FROM private.discipleship_enrolments AS enrolment
                        WHERE publication.id IS NOT NULL
                          AND enrolment.publication_id = publication.id
                          AND enrolment.organization_id = p_organization_id
                          AND enrolment.church_id = p_church_id
                    ) AS report ON true
                    WHERE course_version.organization_id = curriculum.organization_id
                      AND course_version.curriculum_id = curriculum.id
                ), '[]'::jsonb)
            )
            ORDER BY curriculum.created_at DESC, curriculum.id
        ),
        '[]'::jsonb
    )
    INTO v_curricula
    FROM private.discipleship_curricula AS curriculum
    WHERE curriculum.organization_id = p_organization_id;

    RETURN pg_catalog.jsonb_build_object(
        'organization_id', p_organization_id,
        'branch_id', p_church_id,
        'can_manage_curriculum', v_can_manage_curriculum,
        'can_manage_branch', v_can_manage_branch,
        'curricula', v_curricula
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_my_discipleship_curriculum(
    p_organization_id uuid,
    p_title text,
    p_summary text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_curriculum_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_organization_id IS NULL
       OR p_title IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_title)) NOT BETWEEN 2 AND 160
       OR (p_summary IS NOT NULL AND pg_catalog.char_length(p_summary) > 2000) THEN
        RAISE EXCEPTION 'Enter a curriculum title of 2 to 160 characters and a summary no longer than 2000 characters.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT private.discipleship_user_can_manage_curriculum(
        v_actor_id, p_organization_id
    ) THEN
        RAISE EXCEPTION 'Only an active Organization Owner or Administrator may create curriculum templates.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.discipleship_curricula (
        organization_id, title, summary, curriculum_status, created_by
    )
    VALUES (
        p_organization_id,
        pg_catalog.btrim(p_title),
        NULLIF(pg_catalog.btrim(COALESCE(p_summary, '')), ''),
        'draft',
        v_actor_id
    )
    RETURNING id INTO v_curriculum_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, actor_user_id, curriculum_id, action, details
    )
    VALUES (
        p_organization_id, v_actor_id, v_curriculum_id, 'curriculum_created',
        pg_catalog.jsonb_build_object('source', 'p4_2_curriculum_administration')
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'created',
        'curriculum_id', v_curriculum_id,
        'curriculum_status', 'draft'
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_my_discipleship_course_version(
    p_organization_id uuid,
    p_curriculum_id uuid,
    p_course_title text,
    p_course_summary text,
    p_content jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_curriculum_status text;
    v_version_number integer;
    v_course_version_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_organization_id IS NULL OR p_curriculum_id IS NULL
       OR p_course_title IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_course_title)) NOT BETWEEN 2 AND 160
       OR (p_course_summary IS NOT NULL AND pg_catalog.char_length(p_course_summary) > 4000)
       OR p_content IS NULL
       OR pg_catalog.jsonb_typeof(p_content) IS DISTINCT FROM 'object'
       OR pg_catalog.octet_length(p_content::text) > 524288 THEN
        RAISE EXCEPTION 'Enter a valid course title, summary and structured course content within the 512 KB limit.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT private.discipleship_user_can_manage_curriculum(
        v_actor_id, p_organization_id
    ) THEN
        RAISE EXCEPTION 'Only an active Organization Owner or Administrator may create course versions.'
            USING ERRCODE = '42501';
    END IF;

    SELECT curriculum.curriculum_status
      INTO v_curriculum_status
      FROM private.discipleship_curricula AS curriculum
     WHERE curriculum.organization_id = p_organization_id
       AND curriculum.id = p_curriculum_id
     FOR UPDATE;

    IF NOT FOUND OR v_curriculum_status = 'archived' THEN
        RAISE EXCEPTION 'This curriculum is unavailable or archived; create a new curriculum before authoring another version.'
            USING ERRCODE = '55000';
    END IF;

    SELECT COALESCE(pg_catalog.max(course_version.version_number), 0) + 1
      INTO v_version_number
      FROM private.discipleship_course_versions AS course_version
     WHERE course_version.organization_id = p_organization_id
       AND course_version.curriculum_id = p_curriculum_id;

    IF v_version_number > 10000 THEN
        RAISE EXCEPTION 'This curriculum has reached its version limit.'
            USING ERRCODE = '22023';
    END IF;

    INSERT INTO private.discipleship_course_versions (
        organization_id, curriculum_id, version_number, course_title,
        course_summary, content, created_by
    )
    VALUES (
        p_organization_id, p_curriculum_id, v_version_number,
        pg_catalog.btrim(p_course_title),
        NULLIF(pg_catalog.btrim(COALESCE(p_course_summary, '')), ''),
        p_content, v_actor_id
    )
    RETURNING id INTO v_course_version_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, actor_user_id, curriculum_id, action, details
    )
    VALUES (
        p_organization_id, v_actor_id, p_curriculum_id, 'course_version_created',
        pg_catalog.jsonb_build_object('version_number', v_version_number)
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'created',
        'course_version_id', v_course_version_id,
        'version_number', v_version_number
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.activate_my_discipleship_curriculum(
    p_organization_id uuid,
    p_curriculum_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_curriculum_status text;
    v_version_count integer;
BEGIN
    IF v_actor_id IS NULL OR p_organization_id IS NULL OR p_curriculum_id IS NULL THEN
        RAISE EXCEPTION 'Choose a curriculum to activate.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT private.discipleship_user_can_manage_curriculum(v_actor_id, p_organization_id) THEN
        RAISE EXCEPTION 'You are not authorized to activate this curriculum.'
            USING ERRCODE = '42501';
    END IF;

    SELECT curriculum.curriculum_status
      INTO v_curriculum_status
      FROM private.discipleship_curricula AS curriculum
     WHERE curriculum.organization_id = p_organization_id
       AND curriculum.id = p_curriculum_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Curriculum not found.'
            USING ERRCODE = '42501';
    END IF;

    IF v_curriculum_status = 'archived' THEN
        RAISE EXCEPTION 'An archived curriculum cannot be activated again.'
            USING ERRCODE = '55000';
    END IF;

    SELECT pg_catalog.count(*)::integer
      INTO v_version_count
      FROM private.discipleship_course_versions AS course_version
     WHERE course_version.organization_id = p_organization_id
       AND course_version.curriculum_id = p_curriculum_id;

    IF v_version_count = 0 THEN
        RAISE EXCEPTION 'Create at least one valid immutable course version before activating this curriculum.'
            USING ERRCODE = '55000';
    END IF;

    IF v_curriculum_status = 'draft' THEN
        UPDATE private.discipleship_curricula
           SET curriculum_status = 'active',
               updated_at = pg_catalog.statement_timestamp()
         WHERE organization_id = p_organization_id
           AND id = p_curriculum_id;

        INSERT INTO private.discipleship_audit_events (
            organization_id, actor_user_id, curriculum_id, action, details
        )
        VALUES (
            p_organization_id, v_actor_id, p_curriculum_id, 'curriculum_activated',
            pg_catalog.jsonb_build_object('version_count', v_version_count)
        );
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'status', 'active',
        'curriculum_id', p_curriculum_id,
        'version_count', v_version_count
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.archive_my_discipleship_curriculum(
    p_organization_id uuid,
    p_curriculum_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_curriculum_status text;
BEGIN
    IF v_actor_id IS NULL OR p_organization_id IS NULL OR p_curriculum_id IS NULL THEN
        RAISE EXCEPTION 'Choose a curriculum to archive.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT private.discipleship_user_can_manage_curriculum(v_actor_id, p_organization_id) THEN
        RAISE EXCEPTION 'You are not authorized to archive this curriculum.'
            USING ERRCODE = '42501';
    END IF;

    SELECT curriculum.curriculum_status
      INTO v_curriculum_status
      FROM private.discipleship_curricula AS curriculum
     WHERE curriculum.organization_id = p_organization_id
       AND curriculum.id = p_curriculum_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Curriculum not found.'
            USING ERRCODE = '42501';
    END IF;

    IF v_curriculum_status = 'archived' THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_archived',
            'curriculum_id', p_curriculum_id
        );
    END IF;

    UPDATE private.discipleship_curricula
       SET curriculum_status = 'archived',
           updated_at = pg_catalog.statement_timestamp()
     WHERE organization_id = p_organization_id
       AND id = p_curriculum_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, actor_user_id, curriculum_id, action, details
    )
    VALUES (
        p_organization_id, v_actor_id, p_curriculum_id, 'curriculum_archived',
        pg_catalog.jsonb_build_object('previous_status', v_curriculum_status)
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'archived',
        'curriculum_id', p_curriculum_id
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_my_discipleship_branch_publication(
    p_organization_id uuid,
    p_church_id uuid,
    p_curriculum_id uuid,
    p_course_version_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_curriculum_status text;
    v_existing_id uuid;
    v_existing_status text;
    v_publication_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_organization_id IS NULL OR p_church_id IS NULL
       OR p_curriculum_id IS NULL OR p_course_version_id IS NULL THEN
        RAISE EXCEPTION 'Choose an organization, approved branch, curriculum and course version.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT private.discipleship_user_can_manage_branch(
        v_actor_id, p_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'Only an authorized Branch Admin or Discipleship Coordinator may prepare branch courses.'
            USING ERRCODE = '42501';
    END IF;

    SELECT curriculum.curriculum_status
      INTO v_curriculum_status
      FROM private.discipleship_curricula AS curriculum
     WHERE curriculum.organization_id = p_organization_id
       AND curriculum.id = p_curriculum_id
     FOR SHARE;

    IF NOT FOUND
       OR v_curriculum_status IS DISTINCT FROM 'active'
       OR NOT EXISTS (
            SELECT 1
            FROM private.discipleship_course_versions AS course_version
            WHERE course_version.organization_id = p_organization_id
              AND course_version.curriculum_id = p_curriculum_id
              AND course_version.id = p_course_version_id
       ) THEN
        RAISE EXCEPTION 'Only a version of an active curriculum can be prepared for a branch.'
            USING ERRCODE = '55000';
    END IF;

    SELECT publication.id, publication.publication_status
      INTO v_existing_id, v_existing_status
      FROM private.discipleship_branch_publications AS publication
     WHERE publication.organization_id = p_organization_id
       AND publication.church_id = p_church_id
       AND publication.course_version_id = p_course_version_id
       AND publication.publication_status IN ('draft', 'published')
     ORDER BY publication.created_at DESC
     LIMIT 1
     FOR UPDATE;

    IF FOUND THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_prepared',
            'publication_id', v_existing_id,
            'publication_status', v_existing_status
        );
    END IF;

    INSERT INTO private.discipleship_branch_publications (
        organization_id, church_id, curriculum_id, course_version_id,
        publication_status, created_by
    )
    VALUES (
        p_organization_id, p_church_id, p_curriculum_id, p_course_version_id,
        'draft', v_actor_id
    )
    RETURNING id INTO v_publication_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, curriculum_id,
        publication_id, action, details
    )
    VALUES (
        p_organization_id, p_church_id, v_actor_id, p_curriculum_id,
        v_publication_id, 'branch_publication_created',
        pg_catalog.jsonb_build_object('course_version_id', p_course_version_id)
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'draft_created',
        'publication_id', v_publication_id,
        'publication_status', 'draft'
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.publish_my_discipleship_branch_course(
    p_organization_id uuid,
    p_church_id uuid,
    p_publication_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_publication record;
    v_published_at timestamptz;
BEGIN
    IF v_actor_id IS NULL OR p_organization_id IS NULL
       OR p_church_id IS NULL OR p_publication_id IS NULL THEN
        RAISE EXCEPTION 'Choose a branch course to publish.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT private.discipleship_user_can_manage_branch(
        v_actor_id, p_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'You are not authorized to publish courses in this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT
        publication.id,
        publication.curriculum_id,
        publication.publication_status,
        curriculum.curriculum_status
      INTO v_publication
      FROM private.discipleship_branch_publications AS publication
      JOIN private.discipleship_curricula AS curriculum
        ON curriculum.organization_id = publication.organization_id
       AND curriculum.id = publication.curriculum_id
      JOIN public.churches AS church
        ON church.id = publication.church_id
     WHERE publication.organization_id = p_organization_id
       AND publication.church_id = p_church_id
       AND publication.id = p_publication_id
       AND church.status = 'approved'
     FOR UPDATE OF publication, curriculum;

    IF NOT FOUND OR v_publication.curriculum_status IS DISTINCT FROM 'active' THEN
        RAISE EXCEPTION 'This course or its curriculum is unavailable for publication.'
            USING ERRCODE = '55000';
    END IF;

    IF v_publication.publication_status = 'published' THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_published',
            'publication_id', p_publication_id
        );
    END IF;

    IF v_publication.publication_status IS DISTINCT FROM 'draft' THEN
        RAISE EXCEPTION 'Only a draft branch course can be published.'
            USING ERRCODE = '55000';
    END IF;

    v_published_at := pg_catalog.statement_timestamp();

    BEGIN
        UPDATE private.discipleship_branch_publications
           SET publication_status = 'published',
               published_by = v_actor_id,
               published_at = v_published_at,
               updated_at = v_published_at
         WHERE organization_id = p_organization_id
           AND church_id = p_church_id
           AND id = p_publication_id;
    EXCEPTION WHEN unique_violation THEN
        RAISE EXCEPTION 'Archive the currently published version of this curriculum in this branch before publishing another version.'
            USING ERRCODE = '23505';
    END;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, curriculum_id,
        publication_id, action, details
    )
    VALUES (
        p_organization_id, p_church_id, v_actor_id, v_publication.curriculum_id,
        p_publication_id, 'branch_course_published',
        pg_catalog.jsonb_build_object('published_at', v_published_at)
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'published',
        'publication_id', p_publication_id,
        'published_at', v_published_at
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.archive_my_discipleship_branch_course(
    p_organization_id uuid,
    p_church_id uuid,
    p_publication_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_publication record;
    v_archived_at timestamptz;
BEGIN
    IF v_actor_id IS NULL OR p_organization_id IS NULL
       OR p_church_id IS NULL OR p_publication_id IS NULL THEN
        RAISE EXCEPTION 'Choose a branch course to archive.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT private.discipleship_user_can_manage_branch(
        v_actor_id, p_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'You are not authorized to archive courses in this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT publication.id, publication.curriculum_id, publication.publication_status
      INTO v_publication
      FROM private.discipleship_branch_publications AS publication
     WHERE publication.organization_id = p_organization_id
       AND publication.church_id = p_church_id
       AND publication.id = p_publication_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Branch course publication not found.'
            USING ERRCODE = '42501';
    END IF;

    IF v_publication.publication_status = 'archived' THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_archived',
            'publication_id', p_publication_id
        );
    END IF;

    v_archived_at := pg_catalog.statement_timestamp();

    UPDATE private.discipleship_branch_publications
       SET publication_status = 'archived',
           updated_at = v_archived_at
     WHERE organization_id = p_organization_id
       AND church_id = p_church_id
       AND id = p_publication_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, curriculum_id,
        publication_id, action, details
    )
    VALUES (
        p_organization_id, p_church_id, v_actor_id, v_publication.curriculum_id,
        p_publication_id, 'branch_course_archived',
        pg_catalog.jsonb_build_object('previous_status', v_publication.publication_status)
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'archived',
        'publication_id', p_publication_id,
        'archived_at', v_archived_at
    );
END;
$function$;

-- Only the authenticated application role can invoke the narrowly scoped RPCs.
REVOKE ALL ON FUNCTION public.can_manage_my_discipleship_workspace(uuid,uuid)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.list_my_discipleship_admin_workspace(uuid,uuid)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.create_my_discipleship_curriculum(uuid,text,text)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.create_my_discipleship_course_version(uuid,uuid,text,text,jsonb)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.activate_my_discipleship_curriculum(uuid,uuid)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.archive_my_discipleship_curriculum(uuid,uuid)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.create_my_discipleship_branch_publication(uuid,uuid,uuid,uuid)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.publish_my_discipleship_branch_course(uuid,uuid,uuid)
    FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.archive_my_discipleship_branch_course(uuid,uuid,uuid)
    FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.can_manage_my_discipleship_workspace(uuid,uuid)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_admin_workspace(uuid,uuid)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_my_discipleship_curriculum(uuid,text,text)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_my_discipleship_course_version(uuid,uuid,text,text,jsonb)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.activate_my_discipleship_curriculum(uuid,uuid)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.archive_my_discipleship_curriculum(uuid,uuid)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_my_discipleship_branch_publication(uuid,uuid,uuid,uuid)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.publish_my_discipleship_branch_course(uuid,uuid,uuid)
    TO authenticated;
GRANT EXECUTE ON FUNCTION public.archive_my_discipleship_branch_course(uuid,uuid,uuid)
    TO authenticated;

COMMENT ON FUNCTION public.list_my_discipleship_admin_workspace(uuid,uuid) IS
    'P4.2 returns organization curriculum metadata and exact-branch publication state; lesson content is visible only to authorized organization curriculum managers and learner data is aggregate-only.';
COMMENT ON FUNCTION public.create_my_discipleship_course_version(uuid,uuid,text,text,jsonb) IS
    'P4.2 appends a new validated immutable course version; existing versions and learner journeys are never edited in place.';
COMMENT ON FUNCTION public.publish_my_discipleship_branch_course(uuid,uuid,uuid) IS
    'P4.2 publishes a prepared course only for a branch whose manager has current exact-branch membership and role delegation.';
COMMENT ON FUNCTION public.archive_my_discipleship_branch_course(uuid,uuid,uuid) IS
    'P4.2 archives a branch offering while preserving existing learner progress and publication history.';

COMMIT;
