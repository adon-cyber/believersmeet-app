\set ON_ERROR_STOP on
BEGIN;

CREATE TEMP TABLE refund_test_state(request_id uuid);
CREATE TEMP TABLE refund_unknown_test_state(request_id uuid);
GRANT SELECT,INSERT,UPDATE ON refund_test_state TO authenticated,service_role;
GRANT SELECT,INSERT,UPDATE ON refund_unknown_test_state TO authenticated,service_role;

INSERT INTO public.churches(id,status)
VALUES ('72000000-0000-4000-8000-000000000001','approved');

INSERT INTO auth.users(id) VALUES
 ('73000000-0000-4000-8000-000000000001'),
 ('73000000-0000-4000-8000-000000000002'),
 ('73000000-0000-4000-8000-000000000003'),
 ('73000000-0000-4000-8000-000000000004'),
 ('73000000-0000-4000-8000-000000000005'),
 ('73000000-0000-4000-8000-000000000006');

INSERT INTO public.profiles(id,church_id,status,is_blocked,full_name) VALUES
 ('73000000-0000-4000-8000-000000000001','72000000-0000-4000-8000-000000000001','active',false,'Ticket Buyer'),
 ('73000000-0000-4000-8000-000000000002','72000000-0000-4000-8000-000000000001','active',false,'Finance Approver'),
 ('73000000-0000-4000-8000-000000000003','72000000-0000-4000-8000-000000000001','active',false,'Finance Submitter'),
 ('73000000-0000-4000-8000-000000000004','72000000-0000-4000-8000-000000000001','active',false,'Finance Confirmer'),
 ('73000000-0000-4000-8000-000000000005','72000000-0000-4000-8000-000000000001','active',false,'Finance Viewer'),
 ('73000000-0000-4000-8000-000000000006','72000000-0000-4000-8000-000000000001','active',false,'Accountant');

INSERT INTO public.church_financial_user_roles(id,church_id,user_id,role_id) VALUES
 ('74000000-0000-4000-8000-000000000001','72000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','71000000-0000-4000-8000-000000000003'),
 ('74000000-0000-4000-8000-000000000002','72000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000002','71000000-0000-4000-8000-000000000004'),
 ('74000000-0000-4000-8000-000000000003','72000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000002','71000000-0000-4000-8000-000000000006'),
 ('74000000-0000-4000-8000-000000000004','72000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000003','71000000-0000-4000-8000-000000000006'),
 ('74000000-0000-4000-8000-000000000005','72000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000004','71000000-0000-4000-8000-000000000003'),
 ('74000000-0000-4000-8000-000000000006','72000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000005','71000000-0000-4000-8000-000000000005'),
 ('74000000-0000-4000-8000-000000000007','72000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000006','71000000-0000-4000-8000-000000000001');

INSERT INTO public.events(id,church_id,host_church_id,title,pricing_type,event_date) VALUES
 ('75000000-0000-4000-8000-000000000001','72000000-0000-4000-8000-000000000001',NULL,'Refund V1 Future Event','paid',pg_catalog.clock_timestamp()+interval '7 days'),
 ('75000000-0000-4000-8000-000000000002','72000000-0000-4000-8000-000000000001',NULL,'Refund V1 Past Event','paid',pg_catalog.clock_timestamp()-interval '1 day');

INSERT INTO public.transactions(id,church_id,user_id,merchant_reference,amount,currency,payment_type,payment_method,status) VALUES
 ('76000000-0000-4000-8000-000000000001','72000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','BM-TICKET-76000000-0000-4000-8000-000000000001',25000,'UGX','event_ticket','pesapal','COMPLETED'),
 ('76000000-0000-4000-8000-000000000002','72000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','BM-TICKET-76000000-0000-4000-8000-000000000002',25000,'UGX','event_ticket','pesapal','COMPLETED'),
 ('76000000-0000-4000-8000-000000000003','72000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','BM-TICKET-76000000-0000-4000-8000-000000000003',25000,'UGX','event_ticket','cash','COMPLETED'),
 ('76000000-0000-4000-8000-000000000004','72000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','BM-TICKET-76000000-0000-4000-8000-000000000004',25000,'UGX','event_ticket','pesapal','FAILED'),
 ('76000000-0000-4000-8000-000000000005','72000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','BM-TICKET-76000000-0000-4000-8000-000000000005',25000,'UGX','donation','pesapal','COMPLETED'),
 ('76000000-0000-4000-8000-000000000006','72000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','BM-TICKET-76000000-0000-4000-8000-000000000006',25000,'UGX','event_ticket','pesapal','COMPLETED'),
 ('76000000-0000-4000-8000-000000000007','72000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','BM-TICKET-76000000-0000-4000-8000-000000000007',25000,'UGX','event_ticket','pesapal','COMPLETED'),
 ('76000000-0000-4000-8000-000000000008','72000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','BM-TICKET-76000000-0000-4000-8000-000000000008',25000,'UGX','event_ticket','pesapal','COMPLETED');

INSERT INTO public.event_ticket_orders(id,church_id,event_id,buyer_user_id,merchant_reference,transaction_id,amount,currency_code,currency_minor_unit_exponent,payment_status,ticket_status,ticket_issued_at,payment_completed_at) VALUES
 ('77000000-0000-4000-8000-000000000001','72000000-0000-4000-8000-000000000001','75000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','BM-TICKET-76000000-0000-4000-8000-000000000001','76000000-0000-4000-8000-000000000001',25000,'UGX',0,'COMPLETED','ISSUED',pg_catalog.clock_timestamp(),pg_catalog.clock_timestamp()),
 ('77000000-0000-4000-8000-000000000002','72000000-0000-4000-8000-000000000001','75000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','BM-TICKET-76000000-0000-4000-8000-000000000002','76000000-0000-4000-8000-000000000002',25000,'UGX',0,'COMPLETED','ISSUED',pg_catalog.clock_timestamp(),pg_catalog.clock_timestamp()),
 ('77000000-0000-4000-8000-000000000003','72000000-0000-4000-8000-000000000001','75000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','BM-TICKET-76000000-0000-4000-8000-000000000003','76000000-0000-4000-8000-000000000003',25000,'UGX',0,'COMPLETED','ISSUED',pg_catalog.clock_timestamp(),pg_catalog.clock_timestamp()),
 ('77000000-0000-4000-8000-000000000004','72000000-0000-4000-8000-000000000001','75000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','BM-TICKET-76000000-0000-4000-8000-000000000004','76000000-0000-4000-8000-000000000004',25000,'UGX',0,'FAILED','NOT_ISSUED',NULL,NULL),
 ('77000000-0000-4000-8000-000000000005','72000000-0000-4000-8000-000000000001','75000000-0000-4000-8000-000000000002','73000000-0000-4000-8000-000000000001','BM-TICKET-76000000-0000-4000-8000-000000000005','76000000-0000-4000-8000-000000000005',25000,'UGX',0,'COMPLETED','ISSUED',pg_catalog.clock_timestamp(),pg_catalog.clock_timestamp()),
 ('77000000-0000-4000-8000-000000000006','72000000-0000-4000-8000-000000000001','75000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','BM-TICKET-76000000-0000-4000-8000-000000000006','76000000-0000-4000-8000-000000000006',25000,'UGX',0,'COMPLETED','ISSUED',pg_catalog.clock_timestamp(),pg_catalog.clock_timestamp()),
 ('77000000-0000-4000-8000-000000000007','72000000-0000-4000-8000-000000000001','75000000-0000-4000-8000-000000000002','73000000-0000-4000-8000-000000000001','BM-TICKET-76000000-0000-4000-8000-000000000007','76000000-0000-4000-8000-000000000007',25000,'UGX',0,'COMPLETED','ISSUED',pg_catalog.clock_timestamp(),pg_catalog.clock_timestamp()),
 ('77000000-0000-4000-8000-000000000008','72000000-0000-4000-8000-000000000001','75000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','BM-TICKET-76000000-0000-4000-8000-000000000008','76000000-0000-4000-8000-000000000008',25000,'UGX',0,'COMPLETED','ISSUED',pg_catalog.clock_timestamp(),pg_catalog.clock_timestamp());

INSERT INTO public.event_registrations(id,event_id,profile_id,user_id,event_ticket_order_id,is_free,amount_paid,attendee_name) VALUES
 ('78000000-0000-4000-8000-000000000001','75000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','77000000-0000-4000-8000-000000000001',false,25000,'Refund Buyer'),
 ('78000000-0000-4000-8000-000000000002','75000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','77000000-0000-4000-8000-000000000002',false,25000,'Already Used Buyer'),
 ('78000000-0000-4000-8000-000000000003','75000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','77000000-0000-4000-8000-000000000003',false,25000,'Manual Buyer'),
 ('78000000-0000-4000-8000-000000000004','75000000-0000-4000-8000-000000000002','73000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','77000000-0000-4000-8000-000000000005',false,25000,'Past Event Buyer'),
 ('78000000-0000-4000-8000-000000000005','75000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','77000000-0000-4000-8000-000000000006',false,25000,'Missing Confirmation Buyer'),
 ('78000000-0000-4000-8000-000000000006','75000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','77000000-0000-4000-8000-000000000008',false,25000,'Unknown Refund Resolution Buyer');

INSERT INTO public.event_attendees(id,event_id,user_id,user_email,event_ticket_order_id,status,updated_at) VALUES
 ('79000000-0000-4000-8000-000000000001','75000000-0000-4000-8000-000000000001','73000000-0000-4000-8000-000000000001','buyer@example.test','77000000-0000-4000-8000-000000000001','registered',pg_catalog.clock_timestamp());

INSERT INTO private.event_checkins(id,event_id,event_registration_id,event_ticket_order_id,ticket_reference,admission_type,checked_in_by) VALUES
 ('7a000000-0000-4000-8000-000000000001','75000000-0000-4000-8000-000000000001','78000000-0000-4000-8000-000000000002','77000000-0000-4000-8000-000000000002','BM-TKT-78000000-0000-4000-8000-000000000002','paid_ticket','73000000-0000-4000-8000-000000000001');

-- The confirmation persistence migration and refund contract seed provider codes through the service-only RPC.
UPDATE public.event_ticket_orders
   SET event_id='75000000-0000-4000-8000-000000000002'
 WHERE id='77000000-0000-4000-8000-000000000007';

-- Persist original provider confirmation evidence through the service-only RPC.
SET ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role','service_role',true);
SELECT public.event_ticket_store_provider_confirmation_code(
    '76000000-0000-4000-8000-000000000001',
    'BM-TICKET-76000000-0000-4000-8000-000000000001',
    'TEST-REFUND-CONFIRMATION','ipn'
);
SELECT public.event_ticket_store_provider_confirmation_code(
    '76000000-0000-4000-8000-000000000002',
    'BM-TICKET-76000000-0000-4000-8000-000000000002',
    'TEST-USED-CONFIRMATION','ipn'
);
SELECT public.event_ticket_store_provider_confirmation_code(
    '76000000-0000-4000-8000-000000000008',
    'BM-TICKET-76000000-0000-4000-8000-000000000008',
    'TEST-UNKNOWN-CONFIRMATION','ipn'
);
RESET ROLE;

-- Buyer requests the full refund. Buyer has a Finance role only to verify
-- that even an otherwise-authorized approver cannot approve their own request.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','73000000-0000-4000-8000-000000000001',true);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',true);
INSERT INTO refund_test_state(request_id)
SELECT (public.request_event_ticket_refund(
    '77000000-0000-4000-8000-000000000001',
    'The event arrangements changed and I can no longer attend.'
)->>'refund_request_id')::uuid;

DO $buyer_tests$
DECLARE
    v_count integer;
    v_request_id uuid := (SELECT request_id FROM refund_test_state);
BEGIN
    SELECT count(*) INTO v_count FROM public.list_my_event_ticket_refunds();
    IF v_count<>1 THEN
        RAISE EXCEPTION 'Buyer should see exactly one of their own refund requests.';
    END IF;

    BEGIN
        PERFORM public.review_event_ticket_refund(v_request_id,'approve','I am the original requester.');
        RAISE EXCEPTION 'Refund requester unexpectedly approved their own request.';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;

    BEGIN
        PERFORM public.request_event_ticket_refund(
            '77000000-0000-4000-8000-000000000001',
            'Second request against the same original paid ticket.'
        );
        RAISE EXCEPTION 'A second refund request was accepted for the same original ticket.';
    EXCEPTION WHEN unique_violation THEN NULL;
    END;

    BEGIN
        PERFORM public.event_ticket_check_in(
            '75000000-0000-4000-8000-000000000001',
            'BM-TKT-78000000-0000-4000-8000-000000000001'
        );
        RAISE EXCEPTION 'A ticket with an active refund request was checked in.';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
    END;
END;
$buyer_tests$;

DO $ineligible_requests$
BEGIN
    BEGIN
        PERFORM public.request_event_ticket_refund('77000000-0000-4000-8000-000000000002','This ticket was already checked in at the venue.');
        RAISE EXCEPTION 'An already checked-in ticket was accepted for refund.';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
    END;

    BEGIN
        PERFORM public.request_event_ticket_refund('77000000-0000-4000-8000-000000000003','This was a manual cash payment at the venue.');
        RAISE EXCEPTION 'A manual cash payment was accepted into Pesapal Refund V1.';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;

    BEGIN
        PERFORM public.request_event_ticket_refund('77000000-0000-4000-8000-000000000004','This payment failed and no paid ticket should exist.');
        RAISE EXCEPTION 'A failed payment was accepted for refund.';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;

    BEGIN
        PERFORM public.request_event_ticket_refund('77000000-0000-4000-8000-000000000005','This payment is a donation and not an event ticket.');
        RAISE EXCEPTION 'A donation transaction was accepted into Event Ticket Refund V1.';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;

    BEGIN
        PERFORM public.request_event_ticket_refund('77000000-0000-4000-8000-000000000006','The private Pesapal confirmation reference is missing.');
        RAISE EXCEPTION 'A paid ticket with no stored provider confirmation code was accepted.';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
    END;

    BEGIN
        PERFORM public.request_event_ticket_refund('77000000-0000-4000-8000-000000000007','This event has already started and cannot be refunded through V1.');
        RAISE EXCEPTION 'A past-event ticket was accepted for refund.';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$ineligible_requests$;
RESET ROLE;

-- The reviewer can approve but cannot submit their own review.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','73000000-0000-4000-8000-000000000002',true);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',true);
DO $reviewer_tests$
DECLARE
    v_request_id uuid := (SELECT request_id FROM refund_test_state);
    v_result jsonb;
BEGIN
    BEGIN
        PERFORM public.get_event_ticket_refund_submission_context(v_request_id);
        RAISE EXCEPTION 'The refund reviewer unexpectedly obtained provider submission context for their own review.';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;

    v_result := public.review_event_ticket_refund(v_request_id,'approve','Verified original payment and upcoming event eligibility.');
    IF v_result->>'status' IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'Independent Finance approval failed: %.',v_result;
    END IF;

    BEGIN
        PERFORM public.claim_event_ticket_refund_provider_submission(v_request_id);
        RAISE EXCEPTION 'The independent reviewer unexpectedly submitted their own approved review.';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$reviewer_tests$;
RESET ROLE;

-- Financial Viewer can read the event queue but cannot obtain submission context or approve.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','73000000-0000-4000-8000-000000000005',true);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',true);
DO $viewer_tests$
DECLARE
    v_count integer;
    v_request_id uuid := (SELECT request_id FROM refund_test_state);
BEGIN
    SELECT count(*) INTO v_count FROM public.list_event_ticket_refunds('75000000-0000-4000-8000-000000000001',NULL);
    IF v_count<>1 THEN RAISE EXCEPTION 'Financial Viewer should read the authorized event refund queue.'; END IF;

    BEGIN
        PERFORM public.get_event_ticket_refund_submission_context(v_request_id);
        RAISE EXCEPTION 'Financial Viewer unexpectedly obtained refund submission context.';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;

    BEGIN
        PERFORM public.review_event_ticket_refund(v_request_id,'approve','Viewer cannot approve refunds.');
        RAISE EXCEPTION 'Financial Viewer unexpectedly approved a refund.';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$viewer_tests$;
RESET ROLE;

-- A different Finance Submitter claims the single provider attempt.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','73000000-0000-4000-8000-000000000003',true);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',true);
DO $submitter_tests$
DECLARE
    v_request_id uuid := (SELECT request_id FROM refund_test_state);
    v_context jsonb;
    v_claim jsonb;
BEGIN
    v_context := public.get_event_ticket_refund_submission_context(v_request_id);
    IF v_context->>'username' IS DISTINCT FROM 'Finance Submitter'
       OR v_context->>'currency_code' IS DISTINCT FROM 'UGX'
       OR (v_context->>'amount')::numeric IS DISTINCT FROM 25000::numeric THEN
        RAISE EXCEPTION 'Finance submission context returned unexpected original payment details: %.',v_context;
    END IF;

    v_claim := public.claim_event_ticket_refund_provider_submission(v_request_id);
    IF v_claim->>'refund_request_id' IS DISTINCT FROM v_request_id::text THEN
        RAISE EXCEPTION 'Provider submission claim returned an unexpected refund request.';
    END IF;

    BEGIN
        PERFORM public.claim_event_ticket_refund_provider_submission(v_request_id);
        RAISE EXCEPTION 'A second Pesapal submission attempt was allowed.';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
    END;

    BEGIN
        PERFORM public.confirm_event_ticket_refund_settlement(v_request_id,25000,'UGX','SETTLEMENT-1234',pg_catalog.clock_timestamp(),'I did not receive the settlement.');
        RAISE EXCEPTION 'The provider submitter unexpectedly confirmed their own refund settlement.';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$submitter_tests$;
RESET ROLE;

-- A ticket remains blocked from admission while the provider outcome is pending.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','73000000-0000-4000-8000-000000000006',true);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',true);
DO $accountant_checkin$
BEGIN
    BEGIN
        PERFORM public.event_ticket_check_in('75000000-0000-4000-8000-000000000001','BM-TKT-78000000-0000-4000-8000-000000000001');
        RAISE EXCEPTION 'A ticket with a provider refund attempt in progress was checked in.';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
    END;
END;
$accountant_checkin$;
RESET ROLE;

-- Only the trusted server can store the provider response.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','73000000-0000-4000-8000-000000000003',true);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',true);
DO $client_provider_denial$
BEGIN
    BEGIN
        PERFORM public.record_event_ticket_refund_provider_result((SELECT request_id FROM refund_test_state),'accepted','Refund request successfully');
        RAISE EXCEPTION 'An authenticated Finance user directly recorded a Pesapal response.';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$client_provider_denial$;
RESET ROLE;

SET ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role','service_role',true);
SELECT public.record_event_ticket_refund_provider_result((SELECT request_id FROM refund_test_state),'accepted','Refund request successfully');
RESET ROLE;

DO $provider_state$
DECLARE
    v_count integer;
    v_status text;
BEGIN
    SELECT count(*) INTO v_count
      FROM private.event_ticket_refund_provider_events
     WHERE transaction_id='76000000-0000-4000-8000-000000000001'
       AND event_type='submission_started';
    IF v_count<>1 THEN RAISE EXCEPTION 'Exactly one provider submission attempt must exist.'; END IF;

    SELECT status INTO v_status FROM private.event_ticket_refund_requests WHERE id=(SELECT request_id FROM refund_test_state);
    IF v_status IS DISTINCT FROM 'provider_accepted' THEN
        RAISE EXCEPTION 'Provider acceptance must remain pending settlement, not confirmed. Current status: %.',v_status;
    END IF;

    BEGIN
        PERFORM public.record_event_ticket_refund_provider_result((SELECT request_id FROM refund_test_state),'accepted','Duplicate response');
        RAISE EXCEPTION 'A duplicate provider result was accepted.';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
    END;

END;
$provider_state$;

SET ROLE service_role;
DO $service_role_direct_read$
BEGIN
    BEGIN
        PERFORM 1 FROM private.event_ticket_refund_requests;
        RAISE EXCEPTION 'Service role unexpectedly had direct table SELECT on private refund records.';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END;
$service_role_direct_read$;
RESET ROLE;

-- A third Finance user confirms independent settlement evidence.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','73000000-0000-4000-8000-000000000004',true);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',true);
DO $confirmer_tests$
DECLARE
    v_request_id uuid := (SELECT request_id FROM refund_test_state);
    v_result jsonb;
BEGIN
    BEGIN
        PERFORM public.confirm_event_ticket_refund_settlement(
            v_request_id,
            24999,
            'UGX',
            'PESAPAL-SETTLEMENT-REFERENCE-WRONG',
            pg_catalog.clock_timestamp(),
            'This evidence does not match the original ticket payment amount.'
        );
        RAISE EXCEPTION 'A mismatched settlement amount was accepted.';
    EXCEPTION WHEN check_violation THEN NULL;
    END;

    v_result := public.confirm_event_ticket_refund_settlement(
        v_request_id,
        25000,
        'UGX',
        'PESAPAL-SETTLEMENT-REFERENCE-1234',
        pg_catalog.clock_timestamp(),
        'Merchant portal confirms the full UGX refund has settled to the original payer.'
    );
    IF v_result->>'status' IS DISTINCT FROM 'confirmed'
       OR v_result->>'ticket_status' IS DISTINCT FROM 'REVOKED'
       OR v_result->>'accounting_status' IS DISTINCT FROM 'requires_review' THEN
        RAISE EXCEPTION 'Refund settlement confirmation returned an unexpected result: %.',v_result;
    END IF;

    BEGIN
        PERFORM public.confirm_event_ticket_refund_settlement(
            v_request_id,25000,'UGX','PESAPAL-SETTLEMENT-REFERENCE-5678',
            pg_catalog.clock_timestamp(),'This must not settle the same refund twice.'
        );
        RAISE EXCEPTION 'A duplicate refund settlement confirmation was accepted.';
    EXCEPTION WHEN insufficient_privilege OR object_not_in_prerequisite_state THEN NULL;
    END;
END;
$confirmer_tests$;
RESET ROLE;

-- Verify that settlement did not rewrite the original successful payment.
DO $final_state$
DECLARE
    v_payment_status text;
    v_ticket_status text;
    v_transaction_status text;
    v_attendee_status text;
    v_request_status text;
    v_registrations integer;
    v_source_count integer;
    v_audit_count integer;
BEGIN
    SELECT payment_status,ticket_status INTO v_payment_status,v_ticket_status
      FROM public.event_ticket_orders WHERE id='77000000-0000-4000-8000-000000000001';
    SELECT status INTO v_transaction_status
      FROM public.transactions WHERE id='76000000-0000-4000-8000-000000000001';
    SELECT status INTO v_attendee_status
      FROM public.event_attendees WHERE event_ticket_order_id='77000000-0000-4000-8000-000000000001';
    SELECT status INTO v_request_status
      FROM private.event_ticket_refund_requests WHERE id=(SELECT request_id FROM refund_test_state);
    SELECT count(*) INTO v_registrations
      FROM public.event_registrations WHERE event_ticket_order_id='77000000-0000-4000-8000-000000000001';
    SELECT count(*) INTO v_source_count
      FROM public.accounting_source_events
     WHERE source_transaction_id='76000000-0000-4000-8000-000000000001'
       AND event_type='ticket_refund_confirmed' AND status='requires_review';
    SELECT count(*) INTO v_audit_count
      FROM private.event_ticket_refund_audit WHERE refund_request_id=(SELECT request_id FROM refund_test_state);

    IF v_payment_status IS DISTINCT FROM 'REFUNDED'
       OR v_ticket_status IS DISTINCT FROM 'REVOKED'
       OR v_transaction_status IS DISTINCT FROM 'COMPLETED'
       OR v_attendee_status IS DISTINCT FROM 'revoked'
       OR v_request_status IS DISTINCT FROM 'confirmed'
       OR v_registrations<>1 OR v_source_count<>1 OR v_audit_count<>5 THEN
        RAISE EXCEPTION 'Final refund state is inconsistent: order %, ticket %, transaction %, attendee %, request %, registrations %, source events %, audit events %.',
            v_payment_status,v_ticket_status,v_transaction_status,v_attendee_status,v_request_status,v_registrations,v_source_count,v_audit_count;
    END IF;
END;
$final_state$;

-- A refunded/revoked ticket cannot be checked in after settlement.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','73000000-0000-4000-8000-000000000006',true);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',true);
DO $post_refund_checkin$
BEGIN
    BEGIN
        PERFORM public.event_ticket_check_in('75000000-0000-4000-8000-000000000001','BM-TKT-78000000-0000-4000-8000-000000000001');
        RAISE EXCEPTION 'A refunded/revoked ticket was checked in.';
    EXCEPTION WHEN check_violation THEN NULL;
    END;
END;
$post_refund_checkin$;
RESET ROLE;

-- A second request simulates a provider timeout. Finance later confirms from the
-- merchant portal that no refund was paid, which releases the hold without
-- allowing a second Pesapal submission.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','73000000-0000-4000-8000-000000000001',true);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',true);
INSERT INTO refund_unknown_test_state(request_id)
SELECT (public.request_event_ticket_refund(
    '77000000-0000-4000-8000-000000000008',
    'The provider request timed out and Finance must reconcile the payment.'
)->>'refund_request_id')::uuid;
RESET ROLE;

SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','73000000-0000-4000-8000-000000000002',true);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',true);
SELECT public.review_event_ticket_refund(
    (SELECT request_id FROM refund_unknown_test_state),
    'approve',
    'Verified the second original payment and upcoming event.'
);
RESET ROLE;

SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','73000000-0000-4000-8000-000000000003',true);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',true);
SELECT public.claim_event_ticket_refund_provider_submission(
    (SELECT request_id FROM refund_unknown_test_state)
);
RESET ROLE;

SET ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role','service_role',true);
SELECT public.record_event_ticket_refund_provider_result(
    (SELECT request_id FROM refund_unknown_test_state),
    'unknown',
    'Timeout: no reliable provider response.'
);
RESET ROLE;

SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','73000000-0000-4000-8000-000000000004',true);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',true);
DO $not_refunded_resolution$
DECLARE
    v_request_id uuid := (SELECT request_id FROM refund_unknown_test_state);
    v_result jsonb;
BEGIN
    v_result := public.resolve_event_ticket_refund_not_settled(
        v_request_id,
        'MERCHANT-RECON-REFERENCE-9988',
        'Merchant portal confirms no refund was processed for this payment.'
    );

    IF v_result->>'status' IS DISTINCT FROM 'provider_rejected'
       OR v_result->>'ticket_status' IS DISTINCT FROM 'ISSUED'
       OR v_result->>'resubmission_allowed' IS DISTINCT FROM 'false' THEN
        RAISE EXCEPTION 'Not-refunded resolution returned an unexpected result: %.',v_result;
    END IF;
END;
$not_refunded_resolution$;
RESET ROLE;

-- The still-issued ticket can be admitted again after independent no-refund evidence.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','73000000-0000-4000-8000-000000000006',true);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',true);
DO $ticket_released$
DECLARE
    v_result jsonb;
BEGIN
    v_result := public.event_ticket_check_in(
        '75000000-0000-4000-8000-000000000001',
        'BM-TKT-78000000-0000-4000-8000-000000000006'
    );

    IF v_result->>'status' IS DISTINCT FROM 'checked_in' THEN
        RAISE EXCEPTION 'Ticket was not returned to admission after independent no-refund reconciliation: %.',v_result;
    END IF;
END;
$ticket_released$;
RESET ROLE;

-- Reconciliation does not permit retrying the one provider attempt.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','73000000-0000-4000-8000-000000000003',true);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',true);
DO $no_retry$
BEGIN
    BEGIN
        PERFORM public.claim_event_ticket_refund_provider_submission(
            (SELECT request_id FROM refund_unknown_test_state)
        );
        RAISE EXCEPTION 'A provider refund was resubmitted after reconciliation.';
    EXCEPTION WHEN object_not_in_prerequisite_state THEN NULL;
    END;
END;
$no_retry$;
RESET ROLE;

DO $no_refund_final_state$
DECLARE
    v_status text;
    v_payment_status text;
    v_ticket_status text;
    v_transaction_status text;
    v_attempts integer;
    v_checkins integer;
BEGIN
    SELECT status INTO v_status
      FROM private.event_ticket_refund_requests
     WHERE id=(SELECT request_id FROM refund_unknown_test_state);
    SELECT payment_status,ticket_status
      INTO v_payment_status,v_ticket_status
      FROM public.event_ticket_orders
     WHERE id='77000000-0000-4000-8000-000000000008';
    SELECT status INTO v_transaction_status
      FROM public.transactions
     WHERE id='76000000-0000-4000-8000-000000000008';
    SELECT count(*) INTO v_attempts
      FROM private.event_ticket_refund_provider_events
     WHERE transaction_id='76000000-0000-4000-8000-000000000008'
       AND event_type='submission_started';
    SELECT count(*) INTO v_checkins
      FROM private.event_checkins
     WHERE event_ticket_order_id='77000000-0000-4000-8000-000000000008';

    IF v_status IS DISTINCT FROM 'provider_rejected'
       OR v_payment_status IS DISTINCT FROM 'COMPLETED'
       OR v_ticket_status IS DISTINCT FROM 'ISSUED'
       OR v_transaction_status IS DISTINCT FROM 'COMPLETED'
       OR v_attempts<>1
       OR v_checkins<>1 THEN
        RAISE EXCEPTION 'No-refund reconciliation state is inconsistent: request %, payment %, ticket %, transaction %, attempts %, check-ins %.',
            v_status,v_payment_status,v_ticket_status,v_transaction_status,v_attempts,v_checkins;
    END IF;
END;
$no_refund_final_state$;

DO $immutable$
BEGIN
    BEGIN
        UPDATE private.event_ticket_refund_audit SET reason='mutated'
         WHERE refund_request_id=(SELECT request_id FROM refund_test_state);
        RAISE EXCEPTION 'Refund audit evidence was mutable.';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;

    BEGIN
        DELETE FROM private.event_ticket_refund_settlements
         WHERE refund_request_id=(SELECT request_id FROM refund_test_state);
        RAISE EXCEPTION 'Refund settlement evidence was deletable.';
    EXCEPTION WHEN SQLSTATE '55000' THEN NULL;
    END;
END;
$immutable$;

SELECT 'EVENT TICKET REFUND V1 POSTGRESQL 17 CONTRACT PASSED' AS result;
ROLLBACK;
