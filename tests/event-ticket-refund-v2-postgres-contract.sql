-- PostgreSQL 17 runtime contract for the private event-ticket refund V2 ledger.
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
('10000000-0000-4000-8000-000000000005'),
('10000000-0000-4000-8000-000000000006'),
('10000000-0000-4000-8000-000000000007'),
('10000000-0000-4000-8000-000000000008'),
('10000000-0000-4000-8000-000000000009');

INSERT INTO public.churches(id) VALUES
('20000000-0000-4000-8000-000000000001'),
('20000000-0000-4000-8000-000000000002');

INSERT INTO public.profiles(id,church_id,status,is_blocked) VALUES
('10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','active',FALSE),
('10000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001','active',FALSE),
('10000000-0000-4000-8000-000000000003','20000000-0000-4000-8000-000000000002','inactive',FALSE),
('10000000-0000-4000-8000-000000000004','20000000-0000-4000-8000-000000000002','active',FALSE),
('10000000-0000-4000-8000-000000000005','20000000-0000-4000-8000-000000000001','active',FALSE),
('10000000-0000-4000-8000-000000000006','20000000-0000-4000-8000-000000000001','active',FALSE),
('10000000-0000-4000-8000-000000000007','20000000-0000-4000-8000-000000000001','inactive',FALSE),
('10000000-0000-4000-8000-000000000008','20000000-0000-4000-8000-000000000001','active',TRUE),
('10000000-0000-4000-8000-000000000009','20000000-0000-4000-8000-000000000001','active',FALSE);

UPDATE public.profiles SET full_name='Finance Submitter' WHERE id='10000000-0000-4000-8000-000000000009';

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
),
(
 '40000000-0000-4000-8000-000000000006',
 '20000000-0000-4000-8000-000000000001',
 '10000000-0000-4000-8000-000000000005',
 'BM-TICKET-50000000-0000-4000-8000-000000000006',
 60000,'UGX','event_ticket','pesapal','COMPLETED'
),
(
 '40000000-0000-4000-8000-000000000007',
 '20000000-0000-4000-8000-000000000001',
 '10000000-0000-4000-8000-000000000005',
 'BM-TICKET-50000000-0000-4000-8000-000000000007',
 25000,'UGX','event_ticket','pesapal','COMPLETED'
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
),
(
 '50000000-0000-4000-8000-000000000006',
 '20000000-0000-4000-8000-000000000001',
 '30000000-0000-4000-8000-000000000002',
 '10000000-0000-4000-8000-000000000005',
 'BM-TICKET-50000000-0000-4000-8000-000000000006',
 '40000000-0000-4000-8000-000000000006',
 60000,'UGX',0,'COMPLETED','ISSUED'
),
(
 '50000000-0000-4000-8000-000000000007',
 '20000000-0000-4000-8000-000000000001',
 '30000000-0000-4000-8000-000000000002',
 NULL,
 'BM-TICKET-50000000-0000-4000-8000-000000000007',
 '40000000-0000-4000-8000-000000000007',
 25000,'UGX',0,'COMPLETED','ISSUED'
);
INSERT INTO private.event_ticket_guest_attendees(
 order_id,event_id,attendee_name,created_by
) VALUES (
 '50000000-0000-4000-8000-000000000007',
 '30000000-0000-4000-8000-000000000002',
 'Guest Attendee',
 '10000000-0000-4000-8000-000000000005'
);

-- A requester may also hold the approval role; identity separation must still
-- block them from deciding their own request. A different user is the reviewer.
INSERT INTO public.test_church_financial_permissions(user_id,church_id,permission_key) VALUES
('10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','accounting.event_ticket_refunds.approve'),
('10000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001','accounting.event_ticket_refunds.approve'),
('10000000-0000-4000-8000-000000000004','20000000-0000-4000-8000-000000000002','accounting.event_ticket_refunds.read'),
('10000000-0000-4000-8000-000000000003','20000000-0000-4000-8000-000000000002','accounting.event_ticket_refunds.read'),
('10000000-0000-4000-8000-000000000005','20000000-0000-4000-8000-000000000001','accounting.reports.read'),
('10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','accounting.event_ticket_refunds.evidence.record'),
('10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','accounting.event_ticket_refunds.evidence.verify'),
('10000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001','accounting.event_ticket_refunds.evidence.record'),
('10000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001','accounting.event_ticket_refunds.evidence.verify'),
('10000000-0000-4000-8000-000000000004','20000000-0000-4000-8000-000000000002','accounting.event_ticket_refunds.evidence.record'),
('10000000-0000-4000-8000-000000000004','20000000-0000-4000-8000-000000000002','accounting.event_ticket_refunds.evidence.verify'),
('10000000-0000-4000-8000-000000000005','20000000-0000-4000-8000-000000000001','accounting.event_ticket_refunds.evidence.record'),
('10000000-0000-4000-8000-000000000005','20000000-0000-4000-8000-000000000001','accounting.event_ticket_refunds.evidence.verify'),
('10000000-0000-4000-8000-000000000006','20000000-0000-4000-8000-000000000001','accounting.event_ticket_refunds.evidence.verify'),
('10000000-0000-4000-8000-000000000007','20000000-0000-4000-8000-000000000001','accounting.event_ticket_refunds.evidence.record'),
('10000000-0000-4000-8000-000000000007','20000000-0000-4000-8000-000000000001','accounting.event_ticket_refunds.evidence.verify'),
('10000000-0000-4000-8000-000000000008','20000000-0000-4000-8000-000000000001','accounting.event_ticket_refunds.evidence.record'),
('10000000-0000-4000-8000-000000000008','20000000-0000-4000-8000-000000000001','accounting.event_ticket_refunds.evidence.verify'),
('10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','accounting.event_ticket_refunds.submit'),
('10000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001','accounting.event_ticket_refunds.submit'),
('10000000-0000-4000-8000-000000000006','20000000-0000-4000-8000-000000000001','accounting.event_ticket_refunds.submit'),
('10000000-0000-4000-8000-000000000009','20000000-0000-4000-8000-000000000001','accounting.event_ticket_refunds.submit');

-- Test-only Finance role catalog and active church-scoped assignments
-- used by the trusted-service submission claim permission recheck.
INSERT INTO public.church_financial_roles(id,role_code,is_active) VALUES
('90000000-0000-4000-8000-000000000001','refund_submit_test',TRUE);
INSERT INTO public.church_financial_role_permissions(role_id,permission_key) VALUES
('90000000-0000-4000-8000-000000000001','accounting.event_ticket_refunds.submit');
INSERT INTO public.church_financial_user_roles(
    id,church_id,user_id,role_id,revoked_at
) VALUES
('91000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001','90000000-0000-4000-8000-000000000001',NULL),
('91000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000002','90000000-0000-4000-8000-000000000001',NULL),
('91000000-0000-4000-8000-000000000003','20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000006','90000000-0000-4000-8000-000000000001',NULL),
('91000000-0000-4000-8000-000000000004','20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000009','90000000-0000-4000-8000-000000000001',NULL),
('91000000-0000-4000-8000-000000000005','20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000007','90000000-0000-4000-8000-000000000001',NULL),
('91000000-0000-4000-8000-000000000006','20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000008','90000000-0000-4000-8000-000000000001',NULL),
('91000000-0000-4000-8000-000000000007','20000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000003','90000000-0000-4000-8000-000000000001',NULL);

-- Purchaser request creation is the only initiation path in this tranche.
-- The buyer supplies an order, amount, reason and idempotency key; church,
-- event, transaction, buyer, currency and precision are derived server-side.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',TRUE);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',TRUE);

SELECT (public.event_ticket_refund_request(
    '50000000-0000-4000-8000-000000000005',
    30000,
    'Purchaser requests a refund for this ticket.',
    '70000000-0000-4000-8000-000000000011'
)->>'refund_request_id') AS created_request_id \gset

SELECT public.test_assert(
    (public.event_ticket_refund_request(
        '50000000-0000-4000-8000-000000000005',
        30000,
        'Purchaser requests a refund for this ticket.',
        '70000000-0000-4000-8000-000000000011'
    )->>'idempotent_replay')::BOOLEAN IS TRUE,
    'same purchaser request idempotency key returns the existing request'
);

SELECT public.test_assert(
    (SELECT count(*) = 1
       FROM public.event_ticket_refund_list(NULL,25,NULL,NULL)
      WHERE refund_request_id = :'created_request_id'::UUID),
    'buyer can list their own refund request'
);

SELECT public.test_expect_sqlstate(
    'idempotency key cannot be reused with a different amount',
    $sql$SELECT public.event_ticket_refund_request(
        '50000000-0000-4000-8000-000000000005',
        25000,
        'Different amount for the same idempotency key.',
        '70000000-0000-4000-8000-000000000011'
    )$sql$,
    '23505'
);

SELECT public.test_expect_sqlstate(
    'one active refund request is permitted per original payment',
    $sql$SELECT public.event_ticket_refund_request(
        '50000000-0000-4000-8000-000000000005',
        30000,
        'Another request with a new idempotency key.',
        '70000000-0000-4000-8000-000000000012'
    )$sql$,
    '23505'
);

SELECT public.test_expect_sqlstate(
    'pending and unissued ticket cannot enter refund request workflow',
    $sql$SELECT public.event_ticket_refund_request(
        '50000000-0000-4000-8000-000000000003',
        10000,
        'Pending order is not eligible for a refund request.',
        '70000000-0000-4000-8000-000000000013'
    )$sql$,
    '23514'
);

SELECT public.test_expect_sqlstate(
    'refund request amount must match immutable order currency precision',
    $sql$SELECT public.event_ticket_refund_request(
        '50000000-0000-4000-8000-000000000001',
        125.001,
        'USD amount exceeds the saved currency precision.',
        '70000000-0000-4000-8000-000000000014'
    )$sql$,
    '22023'
);

RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000005',TRUE);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',TRUE);
SELECT public.test_expect_sqlstate(
    'a memberless guest ticket cannot enter the buyer refund request workflow',
    $sql$SELECT public.event_ticket_refund_request(
        '50000000-0000-4000-8000-000000000007',
        25000,
        'Guest tickets must use their separate manual workflow.',
        '70000000-0000-4000-8000-000000000031'
    )$sql$,
    'P0002'
);

SELECT public.test_expect_sqlstate(
    'ticket purchaser cannot request a refund for another buyer order',
    $sql$SELECT public.event_ticket_refund_request(
        '50000000-0000-4000-8000-000000000005',
        30000,
        'Attempt to request a different buyers refund.',
        '70000000-0000-4000-8000-000000000015'
    )$sql$,
    'P0002'
);
SELECT public.test_assert(
    (SELECT count(*) = 0
       FROM public.event_ticket_refund_list(NULL,25,NULL,NULL)),
    'buyer refund list never exposes another purchaser request'
);
RESET ROLE;

-- Finance-wide read is a distinct, explicit, church-scoped permission. A
-- generic reports permission or approval permission is not sufficient.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',TRUE);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',TRUE);
SELECT public.test_expect_sqlstate(
    'approval permission alone does not grant Finance refund read',
    $sql$SELECT count(*) FROM public.event_ticket_refund_list(
        '20000000-0000-4000-8000-000000000001',25,NULL,NULL
    )$sql$,
    '42501'
);
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000005',TRUE);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',TRUE);
SELECT public.test_expect_sqlstate(
    'general accounting report permission does not grant refund read',
    $sql$SELECT count(*) FROM public.event_ticket_refund_list(
        '20000000-0000-4000-8000-000000000001',25,NULL,NULL
    )$sql$,
    '42501'
);
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000003',TRUE);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',TRUE);
SELECT public.test_expect_sqlstate(
    'inactive profile cannot use an otherwise mapped Finance refund read permission',
    $sql$SELECT count(*) FROM public.event_ticket_refund_list(
        '20000000-0000-4000-8000-000000000002',25,NULL,NULL
    )$sql$,
    '42501'
);
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000004',TRUE);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',TRUE);
SELECT public.test_assert(
    (SELECT count(*) = 1
       FROM public.event_ticket_refund_list(
           '20000000-0000-4000-8000-000000000002',25,NULL,NULL
       )
      WHERE refund_request_id = :'created_request_id'::UUID
        AND buyer_user_id = '10000000-0000-4000-8000-000000000001'),
    'active Finance reader with the dedicated key can read its church refund request'
);
SELECT public.test_expect_sqlstate(
    'Finance reader cannot select private refund request table directly',
    $sql$SELECT count(*) FROM private.event_ticket_refund_requests$sql$,
    '42501'
);
SELECT public.test_expect_sqlstate(
    'Finance refund read permission cannot be used across churches',
    $sql$SELECT count(*) FROM public.event_ticket_refund_list(
        '20000000-0000-4000-8000-000000000001',25,NULL,NULL
    )$sql$,
    '42501'
);
SELECT public.test_expect_sqlstate(
    'Finance refund list validates page size',
    $sql$SELECT count(*) FROM public.event_ticket_refund_list(
        '20000000-0000-4000-8000-000000000002',0,NULL,NULL
    )$sql$,
    '22023'
);
SELECT public.test_expect_sqlstate(
    'Finance refund list requires a complete keyset cursor',
    $sql$SELECT count(*) FROM public.event_ticket_refund_list(
        '20000000-0000-4000-8000-000000000002',25,pg_catalog.clock_timestamp(),NULL
    )$sql$,
    '22023'
);
RESET ROLE;

DO $request_source_check$
BEGIN
    IF EXISTS (
        SELECT 1
          FROM pg_catalog.pg_constraint
         WHERE conrelid = 'private.event_ticket_refund_requests'::regclass
           AND conname = 'event_ticket_refund_requests_source_chk'
           AND pg_catalog.pg_get_constraintdef(oid) NOT LIKE '%buyer%'
    ) THEN
        RAISE EXCEPTION 'Refund request source constraint unexpectedly permits non-buyer initiation.';
    END IF;
END;
$request_source_check$;

SELECT public.test_expect_sqlstate(
    'event-manager request source is not accepted by the private ledger',
    $sql$INSERT INTO private.event_ticket_refund_requests(
        church_id,event_id,order_id,transaction_id,buyer_user_id,requested_by_user_id,
        request_source,request_idempotency_key,original_amount,requested_amount,
        currency_code,currency_minor_unit_exponent,reason
    ) VALUES (
        '20000000-0000-4000-8000-000000000002',
        '30000000-0000-4000-8000-000000000003',
        '50000000-0000-4000-8000-000000000005',
        '40000000-0000-4000-8000-000000000005',
        '10000000-0000-4000-8000-000000000001',
        '10000000-0000-4000-8000-000000000004',
        'event_manager','70000000-0000-4000-8000-000000000016',
        30000,30000,'UGX',0,'Event manager must not initiate in tranche one.'
    )$sql$,
    '23514'
);

-- No browser/API role has direct access to request data in the private schema.
DO $request_read_grants$
BEGIN
    IF pg_catalog.has_table_privilege('anon','private.event_ticket_refund_requests','SELECT')
       OR pg_catalog.has_table_privilege('authenticated','private.event_ticket_refund_requests','SELECT')
       OR pg_catalog.has_table_privilege('service_role','private.event_ticket_refund_requests','SELECT') THEN
        RAISE EXCEPTION 'Direct SELECT privilege unexpectedly exists on private refund requests.';
    END IF;
    IF pg_catalog.has_function_privilege('anon','public.event_ticket_refund_request(uuid,numeric,text,uuid)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_request(uuid,numeric,text,uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_request(uuid,numeric,text,uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_refund_list(uuid,integer,timestamp with time zone,uuid)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_list(uuid,integer,timestamp with time zone,uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_list(uuid,integer,timestamp with time zone,uuid)','EXECUTE') THEN
        RAISE EXCEPTION 'Refund request/read RPC grants do not match the authenticated-only contract.';
    END IF;
END;
$request_read_grants$;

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
    'active pending payment cannot enter refund V2 ledger',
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

-- Finance submission authority is checked through the authenticated
-- context RPC, then the trusted server revalidates the exact current role
-- assignment and permission before it can claim the only provider attempt.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',TRUE);
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',TRUE);
SELECT public.test_expect_sqlstate(
    'refund requester cannot read provider submission context even with submit permission',
    $sql$SELECT public.event_ticket_refund_get_submission_context('60000000-0000-4000-8000-000000000001')$sql$,
    '42501'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',TRUE);
SELECT public.test_expect_sqlstate(
    'original approver cannot read provider submission context even with submit permission',
    $sql$SELECT public.event_ticket_refund_get_submission_context('60000000-0000-4000-8000-000000000001')$sql$,
    '42501'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000009',TRUE);
SELECT public.test_assert(
    public.event_ticket_refund_get_submission_context('60000000-0000-4000-8000-000000000001')->>'username' = 'Finance Submitter',
    'different active same-church Finance submitter can read the approved submission context'
);
SELECT public.test_assert(
    (public.event_ticket_refund_get_submission_context('60000000-0000-4000-8000-000000000001')->>'original_amount')::NUMERIC = 125.00
    AND (public.event_ticket_refund_get_submission_context('60000000-0000-4000-8000-000000000001')->>'amount')::NUMERIC = 125.00,
    'submission context returns exact original and requested amount snapshots as decimal text'
);
SELECT public.test_expect_sqlstate(
    'browser cannot claim the one-time Pesapal attempt directly',
    $sql$SELECT public.event_ticket_refund_claim_provider_submission(
        '60000000-0000-4000-8000-000000000001',
        '80000000-0000-4000-8000-000000000001',
        '10000000-0000-4000-8000-000000000009'
    )$sql$,
    '42501'
);
RESET ROLE;

-- The trusted claim independently enforces maker/checker and rechecks
-- current role state. The context lookup above is not treated as authority
-- to submit later if the role or assignment changes in between.
SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role','service_role',TRUE);
SELECT public.test_expect_sqlstate(
    'requester cannot claim provider submission even via trusted server',
    $sql$SELECT public.event_ticket_refund_claim_provider_submission(
        '60000000-0000-4000-8000-000000000001',
        '80000000-0000-4000-8000-000000000021',
        '10000000-0000-4000-8000-000000000001'
    )$sql$,
    '42501'
);
SELECT public.test_expect_sqlstate(
    'original approver cannot claim provider submission even via trusted server',
    $sql$SELECT public.event_ticket_refund_claim_provider_submission(
        '60000000-0000-4000-8000-000000000001',
        '80000000-0000-4000-8000-000000000022',
        '10000000-0000-4000-8000-000000000002'
    )$sql$,
    '42501'
);
SELECT public.test_expect_sqlstate(
    'same-church Finance user without submit permission cannot claim',
    $sql$SELECT public.event_ticket_refund_claim_provider_submission(
        '60000000-0000-4000-8000-000000000001',
        '80000000-0000-4000-8000-000000000023',
        '10000000-0000-4000-8000-000000000005'
    )$sql$,
    '42501'
);

RESET ROLE;

-- Fixture owner simulates role revocation between context and provider claim.
DELETE FROM public.church_financial_user_roles
 WHERE user_id = '10000000-0000-4000-8000-000000000009'
   AND church_id = '20000000-0000-4000-8000-000000000001';
SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role','service_role',TRUE);
SELECT public.test_expect_sqlstate(
    'submit permission revoked after context lookup blocks the final claim',
    $sql$SELECT public.event_ticket_refund_claim_provider_submission(
        '60000000-0000-4000-8000-000000000001',
        '80000000-0000-4000-8000-000000000024',
        '10000000-0000-4000-8000-000000000009'
    )$sql$,
    '42501'
);
RESET ROLE;
INSERT INTO public.church_financial_user_roles(
    id,church_id,user_id,role_id,revoked_at
) VALUES (
    '91000000-0000-4000-8000-000000000008',
    '20000000-0000-4000-8000-000000000001',
    '10000000-0000-4000-8000-000000000009',
    '90000000-0000-4000-8000-000000000001',
    NULL
);

-- A malformed/legacy buyer-labelled refund row must not turn a private
-- memberless guest order into a Pesapal refund, even if Finance approves it.
-- Disable only the request identity trigger in this disposable fixture to
-- emulate a pre-existing corrupt/legacy row; production never disables it.
ALTER TABLE private.event_ticket_refund_requests
    DISABLE TRIGGER event_ticket_refund_requests_guard_trg;
INSERT INTO private.event_ticket_refund_requests(
    id,church_id,event_id,order_id,transaction_id,buyer_user_id,
    requested_by_user_id,request_source,request_idempotency_key,
    original_amount,requested_amount,currency_code,currency_minor_unit_exponent,reason
) VALUES (
    '60000000-0000-4000-8000-000000000007',
    '20000000-0000-4000-8000-000000000001',
    '30000000-0000-4000-8000-000000000002',
    '50000000-0000-4000-8000-000000000007',
    '40000000-0000-4000-8000-000000000007',
    '10000000-0000-4000-8000-000000000005',
    '10000000-0000-4000-8000-000000000005',
    'buyer','70000000-0000-4000-8000-000000000031',
    25000,25000,'UGX',0,'Legacy guest-linked refund must be rejected.'
);
ALTER TABLE private.event_ticket_refund_requests
    ENABLE TRIGGER event_ticket_refund_requests_guard_trg;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',TRUE);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',TRUE);
SELECT public.event_ticket_refund_decide(
    '60000000-0000-4000-8000-000000000007',
    'approved',
    'Fixture-only legacy guest request for fail-closed contract.'
);
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000009',TRUE);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',TRUE);
SELECT public.test_expect_sqlstate(
    'Finance submission context rejects a memberless guest order',
    $sql$SELECT public.event_ticket_refund_get_submission_context('60000000-0000-4000-8000-000000000007')$sql$,
    '55000'
);
RESET ROLE;

SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role','service_role',TRUE);
SELECT public.test_expect_sqlstate(
    'trusted Pesapal provider claim rejects a memberless guest order',
    $sql$SELECT public.event_ticket_refund_claim_provider_submission(
        '60000000-0000-4000-8000-000000000007',
        '80000000-0000-4000-8000-000000000031',
        '10000000-0000-4000-8000-000000000009'
    )$sql$,
    '55000'
);
RESET ROLE;

SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role','service_role',TRUE);

-- The backend passes the user ID from its verified Supabase auth.getUser()
-- result into the service-role-only claim; browsers cannot invoke this RPC.
SELECT (public.event_ticket_refund_claim_provider_submission(
    '60000000-0000-4000-8000-000000000001',
    '80000000-0000-4000-8000-000000000001',
    '10000000-0000-4000-8000-000000000009'
)->>'attempt_id') AS main_attempt_id \gset
RESET ROLE;

SELECT public.test_assert(
    (SELECT submitted_by_user_id = '10000000-0000-4000-8000-000000000009'::UUID
       FROM private.event_ticket_refund_provider_attempts
      WHERE id = :'main_attempt_id'::UUID),
    'provider attempt stores the verified Finance submitter identity'
);

SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role','service_role',TRUE);
SELECT public.test_expect_sqlstate(
    'second authorized submitter cannot claim an already claimed original payment',
    $sql$SELECT public.event_ticket_refund_claim_provider_submission(
        '60000000-0000-4000-8000-000000000001',
        '80000000-0000-4000-8000-000000000009',
        '10000000-0000-4000-8000-000000000006'
    )$sql$,
    '55000'
);
SELECT public.test_expect_sqlstate(
    'inactive submitter cannot claim with a stale role assignment',
    $sql$SELECT public.event_ticket_refund_claim_provider_submission(
        '60000000-0000-4000-8000-000000000001',
        '80000000-0000-4000-8000-000000000010',
        '10000000-0000-4000-8000-000000000007'
    )$sql$,
    '42501'
);
SELECT public.test_expect_sqlstate(
    'blocked submitter cannot claim with a stale role assignment',
    $sql$SELECT public.event_ticket_refund_claim_provider_submission(
        '60000000-0000-4000-8000-000000000001',
        '80000000-0000-4000-8000-000000000011',
        '10000000-0000-4000-8000-000000000008'
    )$sql$,
    '42501'
);
SELECT public.test_expect_sqlstate(
    'cross-church submitter cannot claim another church refund',
    $sql$SELECT public.event_ticket_refund_claim_provider_submission(
        '60000000-0000-4000-8000-000000000001',
        '80000000-0000-4000-8000-000000000012',
        '10000000-0000-4000-8000-000000000003'
    )$sql$,
    '42501'
);
SELECT public.test_assert(
    (public.event_ticket_refund_claim_provider_submission(
        '60000000-0000-4000-8000-000000000001',
        '80000000-0000-4000-8000-000000000001',
        '10000000-0000-4000-8000-000000000009'
    )->>'idempotent_replay')::BOOLEAN IS TRUE,
    'same Finance submitter and idempotency key returns existing provider attempt'
);
SELECT public.test_assert(
    (public.event_ticket_refund_claim_provider_submission(
        '60000000-0000-4000-8000-000000000001',
        '80000000-0000-4000-8000-000000000001',
        '10000000-0000-4000-8000-000000000009'
    )->>'submit_provider_again')::BOOLEAN IS FALSE,
    'claim replay never authorizes a second provider submission'
);
RESET ROLE;

-- Browser actions cannot persist provider outcomes; only the trusted server can.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000009',TRUE);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',TRUE);
SELECT public.test_expect_sqlstate(
    'authenticated Finance submitter cannot record a provider outcome directly',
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

-- The read-only permission preflight runs before the API reads or uploads
-- file bytes. The recording RPC still repeats these checks in its transaction.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000005',TRUE);
SELECT public.test_assert(
    public.event_ticket_refund_assert_settlement_evidence_record_permission(
        '60000000-0000-4000-8000-000000000001'
    ) IS TRUE,
    'active authorized same-church evidence recorder passes upload preflight'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000009',TRUE);
SELECT public.test_expect_sqlstate(
    'active same-church user without evidence permission is rejected before file upload',
    $sql$SELECT public.event_ticket_refund_assert_settlement_evidence_record_permission(
        '60000000-0000-4000-8000-000000000001'
    )$sql$,
    '42501'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',TRUE);
SELECT public.test_expect_sqlstate(
    'refund requester is rejected before evidence file upload',
    $sql$SELECT public.event_ticket_refund_assert_settlement_evidence_record_permission(
        '60000000-0000-4000-8000-000000000001'
    )$sql$,
    '42501'
);
RESET ROLE;

-- The browser cannot submit a digest or object path. The trusted server first
-- downloads the stored object and creates a single-use attestation with service_role.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000005',TRUE);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',TRUE);

SELECT public.test_expect_sqlstate(
    'authenticated user cannot create a trusted storage hash attestation',
    $sql$SELECT public.event_ticket_refund_attest_settlement_evidence_file(
        '60000000-0000-4000-8000-000000000001',NULL,
        '10000000-0000-4000-8000-000000000005',
        'refunds/60000000-0000-4000-8000-000000000001/80000000-0000-4000-8000-000000000001.pdf',
        pg_catalog.repeat('a',64),'application/pdf',128
    )$sql$,
    '42501'
);

SELECT public.test_expect_sqlstate(
    'authenticated caller cannot record evidence without a server-issued attestation',
    $sql$SELECT public.event_ticket_refund_record_settlement_evidence(
        '60000000-0000-4000-8000-000000000001','merchant_portal','no-server-proof',
        '80000000-0000-4000-8000-000000000099',125.00,'USD'
    )$sql$,
    '42501'
);
RESET ROLE;

-- Invalid object path, digest, MIME or length cannot be attested even by the
-- server endpoint; its inputs must describe a supported retained file.
SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role','service_role',TRUE);
SELECT public.test_expect_sqlstate(
    'server attestation rejects a path outside the refund request namespace',
    $sql$SELECT public.event_ticket_refund_attest_settlement_evidence_file(
        '60000000-0000-4000-8000-000000000001',NULL,
        '10000000-0000-4000-8000-000000000005',
        'other-folder/80000000-0000-4000-8000-000000000001.pdf',
        pg_catalog.repeat('a',64),'application/pdf',128
    )$sql$,
    '22023'
);

SELECT public.test_expect_sqlstate(
    'server attestation rejects an unsupported evidence MIME type',
    $sql$SELECT public.event_ticket_refund_attest_settlement_evidence_file(
        '60000000-0000-4000-8000-000000000001',NULL,
        '10000000-0000-4000-8000-000000000005',
        'refunds/60000000-0000-4000-8000-000000000001/80000000-0000-4000-8000-000000000001.pdf',
        pg_catalog.repeat('a',64),'image/svg+xml',128
    )$sql$,
    '22023'
);

SELECT public.test_expect_sqlstate(
    'server attestation rejects an invalid SHA-256 digest',
    $sql$SELECT public.event_ticket_refund_attest_settlement_evidence_file(
        '60000000-0000-4000-8000-000000000001',NULL,
        '10000000-0000-4000-8000-000000000005',
        'refunds/60000000-0000-4000-8000-000000000001/80000000-0000-4000-8000-000000000001.pdf',
        'not-a-hash','application/pdf',128
    )$sql$,
    '22023'
);

SELECT public.event_ticket_refund_attest_settlement_evidence_file(
    '60000000-0000-4000-8000-000000000001',
    NULL,
    '10000000-0000-4000-8000-000000000005',
    'refunds/60000000-0000-4000-8000-000000000001/80000000-0000-4000-8000-000000000001.pdf',
    pg_catalog.repeat('a',64),
    'application/pdf',
    128
) AS upload_attestation_id \gset

RESET ROLE;

-- The authorized recorder consumes the server-issued one-use proof. Actor
-- identity is still derived from auth.uid(), not from the client payload.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000005',TRUE);
SELECT public.event_ticket_refund_record_settlement_evidence(
    '60000000-0000-4000-8000-000000000001',
    'merchant_portal',
    'merchant-portal-case-001',
    :'upload_attestation_id'::UUID,
    125.00,
    'USD'
) AS settlement_evidence_id \gset

RESET ROLE;

SELECT public.test_assert(
    (SELECT count(*) = 1
       FROM private.event_ticket_refund_settlement_evidence
      WHERE id = :'settlement_evidence_id'::UUID
        AND refund_request_id = '60000000-0000-4000-8000-000000000001'
        AND transaction_id = '40000000-0000-4000-8000-000000000001'
        AND recorded_by_user_id = '10000000-0000-4000-8000-000000000005'
        AND storage_attestation_id = :'upload_attestation_id'::UUID
        AND storage_object_key = 'refunds/60000000-0000-4000-8000-000000000001/80000000-0000-4000-8000-000000000001.pdf'
        AND evidence_sha256 = pg_catalog.repeat('a',64)
        AND storage_content_type = 'application/pdf'
        AND storage_size_bytes = 128)
    AND EXISTS (
        SELECT 1 FROM public.profiles p
         WHERE p.id = '10000000-0000-4000-8000-000000000005'
           AND p.church_id = '20000000-0000-4000-8000-000000000001'
           AND p.status = 'active' AND p.is_blocked IS FALSE
    )
    AND EXISTS (
        SELECT 1 FROM private.event_ticket_refund_attestation_uses c
         WHERE c.attestation_id = :'upload_attestation_id'::UUID
           AND c.evidence_id = :'settlement_evidence_id'::UUID
           AND c.consumed_by_user_id = '10000000-0000-4000-8000-000000000005'
    ),
    'authorized recorder consumes a one-use server hash attestation for exact retained object metadata'
);

-- A requester or approver cannot use even a validly shaped attestation.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',TRUE);
SELECT public.test_expect_sqlstate(
    'refund requester cannot record settlement evidence even with an attestation ID',
    pg_catalog.format(
        'SELECT public.event_ticket_refund_record_settlement_evidence(%L::UUID,%L,%L,%L::UUID,125.00,%L)',
        '60000000-0000-4000-8000-000000000001','merchant_portal','requester-recorder',
        :'upload_attestation_id','USD'
    ),
    '42501'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',TRUE);
SELECT public.test_expect_sqlstate(
    'original approver cannot record settlement evidence even with an attestation ID',
    pg_catalog.format(
        'SELECT public.event_ticket_refund_record_settlement_evidence(%L::UUID,%L,%L,%L::UUID,125.00,%L)',
        '60000000-0000-4000-8000-000000000001','merchant_portal','approver-recorder',
        :'upload_attestation_id','USD'
    ),
    '42501'
);

-- The authorized recorder cannot reuse an already consumed attestation.
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000005',TRUE);
SELECT public.test_expect_sqlstate(
    'recording attestation can be consumed only once',
    pg_catalog.format(
        'SELECT public.event_ticket_refund_record_settlement_evidence(%L::UUID,%L,%L,%L::UUID,125.00,%L)',
        '60000000-0000-4000-8000-000000000001','merchant_portal','replay-attestation',
        :'upload_attestation_id','USD'
    ),
    '42501'
);

SELECT public.test_expect_sqlstate(
    'settlement amount must exactly match approved request',
    $sql$SELECT public.event_ticket_refund_record_settlement_evidence(
        '60000000-0000-4000-8000-000000000001','merchant_portal','wrong-amount',
        '80000000-0000-4000-8000-000000000099',124.00,'USD'
    )$sql$,
    '23514'
);

SELECT public.test_expect_sqlstate(
    'settlement currency must exactly match approved request',
    $sql$SELECT public.event_ticket_refund_record_settlement_evidence(
        '60000000-0000-4000-8000-000000000001','merchant_portal','wrong-currency',
        '80000000-0000-4000-8000-000000000099',125.00,'UGX'
    )$sql$,
    '23514'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000009',TRUE);
SELECT public.test_expect_sqlstate(
    'active same-church user without evidence permission cannot record evidence',
    $sql$SELECT public.event_ticket_refund_record_settlement_evidence(
        '60000000-0000-4000-8000-000000000001','merchant_portal','no-record-permission',
        '80000000-0000-4000-8000-000000000099',125.00,'USD'
    )$sql$,
    '42501'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000007',TRUE);
SELECT public.test_expect_sqlstate(
    'inactive profile with a mapped evidence permission is rejected',
    $sql$SELECT public.event_ticket_refund_record_settlement_evidence(
        '60000000-0000-4000-8000-000000000001','merchant_portal','inactive-recorder',
        '80000000-0000-4000-8000-000000000099',125.00,'USD'
    )$sql$,
    '42501'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000008',TRUE);
SELECT public.test_expect_sqlstate(
    'blocked profile with a mapped evidence permission is rejected',
    $sql$SELECT public.event_ticket_refund_record_settlement_evidence(
        '60000000-0000-4000-8000-000000000001','merchant_portal','blocked-recorder',
        '80000000-0000-4000-8000-000000000099',125.00,'USD'
    )$sql$,
    '42501'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000004',TRUE);
SELECT public.test_expect_sqlstate(
    'active user from another church cannot record settlement evidence',
    $sql$SELECT public.event_ticket_refund_record_settlement_evidence(
        '60000000-0000-4000-8000-000000000001','merchant_portal','cross-church-recorder',
        '80000000-0000-4000-8000-000000000099',125.00,'USD'
    )$sql$,
    '42501'
);
RESET ROLE;

-- Evidence insertion is not verification or refund finalization.
SELECT public.test_assert(
    (SELECT request_status = 'provider_accepted'
       FROM private.event_ticket_refund_requests
      WHERE id = '60000000-0000-4000-8000-000000000001')
    AND (SELECT payment_status = 'COMPLETED' AND ticket_status = 'ISSUED'
           FROM public.event_ticket_orders
          WHERE id = '50000000-0000-4000-8000-000000000001')
    AND (SELECT status = 'COMPLETED'
           FROM public.transactions
          WHERE id = '40000000-0000-4000-8000-000000000001')
    AND NOT EXISTS (
        SELECT 1 FROM private.event_ticket_refund_settlement_verifications
         WHERE settlement_evidence_id = :'settlement_evidence_id'::UUID
    ),
    'recording evidence alone does not verify or finalize refund or mutate original payment/ticket'
);

-- A second actor may retrieve only the minimal private storage metadata after
-- the evidence.verify permission check, then the server re-downloads and hashes it.
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000006',TRUE);
SELECT public.test_assert(
    public.event_ticket_refund_get_settlement_evidence_storage_metadata(
        :'settlement_evidence_id'::UUID
    )->>'storage_object_key' =
    'refunds/60000000-0000-4000-8000-000000000001/80000000-0000-4000-8000-000000000001.pdf',
    'independent verifier gets scoped private object metadata only after permission validation'
);

RESET ROLE;

-- The independent verifier obtains a second, server-created hash attestation
-- after re-downloading the actual stored object and matching the saved digest.
SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role','service_role',TRUE);
SELECT public.event_ticket_refund_attest_settlement_evidence_file(
    '60000000-0000-4000-8000-000000000001',
    :'settlement_evidence_id'::UUID,
    '10000000-0000-4000-8000-000000000006',
    'refunds/60000000-0000-4000-8000-000000000001/80000000-0000-4000-8000-000000000001.pdf',
    pg_catalog.repeat('a',64),
    'application/pdf',
    128
) AS verify_attestation_id \gset
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT public.event_ticket_refund_verify_settlement_evidence(
    :'settlement_evidence_id'::UUID,
    'Independent review after re-downloading and hashing the retained file.',
    :'verify_attestation_id'::UUID
) AS settlement_verification_id \gset

RESET ROLE;

SELECT public.test_assert(
    (SELECT count(*) = 1
       FROM private.event_ticket_refund_settlement_verifications
      WHERE id = :'settlement_verification_id'::UUID
        AND settlement_evidence_id = :'settlement_evidence_id'::UUID
        AND verified_by_user_id = '10000000-0000-4000-8000-000000000006'
        AND storage_attestation_id = :'verify_attestation_id'::UUID)
    AND EXISTS (
        SELECT 1 FROM private.event_ticket_refund_attestation_uses c
         WHERE c.attestation_id = :'verify_attestation_id'::UUID
           AND c.verification_id = :'settlement_verification_id'::UUID
           AND c.consumed_by_user_id = '10000000-0000-4000-8000-000000000006'
    ),
    'second active same-church actor independently verifies using a fresh server hash attestation'
);

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',TRUE);
SELECT public.test_expect_sqlstate(
    'requester cannot verify settlement evidence even when verification key is mapped',
    pg_catalog.format(
        'SELECT public.event_ticket_refund_verify_settlement_evidence(%L::UUID,%L,%L::UUID)',
        :'settlement_evidence_id','Requester self-verification attempt.','80000000-0000-4000-8000-000000000098'
    ),
    '42501'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',TRUE);
SELECT public.test_expect_sqlstate(
    'original approver cannot verify settlement evidence even when verification key is mapped',
    pg_catalog.format(
        'SELECT public.event_ticket_refund_verify_settlement_evidence(%L::UUID,%L,%L::UUID)',
        :'settlement_evidence_id','Approver also attempting verification.','80000000-0000-4000-8000-000000000098'
    ),
    '42501'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000005',TRUE);
SELECT public.test_expect_sqlstate(
    'evidence recorder cannot verify their own evidence even when key is mapped',
    pg_catalog.format(
        'SELECT public.event_ticket_refund_verify_settlement_evidence(%L::UUID,%L,%L::UUID)',
        :'settlement_evidence_id','Recorder attempting to verify the same evidence.','80000000-0000-4000-8000-000000000098'
    ),
    '42501'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000009',TRUE);
SELECT public.test_expect_sqlstate(
    'active same-church user without verification permission cannot verify evidence',
    pg_catalog.format(
        'SELECT public.event_ticket_refund_verify_settlement_evidence(%L::UUID,%L,%L::UUID)',
        :'settlement_evidence_id','No verification permission assigned.','80000000-0000-4000-8000-000000000098'
    ),
    '42501'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000007',TRUE);
SELECT public.test_expect_sqlstate(
    'inactive profile with a mapped verification permission is rejected',
    pg_catalog.format(
        'SELECT public.event_ticket_refund_verify_settlement_evidence(%L::UUID,%L,%L::UUID)',
        :'settlement_evidence_id','Inactive profile verification attempt.','80000000-0000-4000-8000-000000000098'
    ),
    '42501'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000008',TRUE);
SELECT public.test_expect_sqlstate(
    'blocked profile with a mapped verification permission is rejected',
    pg_catalog.format(
        'SELECT public.event_ticket_refund_verify_settlement_evidence(%L::UUID,%L,%L::UUID)',
        :'settlement_evidence_id','Blocked profile verification attempt.','80000000-0000-4000-8000-000000000098'
    ),
    '42501'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000004',TRUE);
SELECT public.test_expect_sqlstate(
    'active user from another church cannot verify settlement evidence',
    pg_catalog.format(
        'SELECT public.event_ticket_refund_verify_settlement_evidence(%L::UUID,%L,%L::UUID)',
        :'settlement_evidence_id','Cross-church verification attempt.','80000000-0000-4000-8000-000000000098'
    ),
    '42501'
);

SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000006',TRUE);
SELECT public.test_expect_sqlstate(
    'a consumed verification attestation cannot be reused',
    pg_catalog.format(
        'SELECT public.event_ticket_refund_verify_settlement_evidence(%L::UUID,%L,%L::UUID)',
        :'settlement_evidence_id','Duplicate hash attestation attempt.', :'verify_attestation_id'
    ),
    '42501'
);
RESET ROLE;

SELECT public.test_assert(
    (SELECT request_status = 'provider_accepted'
       FROM private.event_ticket_refund_requests
      WHERE id = '60000000-0000-4000-8000-000000000001')
    AND (SELECT payment_status = 'COMPLETED' AND ticket_status = 'ISSUED'
           FROM public.event_ticket_orders
          WHERE id = '50000000-0000-4000-8000-000000000001')
    AND (SELECT status = 'COMPLETED'
           FROM public.transactions
          WHERE id = '40000000-0000-4000-8000-000000000001'),
    'independent evidence verification still does not finalize refund or mutate original payment/ticket'
);

SELECT public.test_expect_sqlstate(
    'settlement evidence is append-only',
    pg_catalog.format(
        'UPDATE private.event_ticket_refund_settlement_evidence SET evidence_reference = %L WHERE id = %L::UUID',
        'edited', :'settlement_evidence_id'
    ),
    '55000'
);

SELECT public.test_expect_sqlstate(
    'settlement verification is append-only',
    pg_catalog.format(
        'UPDATE private.event_ticket_refund_settlement_verifications SET verification_reason = %L WHERE id = %L::UUID',
        'edited', :'settlement_verification_id'
    ),
    '55000'
);

SELECT public.test_expect_sqlstate(
    'settlement evidence attestation is append-only',
    pg_catalog.format(
        'UPDATE private.event_ticket_refund_settlement_evidence_attestations SET evidence_sha256 = %L WHERE id = %L::UUID',
        pg_catalog.repeat('b',64), :'upload_attestation_id'
    ),
    '55000'
);

SELECT public.test_expect_sqlstate(
    'attestation consumption is append-only',
    pg_catalog.format(
        'DELETE FROM private.event_ticket_refund_attestation_uses WHERE attestation_id = %L::UUID',
        :'upload_attestation_id'
    ),
    '55000'
);

SELECT public.test_expect_sqlstate(
    'settlement verification cannot be deleted',
    pg_catalog.format(
        'DELETE FROM private.event_ticket_refund_settlement_verifications WHERE id = %L::UUID',
        :'settlement_verification_id'
    ),
    '55000'
);

SELECT public.test_expect_sqlstate(
    'settlement verification cannot be truncated',
    $sql$TRUNCATE TABLE private.event_ticket_refund_settlement_verifications CASCADE$sql$,
    '55000'
);

-- Evidence cannot be recorded while a request is only Finance-approved and has
-- no accepted or explicitly uncertain provider attempt.
INSERT INTO private.event_ticket_refund_requests(
    id,church_id,event_id,order_id,transaction_id,buyer_user_id,
    requested_by_user_id,request_source,request_idempotency_key,
    original_amount,requested_amount,currency_code,currency_minor_unit_exponent,reason
) VALUES (
    '60000000-0000-4000-8000-000000000006',
    '20000000-0000-4000-8000-000000000001',
    '30000000-0000-4000-8000-000000000002',
    '50000000-0000-4000-8000-000000000006',
    '40000000-0000-4000-8000-000000000006',
    '10000000-0000-4000-8000-000000000005',
    '10000000-0000-4000-8000-000000000005',
    'buyer','70000000-0000-4000-8000-000000000006',
    60000,60000,'UGX',0,'Evidence gate requires provider acceptance.'
);

SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',TRUE);
SELECT public.event_ticket_refund_decide(
    '60000000-0000-4000-8000-000000000006','approved','Approved, awaiting provider submission.'
);

RESET ROLE;

SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role','service_role',TRUE);
SELECT public.test_expect_sqlstate(
    'server cannot attest a refund file before provider acceptance',
    $sql$SELECT public.event_ticket_refund_attest_settlement_evidence_file(
        '60000000-0000-4000-8000-000000000006',NULL,
        '10000000-0000-4000-8000-000000000005',
        'refunds/60000000-0000-4000-8000-000000000006/80000000-0000-4000-8000-000000000006.pdf',
        pg_catalog.repeat('a',64),'application/pdf',128
    )$sql$,
    '42501'
);
RESET ROLE;

-- A provider rejection ends the first internal request-- A provider rejection ends the first internal request, but still consumes the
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
    '80000000-0000-4000-8000-000000000004',
    '10000000-0000-4000-8000-000000000009'
)->>'attempt_id') AS rejected_attempt_id \gset
RESET ROLE;

SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role','service_role',TRUE);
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
        '80000000-0000-4000-8000-000000000005',
        '10000000-0000-4000-8000-000000000009'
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
    '80000000-0000-4000-8000-000000000002',
    '10000000-0000-4000-8000-000000000009'
)->>'attempt_id') AS unknown_attempt_id \gset
RESET ROLE;

SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role','service_role',TRUE);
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
SET LOCAL ROLE service_role;
SELECT pg_catalog.set_config('request.jwt.claim.role','service_role',TRUE);
SELECT public.test_assert(
    (public.event_ticket_refund_claim_provider_submission(
        '60000000-0000-4000-8000-000000000002',
        '80000000-0000-4000-8000-000000000002',
        '10000000-0000-4000-8000-000000000009'
    )->>'submit_provider_again')::BOOLEAN IS FALSE,
    'ambiguous provider retry never triggers a second submission'
);
RESET ROLE;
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
        'event_ticket_refund_settlement_evidence',
        'event_ticket_refund_settlement_verifications',
        'event_ticket_refund_settlement_evidence_attestations',
        'event_ticket_refund_attestation_uses'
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

    IF pg_catalog.has_function_privilege('anon','public.event_ticket_refund_attest_settlement_evidence_file(uuid,uuid,uuid,text,text,text,bigint)','EXECUTE')
       OR pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_attest_settlement_evidence_file(uuid,uuid,uuid,text,text,text,bigint)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_attest_settlement_evidence_file(uuid,uuid,uuid,text,text,text,bigint)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_refund_get_settlement_evidence_storage_metadata(uuid)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_get_settlement_evidence_storage_metadata(uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_get_settlement_evidence_storage_metadata(uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_refund_assert_settlement_evidence_record_permission(uuid)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_assert_settlement_evidence_record_permission(uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_assert_settlement_evidence_record_permission(uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_refund_record_settlement_evidence(uuid,text,text,uuid,numeric,text)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_record_settlement_evidence(uuid,text,text,uuid,numeric,text)','EXECUTE')
       OR pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_record_settlement_evidence(uuid,text,text,uuid,numeric,text)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_refund_verify_settlement_evidence(uuid,text,uuid)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_verify_settlement_evidence(uuid,text,uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_verify_settlement_evidence(uuid,text,uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_refund_decide(uuid,text,text)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_decide(uuid,text,text)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_refund_get_submission_context(uuid)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_get_submission_context(uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_get_submission_context(uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_refund_claim_provider_submission(uuid,uuid,uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_claim_provider_submission(uuid,uuid,uuid)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_claim_provider_submission(uuid,uuid,uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_record_provider_outcome(uuid,text,text,text,text)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_record_provider_outcome(uuid,text,text,text,text)','EXECUTE') THEN
        RAISE EXCEPTION 'Refund RPC grants do not match the authorization contract.';
    END IF;
END;
$security$;

SELECT 'EVENT TICKET REFUND V2 LEDGER POSTGRESQL 17 CONTRACT: PASS' AS result;

ROLLBACK;
