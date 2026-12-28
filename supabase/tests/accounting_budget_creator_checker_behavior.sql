-- Disposable PostgreSQL 17 runtime contract — budget maker/checker guard.
-- Run only after the canonical V4 migration replay, as postgres.
-- Uses synthetic identities and a synthetic church. The entire fixture rolls back.
-- NEVER run against Staging or Production.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';

DO $fixture_safety$
BEGIN
    IF CURRENT_USER <> 'postgres' THEN
        RAISE EXCEPTION 'Budget maker-checker fixture must run as postgres in disposable CI';
    END IF;

    IF pg_catalog.to_regprocedure('public.accounting_guard_budget_review_separation()') IS NULL
       OR NOT EXISTS (
           SELECT 1
             FROM pg_catalog.pg_trigger
            WHERE tgrelid = 'public.accounting_budgets'::regclass
              AND tgname = 'accounting_budgets_independent_review_guard'
              AND NOT tgisinternal
       ) THEN
        RAISE EXCEPTION 'Budget independent-review trigger is missing from the canonical replay';
    END IF;

    IF EXISTS (
        SELECT 1 FROM auth.users
         WHERE id IN (
            '10000000-0000-4000-8000-000000000901'::uuid,
            '10000000-0000-4000-8000-000000000902'::uuid,
            '10000000-0000-4000-8000-000000000903'::uuid
         )
    ) OR EXISTS (
        SELECT 1 FROM public.churches
         WHERE id = '10000000-0000-4000-8000-000000000904'::uuid
            OR join_code = 'BUDGETGUARD2030'
    ) OR EXISTS (
        SELECT 1 FROM public.accounting_budgets
         WHERE id = '10000000-0000-4000-8000-000000000905'::uuid
            OR budget_code = 'BUD-MAKER-CHECKER-2030'
    ) THEN
        RAISE EXCEPTION 'Budget maker-checker fixture IDs already exist; refusing to overwrite data';
    END IF;
END;
$fixture_safety$;

-- Use the real Auth user trigger to create synthetic member profiles.
INSERT INTO auth.users (
    instance_id, id, aud, role, email, encrypted_password,
    email_confirmed_at, raw_app_meta_data, raw_user_meta_data
) VALUES
    (NULL, '10000000-0000-4000-8000-000000000901', 'authenticated', 'authenticated',
     'budget-guard-creator@example.invalid', '', pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::jsonb, '{"full_name":"Budget Guard Creator"}'::jsonb),
    (NULL, '10000000-0000-4000-8000-000000000902', 'authenticated', 'authenticated',
     'budget-guard-submitter@example.invalid', '', pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::jsonb, '{"full_name":"Budget Guard Submitter"}'::jsonb),
    (NULL, '10000000-0000-4000-8000-000000000903', 'authenticated', 'authenticated',
     'budget-guard-reviewer@example.invalid', '', pg_catalog.now(),
     '{"provider":"email","providers":["email"]}'::jsonb, '{"full_name":"Budget Guard Reviewer"}'::jsonb);

DO $auth_profiles$
BEGIN
    IF EXISTS (
        SELECT fixture.id
          FROM (VALUES
            ('10000000-0000-4000-8000-000000000901'::uuid),
            ('10000000-0000-4000-8000-000000000902'::uuid),
            ('10000000-0000-4000-8000-000000000903'::uuid)
          ) AS fixture(id)
          LEFT JOIN public.profiles p ON p.id = fixture.id
         WHERE p.id IS NULL
            OR p.role IS DISTINCT FROM 'member'
            OR p.status IS DISTINCT FROM 'active'
            OR p.is_blocked IS DISTINCT FROM false
    ) THEN
        RAISE EXCEPTION 'Auth user trigger did not create the expected active budget test profiles';
    END IF;
END;
$auth_profiles$;

INSERT INTO public.churches (
    id, name, join_code, status, applicant_user_id, location, address
) VALUES (
    '10000000-0000-4000-8000-000000000904',
    'Disposable Budget Maker Checker Church',
    'BUDGETGUARD2030',
    'approved',
    '10000000-0000-4000-8000-000000000901',
    'CI fixture',
    'Disposable PostgreSQL 17 only'
);
 
-- Budget create/submit/review actions run under the real entitlement gate.
INSERT INTO public.church_subscriptions (
    church_id,status,trial_starts_at,trial_ends_at,currency
) VALUES (
    '10000000-0000-4000-8000-000000000904'::uuid,
    'trial',
    pg_catalog.clock_timestamp() - INTERVAL '1 day',
    pg_catalog.clock_timestamp() + INTERVAL '30 days',
    'UGX'
);


INSERT INTO public.accounting_budgets (
    id, church_id, budget_code, budget_name,
    fiscal_year_start, fiscal_year_end, functional_currency,
    revision_number, parent_budget_id, status,
    created_by, submitted_by, submitted_at
) VALUES (
    '10000000-0000-4000-8000-000000000905',
    '10000000-0000-4000-8000-000000000904',
    'BUD-MAKER-CHECKER-2030',
    'Disposable Budget Maker Checker Contract',
    DATE '2030-01-01',
    DATE '2030-12-31',
    'UGX',
    1,
    NULL,
    'submitted',
    '10000000-0000-4000-8000-000000000901',
    '10000000-0000-4000-8000-000000000902',
    pg_catalog.clock_timestamp()
);

DO $budget_guard_contract$
DECLARE
    v_budget_id constant uuid := '10000000-0000-4000-8000-000000000905';
    v_creator constant uuid := '10000000-0000-4000-8000-000000000901';
    v_submitter constant uuid := '10000000-0000-4000-8000-000000000902';
    v_reviewer constant uuid := '10000000-0000-4000-8000-000000000903';
    v_actor uuid;
    v_target_status text;
    v_expected_message text;
    v_denied boolean;
    v_message text;
    v_status text;
    v_denial_count integer := 0;
    v_allowed_count integer := 0;
BEGIN
    -- Both the original creator and the later submitter must be blocked from
    -- all three independent review decisions, even when they hold multiple roles.
    FOREACH v_actor IN ARRAY ARRAY[v_creator, v_submitter] LOOP
        IF v_actor = v_creator THEN
            v_expected_message := 'original budget creator';
        ELSE
            v_expected_message := 'budget submitter';
        END IF;

        FOREACH v_target_status IN ARRAY ARRAY['approved', 'returned', 'rejected'] LOOP
            PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_actor::text, true);
            PERFORM pg_catalog.set_config(
                'request.jwt.claims',
                pg_catalog.jsonb_build_object('sub', v_actor, 'role', 'authenticated')::text,
                true
            );

            v_denied := false;
            v_message := NULL;
            BEGIN
                UPDATE public.accounting_budgets
                   SET status = v_target_status
                 WHERE id = v_budget_id;
            EXCEPTION WHEN SQLSTATE '42501' THEN
                v_denied := true;
                GET STACKED DIAGNOSTICS v_message = MESSAGE_TEXT;
            END;

            IF NOT v_denied THEN
                RAISE EXCEPTION '% was incorrectly allowed to set budget status to %',
                    v_expected_message, v_target_status;
            END IF;

            IF pg_catalog.strpos(pg_catalog.lower(v_message), v_expected_message) = 0 THEN
                RAISE EXCEPTION 'Unexpected denial for % -> %: %',
                    v_expected_message, v_target_status, v_message;
            END IF;

            SELECT status INTO v_status
              FROM public.accounting_budgets
             WHERE id = v_budget_id;
            IF v_status IS DISTINCT FROM 'submitted' THEN
                RAISE EXCEPTION 'Denied % decision left the budget in status %',
                    v_target_status, v_status;
            END IF;

            v_denial_count := v_denial_count + 1;
        END LOOP;
    END LOOP;

    -- A different identity must not be rejected by the maker/checker trigger.
    -- Reset each transition inside this disposable transaction so all three
    -- independent outcomes are exercised against the same submitted fixture.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_reviewer::text, true);
    PERFORM pg_catalog.set_config(
        'request.jwt.claims',
        pg_catalog.jsonb_build_object('sub', v_reviewer, 'role', 'authenticated')::text,
        true
    );

    FOREACH v_target_status IN ARRAY ARRAY['approved', 'returned', 'rejected'] LOOP
        UPDATE public.accounting_budgets
           SET status = v_target_status,
               approved_by = CASE WHEN v_target_status = 'approved' THEN v_reviewer ELSE NULL END,
               approved_at = CASE WHEN v_target_status = 'approved' THEN pg_catalog.clock_timestamp() ELSE NULL END
         WHERE id = v_budget_id;

        SELECT status INTO v_status
          FROM public.accounting_budgets
         WHERE id = v_budget_id;
        IF v_status IS DISTINCT FROM v_target_status THEN
            RAISE EXCEPTION 'Independent reviewer could not set budget status to %', v_target_status;
        END IF;

        UPDATE public.accounting_budgets
           SET status = 'submitted',
               approved_by = NULL,
               approved_at = NULL
         WHERE id = v_budget_id;

        v_allowed_count := v_allowed_count + 1;
    END LOOP;

    IF v_denial_count <> 6 OR v_allowed_count <> 3 THEN
        RAISE EXCEPTION 'Unexpected budget maker-checker case counts: denied %, independent allowed %',
            v_denial_count, v_allowed_count;
    END IF;

    RAISE NOTICE 'Budget maker-checker runtime contract passed: 6 creator/submitter denials and 3 independent review transitions.';
END;
$budget_guard_contract$;

ROLLBACK;
