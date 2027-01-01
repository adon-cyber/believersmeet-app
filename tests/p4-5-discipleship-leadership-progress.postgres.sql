\set ON_ERROR_STOP on
\ir p4-4-discipleship-pathways.postgres.sql
\ir ../supabase/migrations/20270102010000_p45_discipleship_leadership_progress_intelligence.sql

DO $p45_progress_intelligence$
DECLARE
    v_result jsonb;
    v_pathway jsonb;
    v_rejected boolean := false;
BEGIN
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );

    v_result := public.get_my_discipleship_pathway_progress_report(
        '10000000-0000-4000-8000-000000000001'
    );

    SELECT item.value INTO v_pathway
      FROM pg_catalog.jsonb_array_elements(v_result->'pathways') AS item(value)
     WHERE item.value->>'pathway_title' = 'A Journey of Discipleship';

    IF v_result->>'report_type' <> 'branch_pathway_progress'
       OR v_result->>'report_window_days' <> '90'
       OR v_result->>'minimum_eligible_learners' <> '10'
       OR v_pathway IS NULL
       OR v_pathway->>'suppressed' <> 'true'
       OR v_pathway->>'minimum_eligible_learners' <> '10'
       OR v_pathway ? 'eligible_learners'
       OR v_pathway ? 'active_learners'
       OR v_pathway ? 'completed_learners'
       OR v_pathway ? 'completion_rate_percentage'
       OR v_pathway ? 'milestones' THEN
        RAISE EXCEPTION 'P4.5 failed to suppress pathway progress counts for a cohort below ten eligible learners.';
    END IF;

    IF v_result::text LIKE '%20000000-0000-4000-8000-000000000002%'
       OR v_result::text LIKE '%learner_user_id%'
       OR v_result::text LIKE '%email%'
       OR v_result::text LIKE '%display_name%'
       OR v_result::text LIKE '%selected_option_key%'
       OR v_result::text LIKE '%prayer_request%'
       OR v_result::text LIKE '%mentor_assignment%' THEN
        RAISE EXCEPTION 'P4.5 leadership report included member identity, contact, assessment answer or mentorship data.';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000003',
        false
    );

    BEGIN
        PERFORM public.get_my_discipleship_pathway_progress_report(
            '10000000-0000-4000-8000-000000000001'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;

    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.5 allowed a blocked or unauthorized account to view branch pathway progress intelligence.';
    END IF;

    IF has_function_privilege('anon', 'public.get_my_discipleship_pathway_progress_report(uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.get_my_discipleship_pathway_progress_report(uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'P4.5 reporting RPC grants are not least-privilege.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', false);
END;
$p45_progress_intelligence$;

SELECT 'P4.5 Discipleship Leadership Progress Intelligence PostgreSQL 17 acceptance passed.' AS result;
