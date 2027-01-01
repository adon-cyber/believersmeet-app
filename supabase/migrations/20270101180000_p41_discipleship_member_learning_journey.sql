-- P4.1-A: member-facing Discipleship Academy learning journey.
-- Depends on P4.0-A and the M2.3/M2.4/P3.1 authorization chain.
-- Candidate only; do not apply to Staging or Production before release-source
-- reconciliation and the full PostgreSQL 17 replay are accepted.
--
-- Authenticated RPCs expose only published courses in the caller's exact
-- active branch and the caller's own enrolments/progress. All protected rows
-- remain in private schema tables with direct browser grants revoked.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $p41_preflight$
BEGIN
    IF to_regclass('public.churches') IS NULL
       OR to_regclass('private.discipleship_curricula') IS NULL
       OR to_regclass('private.discipleship_course_versions') IS NULL
       OR to_regclass('private.discipleship_branch_publications') IS NULL
       OR to_regclass('private.discipleship_enrolments') IS NULL
       OR to_regclass('private.discipleship_lesson_progress') IS NULL
       OR to_regclass('private.discipleship_audit_events') IS NULL THEN
        RAISE EXCEPTION 'P4.1 requires the P4.0 Discipleship Academy foundation.';
    END IF;

    IF to_regprocedure('private.discipleship_user_is_eligible_branch_member(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('public.manage_my_branch_role_assignment(uuid,uuid,uuid,text,text,text)') IS NULL
       OR NOT EXISTS (
            SELECT 1
            FROM pg_catalog.pg_trigger
            WHERE tgrelid = 'private.discipleship_course_versions'::regclass
              AND tgname = 'discipleship_course_versions_immutable'
              AND NOT tgisinternal
       ) THEN
        RAISE EXCEPTION 'P4.1 requires the P4.0 membership, immutable course version and audited role prerequisites.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_constraint
        WHERE conrelid = 'private.discipleship_enrolments'::regclass
          AND conname = 'discipleship_enrolments_publication_learner_key'
    ) THEN
        RAISE EXCEPTION 'P4.1 expected the P4.0 single-attempt enrolment constraint before replacing it with versioned attempts.';
    END IF;
END;
$p41_preflight$;

-- Tighten the P4.0 branch-member helper: an approved mapping alone must not
-- preserve access when the underlying church record is suspended or rejected.
CREATE OR REPLACE FUNCTION private.discipleship_user_is_eligible_branch_member(
    p_user_id uuid,
    p_organization_id uuid,
    p_church_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT p_user_id IS NOT NULL
       AND p_organization_id IS NOT NULL
       AND p_church_id IS NOT NULL
       AND EXISTS (
            SELECT 1
            FROM public.profiles AS profile
            JOIN public.organization_memberships AS organization_membership
              ON organization_membership.user_id = profile.id
             AND organization_membership.organization_id = p_organization_id
            JOIN public.branch_memberships AS branch_membership
              ON branch_membership.organization_id = p_organization_id
             AND branch_membership.church_id = p_church_id
             AND branch_membership.user_id = profile.id
            JOIN public.church_organization_branches AS organization_branch
              ON organization_branch.organization_id = p_organization_id
             AND organization_branch.church_id = p_church_id
            JOIN public.church_organizations AS organization
              ON organization.id = organization_branch.organization_id
            JOIN public.churches AS branch_church
              ON branch_church.id = organization_branch.church_id
            WHERE profile.id = p_user_id
              AND profile.status = 'active'
              AND COALESCE(profile.is_blocked, false) IS FALSE
              AND organization.status = 'active'
              AND organization_branch.branch_status = 'approved'
              AND branch_church.status = 'approved'
              AND organization_membership.membership_status = 'active'
              AND organization_membership.profile_status_snapshot = 'active'
              AND organization_membership.profile_is_blocked_snapshot IS FALSE
              AND branch_membership.membership_status = 'active'
              AND branch_membership.is_approved IS TRUE
              AND branch_membership.profile_status_snapshot = 'active'
              AND branch_membership.profile_is_blocked_snapshot IS FALSE
       );
$function$;

REVOKE ALL ON FUNCTION private.discipleship_user_is_eligible_branch_member(uuid,uuid,uuid)
    FROM PUBLIC, anon, authenticated, service_role;

-- A withdrawn learner may voluntarily enrol again. Keep each attempt as its
-- own immutable history row and allow only one active/completed attempt per
-- publication. A completed attempt remains terminal.
ALTER TABLE private.discipleship_enrolments
    DROP CONSTRAINT discipleship_enrolments_publication_learner_key;

CREATE UNIQUE INDEX discipleship_enrolments_one_current_attempt_idx
    ON private.discipleship_enrolments (publication_id, learner_user_id)
    WHERE enrolment_status IN ('active', 'completed');

-- Validate the JSON lesson contract at insertion time. P4.2's authoring RPCs
-- will use this same trigger; no author may publish malformed lesson IDs.
CREATE OR REPLACE FUNCTION private.validate_discipleship_course_content()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_module jsonb;
    v_lesson jsonb;
    v_module_id text;
    v_lesson_id text;
    v_module_ids text[] := ARRAY[]::text[];
    v_lesson_ids text[] := ARRAY[]::text[];
    v_lesson_count integer := 0;
BEGIN
    IF pg_catalog.jsonb_typeof(NEW.content) IS DISTINCT FROM 'object'
       OR (
            CASE
                WHEN pg_catalog.jsonb_typeof(NEW.content->'modules') = 'array'
                    THEN pg_catalog.jsonb_array_length(NEW.content->'modules') NOT BETWEEN 1 AND 100
                ELSE true
            END
          ) THEN
        RAISE EXCEPTION 'A course must contain between 1 and 100 structured modules.'
            USING ERRCODE = '22023';
    END IF;

    FOR v_module IN
        SELECT module.value
        FROM pg_catalog.jsonb_array_elements(NEW.content->'modules') AS module(value)
    LOOP
        IF pg_catalog.jsonb_typeof(v_module) IS DISTINCT FROM 'object' THEN
            RAISE EXCEPTION 'Every course module must be a structured object.'
                USING ERRCODE = '22023';
        END IF;

        v_module_id := v_module->>'id';
        IF v_module_id IS NULL
           OR v_module_id !~ '^[a-zA-Z0-9][a-zA-Z0-9._:-]{0,127}$'
           OR pg_catalog.btrim(COALESCE(v_module->>'title', '')) = ''
           OR pg_catalog.char_length(v_module->>'title') > 160 THEN
            RAISE EXCEPTION 'Each module requires a valid unique ID and a title of 1 to 160 characters.'
                USING ERRCODE = '22023';
        END IF;

        IF v_module_id = ANY(v_module_ids) THEN
            RAISE EXCEPTION 'Module IDs must be unique within a course version.'
                USING ERRCODE = '22023';
        END IF;
        v_module_ids := pg_catalog.array_append(v_module_ids, v_module_id);

        IF (
            CASE
                WHEN pg_catalog.jsonb_typeof(v_module->'lessons') = 'array'
                    THEN pg_catalog.jsonb_array_length(v_module->'lessons') NOT BETWEEN 1 AND 100
                ELSE true
            END
        ) THEN
            RAISE EXCEPTION 'Each module must contain between 1 and 100 lessons.'
                USING ERRCODE = '22023';
        END IF;

        FOR v_lesson IN
            SELECT lesson.value
            FROM pg_catalog.jsonb_array_elements(v_module->'lessons') AS lesson(value)
        LOOP
            IF pg_catalog.jsonb_typeof(v_lesson) IS DISTINCT FROM 'object' THEN
                RAISE EXCEPTION 'Every lesson must be a structured object.'
                    USING ERRCODE = '22023';
            END IF;

            v_lesson_id := v_lesson->>'id';
            IF v_lesson_id IS NULL
               OR v_lesson_id !~ '^[a-zA-Z0-9][a-zA-Z0-9._:-]{0,127}$'
               OR pg_catalog.btrim(COALESCE(v_lesson->>'title', '')) = ''
               OR pg_catalog.char_length(v_lesson->>'title') > 160 THEN
                RAISE EXCEPTION 'Each lesson requires a valid unique ID and a title of 1 to 160 characters.'
                    USING ERRCODE = '22023';
            END IF;

            IF v_lesson_id = ANY(v_lesson_ids) THEN
                RAISE EXCEPTION 'Lesson IDs must be unique across the entire course version.'
                    USING ERRCODE = '22023';
            END IF;
            v_lesson_ids := pg_catalog.array_append(v_lesson_ids, v_lesson_id);

            IF v_lesson ? 'body'
               AND (
                   pg_catalog.jsonb_typeof(v_lesson->'body') IS DISTINCT FROM 'string'
                   OR pg_catalog.char_length(v_lesson->>'body') > 16000
               ) THEN
                RAISE EXCEPTION 'Lesson body content must be plain text of no more than 16000 characters.'
                    USING ERRCODE = '22023';
            END IF;

            v_lesson_count := v_lesson_count + 1;
            IF v_lesson_count > 500 THEN
                RAISE EXCEPTION 'A course version may contain no more than 500 lessons.'
                    USING ERRCODE = '22023';
            END IF;
        END LOOP;
    END LOOP;

    RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.validate_discipleship_course_content()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER discipleship_course_versions_validate_content
BEFORE INSERT ON private.discipleship_course_versions
FOR EACH ROW EXECUTE FUNCTION private.validate_discipleship_course_content();

CREATE OR REPLACE FUNCTION private.discipleship_course_lesson_count(
    p_content jsonb
)
RETURNS integer
LANGUAGE sql
IMMUTABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT COALESCE(
        pg_catalog.sum(
            pg_catalog.jsonb_array_length(
                CASE
                    WHEN pg_catalog.jsonb_typeof(module.value->'lessons') = 'array'
                        THEN module.value->'lessons'
                    ELSE '[]'::jsonb
                END
            )
        ),
        0
    )::integer
    FROM pg_catalog.jsonb_array_elements(
        CASE
            WHEN pg_catalog.jsonb_typeof(p_content->'modules') = 'array'
                THEN p_content->'modules'
            ELSE '[]'::jsonb
        END
    ) AS module(value);
$function$;

CREATE OR REPLACE FUNCTION private.discipleship_course_has_lesson(
    p_content jsonb,
    p_lesson_key text
)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT p_lesson_key IS NOT NULL
       AND EXISTS (
            SELECT 1
            FROM pg_catalog.jsonb_array_elements(
                CASE
                    WHEN pg_catalog.jsonb_typeof(p_content->'modules') = 'array'
                        THEN p_content->'modules'
                    ELSE '[]'::jsonb
                END
            ) AS module(value)
            CROSS JOIN LATERAL pg_catalog.jsonb_array_elements(
                CASE
                    WHEN pg_catalog.jsonb_typeof(module.value->'lessons') = 'array'
                        THEN module.value->'lessons'
                    ELSE '[]'::jsonb
                END
            ) AS lesson(value)
            WHERE lesson.value->>'id' = p_lesson_key
       );
$function$;

REVOKE ALL ON FUNCTION private.discipleship_course_lesson_count(jsonb)
    FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION private.discipleship_course_has_lesson(jsonb,text)
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.list_my_discipleship_courses(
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
    v_organization_id uuid;
    v_courses jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose an active branch to view discipleship courses.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS branch
     WHERE branch.church_id = p_church_id
       AND branch.branch_status = 'approved';

    IF v_organization_id IS NULL
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_actor_id, v_organization_id, p_church_id
       ) THEN
        RAISE EXCEPTION 'You do not have access to discipleship courses in this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'publication_id', publication.id,
                'curriculum_id', curriculum.id,
                'course_version_id', course_version.id,
                'curriculum_title', curriculum.title,
                'course_title', course_version.course_title,
                'course_summary', course_version.course_summary,
                'version_number', course_version.version_number,
                'module_count', pg_catalog.jsonb_array_length(course_version.content->'modules'),
                'lesson_count', private.discipleship_course_lesson_count(course_version.content),
                'published_at', publication.published_at,
                'my_enrolment_id', mine.id,
                'my_enrolment_status', mine.enrolment_status,
                'my_enrolled_at', mine.enrolled_at,
                'my_completed_lessons', COALESCE(mine.completed_lessons, 0),
                'my_total_lessons', private.discipleship_course_lesson_count(course_version.content)
            )
            ORDER BY curriculum.title, course_version.course_title, publication.published_at DESC
        ),
        '[]'::jsonb
    )
      INTO v_courses
      FROM private.discipleship_branch_publications AS publication
      JOIN private.discipleship_curricula AS curriculum
        ON curriculum.organization_id = publication.organization_id
       AND curriculum.id = publication.curriculum_id
      JOIN private.discipleship_course_versions AS course_version
        ON course_version.organization_id = publication.organization_id
       AND course_version.curriculum_id = publication.curriculum_id
       AND course_version.id = publication.course_version_id
      LEFT JOIN LATERAL (
          SELECT
              enrolment.id,
              enrolment.enrolment_status,
              enrolment.enrolled_at,
              (
                  SELECT pg_catalog.count(*)::integer
                  FROM private.discipleship_lesson_progress AS progress
                  WHERE progress.enrolment_id = enrolment.id
                    AND progress.progress_status = 'completed'
              ) AS completed_lessons
          FROM private.discipleship_enrolments AS enrolment
          WHERE enrolment.publication_id = publication.id
            AND enrolment.learner_user_id = v_actor_id
          ORDER BY enrolment.enrolled_at DESC, enrolment.created_at DESC, enrolment.id DESC
          LIMIT 1
      ) AS mine ON true
     WHERE publication.organization_id = v_organization_id
       AND publication.church_id = p_church_id
       AND publication.publication_status = 'published'
       AND curriculum.curriculum_status = 'active';

    RETURN v_courses;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_my_discipleship_enrolments(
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
    v_organization_id uuid;
    v_enrolments jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose an active branch to view your learning.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS branch
     WHERE branch.church_id = p_church_id
       AND branch.branch_status = 'approved';

    IF v_organization_id IS NULL
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_actor_id, v_organization_id, p_church_id
       ) THEN
        RAISE EXCEPTION 'You do not have access to learning records in this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'enrolment_id', enrolment.id,
                'publication_id', publication.id,
                'course_title', course_version.course_title,
                'course_summary', course_version.course_summary,
                'version_number', course_version.version_number,
                'publication_status', publication.publication_status,
                'enrolment_status', enrolment.enrolment_status,
                'enrolled_at', enrolment.enrolled_at,
                'completed_at', enrolment.completed_at,
                'withdrawn_at', enrolment.withdrawn_at,
                'total_lessons', private.discipleship_course_lesson_count(course_version.content),
                'completed_lessons', (
                    SELECT pg_catalog.count(*)::integer
                    FROM private.discipleship_lesson_progress AS progress
                    WHERE progress.enrolment_id = enrolment.id
                      AND progress.progress_status = 'completed'
                )
            )
            ORDER BY enrolment.enrolled_at DESC, enrolment.created_at DESC, enrolment.id DESC
        ),
        '[]'::jsonb
    )
      INTO v_enrolments
      FROM private.discipleship_enrolments AS enrolment
      JOIN private.discipleship_branch_publications AS publication
        ON publication.organization_id = enrolment.organization_id
       AND publication.church_id = enrolment.church_id
       AND publication.id = enrolment.publication_id
      JOIN private.discipleship_course_versions AS course_version
        ON course_version.organization_id = publication.organization_id
       AND course_version.curriculum_id = publication.curriculum_id
       AND course_version.id = publication.course_version_id
     WHERE enrolment.organization_id = v_organization_id
       AND enrolment.church_id = p_church_id
       AND enrolment.learner_user_id = v_actor_id;

    RETURN v_enrolments;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_my_discipleship_enrolment(
    p_enrolment_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_enrolment record;
    v_progress jsonb;
    v_completed_lessons integer;
    v_total_lessons integer;
BEGIN
    IF v_actor_id IS NULL OR p_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to open your learning record.'
            USING ERRCODE = '42501';
    END IF;

    SELECT
        enrolment.id,
        enrolment.organization_id,
        enrolment.church_id,
        enrolment.learner_user_id,
        enrolment.enrolment_status,
        enrolment.enrolled_at,
        enrolment.completed_at,
        enrolment.withdrawn_at,
        publication.id AS publication_id,
        publication.publication_status,
        curriculum.title AS curriculum_title,
        course_version.id AS course_version_id,
        course_version.course_title,
        course_version.course_summary,
        course_version.version_number,
        course_version.content
      INTO v_enrolment
      FROM private.discipleship_enrolments AS enrolment
      JOIN private.discipleship_branch_publications AS publication
        ON publication.organization_id = enrolment.organization_id
       AND publication.church_id = enrolment.church_id
       AND publication.id = enrolment.publication_id
      JOIN private.discipleship_curricula AS curriculum
        ON curriculum.organization_id = publication.organization_id
       AND curriculum.id = publication.curriculum_id
      JOIN private.discipleship_course_versions AS course_version
        ON course_version.organization_id = publication.organization_id
       AND course_version.curriculum_id = publication.curriculum_id
       AND course_version.id = publication.course_version_id
     WHERE enrolment.id = p_enrolment_id
       AND enrolment.learner_user_id = v_actor_id;

    IF NOT FOUND
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_actor_id, v_enrolment.organization_id, v_enrolment.church_id
       ) THEN
        RAISE EXCEPTION 'This learning record is unavailable.'
            USING ERRCODE = '42501';
    END IF;

    SELECT
        COALESCE(
            pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'lesson_key', progress.lesson_key,
                    'progress_status', progress.progress_status,
                    'started_at', progress.started_at,
                    'completed_at', progress.completed_at
                )
                ORDER BY progress.started_at, progress.lesson_key
            ),
            '[]'::jsonb
        ),
        pg_catalog.count(*) FILTER (WHERE progress.progress_status = 'completed')::integer
      INTO v_progress, v_completed_lessons
      FROM private.discipleship_lesson_progress AS progress
     WHERE progress.enrolment_id = v_enrolment.id;

    v_total_lessons := private.discipleship_course_lesson_count(v_enrolment.content);

    RETURN pg_catalog.jsonb_build_object(
        'enrolment_id', v_enrolment.id,
        'publication_id', v_enrolment.publication_id,
        'publication_status', v_enrolment.publication_status,
        'enrolment_status', v_enrolment.enrolment_status,
        'enrolled_at', v_enrolment.enrolled_at,
        'completed_at', v_enrolment.completed_at,
        'withdrawn_at', v_enrolment.withdrawn_at,
        'curriculum_title', v_enrolment.curriculum_title,
        'course_title', v_enrolment.course_title,
        'course_summary', v_enrolment.course_summary,
        'version_number', v_enrolment.version_number,
        'total_lessons', v_total_lessons,
        'completed_lessons', COALESCE(v_completed_lessons, 0),
        'progress', v_progress,
        'course_content', CASE
            WHEN v_enrolment.enrolment_status = 'withdrawn' THEN NULL
            ELSE v_enrolment.content
        END
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.enrol_myself_in_discipleship_course(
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
    v_enrolment_id uuid;
    v_enrolment_status text;
    v_changed boolean := false;
BEGIN
    IF v_actor_id IS NULL OR p_publication_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and choose a course to enrol.'
            USING ERRCODE = '42501';
    END IF;

    SELECT
        publication.id,
        publication.organization_id,
        publication.church_id,
        publication.publication_status,
        curriculum.curriculum_status
      INTO v_publication
      FROM private.discipleship_branch_publications AS publication
      JOIN private.discipleship_curricula AS curriculum
        ON curriculum.organization_id = publication.organization_id
       AND curriculum.id = publication.curriculum_id
     WHERE publication.id = p_publication_id
     FOR SHARE OF publication, curriculum;

    IF NOT FOUND
       OR v_publication.publication_status IS DISTINCT FROM 'published'
       OR v_publication.curriculum_status IS DISTINCT FROM 'active' THEN
        RAISE EXCEPTION 'This course is not currently available for enrolment.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT private.discipleship_user_is_eligible_branch_member(
        v_actor_id, v_publication.organization_id, v_publication.church_id
    ) THEN
        RAISE EXCEPTION 'You must be an active member of this branch to enrol.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.discipleship_enrolments (
        publication_id, organization_id, church_id, learner_user_id, enrolment_status
    )
    VALUES (
        v_publication.id, v_publication.organization_id, v_publication.church_id,
        v_actor_id, 'active'
    )
    ON CONFLICT (publication_id, learner_user_id)
        WHERE enrolment_status IN ('active', 'completed')
    DO NOTHING
    RETURNING id, enrolment_status
         INTO v_enrolment_id, v_enrolment_status;

    IF FOUND THEN
        v_changed := true;
        INSERT INTO private.discipleship_audit_events (
            organization_id, church_id, actor_user_id, target_user_id,
            publication_id, enrolment_id, action, details
        )
        VALUES (
            v_publication.organization_id, v_publication.church_id, v_actor_id, v_actor_id,
            v_publication.id, v_enrolment_id, 'learner_enrolled',
            pg_catalog.jsonb_build_object('source', 'member_self_enrolment')
        );
    ELSE
        SELECT enrolment.id, enrolment.enrolment_status
          INTO v_enrolment_id, v_enrolment_status
          FROM private.discipleship_enrolments AS enrolment
         WHERE enrolment.publication_id = v_publication.id
           AND enrolment.learner_user_id = v_actor_id
           AND enrolment.enrolment_status IN ('active', 'completed')
         ORDER BY enrolment.enrolled_at DESC, enrolment.id DESC
         LIMIT 1;

        IF v_enrolment_id IS NULL THEN
            RAISE EXCEPTION 'The course enrolment could not be completed. Refresh and try again.'
                USING ERRCODE = '40001';
        END IF;
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'status', CASE
            WHEN v_changed THEN 'enrolled'
            WHEN v_enrolment_status = 'completed' THEN 'already_completed'
            ELSE 'already_enrolled'
        END,
        'enrolment_id', v_enrolment_id,
        'enrolment_status', v_enrolment_status
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.complete_my_discipleship_lesson(
    p_enrolment_id uuid,
    p_lesson_key text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_enrolment record;
    v_progress_id uuid;
    v_lesson_count integer;
    v_completed_count integer;
    v_changed boolean := false;
    v_enrolment_status text;
    v_completed_at timestamptz;
BEGIN
    IF v_actor_id IS NULL
       OR p_enrolment_id IS NULL
       OR p_lesson_key IS NULL
       OR p_lesson_key !~ '^[a-zA-Z0-9][a-zA-Z0-9._:-]{0,127}$' THEN
        RAISE EXCEPTION 'Choose a valid lesson in your learning journey.'
            USING ERRCODE = '22023';
    END IF;

    SELECT
        enrolment.id,
        enrolment.organization_id,
        enrolment.church_id,
        enrolment.learner_user_id,
        enrolment.enrolment_status,
        course_version.content
      INTO v_enrolment
      FROM private.discipleship_enrolments AS enrolment
      JOIN private.discipleship_branch_publications AS publication
        ON publication.organization_id = enrolment.organization_id
       AND publication.church_id = enrolment.church_id
       AND publication.id = enrolment.publication_id
      JOIN private.discipleship_course_versions AS course_version
        ON course_version.organization_id = publication.organization_id
       AND course_version.curriculum_id = publication.curriculum_id
       AND course_version.id = publication.course_version_id
     WHERE enrolment.id = p_enrolment_id
       AND enrolment.learner_user_id = v_actor_id
     FOR UPDATE OF enrolment;

    IF NOT FOUND
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_actor_id, v_enrolment.organization_id, v_enrolment.church_id
       ) THEN
        RAISE EXCEPTION 'This learning record is unavailable.'
            USING ERRCODE = '42501';
    END IF;

    IF v_enrolment.enrolment_status = 'withdrawn' THEN
        RAISE EXCEPTION 'Withdrawn learning records cannot receive new progress.'
            USING ERRCODE = '55000';
    END IF;

    IF NOT private.discipleship_course_has_lesson(v_enrolment.content, p_lesson_key) THEN
        RAISE EXCEPTION 'That lesson does not belong to this course version.'
            USING ERRCODE = '22023';
    END IF;

    INSERT INTO private.discipleship_lesson_progress AS current_progress (
        enrolment_id, lesson_key, progress_status, completed_at
    )
    VALUES (
        v_enrolment.id, p_lesson_key, 'completed', pg_catalog.statement_timestamp()
    )
    ON CONFLICT (enrolment_id, lesson_key)
    DO UPDATE
       SET progress_status = 'completed',
           completed_at = COALESCE(
               current_progress.completed_at,
               pg_catalog.statement_timestamp()
           ),
           updated_at = pg_catalog.statement_timestamp()
     WHERE current_progress.progress_status <> 'completed'
    RETURNING id INTO v_progress_id;

    IF FOUND THEN
        v_changed := true;
        INSERT INTO private.discipleship_audit_events (
            organization_id, church_id, actor_user_id, target_user_id,
            enrolment_id, action, details
        )
        VALUES (
            v_enrolment.organization_id, v_enrolment.church_id, v_actor_id, v_actor_id,
            v_enrolment.id, 'lesson_completed',
            pg_catalog.jsonb_build_object('lesson_key', p_lesson_key)
        );
    END IF;

    SELECT
        private.discipleship_course_lesson_count(v_enrolment.content),
        (
            SELECT pg_catalog.count(*) FILTER (
                WHERE progress.progress_status = 'completed'
            )::integer
            FROM private.discipleship_lesson_progress AS progress
            WHERE progress.enrolment_id = v_enrolment.id
        )
      INTO v_lesson_count, v_completed_count;

    v_completed_count := COALESCE(v_completed_count, 0);
    v_enrolment_status := v_enrolment.enrolment_status;
    v_completed_at := NULL;

    IF v_lesson_count > 0
       AND v_completed_count >= v_lesson_count
       AND v_enrolment_status = 'active' THEN
        v_completed_at := pg_catalog.statement_timestamp();
        UPDATE private.discipleship_enrolments
           SET enrolment_status = 'completed',
               completed_at = v_completed_at,
               updated_at = v_completed_at
         WHERE id = v_enrolment.id
        RETURNING enrolment_status, completed_at
             INTO v_enrolment_status, v_completed_at;
    ELSIF v_enrolment_status = 'completed' THEN
        SELECT enrolment.completed_at
          INTO v_completed_at
          FROM private.discipleship_enrolments AS enrolment
         WHERE enrolment.id = v_enrolment.id;
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'status', CASE
            WHEN NOT v_changed THEN 'already_completed'
            WHEN v_enrolment_status = 'completed' THEN 'course_completed'
            ELSE 'lesson_completed'
        END,
        'enrolment_id', v_enrolment.id,
        'enrolment_status', v_enrolment_status,
        'completed_lessons', v_completed_count,
        'total_lessons', v_lesson_count,
        'completed_at', v_completed_at
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.withdraw_my_discipleship_enrolment(
    p_enrolment_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_enrolment record;
    v_withdrawn_at timestamptz;
BEGIN
    IF v_actor_id IS NULL OR p_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to manage your learning enrolment.'
            USING ERRCODE = '42501';
    END IF;

    SELECT
        enrolment.id,
        enrolment.organization_id,
        enrolment.church_id,
        enrolment.enrolment_status
      INTO v_enrolment
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.id = p_enrolment_id
       AND enrolment.learner_user_id = v_actor_id
     FOR UPDATE;

    IF NOT FOUND
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_actor_id, v_enrolment.organization_id, v_enrolment.church_id
       ) THEN
        RAISE EXCEPTION 'This learning record is unavailable.'
            USING ERRCODE = '42501';
    END IF;

    IF v_enrolment.enrolment_status = 'completed' THEN
        RAISE EXCEPTION 'A completed course cannot be withdrawn.'
            USING ERRCODE = '55000';
    END IF;

    IF v_enrolment.enrolment_status = 'withdrawn' THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_withdrawn',
            'enrolment_id', v_enrolment.id,
            'enrolment_status', 'withdrawn'
        );
    END IF;

    v_withdrawn_at := pg_catalog.statement_timestamp();

    UPDATE private.discipleship_enrolments
       SET enrolment_status = 'withdrawn',
           withdrawn_at = v_withdrawn_at,
           updated_at = v_withdrawn_at
     WHERE id = v_enrolment.id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        enrolment_id, action, details
    )
    VALUES (
        v_enrolment.organization_id, v_enrolment.church_id, v_actor_id, v_actor_id,
        v_enrolment.id, 'enrolment_withdrawn',
        pg_catalog.jsonb_build_object('source', 'member_self_withdrawal')
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'withdrawn',
        'enrolment_id', v_enrolment.id,
        'enrolment_status', 'withdrawn',
        'withdrawn_at', v_withdrawn_at
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.list_my_discipleship_courses(uuid)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_my_discipleship_courses(uuid)
    TO authenticated;

REVOKE ALL ON FUNCTION public.get_my_discipleship_enrolments(uuid)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_my_discipleship_enrolments(uuid)
    TO authenticated;

REVOKE ALL ON FUNCTION public.get_my_discipleship_enrolment(uuid)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_my_discipleship_enrolment(uuid)
    TO authenticated;

REVOKE ALL ON FUNCTION public.enrol_myself_in_discipleship_course(uuid)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.enrol_myself_in_discipleship_course(uuid)
    TO authenticated;

REVOKE ALL ON FUNCTION public.complete_my_discipleship_lesson(uuid,text)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.complete_my_discipleship_lesson(uuid,text)
    TO authenticated;

REVOKE ALL ON FUNCTION public.withdraw_my_discipleship_enrolment(uuid)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.withdraw_my_discipleship_enrolment(uuid)
    TO authenticated;

COMMENT ON FUNCTION public.list_my_discipleship_courses(uuid) IS
    'P4.1 member catalogue: only active, explicitly enrolled members of the exact approved branch see published courses and their own enrolment summary.';
COMMENT ON FUNCTION public.get_my_discipleship_enrolments(uuid) IS
    'P4.1 returns only the signed-in learner''s own enrolments within the exact active branch, including archived-course history.';
COMMENT ON FUNCTION public.get_my_discipleship_enrolment(uuid) IS
    'P4.1 returns only the signed-in learner''s own course version and lesson progress; withdrawn records omit course lesson content.';
COMMENT ON FUNCTION public.enrol_myself_in_discipleship_course(uuid) IS
    'P4.1 voluntary self-enrolment in a published course for an exact active branch membership. Withdrawn attempts are retained and re-enrolment creates a new attempt.';
COMMENT ON FUNCTION public.complete_my_discipleship_lesson(uuid,text) IS
    'P4.1 idempotent lesson completion validates the lesson belongs to the immutable course version and completes the course when all lessons are complete.';
COMMENT ON FUNCTION public.withdraw_my_discipleship_enrolment(uuid) IS
    'P4.1 self-withdrawal closes an active enrolment while retaining lesson progress and immutable audit evidence.';

COMMIT;
