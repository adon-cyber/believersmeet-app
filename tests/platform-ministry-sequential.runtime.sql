-- Combined runtime assertions after applying all five candidate migrations
-- in their intended sequence to tests/platform-ministry-sequential.setup.sql.
\set ON_ERROR_STOP on
BEGIN;

DO $event_currency_gate$
DECLARE
    v_result jsonb;
BEGIN
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '90000000-0000-4000-8000-000000000001',
        true
    );

    IF public.is_event_pesapal_currency_enabled(
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        'USD'
    ) THEN
        RAISE EXCEPTION 'FAIL: USD event checkout was enabled before an explicit church merchant capability decision.';
    END IF;

    v_result := public.super_admin_set_church_pesapal_currency_capability(
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        'UGX',
        true,
        'integration-test-pesapal-confirmation',
        'PostgreSQL sequential integration test approval'
    );

    IF COALESCE((v_result ->> 'audit_recorded')::boolean, false) IS NOT TRUE THEN
        RAISE EXCEPTION 'FAIL: enabling an event merchant currency did not report its audit record.';
    END IF;

    IF NOT public.is_event_pesapal_currency_enabled(
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        'UGX'
    ) THEN
        RAISE EXCEPTION 'FAIL: verified UGX event merchant capability did not pass the combined checkout gate.';
    END IF;

    IF public.is_event_pesapal_currency_enabled(
        'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
        'UGX'
    ) THEN
        RAISE EXCEPTION 'FAIL: a capability enabled for Church A leaked to Church B.';
    END IF;
END;
$event_currency_gate$;

DO $merchant_verification_flow$
DECLARE
    v_thread_id uuid;
    v_message_count integer;
    v_status text;
BEGIN
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '90000000-0000-4000-8000-000000000001',
        true
    );

    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'FAIL: allowlisted platform Super Admin was not recognised.';
    END IF;

    v_thread_id := public.create_merchant_verification_request(
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        'USD',
        'USD merchant verification integration test',
        'Please provide the written Pesapal confirmation for USD acceptance.'
    );

    IF v_thread_id IS NULL THEN
        RAISE EXCEPTION 'FAIL: Super Admin could not create a merchant verification conversation.';
    END IF;

    -- A verification conversation is not itself merchant-currency approval.
    IF public.is_event_pesapal_currency_enabled(
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        'USD'
    ) THEN
        RAISE EXCEPTION 'FAIL: creating a merchant verification request enabled event checkout by itself.';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '10000000-0000-4000-8000-000000000001',
        true
    );

    IF public.is_super_admin() THEN
        RAISE EXCEPTION 'FAIL: Church Admin was treated as platform Super Admin.';
    END IF;

    PERFORM public.send_merchant_verification_message(
        v_thread_id,
        'Church Admin response from the sequential integration fixture.',
        '[]'::jsonb
    );

    SELECT status INTO v_status
    FROM private.merchant_verification_threads
    WHERE id = v_thread_id;

    IF v_status IS DISTINCT FROM 'awaiting_super_admin' THEN
        RAISE EXCEPTION 'FAIL: Church Admin response did not return the conversation to Super Admin review.';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '90000000-0000-4000-8000-000000000001',
        true
    );

    PERFORM public.send_merchant_verification_message(
        v_thread_id,
        'Super Admin acknowledgement from the sequential integration fixture.',
        '[]'::jsonb
    );

    SELECT status INTO v_status
    FROM private.merchant_verification_threads
    WHERE id = v_thread_id;

    SELECT pg_catalog.count(*)::integer INTO v_message_count
    FROM private.merchant_verification_messages
    WHERE thread_id = v_thread_id;

    IF v_status IS DISTINCT FROM 'awaiting_church' OR v_message_count <> 3 THEN
        RAISE EXCEPTION 'FAIL: two-way merchant verification conversation did not preserve its expected status and messages.';
    END IF;

    IF public.is_event_pesapal_currency_enabled(
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        'USD'
    ) THEN
        RAISE EXCEPTION 'FAIL: sending merchant verification messages enabled event checkout without the separate audited capability action.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.notifications
        WHERE church_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
          AND type = 'merchant_verification'
    ) THEN
        RAISE EXCEPTION 'FAIL: merchant verification workflow did not create the church notification.';
    END IF;
END;
$merchant_verification_flow$;

DO $group_chat_authorization$
BEGIN
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        true
    );

    IF NOT private.can_access_group_chat(
        'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
    ) OR NOT public.can_access_group_chat(
        'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
    ) THEN
        RAISE EXCEPTION 'FAIL: appointed group leader did not pass the final public/private group-chat authorization chain.';
    END IF;

    IF public.can_manage_church_content(
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
    ) THEN
        RAISE EXCEPTION 'FAIL: appointed Group Leader received Church Admin content-management privileges.';
    END IF;

    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '40000000-0000-4000-8000-000000000001',
        true
    );

    IF private.can_access_group_chat(
        'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
    ) OR public.can_access_group_chat(
        'cccccccc-cccc-4ccc-8ccc-cccccccccccc'
    ) THEN
        RAISE EXCEPTION 'FAIL: an ordinary nonmember from the same church gained group-chat access.';
    END IF;

    IF pg_catalog.has_function_privilege(
        'anon', 'public.can_access_group_chat(uuid)', 'EXECUTE'
    ) OR NOT pg_catalog.has_function_privilege(
        'authenticated', 'public.can_access_group_chat(uuid)', 'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'FAIL: final public group-chat helper execute grants are not restricted to authenticated users.';
    END IF;
END;
$group_chat_authorization$;

DO $volunteer_archive_policy$
DECLARE
    v_policy_check text;
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM public.volunteer_roster
        WHERE id = 'f2222222-2222-4222-8222-222222222222'
          AND is_active IS FALSE
          AND is_archived IS TRUE
          AND archived_at IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'FAIL: past volunteer slot was not archived by the role-access migration.';
    END IF;

    SELECT with_check INTO v_policy_check
    FROM pg_catalog.pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'volunteer_signups'
      AND policyname = 'volunteer_signups_own_insert';

    IF v_policy_check IS NULL OR v_policy_check NOT LIKE '%is_archived%' THEN
        RAISE EXCEPTION 'FAIL: final volunteer signup policy lost the archived-slot guard.';
    END IF;
END;
$volunteer_archive_policy$;

DO $ai_quota_and_private_table$
DECLARE
    v_result jsonb;
BEGIN
    PERFORM pg_catalog.set_config(
        'request.jwt.claim.sub',
        '20000000-0000-4000-8000-000000000001',
        true
    );

    v_result := public.consume_believersmeet_ai_quota();

    IF COALESCE((v_result ->> 'allowed')::boolean, false) IS NOT TRUE
       OR (v_result ->> 'daily_limit')::integer <> 25 THEN
        RAISE EXCEPTION 'FAIL: an active user could not consume the first BelieversMeet AI quota unit.';
    END IF;

    IF pg_catalog.has_table_privilege(
        'anon', 'private.believersmeet_ai_usage', 'SELECT'
    ) OR pg_catalog.has_table_privilege(
        'authenticated', 'private.believersmeet_ai_usage', 'SELECT'
    ) OR pg_catalog.has_table_privilege(
        'service_role', 'private.believersmeet_ai_usage', 'SELECT'
    ) THEN
        RAISE EXCEPTION 'FAIL: direct API-role access to the private AI usage table was granted.';
    END IF;
END;
$ai_quota_and_private_table$;

SELECT 'FIVE-MIGRATION SEQUENTIAL INTEGRATION CONTRACT PASSED' AS result;
ROLLBACK;
