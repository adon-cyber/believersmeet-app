-- PostgreSQL 17 runtime contract for the private event-ticket refund ledger.
-- Runs only against the disposable CI database created by its workflow.
BEGIN;

CREATE FUNCTION public.test_expect_sqlstate(
    p_label TEXT,
    p_sql TEXT,
    p_expected_state TEXT
)
RETURNS VOID
LANGUAGE plpgsql
AS $function$
DECLARE
    v_state TEXT;
    v_message TEXT;
BEGIN
    BEGIN
        EXECUTE p_sql;
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS
            v_state = RETURNED_SQLSTATE,
            v_message = MESSAGE_TEXT;
        IF v_state = p_expected_state THEN
            RAISE NOTICE 'PASS: % (SQLSTATE %)', p_label, v_state;
            RETURN;
        END IF;
        RAISE EXCEPTION 'FAIL: % expected SQLSTATE %, got %: %',
            p_label, p_expected_state, v_state, v_message
            USING ERRCODE = 'P0001';
    END;

    RAISE EXCEPTION 'FAIL: % expected SQLSTATE %, but no error was raised.',
        p_label, p_expected_state
        USING ERRCODE = 'P0001';
END;
$function$;

CREATE FUNCTION public.test_assert(p_condition BOOLEAN,p_label TEXT)
RETURNS VOID
LANGUAGE plpgsql
AS $function$
BEGIN
    IF p_condition IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'FAIL: %', p_label USING ERRCODE = 'P0001';
    END IF;
    RAISE NOTICE 'PASS: %', p_label;
END;
$function$;

INSERT INTO auth.users(id) VALUES
('10000000-0000-4000-8000-000000000001'),
('10000000-0000-4000-8000-000000000002'),
('10000000-0000-4000-8000-000000000003'),
('10000000-0000-4000-8000-000000000004'),
('10000000-0000-4000-8000-000000000005');

INSERT INTO public.churches(id) VALUES
('20000000-0000-4000-8000-000000000001'),
('20000000-0000-4000-8000-000000000002');

INSERT INTO public.events(id,church_id) VALUES
('30000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001'),
('30000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001'),
('30000000-0000-4000-8000-000000000003','20000000-0000-4000-8000-000000000002');

INSERT INTO public.transactions(
    id,church_id,user_id,merchant_reference,amount,currency,
    payment_type,payment_method,status
) VALUES
(
 '40000000-0000-4000-8000-000000000001',
 '20000000-0000-4000-8000-000000000001',
 '10000000-0000-4000-8000-000000000001',
 'BM-TICKET-50000000-0000-4000-8000-000000000001',
 125.00,'USD','event_ticket','pesapal','COMPLETED'
),
(
 '40000000-0000-4000-8000-000000000002',
 '20000000-0000-4000-8000-000000000001',
 '10000000-0000-4000-8000-000000000005',
 'BM-TICKET-50000000-0000-4000-8000-000000000002',
 50000,'UGX','event_ticket','pesapal','COMPLETED'
),
(
 '40000000-0000-4000-8000-000000000003',
 '20000000-0000-4000-8000-000000000001',
 '10000000-0000-4000-8000-000000000001',
 'BM-TICKET-50000000-0000-4000-8000-000000000003',
 10000,'UGX','event_ticket','pesapal','PENDING'
),
(
 '40000000-0000-4000-8000-000000000004',
 '20000000-0000-4000-8000-000000000001',
 '10000000-0000-4000-8000-000000000005',
 'BM-TICKET-50000000-0000-4000-8000-000000000004',
 80000,'UGX','event_ticket','pesapal','COMPLETED'
),
(
 '40000000-0000-4000-8000-000000000005',
 '20000000-0000-4000-8000-000000000002',
 '10000000-0000-4000-8000-000000000001',
 'BM-TICKET-50000000-0000-4000-8000-000000000005',
 30000,'UGX','event_ticket','pesapal','COMPLETED'
);

INSERT INTO public.event_ticket_orders(
    id,church_id,event_id,buyer_user_id,merchant_reference,transaction_id,
    amount,currency_code,currency_minor_unit_exponent,payment_status,ticket_status
) VALUES
(
 '50000000-0000-4000-8000-000000000001',
 '20000000-0000-4000-8000-000000000001',
 '30000000-0000-4000-8000-000000000001',
 '10000000-0000-4000-8000-000000000001',
 'BM-TICKET-50000000-0000-4000-8000-000000000001',
 '40000000-0000-4000-8000-000000000001',
 125.00,'USD',2,'COMPLETED','ISSUED'
),
(
 '50000000-0000-4000-8000-000000000002',
 '20000000-0000-4000-8000-000000000001',
 '30000000-0000-4000-8000-000000000002',
 '10000000-0000-4000-8000-000000000005',
 'BM-TICKET-50000000-0000-4000-8000-000000000002',
 '40000000-0000-4000-8000-000000000002',
 50000,'UGX',0,'COMPLETED','ISSUED'
),
(
 '50000000-0000-4000-8000-000000000003',
 '20000000-0000-4000-8000-000000000001',
 '30000000-0000-4000-8000-000000000001',
 '10000000-0000-4000-8000-000000000001',
 'BM-TICKET-50000000-0000-4000-8000-000000000003',
 '40000000-0000-4000-8000-000000000003',
 10000,'UGX',0,'PENDING','NOT_ISSUED'
),
(
 '50000000-0000-4000-8000-000000000004',
 '20000000-0000-4000-8000-000000000001',
 '30000000-0000-4000-8000-000000000002',
 '10000000-0000-4000-8000-000000000005',
 'BM-TICKET-50000000-0000-4000-8000-000000000004',
 '40000000-0000-4000-8000-000000000004',
 80000,'UGX',0,'COMPLETED','ISSUED'
),
(
 '50000000-0000-4000-8000-000000000005',
 '20000000-0000-4000-8000-000000000002',
 '30000000-0000-4000-8000-000000000003',
 '10000000-0000-4000-8000-000000000001',
 'BM-TICKET-50000000-0000-4000-8000-000000000005',
 '40000000-0000-4000-8000-000000000005',
 30000,'UGX',0,'COMPLETED','ISSUED'
);

-- A requester may also hold the approval role; identity separation must still
-- block them from deciding their own request. A different user is the reviewer.
INSERT INTO public.test_church_financial_permissions(user_id,church_id,permission_key) VALUES
('10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','accounting.event_ticket_refunds.approve'),
('10000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001','accounting.event_ticket_refunds.approve');

-- Main request: full refund amount is used in this contract. Partial-refund
-- policy and card/mobile-money capability remain product/provider decisions.
INSERT INTO private.event_ticket_refund_requests(
    id,church_id,event_id,order_id,transaction_id,buyer_user_id,
    requested_by_user_id,request_source,request_idempotency_key,
    original_amount,requested_amount,currency_code,currency_minor_unit_exponent,reason
) VALUES (
    '60000000-0000-4000-8000-000000000001',
    '20000000-0000-4000-8000-000000000001',
    '30000000-0000-4000-8000-000000000001',
    '50000000-0000-4000-8000-000000000001',
    '40000000-0000-4000-8000-000000000001',
    '10000000-0000-4000-8000-000000000001',
    '10000000-0000-4000-8000-000000000001',
    'buyer',
    '70000000-0000-4000-8000-000000000001',
    125.00,125.00,'USD',2,
    'Event registration refund request for testing.'
);

SELECT public.test_expect_sqlstate(
    'active pending payment cannot enter refund ledger',
    $sql$INSERT INTO private.event_ticket_refund_requests(
        church_id,event_id,order_id,transaction_id,buyer_user_id,requested_by_user_id,
        request_source,request_idempotency_key,original_amount,requested_amount,
        currency_code,currency_minor_unit_exponent,reason
    ) VALUES (
        '20000000-0000-4000-8000-000000000001',
        '30000000-0000-4000-8000-000000000001',
        '50000000-0000-4000-8000-000000000003',
        '40000000-0000-4000-8000-000000000003',
        '10000000-0000-4000-8000-000000000001',
        '10000000-0000-4000-8000-000000000001',
        'buyer','70000000-0000-4000-8000-000000000003',
        10000,10000,'UGX',0,'Pending payment must be denied.'
    )$sql$,
    '23514'
);

SELECT public.test_expect_sqlstate(
    'refund amount must respect immutable currency exponent',
    $sql$INSERT INTO private.event_ticket_refund_requests(
        church_id,event_id,order_id,transaction_id,buyer_user_id,requested_by_user_id,
        request_source,request_idempotency_key,original_amount,requested_amount,
        currency_code,currency_minor_unit_exponent,reason
    ) VALUES (
        '20000000-0000-4000-8000-000000000001',
        '30000000-0000-4000-8000-000000000001',
        '50000000-0000-4000-8000-000000000001',
        '40000000-0000-4000-8000-000000000001',
        '10000000-0000-4000-8000-000000000001',
        '10000000-0000-4000-8000-000000000001',
        'buyer','70000000-0000-4000-8000-000000000004',
        125.00,125.001,'USD',2,'Invalid currency precision request.'
    )$sql$,
    '22023'
);

SELECT public.test_expect_sqlstate(
    'refund request cannot exceed original payment',
    $sql$INSERT INTO private.event_ticket_refund_requests(
        church_id,event_id,order_id,transaction_id,buyer_user_id,requested_by_user_id,
        request_source,request_idempotency_key,original_amount,requested_amount,
        currency_code,currency_minor_unit_exponent,reason
    ) VALUES (
        '20000000-0000-4000-8000-000000000001',
        '30000000-0000-4000-8000-000000000001',
        '50000000-0000-4000-8000-000000000001',
        '40000000-0000-4000-8000-000000000001',
        '10000000-0000-4000-8000-000000000001',
        '10000000-0000-4000-8000-000000000001',
        'buyer','70000000-0000-4000-8000-000000000005',
        125.00,130.00,'USD',2,'Exceeds original payment.'
    )$sql$,
    '23514'
);

SELECT public.test_expect_sqlstate(
    'cross-church transaction cannot be attached to refund request',
    $sql$INSERT INTO private.event_ticket_refund_requests(
        church_id,event_id,order_id,transaction_id,buyer_user_id,requested_by_user_id,
        request_source,request_idempotency_key,original_amount,requested_amount,
        currency_code,currency_minor_unit_exponent,reason
    ) VALUES (
        '20000000-0000-4000-8000-000000000001',
        '30000000-0000-4000-8000-000000000001',
        '50000000-0000-4000-8000-000000000001',
        '40000000-0000-4000-8000-000000000005',
        '10000000-0000-4000-8000-000000000001',
        '10000000-0000-4000-8000-000000000001',
        'buyer','70000000-0000-4000-8000-000000000006',
        125.00,125.00,'USD',2,'Cross church must be denied.'
    )$sql$,
    '23503'
);

SELECT public.test_expect_sqlstate(
    'only one active refund request per original payment',
    $sql$INSERT INTO private.event_ticket_refund_requests(
        church_id,event_id,order_id,transaction_id,buyer_user_id,requested_by_user_id,
        request_source,request_idempotency_key,original_amount,requested_amount,
        currency_code,currency_minor_unit_exponent,reason
    ) VALUES (
        '20000000-0000-4000-8000-000000000001',
        '30000000-0000-4000-8000-000000000001',
        '50000000-0000-4000-8000-000000000001',
        '40000000-0000-4000-8000-000000000001',
        '10000000-0000-4000-8000-000000000001',
        '10000000-0000-4000-8000-000000000001',
        'buyer','70000000-0000-4000-8000-000000000007',
        125.00,125.00,'USD',2,'Duplicate active request.'
    )$sql$,
    '23505'
);

-- The requester deliberately has the approval permission in the fixture.
-- Maker-checker must reject them because identity, not role selection, matters.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',TRUE);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',TRUE);
SELECT public.test_expect_sqlstate(
    'requester cannot approve own refund even when assigned approval permission',
    $sql$SELECT public.event_ticket_refund_decide(
        '60000000-0000-4000-8000-000000000001','approved','Self approval must fail.'
    )$sql$,
    '42501'
);
RESET ROLE;

-- A separate user with the dedicated church-scoped permission can approve.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',TRUE);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',TRUE);
SELECT public.event_ticket_refund_decide(
    '60000000-0000-4000-8000-000000000001','approved','Reviewed and approved independently.'
);
RESET ROLE;

DO $approved$
BEGIN
    IF (SELECT request_status FROM private.event_ticket_refund_requests
         WHERE id = '60000000-0000-4000-8000-000000000001') IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'Approved refund request did not advance to APPROVED.';
    END IF;
    IF (SELECT actor_user_id FROM private.event_ticket_refund_decisions
         WHERE refund_request_id = '60000000-0000-4000-8000-000000000001')
       = '10000000-0000-4000-8000-000000000001'::UUID THEN
        RAISE EXCEPTION 'Requester identity was incorrectly recorded as the approver.';
    END IF;
END;
$approved$;

-- A service-role-only claim is the one-time gate immediately before a future
-- trusted server provider call. This migration itself never calls Pesapal.
SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role','service_role',TRUE);
SELECT (public.event_ticket_refund_claim_provider_submission(
    '60000000-0000-4000-8000-000000000001',
    '80000000-0000-4000-8000-000000000001'
)->>'attempt_id') AS main_attempt_id \gset

-- Switch to a genuine authenticated role for browser privilege checks.
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',TRUE);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',TRUE);
SELECT public.test_expect_sqlstate(
    'authenticated browser cannot claim provider refund submission',
    $sql$SELECT public.event_ticket_refund_claim_provider_submission(
        '60000000-0000-4000-8000-000000000001',
        '80000000-0000-4000-8000-000000000009'
    )$sql$,
    '42501'
);
SELECT public.test_expect_sqlstate(
    'authenticated browser cannot record provider outcome',
    pg_catalog.format(
        'SELECT public.event_ticket_refund_record_provider_outcome(%L::UUID,%L,%L,%L,%L)',
        :'main_attempt_id',
        'accepted',
        '200',
        'provider-ref-1',
        'accepted'
    ),
    '42501'
);
RESET ROLE;

SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role','service_role',TRUE);
SELECT public.test_assert(
    (public.event_ticket_refund_claim_provider_submission(
        '60000000-0000-4000-8000-000000000001',
        '80000000-0000-4000-8000-000000000009'
    )->>'idempotent_replay')::BOOLEAN IS TRUE,
    'claim retry returns the existing provider attempt'
);
SELECT public.test_assert(
    (public.event_ticket_refund_claim_provider_submission(
        '60000000-0000-4000-8000-000000000001',
        '80000000-0000-4000-8000-000000000009'
    )->>'submit_provider_again')::BOOLEAN IS FALSE,
    'claim retry cannot authorize a second provider submission'
);
RESET ROLE;

DO $claim$
BEGIN
    IF (SELECT count(*) FROM private.event_ticket_refund_provider_attempts
         WHERE transaction_id = '40000000-0000-4000-8000-000000000001') <> 1 THEN
        RAISE EXCEPTION 'Provider idempotency allowed more than one attempt for one payment.';
    END IF;
END;
$claim$;

-- Simulate the provider accepting the request. Accepted is pending settlement,
-- not a completed refund, and must not alter the original transaction or ticket.
SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role','service_role',TRUE);
SELECT public.test_expect_sqlstate(
    'provider status 500 cannot be classified as accepted',
    pg_catalog.format(
        'SELECT public.event_ticket_refund_record_provider_outcome(%L::UUID,%L,%L,%L,%L)',
        :'main_attempt_id','accepted','500','provider-ref-1','must not accept provider rejection'
    ),
    '22023'
);
SELECT public.event_ticket_refund_record_provider_outcome(
    :'main_attempt_id'::UUID,'accepted','200','provider-ref-1',
    'Pesapal accepted the refund request; merchant processing remains pending.'
);
RESET ROLE;

DO $accepted$
BEGIN
    IF (SELECT request_status FROM private.event_ticket_refund_requests
         WHERE id = '60000000-0000-4000-8000-000000000001') IS DISTINCT FROM 'provider_accepted' THEN
        RAISE EXCEPTION 'Provider acceptance did not remain in the pending state.';
    END IF;
    IF (SELECT payment_status FROM public.event_ticket_orders
         WHERE id = '50000000-0000-4000-8000-000000000001') IS DISTINCT FROM 'COMPLETED'
       OR (SELECT ticket_status FROM public.event_ticket_orders
            WHERE id = '50000000-0000-4000-8000-000000000001') IS DISTINCT FROM 'ISSUED'
       OR (SELECT status FROM public.transactions
            WHERE id = '40000000-0000-4000-8000-000000000001') IS DISTINCT FROM 'COMPLETED' THEN
        RAISE EXCEPTION 'Provider acceptance incorrectly changed the original payment or issued ticket.';
    END IF;
    IF (SELECT count(*) FROM private.event_ticket_refund_settlement_evidence
         WHERE refund_request_id = '60000000-0000-4000-8000-000000000001') <> 0 THEN
        RAISE EXCEPTION 'Provider acceptance incorrectly created settlement evidence.';
    END IF;
END;
$accepted$;

SELECT public.test_expect_sqlstate(
    'accepted provider attempt cannot be rewritten',
    $sql$UPDATE private.event_ticket_refund_provider_attempts
       SET attempt_status = 'claimed'
     WHERE id = (SELECT id FROM private.event_ticket_refund_provider_attempts
                  WHERE refund_request_id = '60000000-0000-4000-8000-000000000001')$sql$,
    '55000'
);

SELECT public.test_expect_sqlstate(
    'decision history cannot be updated',
    $sql$UPDATE private.event_ticket_refund_decisions
       SET reason = 'rewritten decision'
     WHERE refund_request_id = '60000000-0000-4000-8000-000000000001'$sql$,
    '55000'
);

SELECT public.test_expect_sqlstate(
    'provider event history cannot be deleted',
    $sql$DELETE FROM private.event_ticket_refund_provider_events
      WHERE provider_attempt_id = (
          SELECT id FROM private.event_ticket_refund_provider_attempts
           WHERE refund_request_id = '60000000-0000-4000-8000-000000000001'
      )$sql$,
    '55000'
);

-- Settlement evidence must match the approved request and be recorded/verified
-- by independent users separate from both requester and approver.
INSERT INTO private.event_ticket_refund_settlement_evidence(
    church_id,refund_request_id,transaction_id,evidence_type,evidence_reference,
    evidence_sha256,settlement_amount,settlement_currency,
    recorded_by_user_id,verified_by_user_id,verified_at
) VALUES (
    '20000000-0000-4000-8000-000000000001',
    '60000000-0000-4000-8000-000000000001',
    '40000000-0000-4000-8000-000000000001',
    'merchant_portal','merchant-portal-case-001',
    pg_catalog.repeat('a',64),125.00,'USD',
    '10000000-0000-4000-8000-000000000004',
    '10000000-0000-4000-8000-000000000003',
    pg_catalog.clock_timestamp()
);

SELECT public.test_expect_sqlstate(
    'settlement evidence must match approved amount and currency',
    $sql$INSERT INTO private.event_ticket_refund_settlement_evidence(
        church_id,refund_request_id,transaction_id,evidence_type,evidence_reference,
        evidence_sha256,settlement_amount,settlement_currency,
        recorded_by_user_id,verified_by_user_id,verified_at
    ) VALUES (
        '20000000-0000-4000-8000-000000000001',
        '60000000-0000-4000-8000-000000000001',
        '40000000-0000-4000-8000-000000000001',
        'merchant_portal','wrong-amount',
        pg_catalog.repeat('b',64),124.00,'USD',
        '10000000-0000-4000-8000-000000000004',
        '10000000-0000-4000-8000-000000000003',
        pg_catalog.clock_timestamp()
    )$sql$,
    '23514'
);

SELECT public.test_expect_sqlstate(
    'settlement verifier cannot be the original approver',
    $sql$INSERT INTO private.event_ticket_refund_settlement_evidence(
        church_id,refund_request_id,transaction_id,evidence_type,evidence_reference,
        evidence_sha256,settlement_amount,settlement_currency,
        recorded_by_user_id,verified_by_user_id,verified_at
    ) VALUES (
        '20000000-0000-4000-8000-000000000001',
        '60000000-0000-4000-8000-000000000001',
        '40000000-0000-4000-8000-000000000001',
        'merchant_portal','same-approver',
        pg_catalog.repeat('c',64),125.00,'USD',
        '10000000-0000-4000-8000-000000000004',
        '10000000-0000-4000-8000-000000000002',
        pg_catalog.clock_timestamp()
    )$sql$,
    '42501'
);

SELECT public.test_expect_sqlstate(
    'refund request cannot be deleted',
    $sql$DELETE FROM private.event_ticket_refund_requests
      WHERE id = '60000000-0000-4000-8000-000000000001'$sql$,
    '55000'
);

SELECT public.test_expect_sqlstate(
    'provider attempt cannot be deleted',
    $sql$DELETE FROM private.event_ticket_refund_provider_attempts
      WHERE transaction_id = '40000000-0000-4000-8000-000000000001'$sql$,
    '55000'
);

SELECT public.test_expect_sqlstate(
    'refund requests cannot be truncated',
    $sql$TRUNCATE TABLE private.event_ticket_refund_requests CASCADE$sql$,
    '55000'
);

SELECT public.test_expect_sqlstate(
    'provider attempts cannot be truncated',
    $sql$TRUNCATE TABLE private.event_ticket_refund_provider_attempts CASCADE$sql$,
    '55000'
);

SELECT public.test_expect_sqlstate(
    'settlement recorder cannot be the original approver',
    $sql$INSERT INTO private.event_ticket_refund_settlement_evidence(
        church_id,refund_request_id,transaction_id,evidence_type,evidence_reference,
        evidence_sha256,settlement_amount,settlement_currency,
        recorded_by_user_id,verified_by_user_id,verified_at
    ) VALUES (
        '20000000-0000-4000-8000-000000000001',
        '60000000-0000-4000-8000-000000000001',
        '40000000-0000-4000-8000-000000000001',
        'merchant_portal','same-approver-recorder',
        pg_catalog.repeat('d',64),125.00,'USD',
        '10000000-0000-4000-8000-000000000002',
        '10000000-0000-4000-8000-000000000003',
        pg_catalog.clock_timestamp()
    )$sql$,
    '42501'
);

SELECT public.test_expect_sqlstate(
    'settlement evidence is append-only',
    $sql$UPDATE private.event_ticket_refund_settlement_evidence
       SET evidence_reference = 'edited'
     WHERE refund_request_id = '60000000-0000-4000-8000-000000000001'$sql$,
    '55000'
);

-- A provider rejection ends the first internal request, but still consumes the
-- single provider submission allowance for that transaction. A later internal
-- request cannot cause another Pesapal call for the same payment.
INSERT INTO private.event_ticket_refund_requests(
    id,church_id,event_id,order_id,transaction_id,buyer_user_id,
    requested_by_user_id,request_source,request_idempotency_key,
    original_amount,requested_amount,currency_code,currency_minor_unit_exponent,reason
) VALUES (
    '60000000-0000-4000-8000-000000000004',
    '20000000-0000-4000-8000-000000000001',
    '30000000-0000-4000-8000-000000000002',
    '50000000-0000-4000-8000-000000000004',
    '40000000-0000-4000-8000-000000000004',
    '10000000-0000-4000-8000-000000000005',
    '10000000-0000-4000-8000-000000000005',
    'buyer','70000000-0000-4000-8000-000000000004',
    80000,80000,'UGX',0,'Provider rejection test request.'
);

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',TRUE);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',TRUE);
SELECT public.event_ticket_refund_decide(
    '60000000-0000-4000-8000-000000000004','approved','Approved for provider contract test.'
);
RESET ROLE;

SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role','service_role',TRUE);
SELECT (public.event_ticket_refund_claim_provider_submission(
    '60000000-0000-4000-8000-000000000004',
    '80000000-0000-4000-8000-000000000004'
)->>'attempt_id') AS rejected_attempt_id \gset
SELECT public.event_ticket_refund_record_provider_outcome(
    :'rejected_attempt_id'::UUID,'rejected','500','provider-ref-4',
    'Provider rejected this refund request.'
);
RESET ROLE;

INSERT INTO private.event_ticket_refund_requests(
    id,church_id,event_id,order_id,transaction_id,buyer_user_id,
    requested_by_user_id,request_source,request_idempotency_key,
    original_amount,requested_amount,currency_code,currency_minor_unit_exponent,reason
) VALUES (
    '60000000-0000-4000-8000-000000000005',
    '20000000-0000-4000-8000-000000000001',
    '30000000-0000-4000-8000-000000000002',
    '50000000-0000-4000-8000-000000000004',
    '40000000-0000-4000-8000-000000000004',
    '10000000-0000-4000-8000-000000000005',
    '10000000-0000-4000-8000-000000000005',
    'buyer','70000000-0000-4000-8000-000000000005',
    80000,80000,'UGX',0,'Second internal request after provider rejection.'
);

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',TRUE);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',TRUE);
SELECT public.event_ticket_refund_decide(
    '60000000-0000-4000-8000-000000000005','approved','Second internal approval for duplicate-provider guard.'
);
RESET ROLE;

SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role','service_role',TRUE);
SELECT public.test_expect_sqlstate(
    'provider cannot submit twice for one original payment after rejection',
    $sql$SELECT public.event_ticket_refund_claim_provider_submission(
        '60000000-0000-4000-8000-000000000005',
        '80000000-0000-4000-8000-000000000005'
    )$sql$,
    '55000'
);
RESET ROLE;

-- A network-ambiguous response is permanently MANUAL_REVIEW; replays only
-- return the existing claim and never authorize another provider submission.
INSERT INTO private.event_ticket_refund_requests(
    id,church_id,event_id,order_id,transaction_id,buyer_user_id,
    requested_by_user_id,request_source,request_idempotency_key,
    original_amount,requested_amount,currency_code,currency_minor_unit_exponent,reason
) VALUES (
    '60000000-0000-4000-8000-000000000002',
    '20000000-0000-4000-8000-000000000001',
    '30000000-0000-4000-8000-000000000002',
    '50000000-0000-4000-8000-000000000002',
    '40000000-0000-4000-8000-000000000002',
    '10000000-0000-4000-8000-000000000005',
    '10000000-0000-4000-8000-000000000005',
    'buyer','70000000-0000-4000-8000-000000000002',
    50000,50000,'UGX',0,'Ambiguous provider timeout contract test.'
);

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',TRUE);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',TRUE);
SELECT public.event_ticket_refund_decide(
    '60000000-0000-4000-8000-000000000002','approved','Approved for timeout contract test.'
);
RESET ROLE;

SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role','service_role',TRUE);
SELECT (public.event_ticket_refund_claim_provider_submission(
    '60000000-0000-4000-8000-000000000002',
    '80000000-0000-4000-8000-000000000002'
)->>'attempt_id') AS unknown_attempt_id \gset
SELECT public.event_ticket_refund_record_provider_outcome(
    :'unknown_attempt_id'::UUID,'unknown',NULL,NULL,
    'Provider outcome could not be confirmed; manual review required.'
);
RESET ROLE;

SELECT public.test_assert(
    (SELECT request_status = 'requires_review'
       FROM private.event_ticket_refund_requests
      WHERE id = '60000000-0000-4000-8000-000000000002'),
    'ambiguous provider outcome enters manual review'
);
SELECT public.test_assert(
    (public.event_ticket_refund_claim_provider_submission(
        '60000000-0000-4000-8000-000000000002',
        '80000000-0000-4000-8000-000000000008'
    )->>'submit_provider_again')::BOOLEAN IS FALSE,
    'ambiguous provider retry never triggers a second submission'
);
SELECT public.test_assert(
    (SELECT payment_status = 'COMPLETED' AND ticket_status = 'ISSUED'
       FROM public.event_ticket_orders
      WHERE id = '50000000-0000-4000-8000-000000000002'),
    'ambiguous provider outcome leaves original payment and ticket unchanged'
);

-- All private tables remain inaccessible to API roles directly, and all RLS
-- boundaries are forced. Only the explicit RPC execution grants are exposed.
DO $security$
DECLARE
    v_name TEXT;
BEGIN
    FOREACH v_name IN ARRAY ARRAY[
        'event_ticket_refund_requests',
        'event_ticket_refund_decisions',
        'event_ticket_refund_provider_attempts',
        'event_ticket_refund_provider_events',
        'event_ticket_refund_settlement_evidence'
    ] LOOP
        IF pg_catalog.has_table_privilege('anon','private.' || v_name,'SELECT')
           OR pg_catalog.has_table_privilege('authenticated','private.' || v_name,'SELECT')
           OR pg_catalog.has_table_privilege('service_role','private.' || v_name,'SELECT')
           OR pg_catalog.has_table_privilege('anon','private.' || v_name,'INSERT')
           OR pg_catalog.has_table_privilege('authenticated','private.' || v_name,'INSERT')
           OR pg_catalog.has_table_privilege('service_role','private.' || v_name,'INSERT') THEN
            RAISE EXCEPTION 'Direct API-role privileges unexpectedly exist for private.%.', v_name;
        END IF;
        IF (SELECT relrowsecurity FROM pg_catalog.pg_class WHERE oid = pg_catalog.to_regclass('private.' || v_name)) IS NOT TRUE
           OR (SELECT relforcerowsecurity FROM pg_catalog.pg_class WHERE oid = pg_catalog.to_regclass('private.' || v_name)) IS NOT TRUE THEN
            RAISE EXCEPTION 'RLS/Force-RLS is not enabled for private.%.', v_name;
        END IF;
    END LOOP;

    IF pg_catalog.has_function_privilege('anon','public.event_ticket_refund_decide(uuid,text,text)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_decide(uuid,text,text)','EXECUTE')
       OR pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_claim_provider_submission(uuid,uuid)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_claim_provider_submission(uuid,uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_record_provider_outcome(uuid,text,text,text,text)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_record_provider_outcome(uuid,text,text,text,text)','EXECUTE') THEN
        RAISE EXCEPTION 'Refund RPC grants do not match the authorization contract.';
    END IF;
END;
$security$;

SELECT 'EVENT TICKET REFUND LEDGER POSTGRESQL 17 CONTRACT: PASS' AS result;

ROLLBACK;
