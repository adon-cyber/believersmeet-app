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
    v_assignment_status text;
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

    -- User 3 is the legacy fixture's active pastor profile but begins
    -- blocked. Clear only this disposable test profile's block so it becomes
    -- a valid third member for independent Branch Admin review coverage.
    UPDATE public.profiles
       SET is_blocked = false
     WHERE id = '20000000-0000-4000-8000-000000000003';

    -- Create exact-branch Branch Admin test authority. User 1 is the
    -- organization owner; the P3.1 lifecycle RPC delegates Branch Admin to
    -- users 2 and 3 after their current branch eligibility is checked.
    IF NOT private.discipleship_user_is_eligible_branch_member(
        '20000000-0000-4000-8000-000000000003', v_org_id,
        '10000000-0000-4000-8000-000000000001'
    ) THEN
        RAISE EXCEPTION 'P4.3-S test reviewer 3 is not an eligible member of the exact test branch.';
    END IF;

    INSERT INTO public.branch_role_assignments (
        organization_id, church_id, user_id, role_code,
        assignment_status, assignment_source, granted_by, grant_reason
    )
    VALUES (
        v_org_id, '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000001', 'branch_admin',
        'active', 'administrator_assignment',
        '20000000-0000-4000-8000-000000000002',
        'P4.3-S disposable test Branch Admin for the organization owner account.'
    )
    ON CONFLICT DO NOTHING;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );
    PERFORM public.manage_my_branch_role_assignment(
        v_org_id, '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000002',
        'branch_admin', 'grant',
        'P4.3-S test delegation of exact-branch Branch Admin verification authority.'
    );
    PERFORM public.manage_my_branch_role_assignment(
        v_org_id, '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000003',
        'branch_admin', 'grant',
        'P4.3-S test delegation of a second independent Branch Admin reviewer.'
    );

    IF NOT private.discipleship_user_is_branch_admin(
           '20000000-0000-4000-8000-000000000001', v_org_id,
           '10000000-0000-4000-8000-000000000001'
       )
       OR NOT private.discipleship_user_is_branch_admin(
           '20000000-0000-4000-8000-000000000002', v_org_id,
           '10000000-0000-4000-8000-000000000001'
       )
       OR NOT private.discipleship_user_is_branch_admin(
           '20000000-0000-4000-8000-000000000003', v_org_id,
           '10000000-0000-4000-8000-000000000001'
       ) THEN
        RAISE EXCEPTION 'P4.3-S test Branch Admin lifecycle did not establish the three distinct exact-branch reviewers.';
    END IF;

    -- A member needs two different active Branch Admins. The owner account
    -- (user 1) is first verified by coordinator/member 2 and admin 3.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );
    v_result := public.record_my_discipleship_adult_attestation(
        '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000001'
    );
    IF v_result->>'status' <> 'pending_second_attestation' THEN
        RAISE EXCEPTION 'P4.3-S first active Branch Admin attestation did not remain pending.';
    END IF;

    -- A first reviewer who loses their Branch Admin assignment before
    -- approval must not count as one of the two active reviewers.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );
    PERFORM public.manage_my_branch_role_assignment(
        v_org_id, '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000002',
        'branch_admin', 'revoke',
        'P4.3-S test removal of the first reviewer before the second approval.'
    );

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000003',
        false
    );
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
        RAISE EXCEPTION 'P4.3-S accepted a first attestation from a reviewer who no longer holds active Branch Admin authority.';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );
    PERFORM public.manage_my_branch_role_assignment(
        v_org_id, '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000002',
        'branch_admin', 'grant',
        'P4.3-S test restore of a currently active first reviewer.'
    );

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000003',
        false
    );
    v_result := public.record_my_discipleship_adult_attestation(
        '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000001'
    );
    IF v_result->>'status' <> 'verified' THEN
        RAISE EXCEPTION 'P4.3-S second, different currently active Branch Admin attestation did not verify the adult member.';
    END IF;

    -- A second learner is verified by owner 1 and reviewer 3; a learner
    -- cannot attest to their own adult status.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );
    v_result := public.record_my_discipleship_adult_attestation(
        '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000002'
    );
    IF v_result->>'status' <> 'pending_second_attestation' THEN
        RAISE EXCEPTION 'P4.3-S learner first attestation did not remain pending.';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000003',
        false
    );
    v_result := public.record_my_discipleship_adult_attestation(
        '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000002'
    );
    IF v_result->>'status' <> 'verified' THEN
        RAISE EXCEPTION 'P4.3-S second independent Branch Admin did not verify the learner.';
    END IF;

    IF NOT private.discipleship_user_is_verified_adult(
           '20000000-0000-4000-8000-000000000002', v_org_id,
           '10000000-0000-4000-8000-000000000001'
       )
       OR NOT private.discipleship_user_is_verified_adult(
           '20000000-0000-4000-8000-000000000001', v_org_id,
           '10000000-0000-4000-8000-000000000001'
       ) THEN
        RAISE EXCEPTION 'P4.3-S did not recognize adult eligibility completed through two independent Branch Admin RPC calls.';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );

    -- Both assessment and certificate eligibility read paths now work only
    -- after the test-only verified-adult records have been installed.
    PERFORM public.list_my_discipleship_assessments(
        '10000000-0000-4000-8000-000000000001'
    );
    PERFORM public.list_my_discipleship_certificate_eligibility(
        '10000000-0000-4000-8000-000000000001'
    );

    -- Course certificate issue/replacement is new credential creation; the
    -- C-chain fixture may already contain a replaced certificate. Do not
    -- reissue it here. The learner wallet must still preserve their history.
    v_result := public.list_my_discipleship_certificates();
    IF pg_catalog.jsonb_array_length(v_result) < 1 THEN
        RAISE EXCEPTION 'P4.3-S hid the learner''s existing certificate history.';
    END IF;

    -- Establish a real active mentorship using two verified adults:
    -- Branch Admin 3 proposes; the mentor accepts; the learner consents.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000003',
        false
    );
    v_result := public.propose_my_discipleship_mentorship(
        '10000000-0000-4000-8000-000000000001',
        v_publication_id,
        '20000000-0000-4000-8000-000000000002',
        '20000000-0000-4000-8000-000000000001',
        'P4.3-S runtime fixture for safeguarding-triggered mentorship closure.'
    );
    v_assignment_id := (v_result->>'assignment_id')::uuid;
    IF v_result->>'status' <> 'proposed' OR v_assignment_id IS NULL THEN
        RAISE EXCEPTION 'P4.3-S could not create test mentorship while both participants had verified adult eligibility.';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );
    v_result := public.accept_my_discipleship_mentorship(v_assignment_id);
    IF v_result->>'status' <> 'mentor_accepted' THEN
        RAISE EXCEPTION 'P4.3-S test mentor could not accept the eligible mentorship proposal.';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );
    v_result := public.grant_my_discipleship_mentorship_consent(
        v_assignment_id, ARRAY['course_summary', 'lesson_progress_summary']::text[]
    );
    IF v_result->>'status' <> 'active'
       OR NOT private.discipleship_user_can_view_mentored_learner(
            '20000000-0000-4000-8000-000000000001', v_assignment_id
       ) THEN
        RAISE EXCEPTION 'P4.3-S test mentorship did not become accessible after acceptance and explicit learner consent.';
    END IF;

    -- Return to Branch Admin 1 for the revocation test below.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );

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

    SELECT assignment.assignment_status
      INTO v_assignment_status
      FROM private.discipleship_mentor_assignments AS assignment
     WHERE assignment.id = v_assignment_id;
    IF v_assignment_status <> 'ended' THEN
        RAISE EXCEPTION 'P4.3-S did not formally end open mentorship after adult eligibility revocation.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM private.discipleship_mentor_consent_events AS consent
         WHERE consent.assignment_id = v_assignment_id
           AND consent.event_type = 'revoked'
           AND consent.scopes = ARRAY[]::text[]
           AND consent.reason = 'Adult eligibility verification revoked.'
    ) THEN
        RAISE EXCEPTION 'P4.3-S did not append the mentorship consent revocation event.';
    END IF;

    IF private.discipleship_user_can_view_mentored_learner(
        '20000000-0000-4000-8000-000000000001', v_assignment_id
    ) THEN
        RAISE EXCEPTION 'P4.3-S retained mentor learner-data access after adult verification revocation.';
    END IF;

    -- The learner and Branch Admin must retain the ended assignment in their
    -- audit history, but the former mentor must no longer receive learner data.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );
    v_result := public.list_my_discipleship_mentorships(
        '10000000-0000-4000-8000-000000000001'
    );
    IF NOT (v_result @> pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object(
            'assignment_id', v_assignment_id,
            'assignment_status', 'ended'
        )
    )) THEN
        RAISE EXCEPTION 'P4.3-S hid the learner''s ended mentorship history after adult verification revocation.';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );
    v_result := public.list_my_discipleship_mentor_admin_workspace(
        '10000000-0000-4000-8000-000000000001'
    );
    IF NOT (v_result->'assignments' @> pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object(
            'assignment_id', v_assignment_id,
            'assignment_status', 'ended',
            'has_current_eligibility', false
        )
    )) THEN
        RAISE EXCEPTION 'P4.3-S hid ended mentorship or current safeguarding status from the Branch Admin workspace.';
    END IF;

    v_result := public.list_my_discipleship_mentored_learners(
        '10000000-0000-4000-8000-000000000001'
    );
    IF v_result <> '[]'::jsonb THEN
        RAISE EXCEPTION 'P4.3-S continued to expose ended mentorship learner data to the former mentor.';
    END IF;

    -- Re-run the learner's own read as the revoked account, not as the
    -- Branch Admin who performed the revocation.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );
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

    -- Revoking current adult eligibility must not erase or hide historical
    -- certificates already issued while the adult decision was valid.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );
    v_result := public.list_my_discipleship_certificates();
    IF pg_catalog.jsonb_array_length(v_result) < 1 THEN
        RAISE EXCEPTION 'P4.3-S removed existing certificate history after adult eligibility revocation.';
    END IF;
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );

    -- Re-verification requires a new first attestation. The same Branch Admin
    -- cannot complete the second attestation on their own.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );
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

    -- The second, different Branch Admin can complete the fresh review cycle.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000003',
        false
    );
    v_result := public.record_my_discipleship_adult_attestation(
        '10000000-0000-4000-8000-000000000001',
        '20000000-0000-4000-8000-000000000002'
    );
    IF v_result->>'status' <> 'verified'
       OR NOT private.discipleship_user_is_verified_adult(
            '20000000-0000-4000-8000-000000000002', v_org_id,
            '10000000-0000-4000-8000-000000000001'
       ) THEN
        RAISE EXCEPTION 'P4.3-S did not complete fresh two-person re-verification.';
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
