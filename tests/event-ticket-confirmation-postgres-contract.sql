\set ON_ERROR_STOP on
BEGIN;

DO $grant_assertions$
BEGIN
    IF pg_catalog.has_table_privilege('anon','private.event_ticket_provider_confirmations','SELECT')
       OR pg_catalog.has_table_privilege('authenticated','private.event_ticket_provider_confirmations','SELECT')
       OR pg_catalog.has_table_privilege('service_role','private.event_ticket_provider_confirmations','SELECT') THEN
        RAISE EXCEPTION 'A browser/API role has direct SELECT on private provider confirmation evidence.';
    END IF;

    IF pg_catalog.has_function_privilege('anon','public.event_ticket_store_provider_confirmation_code(uuid,text,text,text,text)','EXECUTE')
       OR pg_catalog.has_function_privilege('authenticated','public.event_ticket_store_provider_confirmation_code(uuid,text,text,text,text)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('service_role','public.event_ticket_store_provider_confirmation_code(uuid,text,text,text,text)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_get_provider_confirmation_code(uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('authenticated','public.event_ticket_get_provider_confirmation_code(uuid)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('service_role','public.event_ticket_get_provider_confirmation_code(uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_get_provider_refund_details(uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('authenticated','public.event_ticket_get_provider_refund_details(uuid)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('service_role','public.event_ticket_get_provider_refund_details(uuid)','EXECUTE') THEN
        RAISE EXCEPTION 'Provider confirmation RPC execution grants do not match service-role-only policy.';
    END IF;

    IF (SELECT relrowsecurity FROM pg_catalog.pg_class WHERE oid='private.event_ticket_provider_confirmations'::regclass) IS NOT TRUE
       OR (SELECT relforcerowsecurity FROM pg_catalog.pg_class WHERE oid='private.event_ticket_provider_confirmations'::regclass) IS NOT TRUE THEN
        RAISE EXCEPTION 'Provider confirmation table RLS/Force-RLS is not enabled.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM pg_catalog.pg_policies
         WHERE schemaname='private' AND tablename='event_ticket_provider_confirmations'
    ) THEN
        RAISE EXCEPTION 'Unexpected direct-access RLS policy exists for provider confirmation evidence.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='public' AND table_name='transactions' AND column_name IN ('confirmation_code','provider_payment_method')
    ) THEN
        RAISE EXCEPTION 'Provider confirmation code was added to browser-readable public transactions.';
    END IF;
END;
$grant_assertions$;

-- Browser roles cannot read the private table or call either service-only function.
SET ROLE authenticated;
DO $authenticated_denials$
BEGIN
    BEGIN
        PERFORM 1 FROM private.event_ticket_provider_confirmations;
        RAISE EXCEPTION 'Authenticated role unexpectedly read private confirmation evidence.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        PERFORM public.event_ticket_get_provider_confirmation_code('61000000-0000-4000-8000-000000000001');
        RAISE EXCEPTION 'Authenticated role unexpectedly called the private confirmation reader.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        PERFORM public.event_ticket_get_provider_refund_details('61000000-0000-4000-8000-000000000001');
        RAISE EXCEPTION 'Authenticated role unexpectedly called the private refund-detail reader.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    BEGIN
        PERFORM public.event_ticket_store_provider_confirmation_code(
            '61000000-0000-4000-8000-000000000001',
            'BM-TICKET-61000000-0000-4000-8000-000000000001',
            'TEST-CONFIRMATION-001',
            'Visa',
            'ipn'
        );
        RAISE EXCEPTION 'Authenticated role unexpectedly called the confirmation writer.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$authenticated_denials$;
RESET ROLE;

-- The trusted server can write and retrieve the code, but repeated callbacks are idempotent.
SET ROLE service_role;
DO $service_role_acceptance$
DECLARE
    v_result jsonb;
    v_code text;
    v_details jsonb;
BEGIN
    v_result := public.event_ticket_store_provider_confirmation_code(
        '61000000-0000-4000-8000-000000000001',
        'BM-TICKET-61000000-0000-4000-8000-000000000001',
        'TEST-CONFIRMATION-001',
        'Visa',
        'ipn'
    );
    IF v_result->>'stored' IS DISTINCT FROM 'true'
       OR v_result->>'already_stored' IS DISTINCT FROM 'false' THEN
        RAISE EXCEPTION 'First confirmation-code write returned an unexpected result: %.',v_result;
    END IF;

    v_result := public.event_ticket_store_provider_confirmation_code(
        '61000000-0000-4000-8000-000000000001',
        'BM-TICKET-61000000-0000-4000-8000-000000000001',
        'TEST-CONFIRMATION-001',
        'Visa',
        'member_verification'
    );
    IF v_result->>'stored' IS DISTINCT FROM 'true'
       OR v_result->>'already_stored' IS DISTINCT FROM 'true' THEN
        RAISE EXCEPTION 'Idempotent replay returned an unexpected result: %.',v_result;
    END IF;

    v_code := public.event_ticket_get_provider_confirmation_code('61000000-0000-4000-8000-000000000001');
    IF v_code IS DISTINCT FROM 'TEST-CONFIRMATION-001' THEN
        RAISE EXCEPTION 'Service-role confirmation reader returned an unexpected code.';
    END IF;

    v_details := public.event_ticket_get_provider_refund_details('61000000-0000-4000-8000-000000000001');
    IF v_details->>'confirmation_code' IS DISTINCT FROM 'TEST-CONFIRMATION-001'
       OR v_details->>'provider_payment_method' IS DISTINCT FROM 'Visa' THEN
        RAISE EXCEPTION 'Service-role refund-detail reader returned unexpected private tender evidence.';
    END IF;

    v_result := public.event_ticket_store_provider_confirmation_code(
        '61000000-0000-4000-8000-000000000006',
        'BM-TICKET-61000000-0000-4000-8000-000000000006',
        'MOBILE-CONFIRMATION-006',
        'M-Pesa',
        'ipn'
    );
    IF v_result->>'stored' IS DISTINCT FROM 'true' THEN
        RAISE EXCEPTION 'Mobile-money confirmation/tender storage did not succeed.';
    END IF;

    v_details := public.event_ticket_get_provider_refund_details('61000000-0000-4000-8000-000000000006');
    IF v_details->>'confirmation_code' IS DISTINCT FROM 'MOBILE-CONFIRMATION-006'
       OR v_details->>'provider_payment_method' IS DISTINCT FROM 'M-Pesa' THEN
        RAISE EXCEPTION 'Mobile-money tender snapshot was not preserved exactly.';
    END IF;

    BEGIN
        PERFORM public.event_ticket_store_provider_confirmation_code(
            '61000000-0000-4000-8000-000000000001',
            'BM-TICKET-61000000-0000-4000-8000-000000000001',
            'DIFFERENT-CONFIRMATION-CODE',
            'Visa',
            'ipn'
        );
        RAISE EXCEPTION 'A conflicting confirmation code overwrote the original evidence.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    BEGIN
        PERFORM public.event_ticket_store_provider_confirmation_code(
            '61000000-0000-4000-8000-000000000001',
            'BM-TICKET-61000000-0000-4000-8000-000000000001',
            'TEST-CONFIRMATION-001',
            'M-Pesa',
            'ipn'
        );
        RAISE EXCEPTION 'A conflicting provider tender method changed the original evidence.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    BEGIN
        PERFORM 1 FROM private.event_ticket_provider_confirmations;
        RAISE EXCEPTION 'Service role unexpectedly had direct table SELECT.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;
END;
$service_role_acceptance$;
RESET ROLE;

DO $refund_detail_eligibility$
DECLARE
    v_details jsonb;
BEGIN
    UPDATE public.transactions
       SET status='PENDING'
     WHERE id='61000000-0000-4000-8000-000000000001';
    v_details := public.event_ticket_get_provider_refund_details('61000000-0000-4000-8000-000000000001');
    IF v_details IS NOT NULL THEN
        RAISE EXCEPTION 'Private refund details were returned for a non-completed payment.';
    END IF;
    UPDATE public.transactions
       SET status='COMPLETED'
     WHERE id='61000000-0000-4000-8000-000000000001';

    UPDATE public.event_ticket_orders
       SET payment_status='PENDING'
     WHERE transaction_id='61000000-0000-4000-8000-000000000001';
    v_details := public.event_ticket_get_provider_refund_details('61000000-0000-4000-8000-000000000001');
    IF v_details IS NOT NULL THEN
        RAISE EXCEPTION 'Private refund details were returned for a non-completed ticket order.';
    END IF;
    UPDATE public.event_ticket_orders
       SET payment_status='COMPLETED'
     WHERE transaction_id='61000000-0000-4000-8000-000000000001';
END;
$refund_detail_eligibility$;

-- Reject any payment that is not a completed Pesapal event ticket with matching order evidence.
DO $invalid_payment_rejections$
BEGIN
    BEGIN
        PERFORM public.event_ticket_store_provider_confirmation_code(
            '61000000-0000-4000-8000-000000000002',
            'BM-TICKET-61000000-0000-4000-8000-000000000002',
            'DONATION-CONFIRMATION',
            'Visa',
            'ipn'
        );
        RAISE EXCEPTION 'Donation transaction was accepted as an event-ticket confirmation.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    BEGIN
        PERFORM public.event_ticket_store_provider_confirmation_code(
            '61000000-0000-4000-8000-000000000003',
            'BM-TICKET-61000000-0000-4000-8000-000000000003',
            'FAILED-CONFIRMATION',
            'Visa',
            'ipn'
        );
        RAISE EXCEPTION 'Failed payment was accepted as a completed ticket confirmation.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    BEGIN
        PERFORM public.event_ticket_store_provider_confirmation_code(
            '61000000-0000-4000-8000-000000000004',
            'BM-TICKET-61000000-0000-4000-8000-000000000004',
            'MANUAL-CONFIRMATION',
            'Visa',
            'ipn'
        );
        RAISE EXCEPTION 'Manual payment was accepted as a Pesapal confirmation.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    BEGIN
        PERFORM public.event_ticket_store_provider_confirmation_code(
            '61000000-0000-4000-8000-000000000005',
            'BM-TICKET-61000000-0000-4000-8000-000000000005',
            'MISMATCHED-ORDER-CONFIRMATION',
            'Visa',
            'ipn'
        );
        RAISE EXCEPTION 'Mismatched order amount was accepted.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;

    BEGIN
        PERFORM public.event_ticket_store_provider_confirmation_code(
            '61000000-0000-4000-8000-000000000001',
            'BM-TICKET-61000000-0000-4000-8000-000000000001',
            '   ',
            'Visa',
            'ipn'
        );
        RAISE EXCEPTION 'Blank confirmation code was accepted.';
    EXCEPTION WHEN invalid_parameter_value THEN
        NULL;
    END;

    BEGIN
        PERFORM public.event_ticket_store_provider_confirmation_code(
            '61000000-0000-4000-8000-000000000001',
            'BM-TICKET-61000000-0000-4000-8000-000000000001',
            'TEST-CONFIRMATION-001',
            '   ',
            'ipn'
        );
        RAISE EXCEPTION 'Blank provider payment method was accepted.';
    EXCEPTION WHEN invalid_parameter_value THEN
        NULL;
    END;
END;
$invalid_payment_rejections$;

-- The evidence is immutable even for the database owner; service roles cannot bypass via table grants.
DO $immutable_evidence$
BEGIN
    BEGIN
        UPDATE private.event_ticket_provider_confirmations
           SET confirmation_code='MUTATED'
         WHERE transaction_id='61000000-0000-4000-8000-000000000001';
        RAISE EXCEPTION 'Provider confirmation evidence was mutable.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;

    BEGIN
        DELETE FROM private.event_ticket_provider_confirmations
         WHERE transaction_id='61000000-0000-4000-8000-000000000001';
        RAISE EXCEPTION 'Provider confirmation evidence was deletable.';
    EXCEPTION WHEN SQLSTATE '55000' THEN
        NULL;
    END;
END;
$immutable_evidence$;

DO $row_assertions$
BEGIN
    IF (SELECT count(*) FROM private.event_ticket_provider_confirmations)<>2 THEN
        RAISE EXCEPTION 'Confirmation table should contain exactly one immutable row.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM private.event_ticket_provider_confirmations
         WHERE transaction_id='61000000-0000-4000-8000-000000000001'
           AND confirmation_code='TEST-CONFIRMATION-001'
           AND provider_payment_method='Visa'
           AND capture_source='ipn'
    ) THEN
        RAISE EXCEPTION 'Original provider confirmation evidence was not preserved.';
    END IF;
END;
$row_assertions$;

SELECT 'EVENT TICKET PROVIDER CONFIRMATION POSTGRESQL 17 CONTRACT PASSED' AS result;
ROLLBACK;
