-- Runtime security and workflow contracts for the platform UX migration.
\set ON_ERROR_STOP on

BEGIN;

-- Appointed group leader is allowed into group chat but gains no group-admin powers.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','20000000-0000-4000-8000-000000000001',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"email":"leader@example.test"}',true);

DO $group_leader$
DECLARE
    v_roster_count integer;
    v_message_id uuid;
    v_result record;
BEGIN
    IF NOT private.can_access_group_chat('aaaaaaaa-0000-4000-8000-000000000001') THEN
        RAISE EXCEPTION 'FAIL: appointed group leader cannot access group chat.';
    END IF;

    IF private.can_manage_group_membership('aaaaaaaa-0000-4000-8000-000000000001') THEN
        RAISE EXCEPTION 'FAIL: appointed group leader incorrectly received group-management permissions.';
    END IF;

    SELECT pg_catalog.count(*) INTO v_roster_count
    FROM public.get_group_member_roster_v2('aaaaaaaa-0000-4000-8000-000000000001')
    WHERE user_id='20000000-0000-4000-8000-000000000001';

    IF v_roster_count <> 1 THEN
        RAISE EXCEPTION 'FAIL: appointed leader is missing from the authorised group-chat roster.';
    END IF;

    INSERT INTO public.messages(group_id,sender_id,content,reply_to_message_id)
    VALUES (
        'aaaaaaaa-0000-4000-8000-000000000001',
        auth.uid(),
        'Leader reply inside the same group',
        'aaaaaaaa-2222-4000-8000-000000000001'
    )
    RETURNING id INTO v_message_id;

    IF NOT EXISTS (
        SELECT 1 FROM public.messages WHERE id=v_message_id
    ) THEN
        RAISE EXCEPTION 'FAIL: appointed group leader could not send/reply in group chat.';
    END IF;

    -- Even an authorised leader cannot reply against a message in another group.
    BEGIN
        INSERT INTO public.messages(group_id,sender_id,content,reply_to_message_id)
        VALUES (
            'aaaaaaaa-0000-4000-8000-000000000001',
            auth.uid(),
            'Cross-group reference must fail',
            'aaaaaaaa-2222-4000-8000-000000000002'
        );
        RAISE EXCEPTION 'FAIL: group leader could use a reply reference from another group.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    -- This message is 35 minutes old; the secure RPC must still allow its owner to edit.
    SELECT * INTO v_result
    FROM public.edit_my_message(
        'aaaaaaaa-2222-4000-8000-000000000003',
        'Edited after delivery with no arbitrary ten-minute cutoff'
    );
    IF v_result.content <> 'Edited after delivery with no arbitrary ten-minute cutoff'
       OR v_result.edited_at IS NULL THEN
        RAISE EXCEPTION 'FAIL: old own group text message was not edited.';
    END IF;

    BEGIN
        PERFORM * FROM public.edit_my_message(
            'aaaaaaaa-2222-4000-8000-000000000005',
            'Attempt to overwrite voice payload'
        );
        RAISE EXCEPTION 'FAIL: voice message payload was editable.';
    EXCEPTION WHEN invalid_parameter_value THEN
        NULL;
    END;

    BEGIN
        PERFORM * FROM public.edit_my_message(
            'aaaaaaaa-2222-4000-8000-000000000006',
            'Attempt to edit a protected finance message'
        );
        RAISE EXCEPTION 'FAIL: protected Finance message was editable.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        PERFORM * FROM public.edit_my_message(
            'aaaaaaaa-2222-4000-8000-000000000001',
            'Attempt to edit another member message'
        );
        RAISE EXCEPTION 'FAIL: user edited a message sent by another member.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    -- Direct plain-text messages use the same no-time-limit owner check.
    SELECT * INTO v_result
    FROM public.edit_my_message(
        'aaaaaaaa-2222-4000-8000-000000000004',
        'Edited old direct message'
    );
    IF v_result.content <> 'Edited old direct message' OR v_result.edited_at IS NULL THEN
        RAISE EXCEPTION 'FAIL: old own direct text message was not edited.';
    END IF;
END;
$group_leader$;

-- Ordinary same-church users who are neither approved members nor appointed leaders
-- cannot see or write to an unrelated group thread.
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000001',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"email":"outsider@example.test"}',true);

DO $group_outsider$
DECLARE
    v_visible integer;
BEGIN
    IF private.can_access_group_chat('aaaaaaaa-0000-4000-8000-000000000001') THEN
        RAISE EXCEPTION 'FAIL: nonmember/nonleader gained group-chat access.';
    END IF;

    SELECT pg_catalog.count(*) INTO v_visible
    FROM public.messages
    WHERE group_id='aaaaaaaa-0000-4000-8000-000000000001';

    IF v_visible <> 0 THEN
        RAISE EXCEPTION 'FAIL: nonmember/nonleader can read group messages.';
    END IF;
END;
$group_outsider$;

-- A Church Admin sees role-based Pastor/Deacon/Usher workers and can assign them.
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"email":"admin@example.test"}',true);

DO $visitor_admin$
DECLARE
    v_workers uuid[];
    v_assignment_id uuid;
BEGIN
    SELECT pg_catalog.array_agg(profile_id)
      INTO v_workers
      FROM public.get_church_visitor_followup_workers();

    IF NOT ('50000000-0000-4000-8000-000000000001'::uuid = ANY(v_workers))
       OR NOT ('60000000-0000-4000-8000-000000000001'::uuid = ANY(v_workers))
       OR NOT ('70000000-0000-4000-8000-000000000001'::uuid = ANY(v_workers)) THEN
        RAISE EXCEPTION 'FAIL: unverified Pastor, Deacon or Usher is missing from eligible follow-up workers.';
    END IF;

    IF '80000000-0000-4000-8000-000000000001'::uuid = ANY(v_workers) THEN
        RAISE EXCEPTION 'FAIL: ordinary unverified member was incorrectly listed as eligible.';
    END IF;

    v_assignment_id := public.assign_church_visitor(
        'aaaaaaaa-9999-4000-8000-000000000001',
        '50000000-0000-4000-8000-000000000001',
        NULL
    );

    IF v_assignment_id IS NULL THEN
        RAISE EXCEPTION 'FAIL: Church Admin could not assign an eligible Pastor.';
    END IF;

    BEGIN
        PERFORM public.assign_church_visitor(
            'aaaaaaaa-9999-4000-8000-000000000001',
            '80000000-0000-4000-8000-000000000001',
            NULL
        );
        RAISE EXCEPTION 'FAIL: Church Admin assignment bypassed normal verification for an unverified member.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$visitor_admin$;

-- Assignment-local verification grants only the assigned Pastor access to that visitor.
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','50000000-0000-4000-8000-000000000001',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"email":"pastor@example.test"}',true);

DO $pastor_access$
BEGIN
    IF NOT private.can_access_assigned_church_visitor('aaaaaaaa-9999-4000-8000-000000000001') THEN
        RAISE EXCEPTION 'FAIL: assigned Pastor was not authorised for the assigned visitor follow-up.';
    END IF;

    IF NOT private.can_view_my_visitor_followup_report('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa') THEN
        RAISE EXCEPTION 'FAIL: assignment-verified Pastor could not view their visitor follow-up report.';
    END IF;

    IF private.can_access_assigned_church_visitor('bbbbbbbb-9999-4000-8000-000000000001') THEN
        RAISE EXCEPTION 'FAIL: Pastor was allowed to access a visitor from another church.';
    END IF;
END;
$pastor_access$;

-- Reassign the visitor to the Deacon; the old assignment loses access and the new
-- assignment gets a fresh Church Admin-issued verification record.
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"email":"admin@example.test"}',true);

DO $visitor_reassignment$
DECLARE
    v_assignment_id uuid;
BEGIN
    v_assignment_id := public.assign_church_visitor(
        'aaaaaaaa-9999-4000-8000-000000000001',
        '60000000-0000-4000-8000-000000000001',
        NULL
    );
    IF v_assignment_id IS NULL THEN
        RAISE EXCEPTION 'FAIL: visitor reassignment to Deacon did not create a new assignment.';
    END IF;
END;
$visitor_reassignment$;

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','50000000-0000-4000-8000-000000000001',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"email":"pastor@example.test"}',true);

DO $old_worker_revoked$
BEGIN
    IF private.can_access_assigned_church_visitor('aaaaaaaa-9999-4000-8000-000000000001') THEN
        RAISE EXCEPTION 'FAIL: prior Pastor retained access after reassignment.';
    END IF;
END;
$old_worker_revoked$;

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','60000000-0000-4000-8000-000000000001',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"email":"deacon@example.test"}',true);

DO $new_worker_access$
BEGIN
    IF NOT private.can_access_assigned_church_visitor('aaaaaaaa-9999-4000-8000-000000000001') THEN
        RAISE EXCEPTION 'FAIL: newly assigned Deacon did not receive visitor follow-up access.';
    END IF;
END;
$new_worker_access$;

-- Date-only signup protection: today remains open for the whole Kampala day,
-- while a past date and an inactive slot reject new signup.
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','20000000-0000-4000-8000-000000000001',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"email":"leader@example.test"}',true);

DO $volunteer_dates$
DECLARE
    v_rejected boolean := false;
BEGIN
    INSERT INTO public.volunteer_signups(user_id,slot_id,user_email)
    VALUES ('20000000-0000-4000-8000-000000000001','aaaaaaaa-1111-4000-8000-000000000001','leader@example.test');

    BEGIN
        INSERT INTO public.volunteer_signups(user_id,slot_id,user_email)
        VALUES ('20000000-0000-4000-8000-000000000001','aaaaaaaa-1111-4000-8000-000000000002','leader@example.test');
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'FAIL: new signup was accepted for an expired volunteer slot.';
    END IF;

    v_rejected := false;
    BEGIN
        INSERT INTO public.volunteer_signups(user_id,slot_id,user_email)
        VALUES ('20000000-0000-4000-8000-000000000001','aaaaaaaa-1111-4000-8000-000000000003','leader@example.test');
    EXCEPTION WHEN insufficient_privilege THEN
        v_rejected := true;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'FAIL: signup was accepted for an inactive slot.';
    END IF;
END;
$volunteer_dates$;

-- The AI usage table is private, authenticated users can consume up to 25
-- requests/day, the 26th request is denied, and no prompts are stored.
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','20000000-0000-4000-8000-000000000001',true);
SELECT pg_catalog.set_config('request.jwt.claims','{"email":"leader@example.test"}',true);

DO $ai_quota$
DECLARE
    v_result jsonb;
    i integer;
BEGIN
    FOR i IN 1..25 LOOP
        v_result := public.consume_believersmeet_ai_quota();
        IF v_result->>'allowed' <> 'true' THEN
            RAISE EXCEPTION 'FAIL: BelieversMeet AI daily quota rejected request % before reaching 25.', i;
        END IF;
    END LOOP;

    v_result := public.consume_believersmeet_ai_quota();
    IF v_result->>'allowed' <> 'false'
       OR (v_result->>'remaining')::integer <> 0
       OR (v_result->>'daily_limit')::integer <> 25 THEN
        RAISE EXCEPTION 'FAIL: the 26th daily AI request was not blocked.';
    END IF;
END;
$ai_quota$;

-- Superuser-only verification of private data, immutable profile verification and grants.
RESET ROLE;
DO $final_checks$
BEGIN
    IF (SELECT is_verified FROM public.profiles WHERE id='50000000-0000-4000-8000-000000000001') IS NOT FALSE
       OR (SELECT is_verified FROM public.profiles WHERE id='60000000-0000-4000-8000-000000000001') IS NOT FALSE THEN
        RAISE EXCEPTION 'FAIL: assignment-specific visitor verification mutated global profile verification.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM private.church_visitor_assignments
        WHERE visitor_id='aaaaaaaa-9999-4000-8000-000000000001'
          AND assigned_profile_id='60000000-0000-4000-8000-000000000001'
          AND worker_verified_at IS NOT NULL
          AND worker_verified_by='10000000-0000-4000-8000-000000000001'
          AND worker_verification_method='church_admin_assignment'
          AND status='active'
    ) THEN
        RAISE EXCEPTION 'FAIL: active Deacon assignment lacks its Church Admin-scoped verification evidence.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM private.church_visitor_audit_log
        WHERE visitor_id='aaaaaaaa-9999-4000-8000-000000000001'
          AND action='assignment_reassigned'
    ) THEN
        RAISE EXCEPTION 'FAIL: visitor reassignment was not included in the audit log.';
    END IF;

    IF pg_catalog.has_table_privilege('authenticated','private.believersmeet_ai_usage','SELECT')
       OR pg_catalog.has_table_privilege('anon','private.believersmeet_ai_usage','SELECT')
       OR pg_catalog.has_table_privilege('service_role','private.believersmeet_ai_usage','SELECT') THEN
        RAISE EXCEPTION 'FAIL: direct API-role access to private AI usage table was granted.';
    END IF;

    IF pg_catalog.has_function_privilege('anon','public.edit_my_message(uuid,text)','EXECUTE')
       OR pg_catalog.has_function_privilege('service_role','public.edit_my_message(uuid,text)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated','public.edit_my_message(uuid,text)','EXECUTE') THEN
        RAISE EXCEPTION 'FAIL: message edit RPC execute grants are incorrect.';
    END IF;

    IF pg_catalog.has_function_privilege('anon','public.consume_believersmeet_ai_quota()','EXECUTE')
       OR pg_catalog.has_function_privilege('service_role','public.consume_believersmeet_ai_quota()','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated','public.consume_believersmeet_ai_quota()','EXECUTE') THEN
        RAISE EXCEPTION 'FAIL: AI quota RPC execute grants are incorrect.';
    END IF;
END;
$final_checks$;

SELECT 'PLATFORM UX WORKFLOW POSTGRESQL 17 RUNTIME TESTS PASSED' AS result;
ROLLBACK;
