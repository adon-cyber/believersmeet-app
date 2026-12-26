-- Runtime contract for check-in/refund serialization on disposable PostgreSQL 17.
BEGIN;

CREATE FUNCTION public.test_checkin_expect_sqlstate(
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
            p_label, p_expected_state, v_state, v_message;
    END;

    RAISE EXCEPTION 'FAIL: % expected SQLSTATE %, but no error was raised.',
        p_label, p_expected_state;
END;
$function$;

INSERT INTO auth.users(id) VALUES
('a1000000-0000-4000-8000-000000000001'),
('a1000000-0000-4000-8000-000000000002'),
('a1000000-0000-4000-8000-000000000003')
ON CONFLICT DO NOTHING;

INSERT INTO public.churches(id,status)
VALUES ('a2000000-0000-4000-8000-000000000001','approved')
ON CONFLICT DO NOTHING;

INSERT INTO public.events(id,church_id,host_church_id,pricing_type)
VALUES
('a3000000-0000-4000-8000-000000000001','a2000000-0000-4000-8000-000000000001',NULL,'paid'),
('a3000000-0000-4000-8000-000000000002','a2000000-0000-4000-8000-000000000001',NULL,'paid'),
('a3000000-0000-4000-8000-000000000003','a2000000-0000-4000-8000-000000000001',NULL,'paid')
ON CONFLICT DO NOTHING;

INSERT INTO public.transactions(
    id,church_id,user_id,merchant_reference,amount,currency,
    payment_type,payment_method,status
) VALUES
('a4000000-0000-4000-8000-000000000001','a2000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','BM-TICKET-a5000000-0000-4000-8000-000000000001',10000,'UGX','event_ticket','Pesapal','COMPLETED'),
('a4000000-0000-4000-8000-000000000002','a2000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','BM-TICKET-a5000000-0000-4000-8000-000000000002',10000,'UGX','event_ticket','Pesapal','COMPLETED'),
('a4000000-0000-4000-8000-000000000003','a2000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','BM-TICKET-a5000000-0000-4000-8000-000000000003',10000,'UGX','event_ticket','Pesapal','COMPLETED')
ON CONFLICT DO NOTHING;

INSERT INTO public.event_ticket_orders(
    id,church_id,event_id,buyer_user_id,merchant_reference,transaction_id,
    amount,currency_code,currency_minor_unit_exponent,payment_status,ticket_status
) VALUES
('a5000000-0000-4000-8000-000000000001','a2000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001','BM-TICKET-a5000000-0000-4000-8000-000000000001','a4000000-0000-4000-8000-000000000001',10000,'UGX',0,'COMPLETED','ISSUED'),
('a5000000-0000-4000-8000-000000000002','a2000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000002','a1000000-0000-4000-8000-000000000001','BM-TICKET-a5000000-0000-4000-8000-000000000002','a4000000-0000-4000-8000-000000000002',10000,'UGX',0,'COMPLETED','ISSUED'),
('a5000000-0000-4000-8000-000000000003','a2000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000003','a1000000-0000-4000-8000-000000000001','BM-TICKET-a5000000-0000-4000-8000-000000000003','a4000000-0000-4000-8000-000000000003',10000,'UGX',0,'COMPLETED','ISSUED')
ON CONFLICT DO NOTHING;

INSERT INTO public.event_registrations(
    id,event_id,profile_id,registered_at,amount_paid,coupon_number,
    is_free,attendee_name,attendee_email,user_id,event_ticket_order_id
) VALUES
('a6000000-0000-4000-8000-000000000001','a3000000-0000-4000-8000-000000000001','a1000000-0000-4000-8000-000000000001',pg_catalog.clock_timestamp(),10000,NULL,FALSE,'Refund Request First','buyer@example.test','a1000000-0000-4000-8000-000000000001','a5000000-0000-4000-8000-000000000001'),
('a6000000-0000-4000-8000-000000000002','a3000000-0000-4000-8000-000000000002','a1000000-0000-4000-8000-000000000001',pg_catalog.clock_timestamp(),10000,NULL,FALSE,'Check-in First','buyer@example.test','a1000000-0000-4000-8000-000000000001','a5000000-0000-4000-8000-000000000002'),
('a6000000-0000-4000-8000-000000000003','a3000000-0000-4000-8000-000000000003','a1000000-0000-4000-8000-000000000001',pg_catalog.clock_timestamp(),10000,NULL,FALSE,'No Refund','buyer@example.test','a1000000-0000-4000-8000-000000000001','a5000000-0000-4000-8000-000000000003')
ON CONFLICT DO NOTHING;

-- Case 1: an active refund request blocks check-in. This is the safe result
-- regardless of whether request creation or check-in acquired the transaction lock first.
SELECT pg_catalog.set_config('request.jwt.claim.sub','a1000000-0000-4000-8000-000000000001',FALSE);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',FALSE);
SET ROLE authenticated;

SELECT public.event_ticket_refund_request(
    'a5000000-0000-4000-8000-000000000001',
    10000,
    'Refund request created before admission.',
    'a7000000-0000-4000-8000-000000000001'
);

RESET ROLE;
SELECT pg_catalog.set_config('request.jwt.claim.sub','a1000000-0000-4000-8000-000000000003',FALSE);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',FALSE);
SET ROLE authenticated;

SELECT public.test_checkin_expect_sqlstate(
    'active refund request blocks paid check-in',
    $$SELECT public.event_ticket_check_in('a3000000-0000-4000-8000-000000000001','BM-TKT-a6000000-0000-4000-8000-000000000001')$$,
    '55000'
);

RESET ROLE;
DO $assert_no_checkin$
BEGIN
    IF EXISTS (
        SELECT 1 FROM private.event_checkins
         WHERE event_ticket_order_id='a5000000-0000-4000-8000-000000000001'
    ) THEN
        RAISE EXCEPTION 'A ticket with an active refund request was checked in.';
    END IF;
END;
$assert_no_checkin$;

-- Case 2: a ticket checked in first cannot enter the initial refund workflow.
SELECT pg_catalog.set_config('request.jwt.claim.sub','a1000000-0000-4000-8000-000000000003',FALSE);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',FALSE);
SET ROLE authenticated;
SELECT public.event_ticket_check_in(
    'a3000000-0000-4000-8000-000000000002',
    'BM-TKT-a6000000-0000-4000-8000-000000000002'
);
RESET ROLE;

SELECT pg_catalog.set_config('request.jwt.claim.sub','a1000000-0000-4000-8000-000000000001',FALSE);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',FALSE);
SET ROLE authenticated;
SELECT public.test_checkin_expect_sqlstate(
    'already checked-in ticket is not eligible for refund request',
    $$SELECT public.event_ticket_refund_request('a5000000-0000-4000-8000-000000000002',10000,'Refund after admission must be blocked.','a7000000-0000-4000-8000-000000000002')$$,
    '55000'
);
RESET ROLE;

DO $assert_history$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM private.event_checkins
         WHERE event_ticket_order_id='a5000000-0000-4000-8000-000000000002'
    ) THEN
        RAISE EXCEPTION 'Successful check-in history was not retained.';
    END IF;
    IF EXISTS (
        SELECT 1 FROM private.event_ticket_refund_requests
         WHERE order_id='a5000000-0000-4000-8000-000000000002'
    ) THEN
        RAISE EXCEPTION 'A checked-in ticket unexpectedly received a refund request.';
    END IF;
END;
$assert_history$;

-- Case 3: a completed paid ticket with no active refund remains check-in eligible.
SELECT pg_catalog.set_config('request.jwt.claim.sub','a1000000-0000-4000-8000-000000000003',FALSE);
SELECT pg_catalog.set_config('request.jwt.claim.role','authenticated',FALSE);
SET ROLE authenticated;
SELECT public.event_ticket_check_in(
    'a3000000-0000-4000-8000-000000000003',
    'BM-TKT-a6000000-0000-4000-8000-000000000003'
);
RESET ROLE;

DO $assert_success$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM private.event_checkins
         WHERE event_ticket_order_id='a5000000-0000-4000-8000-000000000003'
    ) THEN
        RAISE EXCEPTION 'A valid paid ticket was not checked in.';
    END IF;
END;
$assert_success$;

DROP FUNCTION public.test_checkin_expect_sqlstate(TEXT,TEXT,TEXT);
ROLLBACK;
