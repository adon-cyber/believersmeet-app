\set ON_ERROR_STOP on

-- P4.3-S replays the full M2 → P3 → P4.0–P4.3-C chain, then applies the
-- two-admin adult safeguarding layer in the disposable PostgreSQL 17 database.
\ir p4-3c-discipleship-certificates-verification.postgres.sql
\ir ../supabase/migrations/20270101235000_p43s_discipleship_adult_safeguarding.sql

DO $p43s_runtime$
DECLARE
    v_org_id uuid;
    v_publication_id uuid := '64200000-0000-4000-8000-000000000001';
    v_result jsonb;
    v_rejected boolean := false;
    v_assignment_id uuid;
    v_count integer;
BEGIN
    SELECT organization_id
      INTO v_org_id
      FROM public.church_organization_branches
     WHERE church_id = '10000000-0000-4000-8000-000000000001';

    IF v_org_id IS NULL THEN
        RAISE EXCEPTION 'P4.3-S test fixture is missing the approved primary branch.';
    END IF;

    -- Neither the learner nor mentor is automatically considered an adult
    -- merely because they have active membership or a coordinator role.
    IF private.discipleship_user_is_verified_adult(
           '20000000-0000-4000-8000-000000000002', v_org_id,
           '10000000-0000-4000-8000-000000000001'
       )
       OR private.discipleship_user_is_verified_adult(
           '20000000-0000-4000-8000-000000000001', v_org_id,
           '10000000-0000-4000-8000-000000000001'
       ) THEN
        RAISE EXCEPTION 'P4.3-S incorrectly trusted membership or existing roles as adult verification.';
    END IF;

    -- A Discipleship Coordinator is not a Branch Admin and cannot view or
    -- administer the sensitive safeguarding register.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );

    v_rejected := false;
    BEGIN
        PERFORM public.list_my_discipleship_adult_verification_workspace(
            '10000000-0000-4000-8000-000000000001'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-S allowed a Discipleship Coordinator to access the Branch Admin safeguarding register.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.record_my_discipleship_adult_attestation(
            '10000000-0000-4000-8000-000000000001',
            '20000000-0000-4000-8000-000000000001'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-S allowed a coordinator without Branch Admin authority to attest adult eligibility.';
    END IF;

    -- The learner cannot open assessment content or certificate eligibility
    -- until a verified-adult decision exists for this exact branch.
    v_rejected := false;
    BEGIN
        PERFORM public.list_my_discipleship_assessments(
            '10000000-0000-4000-8000-000000000001'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-S allowed an unverified learner to read assessment catalogue data.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.list_my_discipleship_certificate_eligibility(
            '10000000-0000-4000-8000-000000000001'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-S allowed an unverified learner to access certificate eligibility.';
    END IF;

    -- Private write paths independently enforce the same rule, even if an
    -- internal caller attempts to bypass the public RPC layer.
    v_rejected := false;
    BEGIN
        INSERT INTO private.discipleship_mentor_assignments (
            organization_id, church_id, publication_id,
            learner_user_id, mentor_user_id, proposed_by, proposal_reason
        )
        VALUES (
            v_org_id, '10000000-0000-4000-8000-000000000001',
            v_publication_id,
            '20000000-0000-4000-8000-000000000002',
            '20000000-0000-4000-8000-000000000001',
            '20000000-0000-4000-8000-000000000002',
            'A direct private write must not bypass the adult verification gate.'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-S allowed a private mentorship insert without verified adult eligibility.';
    END IF;

    -- Seed only the minimal two-attestation outcome for both test participants.
    -- This uses the privileged CI database owner to isolate downstream gates;
    -- the live attestation RPC is separately tested for exact Branch Admin
    -- authorization, self-attestation rejection and distinct reviewer logic.
    INSERT INTO private.discipleship_adult_eligibility (
        organization_id, church_id, user_id, verification_status,
        first_attested_by, first_attested_at,
        second_attested_by, second_attested_at, verified_at
    )
    VALUES
    (
        v_org_id, '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000002', 'verified',
        '20000000-0000-4000-8000-000000000001', pg_catalog.statement_timestamp(),
        '20000000-0000-4000-8000-000000000003', pg_catalog.statement_timestamp(),
        pg_catalog.statement_timestamp()
    ),
    (
        v_org_id, '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000001', 'verified',
        '20000000-0000-4000-8000-000000000002', pg_catalog.statement_timestamp(),
        '20000000-0000-4000-8000-000000000003', pg_catalog.statement_timestamp(),
        pg_catalog.statement_timestamp()
    );

    IF NOT private.discipleship_user_is_verified_adult(
           '20000000-0000-4000-8000-000000000002', v_org_id,
           '10000000-0000-4000-8000-000000000001'
       )
       OR NOT private.discipleship_user_is_verified_adult(
           '20000000-0000-4000-8000-000000000001', v_org_id,
           '10000000-0000-4000-8000-000000000001'
       ) THEN
        RAISE EXCEPTION 'P4.3-S did not recognize a completed two-reviewer adult eligibility record.';
    END IF;

    -- Both assessment and certificate eligibility read paths now work only
    -- after the test-only verified-adult records have been installed.
    PERFORM public.list_my_discipleship_assessments(
        '10000000-0000-4000-8000-000000000001'
    );
    PERFORM public.list_my_discipleship_certificate_eligibility(
        '10000000-0000-4000-8000-000000000001'
    );

    -- The issued certificate from the P4.3-C replay remains in the member's
    -- wallet after adult status changes; verification describes a completed
    -- qualification and is not retroactively invalidated by later revocation.
    v_result := public.issue_my_discipleship_certificate(
        (SELECT enrolment.id
           FROM private.discipleship_enrolments AS enrolment
          WHERE enrolment.publication_id = v_publication_id
            AND enrolment.learner_user_id = '20000000-0000-4000-8000-000000000002'
            AND enrolment.enrolment_status = 'completed'
          ORDER BY enrolment.enrolled_at DESC, enrolment.id DESC
          LIMIT 1)
    );
    IF v_result->>'status' <> 'already_issued' THEN
        RAISE EXCEPTION 'P4.3-S broke access to an existing issued certificate after successful adult eligibility.';
    END IF;

    -- Give user 1 the explicit Branch Admin capability in the disposable
    -- fixture so revocation authorization and immediate gate closure can be
    -- exercised end-to-end. Production role changes remain outside this test.
    INSERT INTO public.branch_role_assignments (
        organization_id, church_id, user_id, role_code,
        assignment_status, assignment_source, granted_by, grant_reason
    )
    VALUES (
        v_org_id, '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000001', 'branch_admin',
        'active', 'administrator_assignment',
        '20000000-0000-4000-8000-000000000002',
        'P4.3-S disposable integration fixture for branch adult eligibility revocation.'
    )
    ON CONFLICT DO NOTHING;

    IF NOT private.discipleship_user_is_branch_admin(
        '20000000-0000-4000-8000-000000000001', v_org_id,
        '10000000-0000-4000-8000-000000000001'
    ) THEN
        RAISE EXCEPTION 'P4.3-S test Branch Admin role was not recognized.';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );

    v_result := public.revoke_my_discipleship_adult_verification(
        '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000002',
        'member_ineligible'
    );
    IF v_result->>'status' <> 'revoked' THEN
        RAISE EXCEPTION 'P4.3-S Branch Admin could not revoke adult eligibility.';
    END IF;

    IF private.discipleship_user_is_verified_adult(
        '20000000-0000-4000-8000-000000000002', v_org_id,
        '10000000-0000-4000-8000-000000000001'
    ) THEN
        RAISE EXCEPTION 'P4.3-S did not immediately deactivate the revoked adult eligibility decision.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.list_my_discipleship_assessments(
            '10000000-0000-4000-8000-000000000001'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-S allowed assessment access after adult eligibility revocation.';
    END IF;

    -- Re-verification requires a new first attestation. The same Branch Admin
    -- cannot complete the second attestation on their own.
    v_result := public.record_my_discipleship_adult_attestation(
        '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000002'
    );
    IF v_result->>'status' <> 'pending_second_attestation' THEN
        RAISE EXCEPTION 'P4.3-S revocation did not permit a fresh two-person re-verification cycle.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.record_my_discipleship_adult_attestation(
            '10000000-0000-4000-8000-000000000001',
            '20000000-0000-4000-8000-000000000002'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-S allowed the same Branch Admin to submit both attestations.';
    END IF;

    SELECT pg_catalog.count(*)::integer
      INTO v_count
      FROM private.discipleship_adult_eligibility_events AS event
     WHERE event.organization_id = v_org_id
       AND event.church_id = '10000000-0000-4000-8000-000000000001'
       AND event.user_id = '20000000-0000-4000-8000-000000000002';

    IF v_count < 2 THEN
        RAISE EXCEPTION 'P4.3-S did not preserve append-only adult eligibility event evidence.';
    END IF;

    -- Direct browser access to safeguarding records is never granted.
    IF has_table_privilege('anon', 'private.discipleship_adult_eligibility', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_adult_eligibility', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_adult_eligibility_events', 'INSERT')
       OR has_function_privilege('anon', 'public.record_my_discipleship_adult_attestation(uuid,uuid)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.revoke_my_discipleship_adult_verification(uuid,uuid,text)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.record_my_discipleship_adult_attestation(uuid,uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.list_my_discipleship_adult_verification_workspace(uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'P4.3-S safeguarding table or RPC privileges are incorrect.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', false);
END;
$p43s_runtime$;

SELECT 'P4.3-S two-admin adult eligibility safeguarding PostgreSQL 17 acceptance passed.' AS result;
