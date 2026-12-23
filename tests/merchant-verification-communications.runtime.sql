-- Runtime security and workflow contract for the merchant verification communications migration.
\set ON_ERROR_STOP on

BEGIN;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);

DO $super_admin$
DECLARE
    v_thread_id uuid;
    v_result jsonb;
    v_unread integer;
BEGIN
    v_thread_id := public.create_merchant_verification_request(
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        'USD',
        'Confirm USD collections for event tickets',
        'Please share Pesapal written confirmation that this church-owned merchant can collect USD, including accepted payment methods and settlement arrangements.'
    );

    v_result := public.get_my_merchant_verification_thread(v_thread_id);
    IF v_result->'thread'->>'status' <> 'awaiting_church'
       OR v_result->'thread'->>'currency_code' <> 'USD'
       OR pg_catalog.jsonb_array_length(v_result->'messages') <> 1 THEN
        RAISE EXCEPTION 'FAIL: Super Admin request was not saved in awaiting_church state or could not be read through the participant RPC.';
    END IF;

    v_result := public.get_my_merchant_verification_thread(v_thread_id);
    IF v_result->'thread'->>'currency_code' <> 'USD'
       OR pg_catalog.jsonb_array_length(v_result->'messages') <> 1 THEN
        RAISE EXCEPTION 'FAIL: Super Admin could not read its private conversation.';
    END IF;

    PERFORM public.mark_my_merchant_verification_thread_read(v_thread_id);
    SELECT unread_count INTO v_unread
      FROM public.list_my_merchant_verification_threads('all',NULL)
     WHERE thread_id=v_thread_id;
    IF v_unread <> 0 THEN
        RAISE EXCEPTION 'FAIL: read marker did not clear the Super Admin unread count.';
    END IF;

    BEGIN
        PERFORM public.create_merchant_verification_request(
            'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
            'USD',
            'Duplicate request',
            'This request must not create a duplicate active thread for the same church and currency.'
        );
        RAISE EXCEPTION 'FAIL: duplicate active request was allowed.';
    EXCEPTION WHEN unique_violation THEN
        NULL;
    END;

    -- Keep the thread ID in a transaction-local setting for the following role checks.
    PERFORM pg_catalog.set_config('test.merchant_verification_thread_id',v_thread_id::text,true);
END;
$super_admin$;

-- Inspect server-generated notifications outside the browser role; clients receive
-- these through the existing owner-scoped notification policy / Realtime flow.
RESET ROLE;
DO $request_notification$
DECLARE
    v_thread_id uuid := pg_catalog.current_setting('test.merchant_verification_thread_id')::uuid;
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.notifications
        WHERE user_id='20000000-0000-4000-8000-000000000001'
          AND type='merchant_verification'
          AND link LIKE '%' || v_thread_id::text || '%'
    ) THEN
        RAISE EXCEPTION 'FAIL: Church Admin in-app notification was not created.';
    END IF;
END;
$request_notification$;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','20000000-0000-4000-8000-000000000001',true);

DO $church_admin$
DECLARE
    v_thread_id uuid := pg_catalog.current_setting('test.merchant_verification_thread_id')::uuid;
    v_message_id uuid;
    v_detail jsonb;
    v_unread integer;
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.list_my_merchant_verification_threads('all',NULL)
        WHERE thread_id=v_thread_id AND church_name='Amen Miracle Uganda'
    ) THEN
        RAISE EXCEPTION 'FAIL: Church Admin could not list its own conversation.';
    END IF;

    v_message_id := public.send_merchant_verification_message(
        v_thread_id,
        'Pesapal support confirmed the USD settlement arrangement. We have attached the support email and merchant verification statement.',
        '[]'::jsonb
    );

    v_detail := public.get_my_merchant_verification_thread(v_thread_id);
    IF v_detail->'thread'->>'status' <> 'awaiting_super_admin' THEN
        RAISE EXCEPTION 'FAIL: Church Admin reply did not return the thread to awaiting_super_admin.';
    END IF;

    v_detail := public.get_my_merchant_verification_thread(v_thread_id);
    IF pg_catalog.jsonb_array_length(v_detail->'messages') <> 2
       OR (v_detail->'messages'->1->>'id')::uuid <> v_message_id THEN
        RAISE EXCEPTION 'FAIL: Church Admin conversation history did not include the reply.';
    END IF;

    SELECT unread_count INTO v_unread
      FROM public.list_my_merchant_verification_threads('all',NULL)
     WHERE thread_id=v_thread_id;
    IF v_unread <> 1 THEN
        RAISE EXCEPTION 'FAIL: Super Admin initial message was not counted as unread for the Church Admin.';
    END IF;

    PERFORM public.mark_my_merchant_verification_thread_read(v_thread_id);
    SELECT unread_count INTO v_unread
      FROM public.list_my_merchant_verification_threads('all',NULL)
     WHERE thread_id=v_thread_id;
    IF v_unread <> 0 THEN
        RAISE EXCEPTION 'FAIL: Church Admin read marker did not clear unread count.';
    END IF;

    -- A different church must not discover or open this thread.
    BEGIN
        PERFORM public.get_my_merchant_verification_thread(v_thread_id);
        -- The current user is the correct Church Admin; this access is expected.
    EXCEPTION WHEN insufficient_privilege THEN
        RAISE EXCEPTION 'FAIL: correct Church Admin was denied access to its own thread.';
    END;

    PERFORM pg_catalog.set_config('test.merchant_verification_thread_id',v_thread_id::text,true);
END;
$church_admin$;

RESET ROLE;
DO $reply_notification$
DECLARE
    v_thread_id uuid := pg_catalog.current_setting('test.merchant_verification_thread_id')::uuid;
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.notifications
        WHERE user_id='10000000-0000-4000-8000-000000000001'
          AND type='merchant_verification'
          AND link LIKE '%' || v_thread_id::text || '%'
    ) THEN
        RAISE EXCEPTION 'FAIL: Super Admin in-app notification was not created for the Church Admin reply.';
    END IF;
END;
$reply_notification$;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',true);

DO $other_church$
DECLARE
    v_thread_id uuid := pg_catalog.current_setting('test.merchant_verification_thread_id')::uuid;
BEGIN
    IF EXISTS (
        SELECT 1 FROM public.list_my_merchant_verification_threads('all',NULL)
        WHERE thread_id=v_thread_id
    ) THEN
        RAISE EXCEPTION 'FAIL: another Church Admin could list a different church conversation.';
    END IF;

    BEGIN
        PERFORM public.get_my_merchant_verification_thread(v_thread_id);
        RAISE EXCEPTION 'FAIL: another Church Admin opened a different church conversation.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$other_church$;

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','40000000-0000-4000-8000-000000000001',true);

DO $ordinary_member$
DECLARE
    v_thread_id uuid := pg_catalog.current_setting('test.merchant_verification_thread_id')::uuid;
BEGIN
    BEGIN
        PERFORM public.get_my_merchant_verification_thread(v_thread_id);
        RAISE EXCEPTION 'FAIL: ordinary member opened a merchant verification conversation.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$ordinary_member$;

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);

DO $review$
DECLARE
    v_thread_id uuid := pg_catalog.current_setting('test.merchant_verification_thread_id')::uuid;
    v_result jsonb;
BEGIN
    PERFORM public.review_merchant_verification_thread(
        v_thread_id,
        'under_review',
        'The provider confirmation and merchant settlement details are being reviewed.'
    );

    v_result := public.review_merchant_verification_thread(
        v_thread_id,
        'evidence_accepted',
        'Pesapal confirmation has been checked and the merchant evidence is accepted.',
        'PESAPAL-SUPPORT-CASE-UG-2026-1042'
    );

    IF v_result->>'status' <> 'evidence_accepted'
       OR v_result->>'currency_enabled' <> 'false' THEN
        RAISE EXCEPTION 'FAIL: evidence acceptance response did not keep online checkout disabled.';
    END IF;

    BEGIN
        PERFORM public.super_admin_set_church_pesapal_currency_capability(
            'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
            'USD',
            true,
            'UNRELATED-REFERENCE',
            'Attempt to enable without the accepted conversation reference.'
        );
        RAISE EXCEPTION 'FAIL: unrelated merchant evidence reference was accepted for checkout enablement.';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN
        NULL;
    END;

    PERFORM public.super_admin_set_church_pesapal_currency_capability(
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        'USD',
        true,
        'PESAPAL-SUPPORT-CASE-UG-2026-1042',
        'Accepted conversation reference used for audited currency enablement.'
    );

    PERFORM public.super_admin_set_church_pesapal_currency_capability(
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        'USD',
        false,
        NULL,
        'Disable test capability after verifying accepted conversation linkage.'
    );

END;
$review$;

-- The superuser test connection verifies the private state after the API-role tests.
RESET ROLE;

DO $private_acl$
BEGIN
    IF pg_catalog.has_table_privilege('authenticated','private.merchant_verification_threads','SELECT')
       OR pg_catalog.has_table_privilege('authenticated','private.merchant_verification_messages','SELECT')
       OR pg_catalog.has_table_privilege('anon','private.merchant_verification_threads','SELECT')
       OR pg_catalog.has_table_privilege('service_role','private.merchant_verification_threads','SELECT') THEN
        RAISE EXCEPTION 'FAIL: private merchant verification tables expose direct API-role SELECT.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM private.church_pesapal_currency_capabilities
        WHERE church_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
          AND currency_code='USD'
          AND is_enabled IS TRUE
    ) THEN
        RAISE EXCEPTION 'FAIL: accepting merchant evidence enabled Pesapal checkout automatically.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM private.merchant_verification_thread_audit
        WHERE thread_id=pg_catalog.current_setting('test.merchant_verification_thread_id')::uuid
          AND action='evidence_accepted'
    ) THEN
        RAISE EXCEPTION 'FAIL: evidence acceptance was not audited.';
    END IF;
END;
$private_acl$;

RESET ROLE;

-- Storage bucket stays private and enforces the intended evidence MIME/size limits.
DO $storage_bucket$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM storage.buckets
        WHERE id='merchant-verification-evidence'
          AND public IS FALSE
          AND file_size_limit=10485760
          AND allowed_mime_types @> ARRAY['application/pdf','image/jpeg','image/png','image/webp']::text[]
    ) THEN
        RAISE EXCEPTION 'FAIL: merchant verification evidence bucket was not configured as private with its file limits.';
    END IF;
END;
$storage_bucket$;

SELECT 'MERCHANT VERIFICATION COMMUNICATIONS RUNTIME TESTS PASSED' AS result;
ROLLBACK;
