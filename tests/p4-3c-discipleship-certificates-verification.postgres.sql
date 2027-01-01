\set ON_ERROR_STOP on

-- P4.3-C replay: M2 → P3 → P4.0 → P4.1 → P4.2-A → P4.2-B → P4.3-A → P4.3-B → P4.3-C.
\ir p4-3b-discipleship-course-knowledge-assessments.postgres.sql
\ir ../supabase/migrations/20270101230000_p43c_discipleship_certificates_verification.sql

\ir ../supabase/migrations/20270101233000_p43_safeguarding_adult_eligibility.sql

-- P4.3 safeguarding test fixture: two distinct active Branch Admins must
-- attest for each member. User 3 is temporarily unblocked for this disposable
-- branch fixture and restored after the safeguarding assertions.
DO $p43_safeguarding_setup$
DECLARE
    v_org_id uuid;
    v_request_id uuid;
    v_result jsonb;
    v_rejected boolean := false;
    v_user1 uuid := '20000000-0000-4000-8000-000000000001';
    v_user2 uuid := '20000000-0000-4000-8000-000000000002';
    v_user3 uuid := '20000000-0000-4000-8000-000000000003';
    v_church_id uuid := '10000000-0000-4000-8000-000000000001';
BEGIN
    SELECT branch.organization_id INTO v_org_id
      FROM public.church_organization_branches AS branch
     WHERE branch.church_id = v_church_id;

    UPDATE public.profiles SET is_blocked = false WHERE id = v_user3;
    UPDATE public.organization_memberships
       SET profile_is_blocked_snapshot = false,
           profile_status_snapshot = 'active'
     WHERE organization_id = v_org_id AND user_id = v_user3;
    UPDATE public.branch_memberships
       SET profile_is_blocked_snapshot = false,
           profile_status_snapshot = 'active'
     WHERE organization_id = v_org_id
       AND church_id = v_church_id
       AND user_id = v_user3;

    IF NOT private.discipleship_user_is_eligible_branch_member(v_user1, v_org_id, v_church_id)
       OR NOT private.discipleship_user_is_eligible_branch_member(v_user2, v_org_id, v_church_id)
       OR NOT private.discipleship_user_is_eligible_branch_member(v_user3, v_org_id, v_church_id) THEN
        RAISE EXCEPTION 'P4.3 safeguarding fixture requires three current members of the exact branch.';
    END IF;

    -- These are trusted test fixtures only. Production assignments must use
    -- the P3.1 role lifecycle RPC; the review RPC still rechecks live status
    -- and exact-branch membership for every attestation.
    UPDATE public.branch_role_assignments
       SET assignment_status = 'active',
           revoked_at = NULL,
           revoked_by = NULL,
           revocation_reason = NULL
     WHERE organization_id = v_org_id
       AND church_id = v_church_id
       AND user_id IN (v_user1, v_user2, v_user3)
       AND role_code = 'branch_admin';

    INSERT INTO public.branch_role_assignments (
        organization_id, church_id, user_id, role_code, assignment_status,
        assignment_source, granted_by, grant_reason
    )
    SELECT v_org_id, v_church_id, fixture.user_id, 'branch_admin', 'active',
           'administrator_assignment', v_user1, 'P4.3 safeguarding acceptance fixture'
      FROM (VALUES (v_user1), (v_user2), (v_user3)) AS fixture(user_id)
     WHERE NOT EXISTS (
         SELECT 1
           FROM public.branch_role_assignments AS existing
          WHERE existing.organization_id = v_org_id
            AND existing.church_id = v_church_id
            AND existing.user_id = fixture.user_id
            AND existing.role_code = 'branch_admin'
            AND existing.assignment_status = 'active'
            AND existing.revoked_at IS NULL
     );

    -- Verify the actual P4.3-C learner before the existing certificate issue
    -- acceptance test. The first reviewer cannot approve their own attestation.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_user2::text, false);
    v_result := public.request_my_discipleship_adult_verification(v_church_id);
    v_request_id := (v_result->>'request_id')::uuid;
    IF v_result->>'status' <> 'pending_first_review' OR v_request_id IS NULL THEN
        RAISE EXCEPTION 'P4.3 safeguarding learner request was not created.';
    END IF;
    PERFORM pg_catalog.set_config('test.p43s_user2_request_id', v_request_id::text, false);

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_user1::text, false);
    v_result := public.review_my_discipleship_adult_verification(v_request_id, true);
    IF v_result->>'status' <> 'pending_second_review' THEN
        RAISE EXCEPTION 'P4.3 safeguarding first distinct Branch Admin attestation failed.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.review_my_discipleship_adult_verification(v_request_id, true);
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3 safeguarding allowed the first reviewer to perform the second attestation.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_user3::text, false);
    v_result := public.review_my_discipleship_adult_verification(v_request_id, true);
    IF v_result->>'status' <> 'verified'
       OR NOT private.discipleship_user_is_verified_adult_member(v_user2, v_org_id, v_church_id) THEN
        RAISE EXCEPTION 'P4.3 safeguarding did not verify adult eligibility after two distinct Branch Admin attestations.';
    END IF;

    -- Verify a second participant to exercise the positive mentorship path.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_user3::text, false);
    v_result := public.request_my_discipleship_adult_verification(v_church_id);
    v_request_id := (v_result->>'request_id')::uuid;
    PERFORM pg_catalog.set_config('test.p43s_user3_request_id', v_request_id::text, false);

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_user1::text, false);
    v_result := public.review_my_discipleship_adult_verification(v_request_id, true);
    IF v_result->>'status' <> 'pending_second_review' THEN
        RAISE EXCEPTION 'P4.3 safeguarding did not accept the first review for the second member.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_user2::text, false);
    v_result := public.review_my_discipleship_adult_verification(v_request_id, true);
    IF v_result->>'status' <> 'verified'
       OR NOT private.discipleship_user_is_verified_adult_member(v_user3, v_org_id, v_church_id) THEN
        RAISE EXCEPTION 'P4.3 safeguarding did not verify the second member with a different reviewer.';
    END IF;

    -- Keep user 3 as an ordinary, unblocked member during the certificate
    -- tests: the later non-manager denial must not depend on an age flag.
    UPDATE public.branch_role_assignments
       SET assignment_status = 'suspended'
     WHERE organization_id = v_org_id
       AND church_id = v_church_id
       AND user_id = v_user3
       AND role_code = 'branch_admin'
       AND assignment_status = 'active';

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', false);
END;
$p43_safeguarding_setup$;

DO $p43c_issuance$
DECLARE
    v_org_id uuid;
    v_publication_id uuid := '64200000-0000-4000-8000-000000000001';
    v_enrolment_id uuid;
    v_eligibility jsonb;
    v_eligibility_item jsonb;
    v_result jsonb;
    v_certificate_id uuid;
    v_token uuid;
    v_rejected boolean := false;
    v_count integer;
BEGIN
    SELECT branch.organization_id
      INTO v_org_id
      FROM public.church_organization_branches AS branch
     WHERE branch.church_id = '10000000-0000-4000-8000-000000000001';

    SELECT enrolment.id
      INTO v_enrolment_id
      FROM private.discipleship_enrolments AS enrolment
     WHERE enrolment.publication_id = v_publication_id
       AND enrolment.learner_user_id = '20000000-0000-4000-8000-000000000002'
       AND enrolment.enrolment_status = 'active'
     ORDER BY enrolment.enrolled_at DESC, enrolment.id DESC
     LIMIT 1;

    IF v_org_id IS NULL OR v_enrolment_id IS NULL THEN
        RAISE EXCEPTION 'P4.3-C fixture is missing its organization or learner enrolment.';
    END IF;

    -- User 2 is the exact-branch member and assigned Discipleship Coordinator.
    -- Complete the only required lesson; P4.1 atomically completes the course.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );

    v_result := public.complete_my_discipleship_lesson(
        v_enrolment_id,
        'lesson-cohort'
    );

    IF v_result->>'enrolment_status' <> 'completed'
       OR v_result->>'completed_lessons' <> '1'
       OR v_result->>'total_lessons' <> '1' THEN
        RAISE EXCEPTION 'P4.3-C test learner did not complete the exact course version and required lesson.';
    END IF;

    -- The P4.3-B fixture contains a required assessment. Its latest submitted
    -- attempt is the passing second attempt; issuance must honour that rule.
    v_eligibility := public.list_my_discipleship_certificate_eligibility(
        '10000000-0000-4000-8000-000000000001'
    );

    SELECT item.value
      INTO v_eligibility_item
      FROM pg_catalog.jsonb_array_elements(v_eligibility) AS item(value)
     WHERE item.value->>'enrolment_id' = v_enrolment_id::text;

    IF v_eligibility_item IS NULL
       OR v_eligibility_item->>'eligible' <> 'true'
       OR v_eligibility_item->>'assessment_required' <> 'true'
       OR v_eligibility_item->>'latest_assessment_passed' <> 'true'
       OR v_eligibility_item->>'certificate_status' IS NOT NULL THEN
        RAISE EXCEPTION 'P4.3-C did not correctly calculate course/assessment certificate eligibility.';
    END IF;

    -- Organization owners are not implicitly entitled to issue a learner's
    -- certificate. Issuance is self-only even for a broad organization role.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );

    v_rejected := false;
    BEGIN
        PERFORM public.issue_my_discipleship_certificate(v_enrolment_id);
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-C allowed an organization owner to issue a certificate for another learner.';
    END IF;

    -- The learner issues their own certificate after meeting every immutable
    -- lesson and assessment criterion.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );

    v_result := public.issue_my_discipleship_certificate(v_enrolment_id);
    v_certificate_id := (v_result->>'certificate_id')::uuid;
    v_token := (v_result->>'verification_token')::uuid;

    IF v_result->>'status' <> 'issued'
       OR v_certificate_id IS NULL
       OR v_token IS NULL
       OR v_certificate_id = v_token
       OR v_result->>'course_title' <> 'Learning Together'
       OR v_result->>'course_version_number' <> '1' THEN
        RAISE EXCEPTION 'P4.3-C did not issue a learner-owned certificate with an opaque verification token and exact course snapshot.';
    END IF;

    -- Issuance is idempotent: retries return the same certificate and token.
    v_result := public.issue_my_discipleship_certificate(v_enrolment_id);
    IF v_result->>'status' <> 'already_issued'
       OR (v_result->>'certificate_id')::uuid <> v_certificate_id
       OR (v_result->>'verification_token')::uuid <> v_token THEN
        RAISE EXCEPTION 'P4.3-C duplicate issue request created or returned a different certificate.';
    END IF;

    -- Current eligibility and learner history show the issued certificate;
    -- certificate details are visible only to its owner.
    v_eligibility := public.list_my_discipleship_certificate_eligibility(
        '10000000-0000-4000-8000-000000000001'
    );
    SELECT item.value INTO v_eligibility_item
      FROM pg_catalog.jsonb_array_elements(v_eligibility) AS item(value)
     WHERE item.value->>'enrolment_id' = v_enrolment_id::text;

    IF v_eligibility_item->>'eligible' <> 'false'
       OR v_eligibility_item->>'certificate_status' <> 'issued'
       OR v_eligibility_item->>'certificate_id' <> v_certificate_id::text THEN
        RAISE EXCEPTION 'P4.3-C eligibility did not identify the current issued certificate.';
    END IF;

    IF pg_catalog.jsonb_array_length(public.list_my_discipleship_certificates()) <> 1 THEN
        RAISE EXCEPTION 'P4.3-C learner certificate history did not return the learner''s own certificate.';
    END IF;

    -- A different account cannot see the learner's certificate history, even
    -- when it holds broad organization ownership.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        false
    );
    IF pg_catalog.jsonb_array_length(public.list_my_discipleship_certificates()) <> 0 THEN
        RAISE EXCEPTION 'P4.3-C exposed another learner''s certificate in the self-only certificate list.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.request_my_discipleship_certificate_replacement(
            v_certificate_id,
            'An unrelated owner account cannot request replacement for another learner.'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-C allowed a non-owner account to request replacement of another learner''s certificate.';
    END IF;

    -- Store the random token for the subsequent actual anon-role verifier
    -- check. This is test-session state, not application storage.
    PERFORM pg_catalog.set_config('test.p43c_initial_token', v_token::text, false);
    PERFORM pg_catalog.set_config('request.headers', '{"cf-connecting-ip":"203.0.113.42"}', false);

    -- Certificate snapshots and immutable event evidence cannot be silently
    -- edited or deleted.
    v_rejected := false;
    BEGIN
        UPDATE private.discipleship_certificates
           SET course_title = 'Tampered certificate'
         WHERE id = v_certificate_id;
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-C allowed a certificate snapshot to be modified.';
    END IF;

    v_rejected := false;
    BEGIN
        DELETE FROM private.discipleship_certificates WHERE id = v_certificate_id;
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-C allowed an issued certificate to be deleted.';
    END IF;

    v_rejected := false;
    BEGIN
        UPDATE private.discipleship_certificate_events
           SET reason = 'tampered'
         WHERE certificate_id = v_certificate_id;
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-C allowed certificate event evidence to be modified.';
    END IF;

    SELECT pg_catalog.count(*)::integer
      INTO v_count
      FROM private.discipleship_certificate_events AS event
     WHERE event.certificate_id = v_certificate_id
       AND event.event_type = 'issued';

    IF v_count <> 1 THEN
        RAISE EXCEPTION 'P4.3-C did not create exactly one immutable issuance event.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', false);
END;
$p43c_issuance$;

-- Execute the public verification RPC using the actual anon database role.
-- It must return only the six approved fields and apply its per-client rate
-- limit without exposing identifiers, tokens, email or closure reasons.
BEGIN;
SET LOCAL ROLE anon;

DO $p43c_anon_verifier$
DECLARE
    v_token uuid := pg_catalog.current_setting('test.p43c_initial_token')::uuid;
    v_result jsonb;
    v_count integer;
    v_key_count integer;
BEGIN
    v_result := public.verify_discipleship_certificate(v_token);

    IF v_result->>'status' <> 'valid'
       OR v_result->>'course_title' <> 'Learning Together'
       OR v_result->>'issuing_church_name' <> 'Existing Church A' THEN
        RAISE EXCEPTION 'P4.3-C anonymous verifier did not confirm the valid certificate with its public snapshot.';
    END IF;

    SELECT pg_catalog.count(*)::integer
      INTO v_key_count
      FROM pg_catalog.jsonb_object_keys(v_result);

    IF v_key_count <> 6
       OR v_result ? 'certificate_id'
       OR v_result ? 'verification_token'
       OR v_result ? 'learner_user_id'
       OR v_result ? 'email'
       OR v_result ? 'phone'
       OR v_result ? 'assessment_attempt_id'
       OR v_result ? 'score_percentage'
       OR v_result ? 'closure_reason' THEN
        RAISE EXCEPTION 'P4.3-C public verifier revealed data beyond its six approved fields.';
    END IF;

    -- There have now been 31 requests from the same synthetic client
    -- (one above plus 30 here). The configured 30-per-10-minute limit applies.
    FOR v_count IN 1..30 LOOP
        v_result := public.verify_discipleship_certificate(v_token);
    END LOOP;

    IF v_result->>'status' <> 'rate_limited'
       OR (SELECT pg_catalog.count(*)::integer FROM pg_catalog.jsonb_object_keys(v_result)) <> 1 THEN
        RAISE EXCEPTION 'P4.3-C public certificate verification did not enforce its rate limit.';
    END IF;
END;
$p43c_anon_verifier$;

RESET ROLE;
COMMIT;

DO $p43c_replacement_and_revocation$
DECLARE
    v_org_id uuid;
    v_publication_id uuid := '64200000-0000-4000-8000-000000000001';
    v_enrolment_id uuid;
    v_certificate_id uuid;
    v_old_token uuid := pg_catalog.current_setting('test.p43c_initial_token')::uuid;
    v_new_certificate_id uuid;
    v_new_token uuid;
    v_request_id uuid;
    v_result jsonb;
    v_admin jsonb;
    v_replacement_events integer;
    v_rejected boolean := false;
    v_status text;
BEGIN
    SELECT branch.organization_id
      INTO v_org_id
      FROM public.church_organization_branches AS branch
     WHERE branch.church_id = '10000000-0000-4000-8000-000000000001';

    SELECT certificate.id, certificate.enrolment_id
      INTO v_certificate_id, v_enrolment_id
      FROM private.discipleship_certificates AS certificate
     WHERE certificate.verification_token = v_old_token
       AND certificate.learner_user_id = '20000000-0000-4000-8000-000000000002';

    IF v_certificate_id IS NULL THEN
        RAISE EXCEPTION 'P4.3-C replacement fixture cannot find its original certificate.';
    END IF;

    -- Use a new synthetic client after the independent anon rate-limit test.
    PERFORM pg_catalog.set_config('request.headers', '{"cf-connecting-ip":"198.51.100.77"}', false);

    -- The learner alone can request a replacement; duplicate clicks are safe.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );

    v_result := public.request_my_discipleship_certificate_replacement(
        v_certificate_id,
        'The learner needs a replacement copy because the printed certificate was damaged.'
    );
    v_request_id := (v_result->>'request_id')::uuid;

    IF v_result->>'status' <> 'requested' OR v_request_id IS NULL THEN
        RAISE EXCEPTION 'P4.3-C did not record a learner-owned certificate replacement request.';
    END IF;

    v_result := public.request_my_discipleship_certificate_replacement(
        v_certificate_id,
        'A repeated replacement request should be idempotent.'
    );
    IF v_result->>'status' <> 'already_requested'
       OR (v_result->>'request_id')::uuid <> v_request_id THEN
        RAISE EXCEPTION 'P4.3-C duplicate replacement request created another pending request.';
    END IF;

    v_rejected := false;
    BEGIN
        PERFORM public.review_my_discipleship_certificate_replacement(
            v_request_id, NULL,
            'A missing review decision must never default to approval.'
        );
    EXCEPTION WHEN invalid_parameter_value THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-C accepted a missing replacement review decision.';
    END IF;

    -- Branch manager sees only certificate administration fields and the
    -- pending replacement request, never the public verification token.
    v_admin := public.list_my_discipleship_certificate_admin_workspace(
        '10000000-0000-4000-8000-000000000001'
    );
    IF pg_catalog.jsonb_array_length(v_admin->'certificates') <> 1
       OR pg_catalog.jsonb_array_length(v_admin->'pending_replacement_requests') <> 1
       OR v_admin::text LIKE '%verification_token%'
       OR v_admin::text LIKE '%learner_user_id%' THEN
        RAISE EXCEPTION 'P4.3-C branch certificate administration returned unexpected fields or omitted the request.';
    END IF;

    -- A blocked non-manager cannot review a replacement request, even when
    -- it is given the request UUID from another account's certificate wallet.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000003',
        false
    );
    v_rejected := false;
    BEGIN
        PERFORM public.review_my_discipleship_certificate_replacement(
            v_request_id, 'approve',
            'A blocked non-manager cannot approve a branch-scoped replacement.'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-C let a blocked non-manager approve a branch-scoped replacement.';
    END IF;

    -- Only the exact branch's active Discipleship Coordinator/Branch Admin
    -- approves the request. The old token is invalidated and a new token issued.
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000002',
        false
    );

    v_result := public.review_my_discipleship_certificate_replacement(
        v_request_id,
        'approve',
        'Approved after confirming the learner''s original course completion record.'
    );

    v_new_certificate_id := (v_result->>'replacement_certificate_id')::uuid;
    v_new_token := (v_result->>'verification_token')::uuid;

    IF v_result->>'status' <> 'approved'
       OR v_new_certificate_id IS NULL
       OR v_new_token IS NULL
       OR v_new_token = v_old_token THEN
        RAISE EXCEPTION 'P4.3-C replacement approval did not issue a fresh certificate token.';
    END IF;

    SELECT certificate.certificate_status
      INTO v_status
      FROM private.discipleship_certificates AS certificate
     WHERE certificate.id = v_certificate_id;

    IF v_status <> 'replaced'
       OR NOT EXISTS (
           SELECT 1
             FROM private.discipleship_certificates AS certificate
            WHERE certificate.id = v_new_certificate_id
              AND certificate.certificate_status = 'issued'
              AND certificate.replaces_certificate_id = v_certificate_id
              AND certificate.enrolment_id = v_enrolment_id
              AND certificate.learner_user_id = '20000000-0000-4000-8000-000000000002'
       ) THEN
        RAISE EXCEPTION 'P4.3-C did not preserve the original certificate and course link during replacement.';
    END IF;

    SELECT request.request_status
      INTO v_status
      FROM private.discipleship_certificate_replacement_requests AS request
     WHERE request.id = v_request_id;

    IF v_status <> 'approved' THEN
        RAISE EXCEPTION 'P4.3-C replacement request was not marked approved.';
    END IF;

    v_result := public.verify_discipleship_certificate(v_old_token);
    IF v_result->>'status' <> 'replaced'
       OR (SELECT pg_catalog.count(*)::integer FROM pg_catalog.jsonb_object_keys(v_result)) <> 1 THEN
        RAISE EXCEPTION 'P4.3-C old certificate token was not invalidated with a minimal replaced response.';
    END IF;

    v_result := public.verify_discipleship_certificate(v_new_token);
    IF v_result->>'status' <> 'valid'
       OR v_result->>'course_title' <> 'Learning Together' THEN
        RAISE EXCEPTION 'P4.3-C replacement certificate did not verify as valid.';
    END IF;

    -- A second replacement request may be declined. The current issued
    -- certificate remains unchanged and its verification token remains valid.
    v_result := public.request_my_discipleship_certificate_replacement(
        v_new_certificate_id,
        'The learner requests another copy for a separate administrative review.'
    );
    v_request_id := (v_result->>'request_id')::uuid;

    v_result := public.review_my_discipleship_certificate_replacement(
        v_request_id,
        'decline',
        'Declined because the existing certificate remains legible and valid.'
    );
    IF v_result->>'status' <> 'declined' THEN
        RAISE EXCEPTION 'P4.3-C did not support an audited replacement request decline.';
    END IF;

    v_result := public.verify_discipleship_certificate(v_new_token);
    IF v_result->>'status' <> 'valid' THEN
        RAISE EXCEPTION 'P4.3-C declined replacement incorrectly changed the current certificate.';
    END IF;

    -- Revocation is a separate branch-manager action. Public verification
    -- immediately returns status only; learner history keeps its record.
    v_result := public.revoke_my_discipleship_certificate(
        v_new_certificate_id,
        'Certificate revoked during the acceptance test after a documented branch review.'
    );
    IF v_result->>'status' <> 'revoked' THEN
        RAISE EXCEPTION 'P4.3-C branch manager could not revoke an issued certificate.';
    END IF;

    v_result := public.verify_discipleship_certificate(v_new_token);
    IF v_result->>'status' <> 'revoked'
       OR (SELECT pg_catalog.count(*)::integer FROM pg_catalog.jsonb_object_keys(v_result)) <> 1 THEN
        RAISE EXCEPTION 'P4.3-C revoked certificate verifier returned more than minimal status.';
    END IF;

    v_result := public.verify_discipleship_certificate(gen_random_uuid());
    IF v_result->>'status' <> 'not_found'
       OR (SELECT pg_catalog.count(*)::integer FROM pg_catalog.jsonb_object_keys(v_result)) <> 1 THEN
        RAISE EXCEPTION 'P4.3-C unknown token did not receive a minimal not-found response.';
    END IF;

    -- A declined replacement request and an approved one both retain evidence.
    SELECT pg_catalog.count(*)::integer
      INTO v_replacement_events
      FROM private.discipleship_certificate_events AS event
     WHERE event.certificate_id IN (v_certificate_id, v_new_certificate_id)
       AND event.event_type IN ('replacement_requested', 'replacement_declined', 'replaced');

    IF v_replacement_events < 4 THEN
        RAISE EXCEPTION 'P4.3-C replacement request/approval/decline event trail is incomplete.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM private.discipleship_audit_events
         WHERE organization_id = v_org_id
           AND action = 'certificate_issued'
           AND details->>'certificate_id' = v_certificate_id::text
    ) OR NOT EXISTS (
        SELECT 1 FROM private.discipleship_audit_events
         WHERE organization_id = v_org_id
           AND action = 'certificate_replaced'
           AND details->>'old_certificate_id' = v_certificate_id::text
    ) OR NOT EXISTS (
        SELECT 1 FROM private.discipleship_audit_events
         WHERE organization_id = v_org_id
           AND action = 'certificate_revoked'
           AND details->>'certificate_id' = v_new_certificate_id::text
    ) THEN
        RAISE EXCEPTION 'P4.3-C issuance, replacement and revocation audit actions are incomplete.';
    END IF;

    -- The learner can still see both historical certificates, but no
    -- verification token is exposed for replaced or revoked records.
    v_result := public.list_my_discipleship_certificates();
    IF pg_catalog.jsonb_array_length(v_result) <> 2
       OR v_result::text LIKE '%' || v_old_token::text || '%'
       OR v_result::text LIKE '%' || v_new_token::text || '%' THEN
        RAISE EXCEPTION 'P4.3-C learner certificate history lost records or exposed closed-certificate tokens.';
    END IF;

    -- Closed certificate records cannot be silently reissued by self-service;
    -- any further change requires a fresh replacement request and review.
    v_rejected := false;
    BEGIN
        PERFORM public.issue_my_discipleship_certificate(v_enrolment_id);
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3-C allowed direct reissue after the current certificate had been revoked.';
    END IF;

    -- No authenticated/anonymous browser role can read certificate tables
    -- directly. Only the minimal token verifier is callable by anon.
    IF has_table_privilege('anon', 'private.discipleship_certificates', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_certificates', 'SELECT')
       OR has_table_privilege('authenticated', 'private.discipleship_certificate_events', 'INSERT')
       OR has_table_privilege('anon', 'private.discipleship_certificate_replacement_requests', 'SELECT')
       OR has_function_privilege('anon', 'public.issue_my_discipleship_certificate(uuid)', 'EXECUTE')
       OR has_function_privilege('anon', 'public.list_my_discipleship_certificates()', 'EXECUTE')
       OR has_function_privilege('anon', 'public.revoke_my_discipleship_certificate(uuid,text)', 'EXECUTE')
       OR NOT has_function_privilege('anon', 'public.verify_discipleship_certificate(uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.issue_my_discipleship_certificate(uuid)', 'EXECUTE')
       OR NOT has_function_privilege('authenticated', 'public.review_my_discipleship_certificate_replacement(uuid,text,text)', 'EXECUTE') THEN
        RAISE EXCEPTION 'P4.3-C private table/RPC privilege boundaries are incorrect.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', false);
END;
$p43c_replacement_and_revocation$;

SELECT 'P4.3-C Certificates, Verification and Revocation PostgreSQL 17 acceptance passed.' AS result;



DO $p43_safeguarding_enforcement$
DECLARE
    v_org_id uuid;
    v_assignment_id uuid := gen_random_uuid();
    v_request_id uuid := pg_catalog.current_setting('test.p43s_user2_request_id')::uuid;
    v_result jsonb;
    v_rejected boolean := false;
    v_rows integer := 0;
    v_user1 uuid := '20000000-0000-4000-8000-000000000001';
    v_user2 uuid := '20000000-0000-4000-8000-000000000002';
    v_user3 uuid := '20000000-0000-4000-8000-000000000003';
    v_church_id uuid := '10000000-0000-4000-8000-000000000001';
    v_publication_id uuid := '64200000-0000-4000-8000-000000000001';
BEGIN
    SELECT branch.organization_id INTO v_org_id
      FROM public.church_organization_branches AS branch
     WHERE branch.church_id = v_church_id;

    IF NOT private.discipleship_user_is_verified_adult_member(v_user2, v_org_id, v_church_id)
       OR NOT private.discipleship_user_is_verified_adult_member(v_user3, v_org_id, v_church_id)
       OR private.discipleship_user_is_verified_adult_member(v_user1, v_org_id, v_church_id)
       OR private.discipleship_user_is_verified_adult_member(v_user2, v_org_id, '10000000-0000-4000-8000-000000000003') THEN
        RAISE EXCEPTION 'P4.3 safeguarding branch-local adult verification state is incorrect.';
    END IF;

    -- Unverified members cannot create a mentorship assignment even when the
    -- other participant is verified and the caller supplies a valid publication.
    v_rejected := false;
    BEGIN
        INSERT INTO private.discipleship_mentor_assignments (
            organization_id, church_id, publication_id,
            learner_user_id, mentor_user_id, proposed_by, proposal_reason
        )
        VALUES (
            v_org_id, v_church_id, v_publication_id,
            v_user1, v_user2, v_user2,
            'Unverified learner must be denied by the database safeguard.'
        );
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3 safeguarding allowed an unverified learner into mentorship.';
    END IF;

    -- A verified adult can establish an assignment with another verified
    -- adult. Both consent and exact branch binding remain separate requirements.
    INSERT INTO private.discipleship_mentor_assignments (
        id, organization_id, church_id, publication_id,
        learner_user_id, mentor_user_id, assignment_status,
        proposed_by, proposal_reason, accepted_at, consented_at, consent_version
    )
    VALUES (
        v_assignment_id, v_org_id, v_church_id, v_publication_id,
        v_user3, v_user2, 'active',
        v_user1, 'Safeguarding positive-path fixture assignment.',
        pg_catalog.statement_timestamp(), pg_catalog.statement_timestamp(), 1
    );

    INSERT INTO private.discipleship_mentor_consent_events (
        organization_id, church_id, assignment_id, actor_user_id,
        consent_version, event_type, scopes
    )
    VALUES (
        v_org_id, v_church_id, v_assignment_id, v_user3,
        1, 'granted', ARRAY['course_summary']::text[]
    );

    IF NOT private.discipleship_user_can_view_mentored_learner(v_user2, v_assignment_id) THEN
        RAISE EXCEPTION 'P4.3 safeguarding blocked a fully verified, consented mentorship relationship.';
    END IF;

    -- Assessment attempt writes are guarded independently of the RPC and UI.
    v_rejected := false;
    BEGIN
        INSERT INTO private.discipleship_assessment_attempts (
            organization_id, curriculum_id, course_version_id, church_id,
            publication_id, enrolment_id, assessment_definition_id,
            learner_user_id, attempt_number, attempt_status, question_count
        )
        SELECT attempt.organization_id,
               attempt.curriculum_id,
               attempt.course_version_id,
               attempt.church_id,
               attempt.publication_id,
               attempt.enrolment_id,
               attempt.assessment_definition_id,
               v_user1,
               10,
               'in_progress',
               attempt.question_count
          FROM private.discipleship_assessment_attempts AS attempt
         WHERE attempt.learner_user_id = v_user2
         ORDER BY attempt.started_at DESC
         LIMIT 1;
        GET DIAGNOSTICS v_rows = ROW_COUNT;
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    -- The insert's BEFORE trigger must fail before any row can be inserted.
    IF NOT v_rejected OR v_rows <> 0 THEN
        RAISE EXCEPTION 'P4.3 safeguarding did not reject an assessment attempt for an unverified member.';
    END IF;

    -- Certificate issuance has its own trigger. Copying a valid adult's
    -- course snapshot while substituting an unverified learner must be denied.
    v_rejected := false;
    BEGIN
        INSERT INTO private.discipleship_certificates (
            id, organization_id, church_id, publication_id, enrolment_id,
            curriculum_id, course_version_id, assessment_definition_id,
            assessment_attempt_id, learner_user_id, learner_display_name,
            course_title, course_version_number, issuing_church_name,
            verification_token, certificate_status, issued_at, issued_by
        )
        SELECT gen_random_uuid(),
               certificate.organization_id,
               certificate.church_id,
               certificate.publication_id,
               certificate.enrolment_id,
               certificate.curriculum_id,
               certificate.course_version_id,
               certificate.assessment_definition_id,
               certificate.assessment_attempt_id,
               v_user1,
               'Unverified Test Member',
               certificate.course_title,
               certificate.course_version_number,
               certificate.issuing_church_name,
               gen_random_uuid(),
               'issued',
               pg_catalog.statement_timestamp(),
               v_user1
          FROM private.discipleship_certificates AS certificate
         WHERE certificate.learner_user_id = v_user2
         ORDER BY certificate.issued_at
         LIMIT 1;
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'P4.3 safeguarding allowed certificate issuance for an unverified member.';
    END IF;

    -- Revocation immediately ends the verified member's open mentorship,
    -- appends consent-revocation evidence, and cannot revive old access later.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub', v_user1::text, false);
    v_result := public.revoke_my_discipleship_adult_verification(v_request_id);
    IF v_result->>'status' <> 'revoked'
       OR private.discipleship_user_is_verified_adult_member(v_user2, v_org_id, v_church_id)
       OR private.discipleship_user_can_view_mentored_learner(v_user2, v_assignment_id) THEN
        RAISE EXCEPTION 'P4.3 safeguarding revocation did not remove adult eligibility and mentor access.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM private.discipleship_mentor_assignments AS assignment
         WHERE assignment.id = v_assignment_id
           AND assignment.assignment_status = 'revoked'
           AND assignment.closed_by = v_user1
    ) OR NOT EXISTS (
        SELECT 1
          FROM private.discipleship_mentor_consent_events AS consent
         WHERE consent.assignment_id = v_assignment_id
           AND consent.event_type = 'revoked'
    ) OR NOT EXISTS (
        SELECT 1
          FROM private.discipleship_adult_verification_events AS event
         WHERE event.request_id = v_request_id
           AND event.event_type = 'revoked'
           AND event.actor_user_id = v_user1
    ) THEN
        RAISE EXCEPTION 'P4.3 safeguarding revocation did not close assignments and append every required audit event.';
    END IF;

    -- Restore the original blocked fixture for all downstream P4.4/P4.5 tests.
    UPDATE public.profiles SET is_blocked = true WHERE id = v_user3;
    UPDATE public.organization_memberships
       SET profile_is_blocked_snapshot = true
     WHERE organization_id = v_org_id AND user_id = v_user3;
    UPDATE public.branch_memberships
       SET profile_is_blocked_snapshot = true
     WHERE organization_id = v_org_id
       AND church_id = v_church_id
       AND user_id = v_user3;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub', '', false);
END;
$p43_safeguarding_enforcement$;

SELECT 'P4.3 safeguarding adult eligibility PostgreSQL 17 acceptance passed.' AS result;
