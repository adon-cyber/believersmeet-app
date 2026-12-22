-- Runtime security contract for group leaders, visitor follow-up roles and expired volunteer slots.
\set ON_ERROR_STOP on

BEGIN;

-- A designated group leader who is not a group_members row can enter and post.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','20000000-0000-4000-8000-000000000001',true);

DO $group_leader$
DECLARE
    v_group_id uuid := 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
    v_roster_count integer;
BEGIN
    IF NOT public.can_access_group_chat(v_group_id) THEN
        RAISE EXCEPTION 'FAIL: appointed group leader was not granted access to their own church group.';
    END IF;

    INSERT INTO public.messages (
        group_id, sender_id, receiver_id, recipient_id, content
    )
    VALUES (
        v_group_id,
        auth.uid(),
        NULL,
        NULL,
        'Group leader message test.'
    );

    SELECT pg_catalog.count(*)::integer
      INTO v_roster_count
      FROM public.get_group_member_roster_v2(v_group_id)
     WHERE user_id = auth.uid();

    IF v_roster_count <> 1 THEN
        RAISE EXCEPTION 'FAIL: group leader could not read the curated group chat roster.';
    END IF;

    INSERT INTO storage.objects (bucket_id, name, owner_id)
    VALUES (
        'chat-voice-messages',
        'groups/' || v_group_id::text || '/' || auth.uid()::text || '/leader-voice.webm',
        auth.uid()
    );
END;
$group_leader$;

RESET ROLE;
DO $group_leader_notification$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.notifications
        WHERE user_id = '50000000-0000-4000-8000-000000000001'
          AND type = 'group_message'
    ) THEN
        RAISE EXCEPTION 'FAIL: approved group member did not receive a message notification from the appointed leader.';
    END IF;
END;
$group_leader_notification$;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','50000000-0000-4000-8000-000000000001',true);

DO $member_message$
DECLARE
    v_group_id uuid := 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
BEGIN
    INSERT INTO public.messages (
        group_id, sender_id, receiver_id, recipient_id, content
    )
    VALUES (
        v_group_id,
        auth.uid(),
        NULL,
        NULL,
        'Approved member message test.'
    );
END;
$member_message$;

RESET ROLE;
DO $appointed_leader_notification$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.notifications
        WHERE user_id = '20000000-0000-4000-8000-000000000001'
          AND type = 'group_message'
    ) THEN
        RAISE EXCEPTION 'FAIL: appointed group leader did not receive a message notification without an ordinary membership row.';
    END IF;
END;
$appointed_leader_notification$;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','70000000-0000-4000-8000-000000000001',true);

DO $cross_church$
DECLARE
    v_group_id uuid := 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
BEGIN
    IF public.can_access_group_chat(v_group_id) THEN
        RAISE EXCEPTION 'FAIL: a leader from another church was granted access to this group.';
    END IF;

    IF EXISTS (SELECT 1 FROM public.messages WHERE group_id = v_group_id) THEN
        RAISE EXCEPTION 'FAIL: a leader from another church could read the private group conversation.';
    END IF;

    BEGIN
        INSERT INTO public.messages (
            group_id, sender_id, receiver_id, recipient_id, content
        )
        VALUES (v_group_id, auth.uid(), NULL, NULL, 'Cross-church attempt.');
        RAISE EXCEPTION 'FAIL: a leader from another church inserted a group message.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        INSERT INTO storage.objects (bucket_id, name, owner_id)
        VALUES (
            'chat-voice-messages',
            'groups/' || v_group_id::text || '/' || auth.uid()::text || '/cross-church.webm',
            auth.uid()
        );
        RAISE EXCEPTION 'FAIL: a leader from another church uploaded a group voice recording.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$cross_church$;

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);

DO $visitor_admin$
DECLARE
    v_worker_count integer;
    v_ministry_count integer;
    v_assignment_id uuid;
BEGIN
    SELECT pg_catalog.count(*)::integer
      INTO v_worker_count
      FROM public.get_church_visitor_followup_workers();

    IF v_worker_count <> 5 THEN
        RAISE EXCEPTION 'FAIL: expected three assigned ministry roles plus the Church Admin and one ordinarily verified worker, received %.', v_worker_count;
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.get_church_visitor_followup_workers()
        WHERE profile_id = '60000000-0000-4000-8000-000000000001'
    ) THEN
        RAISE EXCEPTION 'FAIL: an unverified ordinary member was included in visitor follow-up workers.';
    END IF;

    SELECT pg_catalog.count(*)::integer
      INTO v_ministry_count
      FROM public.get_church_visitor_followup_workers()
     WHERE profile_id IN (
        '20000000-0000-4000-8000-000000000001',
        '30000000-0000-4000-8000-000000000001',
        '40000000-0000-4000-8000-000000000001'
     );

    IF v_ministry_count <> 3 THEN
        RAISE EXCEPTION 'FAIL: active Pastor, Deacon and Usher roles were not auto-eligible for Church Admin assignment.';
    END IF;

    v_assignment_id := public.assign_church_visitor(
        'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
        '20000000-0000-4000-8000-000000000001',
        pg_catalog.clock_timestamp() + INTERVAL '2 days'
    );

    IF v_assignment_id IS NULL THEN
        RAISE EXCEPTION 'FAIL: Church Admin could not assign a visitor to an active unverified Pastor.';
    END IF;

    BEGIN
        PERFORM public.assign_church_visitor(
            'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
            '60000000-0000-4000-8000-000000000001',
            pg_catalog.clock_timestamp() + INTERVAL '2 days'
        );
        RAISE EXCEPTION 'FAIL: Church Admin could assign an unverified ordinary member without an eligible ministry role.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        PERFORM public.assign_church_visitor(
            'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
            '70000000-0000-4000-8000-000000000001',
            pg_catalog.clock_timestamp() + INTERVAL '2 days'
        );
        RAISE EXCEPTION 'FAIL: Church Admin assigned a worker from another church.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$visitor_admin$;

RESET ROLE;

DO $profile_verification_unchanged$
BEGIN
    IF EXISTS (
        SELECT 1 FROM public.profiles
        WHERE id = '20000000-0000-4000-8000-000000000001'
          AND is_verified IS TRUE
    ) THEN
        RAISE EXCEPTION 'FAIL: visitor assignment changed the account-wide profile verification flag.';
    END IF;
END;
$profile_verification_unchanged$;

-- Visitor assignment access remains scoped to the assigned record and church.
DO $visitor_access$
BEGIN
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','20000000-0000-4000-8000-000000000001',true);
    IF NOT private.can_access_assigned_church_visitor('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee') THEN
        RAISE EXCEPTION 'FAIL: assigned Pastor could not access their own visitor follow-up.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',true);
    IF private.can_access_assigned_church_visitor('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee') THEN
        RAISE EXCEPTION 'FAIL: an eligible but unassigned Deacon could access a visitor record.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub','70000000-0000-4000-8000-000000000001',true);
    IF private.can_access_assigned_church_visitor('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee') THEN
        RAISE EXCEPTION 'FAIL: another church worker could access the visitor record.';
    END IF;
END;
$visitor_access$;

-- Old volunteer dates are archived in Kampala time; future or undated slots remain.
DO $volunteer_archive$
DECLARE
    v_past record;
BEGIN
    SELECT is_active,is_archived,archived_at
      INTO v_past
      FROM public.volunteer_roster
     WHERE id = 'f2222222-2222-4222-8222-222222222222';

    IF v_past.is_active IS TRUE
       OR v_past.is_archived IS NOT TRUE
       OR v_past.archived_at IS NULL THEN
        RAISE EXCEPTION 'FAIL: expired volunteer slot was not archived.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.volunteer_roster
        WHERE id='f1111111-1111-4111-8111-111111111111'
          AND is_active IS TRUE
          AND is_archived IS FALSE
    ) THEN
        RAISE EXCEPTION 'FAIL: future volunteer slot was incorrectly archived.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.get_volunteer_slot_summaries(
            ARRAY['f2222222-2222-4222-8222-222222222222']::uuid[]
        )
    ) THEN
        RAISE EXCEPTION 'FAIL: expired volunteer slot is still present in signup summaries.';
    END IF;
END;
$volunteer_archive$;

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','50000000-0000-4000-8000-000000000001',true);

DO $volunteer_signup$
BEGIN
    INSERT INTO public.volunteer_signups (
        slot_id, user_id, user_email, full_name, slot_title
    )
    VALUES (
        'f1111111-1111-4111-8111-111111111111',
        auth.uid(),
        NULL,
        'Verified Member',
        'Future Volunteer Slot'
    );

    BEGIN
        INSERT INTO public.volunteer_signups (
            slot_id, user_id, user_email, full_name, slot_title
        )
        VALUES (
            'f2222222-2222-4222-8222-222222222222',
            auth.uid(),
            NULL,
            'Verified Member',
            'Past Volunteer Slot'
        );
        RAISE EXCEPTION 'FAIL: a member signed up for an expired volunteer slot.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$volunteer_signup$;

RESET ROLE;

SELECT 'ROLE ACCESS AND MINISTRY OPERATIONS RUNTIME TESTS PASSED' AS result;
ROLLBACK;
