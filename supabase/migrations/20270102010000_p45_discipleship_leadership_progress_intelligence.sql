-- P4.5: branch-scoped leadership intelligence for discipleship pathways.
-- Aggregate-only reporting. Groups below ten eligible learners are suppressed.
-- Candidate only; do not apply to Staging or Production before release approval.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '120s';

DO $p45_preflight$
BEGIN
    IF to_regclass('private.discipleship_pathway_branch_publications') IS NULL
       OR to_regclass('private.discipleship_pathway_branch_publication_items') IS NULL
       OR to_regclass('private.discipleship_pathway_enrolments') IS NULL
       OR to_regclass('private.discipleship_pathways') IS NULL
       OR to_regclass('private.discipleship_pathway_versions') IS NULL
       OR to_regprocedure('private.discipleship_user_can_manage_branch(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('private.discipleship_user_is_eligible_branch_member(uuid,uuid,uuid)') IS NULL
       OR to_regprocedure('private.discipleship_pathway_course_completion_met(uuid,uuid)') IS NULL THEN
        RAISE EXCEPTION 'P4.5 requires the complete P4.4 Discipleship Pathways foundation.';
    END IF;
END;
$p45_preflight$;

CREATE OR REPLACE FUNCTION public.get_my_discipleship_pathway_progress_report(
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
    v_generated_at timestamptz := pg_catalog.statement_timestamp();
    v_window_start timestamptz := pg_catalog.statement_timestamp() - interval '90 days';
    v_result jsonb;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Sign in and select an active branch to view pathway progress intelligence.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.organization_id
      INTO v_organization_id
      FROM public.church_organization_branches AS branch
     WHERE branch.church_id = p_church_id
       AND branch.branch_status = 'approved';

    IF v_organization_id IS NULL THEN
        RAISE EXCEPTION 'The selected branch is not currently approved.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT private.discipleship_user_can_manage_branch(
        v_actor_id, v_organization_id, p_church_id
    ) THEN
        RAISE EXCEPTION 'Only an active Branch Admin or Discipleship Coordinator may view pathway progress intelligence for this branch.'
            USING ERRCODE = '42501';
    END IF;

    WITH eligible_pathway_enrolments AS MATERIALIZED (
        SELECT
            enrolment.id AS pathway_enrolment_id,
            enrolment.pathway_publication_id,
            enrolment.learner_user_id,
            enrolment.enrolment_status
        FROM private.discipleship_pathway_enrolments AS enrolment
        WHERE enrolment.organization_id = v_organization_id
          AND enrolment.church_id = p_church_id
          AND enrolment.enrolled_at >= v_window_start
          AND private.discipleship_user_is_eligible_branch_member(
                enrolment.learner_user_id, v_organization_id, p_church_id
          )
    ),
    pathway_metrics AS (
        SELECT
            publication.id AS pathway_publication_id,
            publication.pathway_id,
            publication.pathway_version_id,
            version.pathway_title,
            version.version_number,
            pg_catalog.count(DISTINCT eligible.learner_user_id)::integer AS eligible_learners,
            pg_catalog.count(DISTINCT eligible.learner_user_id)
                FILTER (WHERE eligible.enrolment_status = 'active')::integer AS active_learners,
            pg_catalog.count(DISTINCT eligible.learner_user_id)
                FILTER (WHERE eligible.enrolment_status = 'completed')::integer AS completed_learners
        FROM private.discipleship_pathway_branch_publications AS publication
        JOIN private.discipleship_pathway_versions AS version
          ON version.id = publication.pathway_version_id
         AND version.organization_id = publication.organization_id
         AND version.pathway_id = publication.pathway_id
        JOIN eligible_pathway_enrolments AS eligible
          ON eligible.pathway_publication_id = publication.id
        WHERE publication.organization_id = v_organization_id
          AND publication.church_id = p_church_id
        GROUP BY
            publication.id,
            publication.pathway_id,
            publication.pathway_version_id,
            version.pathway_title,
            version.version_number
    ),
    milestone_metrics AS (
        SELECT
            item.pathway_publication_id,
            item.step_number,
            item.milestone_title,
            pg_catalog.count(DISTINCT eligible.learner_user_id)::integer AS eligible_learners,
            pg_catalog.count(DISTINCT eligible.learner_user_id)
                FILTER (WHERE course_enrolment.id IS NOT NULL)::integer AS started_learners,
            pg_catalog.count(DISTINCT eligible.learner_user_id)
                FILTER (
                    WHERE private.discipleship_pathway_course_completion_met(
                        item.course_publication_id, eligible.learner_user_id
                    )
                )::integer AS completed_learners
        FROM private.discipleship_pathway_branch_publication_items AS item
        JOIN eligible_pathway_enrolments AS eligible
          ON eligible.pathway_publication_id = item.pathway_publication_id
        LEFT JOIN private.discipleship_enrolments AS course_enrolment
          ON course_enrolment.publication_id = item.course_publication_id
         AND course_enrolment.learner_user_id = eligible.learner_user_id
         AND course_enrolment.enrolment_status IN ('active', 'completed')
        GROUP BY item.pathway_publication_id, item.step_number, item.milestone_title
    ),
    pathway_rows AS (
        SELECT
            metric.pathway_title,
            metric.version_number,
            metric.pathway_publication_id,
            CASE
                WHEN metric.eligible_learners < 10 THEN
                    pg_catalog.jsonb_build_object(
                        'pathway_title', metric.pathway_title,
                        'version_number', metric.version_number,
                        'suppressed', true,
                        'minimum_eligible_learners', 10
                    )
                ELSE
                    pg_catalog.jsonb_build_object(
                        'pathway_title', metric.pathway_title,
                        'version_number', metric.version_number,
                        'suppressed', false,
                        'minimum_eligible_learners', 10,
                        'eligible_learners', metric.eligible_learners,
                        'active_learners', metric.active_learners,
                        'completed_learners', metric.completed_learners,
                        'completion_rate_percentage',
                            pg_catalog.round(
                                metric.completed_learners::numeric * 100
                                / NULLIF(metric.eligible_learners, 0),
                                1
                            ),
                        'milestones', COALESCE((
                            SELECT pg_catalog.jsonb_agg(
                                pg_catalog.jsonb_build_object(
                                    'step_number', milestone.step_number,
                                    'milestone_title', milestone.milestone_title,
                                    'eligible_learners', milestone.eligible_learners,
                                    'started_learners', milestone.started_learners,
                                    'completed_learners', milestone.completed_learners,
                                    'completion_rate_percentage',
                                        pg_catalog.round(
                                            milestone.completed_learners::numeric * 100
                                            / NULLIF(milestone.eligible_learners, 0),
                                            1
                                        )
                                )
                                ORDER BY milestone.step_number
                            )
                            FROM milestone_metrics AS milestone
                            WHERE milestone.pathway_publication_id = metric.pathway_publication_id
                        ), '[]'::jsonb)
                    )
            END AS report_row
        FROM pathway_metrics AS metric
    )
    SELECT pg_catalog.jsonb_build_object(
        'report_type', 'branch_pathway_progress',
        'report_window_days', 90,
        'window_started_at', v_window_start,
        'generated_at', v_generated_at,
        'minimum_eligible_learners', 10,
        'privacy_notice', 'Only aggregate pathway and milestone progress for groups of at least ten currently eligible learners is shown. Individual learner records are not included.',
        'pathways', COALESCE(
            pg_catalog.jsonb_agg(
                pathway.report_row
                ORDER BY pathway.pathway_title, pathway.version_number DESC
            ),
            '[]'::jsonb
        )
    )
      INTO v_result
      FROM pathway_rows AS pathway;

    RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_my_discipleship_pathway_progress_report(uuid)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_my_discipleship_pathway_progress_report(uuid)
    TO authenticated;

COMMENT ON FUNCTION public.get_my_discipleship_pathway_progress_report(uuid) IS
    'Branch-manager-only aggregate pathway progress for the trailing 90 days. Suppresses pathway groups below ten currently eligible learners and never returns learner identities or individual records.';

COMMIT;

SELECT 'P4.5 Discipleship Leadership Progress Intelligence migration applied.' AS result;
