-- P4.1-A: member-facing Discipleship Academy catalogue and learning lifecycle.
-- Depends on P4.0-A plus the M2.4 branch membership, profile eligibility and
-- subscription entitlement model. Candidate only; do not apply to Staging or
-- Production until the complete migration-source manifest and release replay pass.
--
-- These public RPCs use SECURITY DEFINER solely because P4 data lives in the
-- private schema and has no direct browser grants. Each RPC derives auth.uid(),
-- rechecks current exact-branch membership and entitlement, and has a narrowed
-- EXECUTE grant. No caller-supplied user ID is accepted.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $p41_preflight$
BEGIN
    IF to_regclass('private.discipleship_curricula') IS NULL
       OR to_regclass('private.discipleship_course_versions') IS NULL
       OR to_regclass('private.discipleship_branch_publications') IS NULL
       OR to_regclass('private.discipleship_enrolments') IS NULL
       OR to_regclass('private.discipleship_lesson_progress') IS NULL
       OR to_regclass('private.discipleship_audit_events') IS NULL
       OR to_regprocedure('private.discipleship_user_is_eligible_branch_member(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('private.church_has_subscription_entitlement(uuid,timestamp with time zone)') IS NULL THEN
        RAISE EXCEPTION 'P4.1-A requires the P4.0 Academy tables, branch eligibility helper and M2.4 subscription entitlement helper.';
    END IF;
END;
$p41_preflight$;

-- Course JSON is data, never HTML or executable markup. Validate its shape,
-- identifiers, field lengths and nested arrays before the member RPC returns it.
CREATE OR REPLACE FUNCTION private.discipleship_course_content_is_valid(p_content jsonb)
RETURNS boolean
LANGUAGE plpgsql
IMMUTABLE
SET search_path = ''
AS $function$
DECLARE
    v_key text;
    v_module jsonb;
    v_lesson jsonb;
    v_reference jsonb;
    v_objective jsonb;
    v_module_id text;
    v_lesson_id text;
    v_module_ids text[] := ARRAY[]::text[];
    v_lesson_ids text[] := ARRAY[]::text[];
BEGIN
    IF p_content IS NULL
       OR pg_catalog.jsonb_typeof(p_content) IS DISTINCT FROM 'object'
       OR pg_catalog.octet_length(p_content::text) > 524288
       OR pg_catalog.jsonb_typeof(p_content->'modules') IS DISTINCT FROM 'array'
       OR pg_catalog.jsonb_array_length(p_content->'modules') NOT BETWEEN 1 AND 100 THEN
        RETURN false;
    END IF;

    FOR v_key IN
        SELECT key FROM pg_catalog.jsonb_object_keys(p_content) AS object_keys(key)
    LOOP
        IF v_key NOT IN ('modules', 'learning_objectives', 'estimated_minutes') THEN
            RETURN false;
        END IF;
    END LOOP;

    IF p_content ? 'estimated_minutes' THEN
        IF pg_catalog.jsonb_typeof(p_content->'estimated_minutes') IS DISTINCT FROM 'number'
           OR (p_content->>'estimated_minutes')::numeric NOT BETWEEN 1 AND 1440 THEN
            RETURN false;
        END IF;
    END IF;

    IF p_content ? 'learning_objectives' THEN
        IF pg_catalog.jsonb_typeof(p_content->'learning_objectives') IS DISTINCT FROM 'array'
           OR pg_catalog.jsonb_array_length(p_content->'learning_objectives') NOT BETWEEN 1 AND 20 THEN
            RETURN false;
        END IF;
        FOR v_objective IN
            SELECT value FROM pg_catalog.jsonb_array_elements(p_content->'learning_objectives') AS objective(value)
        LOOP
            IF pg_catalog.jsonb_typeof(v_objective) IS DISTINCT FROM 'string'
               OR pg_catalog.char_length(v_objective #>> '{}') NOT BETWEEN 3 AND 500 THEN
                RETURN false;
            END IF;
        END LOOP;
    END IF;

    FOR v_module IN
        SELECT value FROM pg_catalog.jsonb_array_elements(p_content->'modules') AS modules(value)
    LOOP
        IF pg_catalog.jsonb_typeof(v_module) IS DISTINCT FROM 'object'
           OR pg_catalog.jsonb_typeof(v_module->'lessons') IS DISTINCT FROM 'array'
           OR pg_catalog.jsonb_array_length(v_module->'lessons') NOT BETWEEN 1 AND 100 THEN
            RETURN false;
        END IF;

        FOR v_key IN
            SELECT key FROM pg_catalog.jsonb_object_keys(v_module) AS object_keys(key)
        LOOP
            IF v_key NOT IN ('id', 'title', 'summary', 'lessons') THEN
                RETURN false;
            END IF;
        END LOOP;

        v_module_id := v_module->>'id';
        IF v_module_id IS NULL
           OR v_module_id !~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'
           OR pg_catalog.jsonb_typeof(v_module->'title') IS DISTINCT FROM 'string'
           OR pg_catalog.char_length(pg_catalog.btrim(v_module->>'title')) NOT BETWEEN 2 AND 160
           OR v_module_id = ANY(v_module_ids) THEN
            RETURN false;
        END IF;
        v_module_ids := pg_catalog.array_append(v_module_ids, v_module_id);

        IF v_module ? 'summary' AND (
            pg_catalog.jsonb_typeof(v_module->'summary') IS DISTINCT FROM 'string'
            OR pg_catalog.char_length(v_module->>'summary') > 2000
        ) THEN
            RETURN false;
        END IF;

        FOR v_lesson IN
            SELECT value FROM pg_catalog.jsonb_array_elements(v_module->'lessons') AS lessons(value)
        LOOP
            IF pg_catalog.jsonb_typeof(v_lesson) IS DISTINCT FROM 'object' THEN
                RETURN false;
            END IF;

            FOR v_key IN
                SELECT key FROM pg_catalog.jsonb_object_keys(v_lesson) AS object_keys(key)
            LOOP
                IF v_key NOT IN ('id', 'title', 'summary', 'body', 'scripture_references', 'estimated_minutes') THEN
                    RETURN false;
                END IF;
            END LOOP;

            v_lesson_id := v_lesson->>'id';
            IF v_lesson_id IS NULL
               OR v_lesson_id !~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'
               OR pg_catalog.jsonb_typeof(v_lesson->'title') IS DISTINCT FROM 'string'
               OR pg_catalog.char_length(pg_catalog.btrim(v_lesson->>'title')) NOT BETWEEN 2 AND 160
               OR v_lesson_id = ANY(v_lesson_ids) THEN
                RETURN false;
            END IF;
            v_lesson_ids := pg_catalog.array_append(v_lesson_ids, v_lesson_id);

            IF v_lesson ? 'summary' AND (
                pg_catalog.jsonb_typeof(v_lesson->'summary') IS DISTINCT FROM 'string'
                OR pg_catalog.char_length(v_lesson->>'summary') > 2000
            ) THEN
                RETURN false;
            END IF;

            IF v_lesson ? 'body' AND (
                pg_catalog.jsonb_typeof(v_lesson->'body') IS DISTINCT FROM 'string'
                OR pg_catalog.char_length(v_lesson->>'body') > 12000
            ) THEN
                RETURN false;
            END IF;

            IF v_lesson ? 'estimated_minutes' AND (
                pg_catalog.jsonb_typeof(v_lesson->'estimated_minutes') IS DISTINCT FROM 'number'
                OR (v_lesson->>'estimated_minutes')::numeric NOT BETWEEN 1 AND 240
            ) THEN
                RETURN false;
            END IF;

            IF v_lesson ? 'scripture_references' THEN
                IF pg_catalog.jsonb_typeof(v_lesson->'scripture_references') IS DISTINCT FROM 'array'
                   OR pg_catalog.jsonb_array_length(v_lesson->'scripture_references') NOT BETWEEN 1 AND 20 THEN
                    RETURN false;
                END IF;
                FOR v_reference IN
                    SELECT value FROM pg_catalog.jsonb_array_elements(v_lesson->'scripture_references') AS scripture_refs(value)
                LOOP
                    IF pg_catalog.jsonb_typeof(v_reference) IS DISTINCT FROM 'string'
                       OR pg_catalog.char_length(pg_catalog.btrim(v_reference #>> '{}')) NOT BETWEEN 1 AND 160 THEN
                        RETURN false;
                    END IF;
                END LOOP;
            END IF;
        END LOOP;
    END LOOP;

    RETURN true;
EXCEPTION
    WHEN invalid_text_representation OR numeric_value_out_of_range THEN
        RETURN false;
END;
$function$;

REVOKE ALL ON FUNCTION private.discipleship_course_content_is_valid(jsonb)
    FROM PUBLIC, anon, authenticated, service_role;

ALTER TABLE private.discipleship_course_versions
    ADD CONSTRAINT discipleship_course_versions_content_shape_chk
    CHECK (private.discipleship_course_content_is_valid(content));

-- Reconcile any P4.0 fixture or future pre-P4.1 progress rows that already
-- completed every lesson before the member completion RPC was introduced.
WITH newly_completed AS (
    UPDATE private.discipleship_enrolments AS enrolment
       SET enrolment_status = 'completed',
           completed_at = COALESCE(enrolment.completed_at, pg_catalog.statement_timestamp()),
           updated_at = pg_catalog.statement_timestamp()
      FROM private.discipleship_branch_publications AS publication
      JOIN private.discipleship_course_versions AS version
        ON version.organization_id = publication.organization_id
       AND version.curriculum_id = publication.curriculum_id
       AND version.id = publication.course_version_id
     WHERE enrolment.publication_id = publication.id
       AND enrolment.organization_id = publication.organization_id
       AND enrolment.church_id = publication.church_id
       AND enrolment.enrolment_status = 'active'
       AND EXISTS (
           SELECT 1
           FROM pg_catalog.jsonb_array_elements(version.content->'modules') AS module(value)
           CROSS JOIN LATERAL pg_catalog.jsonb_array_elements(module.value->'lessons') AS lesson(value)
       )
       AND NOT EXISTS (
           SELECT 1
           FROM pg_catalog.jsonb_array_elements(version.content->'modules') AS module(value)
           CROSS JOIN LATERAL pg_catalog.jsonb_array_elements(module.value->'lessons') AS lesson(value)
           WHERE NOT EXISTS (
               SELECT 1
               FROM private.discipleship_lesson_progress AS progress
               WHERE progress.enrolment_id = enrolment.id
                 AND progress.lesson_key = lesson.value->>'id'
                 AND progress.progress_status = 'completed'
           )
       )
    RETURNING enrolment.organization_id, enrolment.church_id,
              enrolment.learner_user_id, enrolment.publication_id, enrolment.id
)
INSERT INTO private.discipleship_audit_events (
    organization_id, church_id, actor_user_id, target_user_id,
    publication_id, enrolment_id, action, details
)
SELECT newly_completed.organization_id, newly_completed.church_id,
       newly_completed.learner_user_id, newly_completed.learner_user_id,
       newly_completed.publication_id, newly_completed.id,
       'lesson_completed',
       pg_catalog.jsonb_build_object('course_completed', true, 'completion_backfill', true)
  FROM newly_completed;

-- Selected branch is only UI context. Every P4.1 read/write additionally
-- requires current active organization + branch memberships, account snapshots,
-- approved branch, active organization and a current M2.4 subscription entitlement.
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
            WHERE profile.id = p_user_id
              AND profile.status = 'active'
              AND COALESCE(profile.is_blocked, false) IS FALSE
              AND organization.status = 'active'
              AND organization_branch.branch_status = 'approved'
              AND organization_membership.membership_status = 'active'
              AND organization_membership.profile_status_snapshot = 'active'
              AND organization_membership.profile_is_blocked_snapshot IS FALSE
              AND branch_membership.membership_status = 'active'
              AND branch_membership.is_approved IS TRUE
              AND branch_membership.profile_status_snapshot = 'active'
              AND branch_membership.profile_is_blocked_snapshot IS FALSE
              AND private.church_has_subscription_entitlement(
                    p_church_id,
                    pg_catalog.statement_timestamp()
              )
       );
$function$;

ALTER FUNCTION private.discipleship_user_is_eligible_branch_member(uuid,uuid,uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.discipleship_user_is_eligible_branch_member(uuid,uuid,uuid)
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.list_my_available_discipleship_courses(
    p_church_id uuid,
    p_search text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_search text := NULLIF(pg_catalog.btrim(p_search), '');
    v_courses jsonb;
    v_organization_id uuid;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to browse Discipleship Academy courses.'
            USING ERRCODE = '42501';
    END IF;
    IF p_church_id IS NULL THEN
        RAISE EXCEPTION 'Choose an active church branch.'
            USING ERRCODE = '22023';
    END IF;
    IF p_search IS NOT NULL AND pg_catalog.char_length(p_search) > 100 THEN
        RAISE EXCEPTION 'Course search must be 100 characters or fewer.'
            USING ERRCODE = '22023';
    END IF;
    SELECT branch.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS branch
     WHERE branch.church_id = p_church_id;

    IF NOT FOUND
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_actor_id, v_organization_id, p_church_id
       ) THEN
        RAISE EXCEPTION 'You are not an active, eligible member of this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(course.course_json ORDER BY course.course_title, course.publication_id),
        '[]'::jsonb
    )
      INTO v_courses
      FROM (
          SELECT
              version.course_title AS course_title,
              publication.id AS publication_id,
              pg_catalog.jsonb_build_object(
                  'publication_id', publication.id,
                  'curriculum_id', curriculum.id,
                  'course_title', version.course_title,
                  'course_summary', version.course_summary,
                  'version_number', version.version_number,
                  'published_at', publication.published_at,
                  'module_count', pg_catalog.jsonb_array_length(version.content->'modules'),
                  'lesson_count', (
                      SELECT pg_catalog.count(*)::integer
                      FROM pg_catalog.jsonb_array_elements(version.content->'modules') AS module(value)
                      CROSS JOIN LATERAL pg_catalog.jsonb_array_elements(module.value->'lessons') AS lesson(value)
                  ),
                  'estimated_minutes', version.content->'estimated_minutes',
                  'is_enrolled', enrolment.id IS NOT NULL,
                  'enrolment_id', enrolment.id,
                  'enrolment_status', enrolment.enrolment_status
              ) AS course_json
          FROM private.discipleship_branch_publications AS publication
          JOIN private.discipleship_curricula AS curriculum
            ON curriculum.organization_id = publication.organization_id
           AND curriculum.id = publication.curriculum_id
          JOIN private.discipleship_course_versions AS version
            ON version.organization_id = publication.organization_id
           AND version.curriculum_id = publication.curriculum_id
           AND version.id = publication.course_version_id
          LEFT JOIN private.discipleship_enrolments AS enrolment
            ON enrolment.publication_id = publication.id
           AND enrolment.learner_user_id = v_actor_id
          WHERE publication.church_id = p_church_id
            AND publication.publication_status = 'published'
            AND curriculum.curriculum_status = 'active'
            AND (
                v_search IS NULL
                OR version.course_title ILIKE '%' || v_search || '%'
                OR COALESCE(version.course_summary, '') ILIKE '%' || v_search || '%'
                OR curriculum.title ILIKE '%' || v_search || '%'
            )
          ORDER BY version.course_title, publication.id
          LIMIT 100
      ) AS course;

    RETURN v_courses;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_my_discipleship_course(
    p_publication_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_course jsonb;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to open this discipleship course.'
            USING ERRCODE = '42501';
    END IF;
    IF p_publication_id IS NULL THEN
        RAISE EXCEPTION 'Choose a course to continue.'
            USING ERRCODE = '22023';
    END IF;

    SELECT pg_catalog.jsonb_build_object(
        'publication_id', publication.id,
        'organization_id', publication.organization_id,
        'church_id', publication.church_id,
        'curriculum_id', curriculum.id,
        'course_title', version.course_title,
        'course_summary', version.course_summary,
        'version_number', version.version_number,
        'publication_status', publication.publication_status,
        'published_at', publication.published_at,
        'content', version.content,
        'enrolment',
            CASE WHEN enrolment.id IS NULL THEN NULL
                 ELSE pg_catalog.jsonb_build_object(
                     'id', enrolment.id,
                     'status', enrolment.enrolment_status,
                     'enrolled_at', enrolment.enrolled_at,
                     'completed_at', enrolment.completed_at,
                     'withdrawn_at', enrolment.withdrawn_at
                 )
            END,
        'progress',
            CASE WHEN enrolment.id IS NULL THEN '[]'::jsonb
                 ELSE COALESCE((
                     SELECT pg_catalog.jsonb_agg(
                         pg_catalog.jsonb_build_object(
                             'lesson_key', progress.lesson_key,
                             'status', progress.progress_status,
                             'started_at', progress.started_at,
                             'completed_at', progress.completed_at
                         )
                         ORDER BY progress.lesson_key
                     )
                     FROM private.discipleship_lesson_progress AS progress
                     WHERE progress.enrolment_id = enrolment.id
                 ), '[]'::jsonb)
            END
    )
      INTO v_course
      FROM private.discipleship_branch_publications AS publication
      JOIN private.discipleship_curricula AS curriculum
        ON curriculum.organization_id = publication.organization_id
       AND curriculum.id = publication.curriculum_id
      JOIN private.discipleship_course_versions AS version
        ON version.organization_id = publication.organization_id
       AND version.curriculum_id = publication.curriculum_id
       AND version.id = publication.course_version_id
      LEFT JOIN private.discipleship_enrolments AS enrolment
        ON enrolment.publication_id = publication.id
       AND enrolment.learner_user_id = v_actor_id
      WHERE publication.id = p_publication_id
        AND private.discipleship_user_is_eligible_branch_member(
            v_actor_id, publication.organization_id, publication.church_id
        )
        AND (
            publication.publication_status = 'published'
            OR enrolment.enrolment_status IN ('active', 'completed')
        );

    IF v_course IS NULL THEN
        RAISE EXCEPTION 'This course is unavailable in your active branch or you do not have access to it.'
            USING ERRCODE = '42501';
    END IF;
    RETURN v_course;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_my_discipleship_learning(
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
    v_learning jsonb;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to view your learning journey.'
            USING ERRCODE = '42501';
    END IF;
    IF p_church_id IS NULL OR NOT EXISTS (
        SELECT 1 FROM public.church_organization_branches AS branch
         WHERE branch.church_id = p_church_id
           AND private.discipleship_user_is_eligible_branch_member(
                v_actor_id, branch.organization_id, branch.church_id
           )
    ) THEN
        RAISE EXCEPTION 'You are not an active, eligible member of this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            learning.learning_json
            ORDER BY learning.updated_at DESC, learning.enrolment_id
        ),
        '[]'::jsonb
    )
      INTO v_learning
      FROM (
          SELECT
              enrolment.id AS enrolment_id,
              enrolment.updated_at,
              pg_catalog.jsonb_build_object(
                  'enrolment_id', enrolment.id,
                  'publication_id', publication.id,
                  'course_title', version.course_title,
                  'course_summary', version.course_summary,
                  'version_number', version.version_number,
                  'publication_status', publication.publication_status,
                  'enrolment_status', enrolment.enrolment_status,
                  'enrolled_at', enrolment.enrolled_at,
                  'completed_at', enrolment.completed_at,
                  'withdrawn_at', enrolment.withdrawn_at,
                  'lesson_count', lesson_stats.lesson_count,
                  'completed_lesson_count', lesson_stats.completed_lesson_count,
                  'progress_percent', CASE
                      WHEN lesson_stats.lesson_count = 0 THEN 0
                      ELSE pg_catalog.floor(
                          100.0 * lesson_stats.completed_lesson_count / lesson_stats.lesson_count
                      )::integer
                  END
              ) AS learning_json
          FROM private.discipleship_enrolments AS enrolment
          JOIN private.discipleship_branch_publications AS publication
            ON publication.organization_id = enrolment.organization_id
           AND publication.church_id = enrolment.church_id
           AND publication.id = enrolment.publication_id
          JOIN private.discipleship_course_versions AS version
            ON version.organization_id = publication.organization_id
           AND version.curriculum_id = publication.curriculum_id
           AND version.id = publication.course_version_id
          CROSS JOIN LATERAL (
              SELECT
                  (
                      SELECT pg_catalog.count(*)::integer
                      FROM pg_catalog.jsonb_array_elements(version.content->'modules') AS module(value)
                      CROSS JOIN LATERAL pg_catalog.jsonb_array_elements(module.value->'lessons') AS lesson(value)
                  ) AS lesson_count,
                  (
                      SELECT pg_catalog.count(*)::integer
                      FROM private.discipleship_lesson_progress AS progress
                      WHERE progress.enrolment_id = enrolment.id
                        AND progress.progress_status = 'completed'
                  ) AS completed_lesson_count
          ) AS lesson_stats
          WHERE enrolment.learner_user_id = v_actor_id
            AND enrolment.church_id = p_church_id
      ) AS learning;

    RETURN v_learning;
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
    v_inserted boolean := false;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to enrol in a discipleship course.'
            USING ERRCODE = '42501';
    END IF;
    IF p_publication_id IS NULL THEN
        RAISE EXCEPTION 'Choose a course to enrol.'
            USING ERRCODE = '22023';
    END IF;

    SELECT publication.id, publication.organization_id, publication.church_id,
           publication.curriculum_id, publication.publication_status, curriculum.curriculum_status
      INTO v_publication
      FROM private.discipleship_branch_publications AS publication
      JOIN private.discipleship_curricula AS curriculum
        ON curriculum.organization_id = publication.organization_id
       AND curriculum.id = publication.curriculum_id
     WHERE publication.id = p_publication_id
     FOR SHARE OF publication;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'This course is not available for enrolment in your active branch.'
            USING ERRCODE = '42501';
    END IF;

    IF v_publication.publication_status IS DISTINCT FROM 'published'
       OR v_publication.curriculum_status IS DISTINCT FROM 'active'
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_actor_id, v_publication.organization_id, v_publication.church_id
       ) THEN
        RAISE EXCEPTION 'This course is not available for enrolment in your active branch.'
            USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.discipleship_enrolments (
        publication_id, organization_id, church_id, learner_user_id
    )
    VALUES (
        p_publication_id, v_publication.organization_id, v_publication.church_id, v_actor_id
    )
    ON CONFLICT (publication_id, learner_user_id) DO NOTHING
    RETURNING id, enrolment_status
         INTO v_enrolment_id, v_enrolment_status;

    v_inserted := v_enrolment_id IS NOT NULL;

    IF NOT v_inserted THEN
        SELECT enrolment.id, enrolment.enrolment_status
          INTO v_enrolment_id, v_enrolment_status
          FROM private.discipleship_enrolments AS enrolment
         WHERE enrolment.publication_id = p_publication_id
           AND enrolment.learner_user_id = v_actor_id;
    ELSE
        INSERT INTO private.discipleship_audit_events (
            organization_id, church_id, actor_user_id, target_user_id,
            curriculum_id, publication_id, enrolment_id, action, details
        )
        VALUES (
            v_publication.organization_id, v_publication.church_id, v_actor_id, v_actor_id,
            v_publication.curriculum_id, p_publication_id, v_enrolment_id, 'learner_enrolled', '{}'::jsonb
        );
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'status', CASE
            WHEN v_inserted THEN 'enrolled'
            WHEN v_enrolment_status = 'completed' THEN 'already_completed'
            WHEN v_enrolment_status = 'withdrawn' THEN 'already_withdrawn'
            ELSE 'already_enrolled'
        END,
        'enrolment_id', v_enrolment_id,
        'enrolment_status', v_enrolment_status
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.record_my_discipleship_lesson_progress(
    p_enrolment_id uuid,
    p_lesson_key text,
    p_progress_status text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_enrolment private.discipleship_enrolments%ROWTYPE;
    v_content jsonb;
    v_existing_status text;
    v_course_completed boolean := false;
    v_newly_completed boolean := false;
    v_completed_at timestamptz;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to update your lesson progress.'
            USING ERRCODE = '42501';
    END IF;
    IF p_enrolment_id IS NULL
       OR p_lesson_key IS NULL
       OR p_lesson_key !~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$'
       OR p_progress_status IS NULL
       OR p_progress_status NOT IN ('in_progress', 'completed') THEN
        RAISE EXCEPTION 'Choose a valid enrolment, lesson and progress state.'
            USING ERRCODE = '22023';
    END IF;

    SELECT enrolment.*
      INTO v_enrolment
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.id = p_enrolment_id
       AND enrolment.learner_user_id = v_actor_id
     FOR UPDATE;

    IF NOT FOUND
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_actor_id, v_enrolment.organization_id, v_enrolment.church_id
       ) THEN
        RAISE EXCEPTION 'This learning record is unavailable in your active branch.'
            USING ERRCODE = '42501';
    END IF;

    IF v_enrolment.enrolment_status = 'withdrawn' THEN
        RAISE EXCEPTION 'Withdrawn enrolments cannot receive further lesson progress.'
            USING ERRCODE = '42501';
    END IF;

    SELECT version.content
      INTO v_content
      FROM private.discipleship_branch_publications AS publication
      JOIN private.discipleship_course_versions AS version
        ON version.organization_id = publication.organization_id
       AND version.curriculum_id = publication.curriculum_id
       AND version.id = publication.course_version_id
     WHERE publication.id = v_enrolment.publication_id
       AND publication.organization_id = v_enrolment.organization_id
       AND publication.church_id = v_enrolment.church_id;

    IF v_content IS NULL OR NOT EXISTS (
        SELECT 1
        FROM pg_catalog.jsonb_array_elements(v_content->'modules') AS module(value)
        CROSS JOIN LATERAL pg_catalog.jsonb_array_elements(module.value->'lessons') AS lesson(value)
        WHERE lesson.value->>'id' = p_lesson_key
    ) THEN
        RAISE EXCEPTION 'The selected lesson does not belong to this course version.'
            USING ERRCODE = '22023';
    END IF;

    SELECT progress.progress_status
      INTO v_existing_status
      FROM private.discipleship_lesson_progress AS progress
     WHERE progress.enrolment_id = p_enrolment_id
       AND progress.lesson_key = p_lesson_key
     FOR UPDATE;

    IF v_enrolment.enrolment_status = 'completed'
       AND (v_existing_status IS DISTINCT FROM 'completed' OR p_progress_status <> 'completed') THEN
        RAISE EXCEPTION 'A completed course cannot have its lesson progress changed.'
            USING ERRCODE = '55000';
    END IF;

    IF v_existing_status IS NULL THEN
        INSERT INTO private.discipleship_lesson_progress (
            enrolment_id, lesson_key, progress_status, completed_at
        )
        VALUES (
            p_enrolment_id,
            p_lesson_key,
            p_progress_status,
            CASE WHEN p_progress_status = 'completed'
                 THEN pg_catalog.statement_timestamp() ELSE NULL END
        );
        v_newly_completed := p_progress_status = 'completed';
    ELSE
        UPDATE private.discipleship_lesson_progress AS progress
           SET progress_status = CASE
                   WHEN progress.progress_status = 'completed' OR p_progress_status = 'completed'
                       THEN 'completed'
                   ELSE 'in_progress'
               END,
               completed_at = CASE
                   WHEN progress.progress_status = 'completed'
                     OR p_progress_status = 'completed'
                       THEN COALESCE(progress.completed_at, pg_catalog.statement_timestamp())
                   ELSE NULL
               END,
               updated_at = pg_catalog.statement_timestamp()
         WHERE progress.enrolment_id = p_enrolment_id
           AND progress.lesson_key = p_lesson_key;
        v_newly_completed :=
            v_existing_status IS DISTINCT FROM 'completed'
            AND p_progress_status = 'completed';
    END IF;

    IF v_newly_completed THEN
        SELECT NOT EXISTS (
            SELECT 1
            FROM pg_catalog.jsonb_array_elements(v_content->'modules') AS module(value)
            CROSS JOIN LATERAL pg_catalog.jsonb_array_elements(module.value->'lessons') AS lesson(value)
            WHERE NOT EXISTS (
                SELECT 1
                FROM private.discipleship_lesson_progress AS progress
                WHERE progress.enrolment_id = p_enrolment_id
                  AND progress.lesson_key = lesson.value->>'id'
                  AND progress.progress_status = 'completed'
            )
        )
          INTO v_course_completed;

        IF v_course_completed THEN
            UPDATE private.discipleship_enrolments
               SET enrolment_status = 'completed',
                   completed_at = COALESCE(completed_at, pg_catalog.statement_timestamp()),
                   updated_at = pg_catalog.statement_timestamp()
             WHERE id = p_enrolment_id
               AND enrolment_status = 'active';
        ELSE
            UPDATE private.discipleship_enrolments
               SET updated_at = pg_catalog.statement_timestamp()
             WHERE id = p_enrolment_id;
        END IF;

        INSERT INTO private.discipleship_audit_events (
            organization_id, church_id, actor_user_id, target_user_id,
            publication_id, enrolment_id, action, details
        )
        VALUES (
            v_enrolment.organization_id, v_enrolment.church_id, v_actor_id, v_actor_id,
            v_enrolment.publication_id, p_enrolment_id, 'lesson_completed',
            pg_catalog.jsonb_build_object(
                'lesson_key', p_lesson_key,
                'course_completed', v_course_completed
            )
        );
    ELSE
        UPDATE private.discipleship_enrolments
           SET updated_at = pg_catalog.statement_timestamp()
         WHERE id = p_enrolment_id
           AND enrolment_status = 'active';
    END IF;

    SELECT enrolment.completed_at
      INTO v_completed_at
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.id = p_enrolment_id;

    RETURN pg_catalog.jsonb_build_object(
        'enrolment_id', p_enrolment_id,
        'lesson_key', p_lesson_key,
        'lesson_status', CASE
            WHEN v_existing_status = 'completed' OR p_progress_status = 'completed'
                THEN 'completed'
            ELSE 'in_progress'
        END,
        'course_completed', v_completed_at IS NOT NULL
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
    v_enrolment private.discipleship_enrolments%ROWTYPE;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to manage your course enrolment.'
            USING ERRCODE = '42501';
    END IF;
    IF p_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'Choose an enrolment to withdraw.'
            USING ERRCODE = '22023';
    END IF;

    SELECT enrolment.*
      INTO v_enrolment
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.id = p_enrolment_id
       AND enrolment.learner_user_id = v_actor_id
     FOR UPDATE;

    IF NOT FOUND
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_actor_id, v_enrolment.organization_id, v_enrolment.church_id
       ) THEN
        RAISE EXCEPTION 'This learning record is unavailable in your active branch.'
            USING ERRCODE = '42501';
    END IF;

    IF v_enrolment.enrolment_status = 'withdrawn' THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_withdrawn',
            'enrolment_id', p_enrolment_id
        );
    END IF;

    IF v_enrolment.enrolment_status = 'completed' THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_completed',
            'enrolment_id', p_enrolment_id
        );
    END IF;

    UPDATE private.discipleship_enrolments
       SET enrolment_status = 'withdrawn',
           withdrawn_at = pg_catalog.statement_timestamp(),
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_enrolment_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        publication_id, enrolment_id, action, details
    )
    VALUES (
        v_enrolment.organization_id, v_enrolment.church_id, v_actor_id, v_actor_id,
        v_enrolment.publication_id, p_enrolment_id, 'enrolment_withdrawn', '{}'::jsonb
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'withdrawn',
        'enrolment_id', p_enrolment_id
    );
END;
$function$;

-- No public/anonymous direct execution. Every API function is an authenticated
-- endpoint which rechecks ownership and exact branch eligibility internally.
ALTER FUNCTION public.list_my_available_discipleship_courses(uuid,text) OWNER TO postgres;
ALTER FUNCTION public.get_my_discipleship_course(uuid) OWNER TO postgres;
ALTER FUNCTION public.get_my_discipleship_learning(uuid) OWNER TO postgres;
ALTER FUNCTION public.enrol_myself_in_discipleship_course(uuid) OWNER TO postgres;
ALTER FUNCTION public.record_my_discipleship_lesson_progress(uuid,text,text) OWNER TO postgres;
ALTER FUNCTION public.withdraw_my_discipleship_enrolment(uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.list_my_available_discipleship_courses(uuid,text)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.get_my_discipleship_course(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.get_my_discipleship_learning(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.enrol_myself_in_discipleship_course(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.record_my_discipleship_lesson_progress(uuid,text,text)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.withdraw_my_discipleship_enrolment(uuid)
    FROM PUBLIC, anon, service_role;

GRANT EXECUTE ON FUNCTION public.list_my_available_discipleship_courses(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_discipleship_course(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_discipleship_learning(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.enrol_myself_in_discipleship_course(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.record_my_discipleship_lesson_progress(uuid,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.withdraw_my_discipleship_enrolment(uuid) TO authenticated;

COMMENT ON FUNCTION public.list_my_available_discipleship_courses(uuid,text) IS
    'P4.1 member course catalogue, limited to the caller''s exact active branch and subscription entitlement; includes only public course metadata and the caller''s own enrolment state.';
COMMENT ON FUNCTION public.get_my_discipleship_course(uuid) IS
    'P4.1 returns a published course or the caller''s existing active/completed course in their current eligible branch, including only their own lesson progress.';
COMMENT ON FUNCTION public.get_my_discipleship_learning(uuid) IS
    'P4.1 returns only the caller''s own enrolments and progress for one exact eligible branch.';
COMMENT ON FUNCTION public.enrol_myself_in_discipleship_course(uuid) IS
    'P4.1 voluntary self-enrolment into a published course in the caller''s exact active and entitled branch. Idempotent per publication and learner.';
COMMENT ON FUNCTION public.record_my_discipleship_lesson_progress(uuid,text,text) IS
    'P4.1 idempotent learner-owned lesson start/completion. Validates the lesson key against the immutable course version and automatically completes the enrolment when every lesson is complete.';
COMMENT ON FUNCTION public.withdraw_my_discipleship_enrolment(uuid) IS
    'P4.1 allows a learner to withdraw only their own active enrolment; course completions remain intact.';

COMMIT;

       OR p_progress_status IS NULL
       OR p_progress_status NOT IN ('in_progress', 'completed') THEN
        RAISE EXCEPTION 'Choose a valid enrolment, lesson and progress state.'
            USING ERRCODE = '22023';
    END IF;

    SELECT enrolment.*
      INTO v_enrolment
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.id = p_enrolment_id
       AND enrolment.learner_user_id = v_actor_id
     FOR UPDATE;

    IF NOT FOUND
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_actor_id, v_enrolment.organization_id, v_enrolment.church_id
       ) THEN
        RAISE EXCEPTION 'This learning record is unavailable in your active branch.'
            USING ERRCODE = '42501';
    END IF;

    IF v_enrolment.enrolment_status = 'withdrawn' THEN
        RAISE EXCEPTION 'Withdrawn enrolments cannot receive further lesson progress.'
            USING ERRCODE = '42501';
    END IF;

    SELECT version.content
      INTO v_content
      FROM private.discipleship_branch_publications AS publication
      JOIN private.discipleship_course_versions AS version
        ON version.organization_id = publication.organization_id
       AND version.curriculum_id = publication.curriculum_id
       AND version.id = publication.course_version_id
     WHERE publication.id = v_enrolment.publication_id
       AND publication.organization_id = v_enrolment.organization_id
       AND publication.church_id = v_enrolment.church_id;

    IF v_content IS NULL OR NOT EXISTS (
        SELECT 1
        FROM pg_catalog.jsonb_array_elements(v_content->'modules') AS module(value)
        CROSS JOIN LATERAL pg_catalog.jsonb_array_elements(module.value->'lessons') AS lesson(value)
        WHERE lesson.value->>'id' = p_lesson_key
    ) THEN
        RAISE EXCEPTION 'The selected lesson does not belong to this course version.'
            USING ERRCODE = '22023';
    END IF;

    SELECT progress.progress_status
      INTO v_existing_status
      FROM private.discipleship_lesson_progress AS progress
     WHERE progress.enrolment_id = p_enrolment_id
       AND progress.lesson_key = p_lesson_key
     FOR UPDATE;

    IF v_enrolment.enrolment_status = 'completed'
       AND (v_existing_status IS DISTINCT FROM 'completed' OR p_progress_status <> 'completed') THEN
        RAISE EXCEPTION 'A completed course cannot have its lesson progress changed.'
            USING ERRCODE = '55000';
    END IF;

    IF v_existing_status IS NULL THEN
        INSERT INTO private.discipleship_lesson_progress (
            enrolment_id, lesson_key, progress_status, completed_at
        )
        VALUES (
            p_enrolment_id,
            p_lesson_key,
            p_progress_status,
            CASE WHEN p_progress_status = 'completed'
                 THEN pg_catalog.statement_timestamp() ELSE NULL END
        );
        v_newly_completed := p_progress_status = 'completed';
    ELSE
        UPDATE private.discipleship_lesson_progress AS progress
           SET progress_status = CASE
                   WHEN progress.progress_status = 'completed' OR p_progress_status = 'completed'
                       THEN 'completed'
                   ELSE 'in_progress'
               END,
               completed_at = CASE
                   WHEN progress.progress_status = 'completed'
                     OR p_progress_status = 'completed'
                       THEN COALESCE(progress.completed_at, pg_catalog.statement_timestamp())
                   ELSE NULL
               END,
               updated_at = pg_catalog.statement_timestamp()
         WHERE progress.enrolment_id = p_enrolment_id
           AND progress.lesson_key = p_lesson_key;
        v_newly_completed :=
            v_existing_status IS DISTINCT FROM 'completed'
            AND p_progress_status = 'completed';
    END IF;

    IF v_newly_completed THEN
        SELECT NOT EXISTS (
            SELECT 1
            FROM pg_catalog.jsonb_array_elements(v_content->'modules') AS module(value)
            CROSS JOIN LATERAL pg_catalog.jsonb_array_elements(module.value->'lessons') AS lesson(value)
            WHERE NOT EXISTS (
                SELECT 1
                FROM private.discipleship_lesson_progress AS progress
                WHERE progress.enrolment_id = p_enrolment_id
                  AND progress.lesson_key = lesson.value->>'id'
                  AND progress.progress_status = 'completed'
            )
        )
          INTO v_course_completed;

        IF v_course_completed THEN
            UPDATE private.discipleship_enrolments
               SET enrolment_status = 'completed',
                   completed_at = COALESCE(completed_at, pg_catalog.statement_timestamp()),
                   updated_at = pg_catalog.statement_timestamp()
             WHERE id = p_enrolment_id
               AND enrolment_status = 'active';
        ELSE
            UPDATE private.discipleship_enrolments
               SET updated_at = pg_catalog.statement_timestamp()
             WHERE id = p_enrolment_id;
        END IF;

        INSERT INTO private.discipleship_audit_events (
            organization_id, church_id, actor_user_id, target_user_id,
            publication_id, enrolment_id, action, details
        )
        VALUES (
            v_enrolment.organization_id, v_enrolment.church_id, v_actor_id, v_actor_id,
            v_enrolment.publication_id, p_enrolment_id, 'lesson_completed',
            pg_catalog.jsonb_build_object(
                'lesson_key', p_lesson_key,
                'course_completed', v_course_completed
            )
        );
    ELSE
        UPDATE private.discipleship_enrolments
           SET updated_at = pg_catalog.statement_timestamp()
         WHERE id = p_enrolment_id
           AND enrolment_status = 'active';
    END IF;

    SELECT enrolment.completed_at
      INTO v_completed_at
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.id = p_enrolment_id;

    RETURN pg_catalog.jsonb_build_object(
        'enrolment_id', p_enrolment_id,
        'lesson_key', p_lesson_key,
        'lesson_status', CASE
            WHEN v_existing_status = 'completed' OR p_progress_status = 'completed'
                THEN 'completed'
            ELSE 'in_progress'
        END,
        'course_completed', v_completed_at IS NOT NULL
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
    v_enrolment private.discipleship_enrolments%ROWTYPE;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to manage your course enrolment.'
            USING ERRCODE = '42501';
    END IF;
    IF p_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'Choose an enrolment to withdraw.'
            USING ERRCODE = '22023';
    END IF;

    SELECT enrolment.*
      INTO v_enrolment
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.id = p_enrolment_id
       AND enrolment.learner_user_id = v_actor_id
     FOR UPDATE;

    IF NOT FOUND
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_actor_id, v_enrolment.organization_id, v_enrolment.church_id
       ) THEN
        RAISE EXCEPTION 'This learning record is unavailable in your active branch.'
            USING ERRCODE = '42501';
    END IF;

    IF v_enrolment.enrolment_status = 'withdrawn' THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_withdrawn',
            'enrolment_id', p_enrolment_id
        );
    END IF;

    IF v_enrolment.enrolment_status = 'completed' THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_completed',
            'enrolment_id', p_enrolment_id
        );
    END IF;

    UPDATE private.discipleship_enrolments
       SET enrolment_status = 'withdrawn',
           withdrawn_at = pg_catalog.statement_timestamp(),
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_enrolment_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        publication_id, enrolment_id, action, details
    )
    VALUES (
        v_enrolment.organization_id, v_enrolment.church_id, v_actor_id, v_actor_id,
        v_enrolment.publication_id, p_enrolment_id, 'enrolment_withdrawn', '{}'::jsonb
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'withdrawn',
        'enrolment_id', p_enrolment_id
    );
END;
$function$;

-- No public/anonymous direct execution. Every API function is an authenticated
-- endpoint which rechecks ownership and exact branch eligibility internally.
ALTER FUNCTION public.list_my_available_discipleship_courses(uuid,text) OWNER TO postgres;
ALTER FUNCTION public.get_my_discipleship_course(uuid) OWNER TO postgres;
ALTER FUNCTION public.get_my_discipleship_learning(uuid) OWNER TO postgres;
ALTER FUNCTION public.enrol_myself_in_discipleship_course(uuid) OWNER TO postgres;
ALTER FUNCTION public.record_my_discipleship_lesson_progress(uuid,text,text) OWNER TO postgres;
ALTER FUNCTION public.withdraw_my_discipleship_enrolment(uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.list_my_available_discipleship_courses(uuid,text)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.get_my_discipleship_course(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.get_my_discipleship_learning(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.enrol_myself_in_discipleship_course(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.record_my_discipleship_lesson_progress(uuid,text,text)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.withdraw_my_discipleship_enrolment(uuid)
    FROM PUBLIC, anon, service_role;

GRANT EXECUTE ON FUNCTION public.list_my_available_discipleship_courses(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_discipleship_course(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_discipleship_learning(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.enrol_myself_in_discipleship_course(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.record_my_discipleship_lesson_progress(uuid,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.withdraw_my_discipleship_enrolment(uuid) TO authenticated;

COMMENT ON FUNCTION public.list_my_available_discipleship_courses(uuid,text) IS
    'P4.1 member course catalogue, limited to the caller''s exact active branch and subscription entitlement; includes only public course metadata and the caller''s own enrolment state.';
COMMENT ON FUNCTION public.get_my_discipleship_course(uuid) IS
    'P4.1 returns a published course or the caller''s existing active/completed course in their current eligible branch, including only their own lesson progress.';
COMMENT ON FUNCTION public.get_my_discipleship_learning(uuid) IS
    'P4.1 returns only the caller''s own enrolments and progress for one exact eligible branch.';
COMMENT ON FUNCTION public.enrol_myself_in_discipleship_course(uuid) IS
    'P4.1 voluntary self-enrolment into a published course in the caller''s exact active and entitled branch. Idempotent per publication and learner.';
COMMENT ON FUNCTION public.record_my_discipleship_lesson_progress(uuid,text,text) IS
    'P4.1 idempotent learner-owned lesson start/completion. Validates the lesson key against the immutable course version and automatically completes the enrolment when every lesson is complete.';
COMMENT ON FUNCTION public.withdraw_my_discipleship_enrolment(uuid) IS
    'P4.1 allows a learner to withdraw only their own active enrolment; course completions remain intact.';

COMMIT;

       OR p_progress_status IS NULL
       OR p_progress_status NOT IN ('in_progress', 'completed') THEN
        RAISE EXCEPTION 'Choose a valid enrolment, lesson and progress state.'
            USING ERRCODE = '22023';
    END IF;

    SELECT enrolment.*
      INTO v_enrolment
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.id = p_enrolment_id
       AND enrolment.learner_user_id = v_actor_id
     FOR UPDATE;

    IF NOT FOUND
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_actor_id, v_enrolment.organization_id, v_enrolment.church_id
       ) THEN
        RAISE EXCEPTION 'This learning record is unavailable in your active branch.'
            USING ERRCODE = '42501';
    END IF;

    IF v_enrolment.enrolment_status = 'withdrawn' THEN
        RAISE EXCEPTION 'Withdrawn enrolments cannot receive further lesson progress.'
            USING ERRCODE = '42501';
    END IF;

    SELECT version.content
      INTO v_content
      FROM private.discipleship_branch_publications AS publication
      JOIN private.discipleship_course_versions AS version
        ON version.organization_id = publication.organization_id
       AND version.curriculum_id = publication.curriculum_id
       AND version.id = publication.course_version_id
     WHERE publication.id = v_enrolment.publication_id
       AND publication.organization_id = v_enrolment.organization_id
       AND publication.church_id = v_enrolment.church_id;

    IF v_content IS NULL OR NOT EXISTS (
        SELECT 1
        FROM pg_catalog.jsonb_array_elements(v_content->'modules') AS module(value)
        CROSS JOIN LATERAL pg_catalog.jsonb_array_elements(module.value->'lessons') AS lesson(value)
        WHERE lesson.value->>'id' = p_lesson_key
    ) THEN
        RAISE EXCEPTION 'The selected lesson does not belong to this course version.'
            USING ERRCODE = '22023';
    END IF;

    SELECT progress.progress_status
      INTO v_existing_status
      FROM private.discipleship_lesson_progress AS progress
     WHERE progress.enrolment_id = p_enrolment_id
       AND progress.lesson_key = p_lesson_key
     FOR UPDATE;

    IF v_enrolment.enrolment_status = 'completed'
       AND (v_existing_status IS DISTINCT FROM 'completed' OR p_progress_status <> 'completed') THEN
        RAISE EXCEPTION 'A completed course cannot have its lesson progress changed.'
            USING ERRCODE = '55000';
    END IF;

    IF v_existing_status IS NULL THEN
        INSERT INTO private.discipleship_lesson_progress (
            enrolment_id, lesson_key, progress_status, completed_at
        )
        VALUES (
            p_enrolment_id,
            p_lesson_key,
            p_progress_status,
            CASE WHEN p_progress_status = 'completed'
                 THEN pg_catalog.statement_timestamp() ELSE NULL END
        );
        v_newly_completed := p_progress_status = 'completed';
    ELSE
        UPDATE private.discipleship_lesson_progress AS progress
           SET progress_status = CASE
                   WHEN progress.progress_status = 'completed' OR p_progress_status = 'completed'
                       THEN 'completed'
                   ELSE 'in_progress'
               END,
               completed_at = CASE
                   WHEN progress.progress_status = 'completed'
                     OR p_progress_status = 'completed'
                       THEN COALESCE(progress.completed_at, pg_catalog.statement_timestamp())
                   ELSE NULL
               END,
               updated_at = pg_catalog.statement_timestamp()
         WHERE progress.enrolment_id = p_enrolment_id
           AND progress.lesson_key = p_lesson_key;
        v_newly_completed :=
            v_existing_status IS DISTINCT FROM 'completed'
            AND p_progress_status = 'completed';
    END IF;

    IF v_newly_completed THEN
        SELECT NOT EXISTS (
            SELECT 1
            FROM pg_catalog.jsonb_array_elements(v_content->'modules') AS module(value)
            CROSS JOIN LATERAL pg_catalog.jsonb_array_elements(module.value->'lessons') AS lesson(value)
            WHERE NOT EXISTS (
                SELECT 1
                FROM private.discipleship_lesson_progress AS progress
                WHERE progress.enrolment_id = p_enrolment_id
                  AND progress.lesson_key = lesson.value->>'id'
                  AND progress.progress_status = 'completed'
            )
        )
          INTO v_course_completed;

        IF v_course_completed THEN
            UPDATE private.discipleship_enrolments
               SET enrolment_status = 'completed',
                   completed_at = COALESCE(completed_at, pg_catalog.statement_timestamp()),
                   updated_at = pg_catalog.statement_timestamp()
             WHERE id = p_enrolment_id
               AND enrolment_status = 'active';
        ELSE
            UPDATE private.discipleship_enrolments
               SET updated_at = pg_catalog.statement_timestamp()
             WHERE id = p_enrolment_id;
        END IF;

        INSERT INTO private.discipleship_audit_events (
            organization_id, church_id, actor_user_id, target_user_id,
            publication_id, enrolment_id, action, details
        )
        VALUES (
            v_enrolment.organization_id, v_enrolment.church_id, v_actor_id, v_actor_id,
            v_enrolment.publication_id, p_enrolment_id, 'lesson_completed',
            pg_catalog.jsonb_build_object(
                'lesson_key', p_lesson_key,
                'course_completed', v_course_completed
            )
        );
    ELSE
        UPDATE private.discipleship_enrolments
           SET updated_at = pg_catalog.statement_timestamp()
         WHERE id = p_enrolment_id
           AND enrolment_status = 'active';
    END IF;

    SELECT enrolment.completed_at
      INTO v_completed_at
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.id = p_enrolment_id;

    RETURN pg_catalog.jsonb_build_object(
        'enrolment_id', p_enrolment_id,
        'lesson_key', p_lesson_key,
        'lesson_status', CASE
            WHEN v_existing_status = 'completed' OR p_progress_status = 'completed'
                THEN 'completed'
            ELSE 'in_progress'
        END,
        'course_completed', v_completed_at IS NOT NULL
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
    v_enrolment private.discipleship_enrolments%ROWTYPE;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to manage your course enrolment.'
            USING ERRCODE = '42501';
    END IF;
    IF p_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'Choose an enrolment to withdraw.'
            USING ERRCODE = '22023';
    END IF;

    SELECT enrolment.*
      INTO v_enrolment
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.id = p_enrolment_id
       AND enrolment.learner_user_id = v_actor_id
     FOR UPDATE;

    IF NOT FOUND
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_actor_id, v_enrolment.organization_id, v_enrolment.church_id
       ) THEN
        RAISE EXCEPTION 'This learning record is unavailable in your active branch.'
            USING ERRCODE = '42501';
    END IF;

    IF v_enrolment.enrolment_status = 'withdrawn' THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_withdrawn',
            'enrolment_id', p_enrolment_id
        );
    END IF;

    IF v_enrolment.enrolment_status = 'completed' THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_completed',
            'enrolment_id', p_enrolment_id
        );
    END IF;

    UPDATE private.discipleship_enrolments
       SET enrolment_status = 'withdrawn',
           withdrawn_at = pg_catalog.statement_timestamp(),
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_enrolment_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        publication_id, enrolment_id, action, details
    )
    VALUES (
        v_enrolment.organization_id, v_enrolment.church_id, v_actor_id, v_actor_id,
        v_enrolment.publication_id, p_enrolment_id, 'enrolment_withdrawn', '{}'::jsonb
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'withdrawn',
        'enrolment_id', p_enrolment_id
    );
END;
$function$;

-- No public/anonymous direct execution. Every API function is an authenticated
-- endpoint which rechecks ownership and exact branch eligibility internally.
ALTER FUNCTION public.list_my_available_discipleship_courses(uuid,text) OWNER TO postgres;
ALTER FUNCTION public.get_my_discipleship_course(uuid) OWNER TO postgres;
ALTER FUNCTION public.get_my_discipleship_learning(uuid) OWNER TO postgres;
ALTER FUNCTION public.enrol_myself_in_discipleship_course(uuid) OWNER TO postgres;
ALTER FUNCTION public.record_my_discipleship_lesson_progress(uuid,text,text) OWNER TO postgres;
ALTER FUNCTION public.withdraw_my_discipleship_enrolment(uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.list_my_available_discipleship_courses(uuid,text)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.get_my_discipleship_course(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.get_my_discipleship_learning(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.enrol_myself_in_discipleship_course(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.record_my_discipleship_lesson_progress(uuid,text,text)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.withdraw_my_discipleship_enrolment(uuid)
    FROM PUBLIC, anon, service_role;

GRANT EXECUTE ON FUNCTION public.list_my_available_discipleship_courses(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_discipleship_course(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_discipleship_learning(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.enrol_myself_in_discipleship_course(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.record_my_discipleship_lesson_progress(uuid,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.withdraw_my_discipleship_enrolment(uuid) TO authenticated;

COMMENT ON FUNCTION public.list_my_available_discipleship_courses(uuid,text) IS
    'P4.1 member course catalogue, limited to the caller''s exact active branch and subscription entitlement; includes only public course metadata and the caller''s own enrolment state.';
COMMENT ON FUNCTION public.get_my_discipleship_course(uuid) IS
    'P4.1 returns a published course or the caller''s existing active/completed course in their current eligible branch, including only their own lesson progress.';
COMMENT ON FUNCTION public.get_my_discipleship_learning(uuid) IS
    'P4.1 returns only the caller''s own enrolments and progress for one exact eligible branch.';
COMMENT ON FUNCTION public.enrol_myself_in_discipleship_course(uuid) IS
    'P4.1 voluntary self-enrolment into a published course in the caller''s exact active and entitled branch. Idempotent per publication and learner.';
COMMENT ON FUNCTION public.record_my_discipleship_lesson_progress(uuid,text,text) IS
    'P4.1 idempotent learner-owned lesson start/completion. Validates the lesson key against the immutable course version and automatically completes the enrolment when every lesson is complete.';
COMMENT ON FUNCTION public.withdraw_my_discipleship_enrolment(uuid) IS
    'P4.1 allows a learner to withdraw only their own active enrolment; course completions remain intact.';

COMMIT;

       OR p_progress_status IS NULL
       OR p_progress_status NOT IN ('in_progress', 'completed') THEN
        RAISE EXCEPTION 'Choose a valid enrolment, lesson and progress state.'
            USING ERRCODE = '22023';
    END IF;

    SELECT enrolment.*
      INTO v_enrolment
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.id = p_enrolment_id
       AND enrolment.learner_user_id = v_actor_id
     FOR UPDATE;

    IF NOT FOUND
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_actor_id, v_enrolment.organization_id, v_enrolment.church_id
       ) THEN
        RAISE EXCEPTION 'This learning record is unavailable in your active branch.'
            USING ERRCODE = '42501';
    END IF;

    IF v_enrolment.enrolment_status = 'withdrawn' THEN
        RAISE EXCEPTION 'Withdrawn enrolments cannot receive further lesson progress.'
            USING ERRCODE = '42501';
    END IF;

    SELECT version.content
      INTO v_content
      FROM private.discipleship_branch_publications AS publication
      JOIN private.discipleship_course_versions AS version
        ON version.organization_id = publication.organization_id
       AND version.curriculum_id = publication.curriculum_id
       AND version.id = publication.course_version_id
     WHERE publication.id = v_enrolment.publication_id
       AND publication.organization_id = v_enrolment.organization_id
       AND publication.church_id = v_enrolment.church_id;

    IF v_content IS NULL OR NOT EXISTS (
        SELECT 1
        FROM pg_catalog.jsonb_array_elements(v_content->'modules') AS module(value)
        CROSS JOIN LATERAL pg_catalog.jsonb_array_elements(module.value->'lessons') AS lesson(value)
        WHERE lesson.value->>'id' = p_lesson_key
    ) THEN
        RAISE EXCEPTION 'The selected lesson does not belong to this course version.'
            USING ERRCODE = '22023';
    END IF;

    SELECT progress.progress_status
      INTO v_existing_status
      FROM private.discipleship_lesson_progress AS progress
     WHERE progress.enrolment_id = p_enrolment_id
       AND progress.lesson_key = p_lesson_key
     FOR UPDATE;

    IF v_enrolment.enrolment_status = 'completed'
       AND (v_existing_status IS DISTINCT FROM 'completed' OR p_progress_status <> 'completed') THEN
        RAISE EXCEPTION 'A completed course cannot have its lesson progress changed.'
            USING ERRCODE = '55000';
    END IF;

    IF v_existing_status IS NULL THEN
        INSERT INTO private.discipleship_lesson_progress (
            enrolment_id, lesson_key, progress_status, completed_at
        )
        VALUES (
            p_enrolment_id,
            p_lesson_key,
            p_progress_status,
            CASE WHEN p_progress_status = 'completed'
                 THEN pg_catalog.statement_timestamp() ELSE NULL END
        );
        v_newly_completed := p_progress_status = 'completed';
    ELSE
        UPDATE private.discipleship_lesson_progress AS progress
           SET progress_status = CASE
                   WHEN progress.progress_status = 'completed' OR p_progress_status = 'completed'
                       THEN 'completed'
                   ELSE 'in_progress'
               END,
               completed_at = CASE
                   WHEN progress.progress_status = 'completed'
                     OR p_progress_status = 'completed'
                       THEN COALESCE(progress.completed_at, pg_catalog.statement_timestamp())
                   ELSE NULL
               END,
               updated_at = pg_catalog.statement_timestamp()
         WHERE progress.enrolment_id = p_enrolment_id
           AND progress.lesson_key = p_lesson_key;
        v_newly_completed :=
            v_existing_status IS DISTINCT FROM 'completed'
            AND p_progress_status = 'completed';
    END IF;

    IF v_newly_completed THEN
        SELECT NOT EXISTS (
            SELECT 1
            FROM pg_catalog.jsonb_array_elements(v_content->'modules') AS module(value)
            CROSS JOIN LATERAL pg_catalog.jsonb_array_elements(module.value->'lessons') AS lesson(value)
            WHERE NOT EXISTS (
                SELECT 1
                FROM private.discipleship_lesson_progress AS progress
                WHERE progress.enrolment_id = p_enrolment_id
                  AND progress.lesson_key = lesson.value->>'id'
                  AND progress.progress_status = 'completed'
            )
        )
          INTO v_course_completed;

        IF v_course_completed THEN
            UPDATE private.discipleship_enrolments
               SET enrolment_status = 'completed',
                   completed_at = COALESCE(completed_at, pg_catalog.statement_timestamp()),
                   updated_at = pg_catalog.statement_timestamp()
             WHERE id = p_enrolment_id
               AND enrolment_status = 'active';
        ELSE
            UPDATE private.discipleship_enrolments
               SET updated_at = pg_catalog.statement_timestamp()
             WHERE id = p_enrolment_id;
        END IF;

        INSERT INTO private.discipleship_audit_events (
            organization_id, church_id, actor_user_id, target_user_id,
            publication_id, enrolment_id, action, details
        )
        VALUES (
            v_enrolment.organization_id, v_enrolment.church_id, v_actor_id, v_actor_id,
            v_enrolment.publication_id, p_enrolment_id, 'lesson_completed',
            pg_catalog.jsonb_build_object(
                'lesson_key', p_lesson_key,
                'course_completed', v_course_completed
            )
        );
    ELSE
        UPDATE private.discipleship_enrolments
           SET updated_at = pg_catalog.statement_timestamp()
         WHERE id = p_enrolment_id
           AND enrolment_status = 'active';
    END IF;

    SELECT enrolment.completed_at
      INTO v_completed_at
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.id = p_enrolment_id;

    RETURN pg_catalog.jsonb_build_object(
        'enrolment_id', p_enrolment_id,
        'lesson_key', p_lesson_key,
        'lesson_status', CASE
            WHEN v_existing_status = 'completed' OR p_progress_status = 'completed'
                THEN 'completed'
            ELSE 'in_progress'
        END,
        'course_completed', v_completed_at IS NOT NULL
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
    v_enrolment private.discipleship_enrolments%ROWTYPE;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to manage your course enrolment.'
            USING ERRCODE = '42501';
    END IF;
    IF p_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'Choose an enrolment to withdraw.'
            USING ERRCODE = '22023';
    END IF;

    SELECT enrolment.*
      INTO v_enrolment
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.id = p_enrolment_id
       AND enrolment.learner_user_id = v_actor_id
     FOR UPDATE;

    IF NOT FOUND
       OR NOT private.discipleship_user_is_eligible_branch_member(
            v_actor_id, v_enrolment.organization_id, v_enrolment.church_id
       ) THEN
        RAISE EXCEPTION 'This learning record is unavailable in your active branch.'
            USING ERRCODE = '42501';
    END IF;

    IF v_enrolment.enrolment_status = 'withdrawn' THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_withdrawn',
            'enrolment_id', p_enrolment_id
        );
    END IF;

    IF v_enrolment.enrolment_status = 'completed' THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_completed',
            'enrolment_id', p_enrolment_id
        );
    END IF;

    UPDATE private.discipleship_enrolments
       SET enrolment_status = 'withdrawn',
           withdrawn_at = pg_catalog.statement_timestamp(),
           updated_at = pg_catalog.statement_timestamp()
     WHERE id = p_enrolment_id;

    INSERT INTO private.discipleship_audit_events (
        organization_id, church_id, actor_user_id, target_user_id,
        publication_id, enrolment_id, action, details
    )
    VALUES (
        v_enrolment.organization_id, v_enrolment.church_id, v_actor_id, v_actor_id,
        v_enrolment.publication_id, p_enrolment_id, 'enrolment_withdrawn', '{}'::jsonb
    );

    RETURN pg_catalog.jsonb_build_object(
        'status', 'withdrawn',
        'enrolment_id', p_enrolment_id
    );
END;
$function$;

-- No public/anonymous direct execution. Every API function is an authenticated
-- endpoint which rechecks ownership and exact branch eligibility internally.
ALTER FUNCTION public.list_my_available_discipleship_courses(uuid,text) OWNER TO postgres;
ALTER FUNCTION public.get_my_discipleship_course(uuid) OWNER TO postgres;
ALTER FUNCTION public.get_my_discipleship_learning(uuid) OWNER TO postgres;
ALTER FUNCTION public.enrol_myself_in_discipleship_course(uuid) OWNER TO postgres;
ALTER FUNCTION public.record_my_discipleship_lesson_progress(uuid,text,text) OWNER TO postgres;
ALTER FUNCTION public.withdraw_my_discipleship_enrolment(uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.list_my_available_discipleship_courses(uuid,text)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.get_my_discipleship_course(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.get_my_discipleship_learning(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.enrol_myself_in_discipleship_course(uuid)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.record_my_discipleship_lesson_progress(uuid,text,text)
    FROM PUBLIC, anon, service_role;
REVOKE ALL ON FUNCTION public.withdraw_my_discipleship_enrolment(uuid)
    FROM PUBLIC, anon, service_role;

GRANT EXECUTE ON FUNCTION public.list_my_available_discipleship_courses(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_discipleship_course(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_discipleship_learning(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.enrol_myself_in_discipleship_course(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.record_my_discipleship_lesson_progress(uuid,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.withdraw_my_discipleship_enrolment(uuid) TO authenticated;

COMMENT ON FUNCTION public.list_my_available_discipleship_courses(uuid,text) IS
    'P4.1 member course catalogue, limited to the caller''s exact active branch and subscription entitlement; includes only public course metadata and the caller''s own enrolment state.';
COMMENT ON FUNCTION public.get_my_discipleship_course(uuid) IS
    'P4.1 returns a published course or the caller''s existing active/completed course in their current eligible branch, including only their own lesson progress.';
COMMENT ON FUNCTION public.get_my_discipleship_learning(uuid) IS
    'P4.1 returns only the caller''s own enrolments and progress for one exact eligible branch.';
COMMENT ON FUNCTION public.enrol_myself_in_discipleship_course(uuid) IS
    'P4.1 voluntary self-enrolment into a published course in the caller''s exact active and entitled branch. Idempotent per publication and learner.';
COMMENT ON FUNCTION public.record_my_discipleship_lesson_progress(uuid,text,text) IS
    'P4.1 idempotent learner-owned lesson start/completion. Validates the lesson key against the immutable course version and automatically completes the enrolment when every lesson is complete.';
COMMENT ON FUNCTION public.withdraw_my_discipleship_enrolment(uuid) IS
    'P4.1 allows a learner to withdraw only their own active enrolment; course completions remain intact.';

COMMIT;
