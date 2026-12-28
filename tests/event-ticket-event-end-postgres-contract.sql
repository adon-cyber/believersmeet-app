-- Runtime contract for EAT event-end ticket fulfilment/check-in.
-- Runs only against the disposable PostgreSQL 17 fixture.

DO $helper$
BEGIN
    IF private.event_ticket_admission_end_at(
        '2026-12-28 00:00:00+00'::timestamptz,
        '16:00:00'::time
    ) IS DISTINCT FROM '2026-12-28 13:00:00+00'::timestamptz THEN
        RAISE EXCEPTION 'Event end was not interpreted as 16:00 Africa/Kampala.';
    END IF;

    IF private.event_ticket_admission_end_at(
        '2026-12-28 23:30:00+00'::timestamptz,
        NULL
    ) IS DISTINCT FROM '2026-12-29 21:00:00+00'::timestamptz THEN
        RAISE EXCEPTION 'Missing event end time did not fall back to next midnight in Africa/Kampala.';
    END IF;
END;
$helper$;

-- Use the real Africa/Kampala calendar date for event test data.
DO $seed$
DECLARE
    v_today_eat date := (pg_catalog.clock_timestamp() AT TIME ZONE 'Africa/Kampala')::date;
BEGIN
    INSERT INTO public.events(id,church_id,title,pricing_type,event_date,event_end_time) VALUES
      ('65000000-0000-4000-8000-000000000001','62000000-0000-4000-8000-000000000001','Future event','paid',
        ((v_today_eat + 1)::timestamp AT TIME ZONE 'Africa/Kampala'),'23:59:59'),
      ('65000000-0000-4000-8000-000000000002','62000000-0000-4000-8000-000000000001','Ended event','paid',
        ((v_today_eat - 2)::timestamp AT TIME ZONE 'Africa/Kampala'),'23:59:59'),
      ('65000000-0000-4000-8000-000000000003','62000000-0000-4000-8000-000000000001','Free event','free',
        (v_today_eat::timestamp AT TIME ZONE 'Africa/Kampala'),'00:00:01');

    INSERT INTO public.transactions(
      id,church_id,user_id,merchant_reference,amount,currency,payment_type,payment_method,status,pesapal_completed_at
    ) VALUES
      ('61000000-0000-4000-8000-000000000001','62000000-0000-4000-8000-000000000001','63000000-0000-4000-8000-000000000001',
       'BM-TICKET-61000000-0000-4000-8000-000000000001',10000,'UGX','event_ticket','pesapal','COMPLETED',clock_timestamp()),
      ('61000000-0000-4000-8000-000000000002','62000000-0000-4000-8000-000000000001','63000000-0000-4000-8000-000000000002',
       'BM-TICKET-61000000-0000-4000-8000-000000000002',10000,'UGX','event_ticket','pesapal','COMPLETED',clock_timestamp()),
      ('61000000-0000-4000-8000-000000000003','62000000-0000-4000-8000-000000000001','63000000-0000-4000-8000-000000000003',
       'BM-TICKET-61000000-0000-4000-8000-000000000003',10000,'UGX','event_ticket','pesapal','COMPLETED',clock_timestamp()),
      ('61000000-0000-4000-8000-000000000004','62000000-0000-4000-8000-000000000001',NULL,
       'BM-TICKET-61000000-0000-4000-8000-000000000004',10000,'UGX','event_ticket','cash','COMPLETED',clock_timestamp());

    INSERT INTO public.event_ticket_orders(
      id,church_id,event_id,buyer_user_id,merchant_reference,transaction_id,amount,currency_code,payment_status,ticket_status
    ) VALUES
      ('64000000-0000-4000-8000-000000000001','62000000-0000-4000-8000-000000000001','65000000-0000-4000-8000-000000000001','63000000-0000-4000-8000-000000000001',
       'BM-TICKET-61000000-0000-4000-8000-000000000001','61000000-0000-4000-8000-000000000001',10000,'UGX','PENDING','NOT_ISSUED'),
      ('64000000-0000-4000-8000-000000000002','62000000-0000-4000-8000-000000000001','65000000-0000-4000-8000-000000000002','63000000-0000-4000-8000-000000000002',
       'BM-TICKET-61000000-0000-4000-8000-000000000002','61000000-0000-4000-8000-000000000002',10000,'UGX','PENDING','NOT_ISSUED'),
      ('64000000-0000-4000-8000-000000000003','62000000-0000-4000-8000-000000000001','65000000-0000-4000-8000-000000000002','63000000-0000-4000-8000-000000000003',
       'BM-TICKET-61000000-0000-4000-8000-000000000003','61000000-0000-4000-8000-000000000003',10000,'UGX','COMPLETED','ISSUED'),
      ('64000000-0000-4000-8000-000000000004','62000000-0000-4000-8000-000000000001','65000000-0000-4000-8000-000000000002',NULL,
       'BM-TICKET-61000000-0000-4000-8000-000000000004','61000000-0000-4000-8000-000000000004',10000,'UGX','COMPLETED','ISSUED');

    INSERT INTO public.event_registrations(
      id,event_id,profile_id,user_id,event_ticket_order_id,coupon_number,is_free,amount_paid,attendee_name
    ) VALUES
      ('66000000-0000-4000-8000-000000000003','65000000-0000-4000-8000-000000000002','63000000-0000-4000-8000-000000000003','63000000-0000-4000-8000-000000000003',
       '64000000-0000-4000-8000-000000000003',NULL,FALSE,10000,'Paid Member'),
      ('66000000-0000-4000-8000-000000000005','65000000-0000-4000-8000-000000000003','63000000-0000-4000-8000-000000000005','63000000-0000-4000-8000-000000000005',
       NULL,'FREE-0005',TRUE,0,'Free Attendee');

    INSERT INTO private.event_ticket_guest_attendees(order_id,event_id,attendee_name,attendee_email)
    VALUES ('64000000-0000-4000-8000-000000000004','65000000-0000-4000-8000-000000000002','Guest Attendee','guest@example.test');

    INSERT INTO private.event_ticket_manual_payments(
      order_id,transaction_id,status,payment_method,church_id,event_id,amount,currency_code
    ) VALUES (
      '64000000-0000-4000-8000-000000000004','61000000-0000-4000-8000-000000000004','approved','cash',
      '62000000-0000-4000-8000-000000000001','65000000-0000-4000-8000-000000000002',10000,'UGX'
    );
END;
$seed$;

-- Future event: verified completion still issues the pass and syncs attendance.
SET ROLE service_role;
SELECT set_config('request.jwt.claim.role','service_role',false);
DO $future_fulfilment$
DECLARE
    v_result jsonb;
BEGIN
    v_result := public.event_ticket_process_verified_transaction('61000000-0000-4000-8000-000000000001');
    IF v_result->>'ticket_status' <> 'ISSUED'
       OR v_result->>'payment_status' <> 'COMPLETED' THEN
        RAISE EXCEPTION 'A payment confirmed before the event end should still issue its pass: %',v_result;
    END IF;
END;
$future_fulfilment$;

-- Ended event: payment remains completed, but no ticket or attendee sync is created.
DO $late_fulfilment$
DECLARE
    v_result jsonb;
BEGIN
    v_result := public.event_ticket_process_verified_transaction('61000000-0000-4000-8000-000000000002');
    IF v_result->>'payment_status' <> 'COMPLETED'
       OR v_result->>'ticket_status' <> 'FULFILLMENT_FAILED'
       OR v_result->>'event_ended' <> 'true'
       OR v_result->>'retry_required' <> 'false' THEN
        RAISE EXCEPTION 'A payment confirmed after event end must remain paid but unissued: %',v_result;
    END IF;
END;
$late_fulfilment$;
RESET ROLE;

DO $fulfilment_assertions$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.event_ticket_orders
         WHERE id='64000000-0000-4000-8000-000000000001'
           AND payment_status='COMPLETED' AND ticket_status='ISSUED'
           AND ticket_issued_at IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'An on-time completed payment did not receive an admission pass.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.event_ticket_orders
         WHERE id='64000000-0000-4000-8000-000000000002'
           AND payment_status='COMPLETED' AND ticket_status='FULFILLMENT_FAILED'
           AND ticket_issued_at IS NULL
           AND fulfillment_error ILIKE '%event ended in Africa/Kampala%'
    ) THEN
        RAISE EXCEPTION 'A late payment did not remain paid and held without an issued ticket.';
    END IF;

    IF EXISTS (SELECT 1 FROM public.event_ticket_sync_calls WHERE order_id='64000000-0000-4000-8000-000000000002')
       OR EXISTS (SELECT 1 FROM public.event_registrations WHERE event_ticket_order_id='64000000-0000-4000-8000-000000000002')
       OR EXISTS (SELECT 1 FROM public.event_attendees WHERE event_ticket_order_id='64000000-0000-4000-8000-000000000002') THEN
        RAISE EXCEPTION 'A late payment created a registration/attendee or invoked attendee sync.';
    END IF;
END;
$fulfilment_assertions$;

-- Paid member and paid guest scans after event end are rejected.
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.role','authenticated',false);
SELECT set_config('request.jwt.claim.sub','63000000-0000-4000-8000-000000000003',false);
DO $paid_member_checkin$
DECLARE
    v_rejected boolean := FALSE;
    v_result jsonb;
BEGIN
    BEGIN
        v_result := public.event_ticket_check_in(
            '65000000-0000-4000-8000-000000000002',
            'BM-TKT-66000000-0000-4000-8000-000000000003'
        );
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_rejected := TRUE;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'A new paid-member check-in after event end was not rejected.';
    END IF;
END;
$paid_member_checkin$;

SELECT set_config('request.jwt.claim.sub','63000000-0000-4000-8000-000000000004',false);
DO $paid_guest_checkin$
DECLARE
    v_rejected boolean := FALSE;
BEGIN
    BEGIN
        PERFORM public.event_ticket_check_in(
            '65000000-0000-4000-8000-000000000002',
            'BM-GUEST-TKT-64000000-0000-4000-8000-000000000004'
        );
    EXCEPTION WHEN SQLSTATE '55000' THEN
        v_rejected := TRUE;
    END;
    IF NOT v_rejected THEN
        RAISE EXCEPTION 'A new paid-guest check-in after event end was not rejected.';
    END IF;
END;
$paid_guest_checkin$;
RESET ROLE;

-- Existing check-ins remain readable after event end and are not treated as new admissions.
INSERT INTO private.event_checkins(event_id,event_registration_id,event_ticket_order_id,ticket_reference,admission_type,checked_in_by)
VALUES ('65000000-0000-4000-8000-000000000002','66000000-0000-4000-8000-000000000003','64000000-0000-4000-8000-000000000003',
        'BM-TKT-66000000-0000-4000-8000-000000000003','paid_ticket','63000000-0000-4000-8000-000000000003');
INSERT INTO private.event_ticket_guest_checkins(event_id,order_id,ticket_reference,attendee_name,checked_in_by)
VALUES ('65000000-0000-4000-8000-000000000002','64000000-0000-4000-8000-000000000004',
        'BM-GUEST-TKT-64000000-0000-4000-8000-000000000004','Guest Attendee','63000000-0000-4000-8000-000000000004');

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.role','authenticated',false);
SELECT set_config('request.jwt.claim.sub','63000000-0000-4000-8000-000000000003',false);
DO $already_paid$
DECLARE v_result jsonb;
BEGIN
    v_result := public.event_ticket_check_in('65000000-0000-4000-8000-000000000002','BM-TKT-66000000-0000-4000-8000-000000000003');
    IF v_result->>'status' <> 'already_checked_in' THEN
        RAISE EXCEPTION 'Previously checked-in paid attendee must still read as already checked in: %',v_result;
    END IF;
END;
$already_paid$;

SELECT set_config('request.jwt.claim.sub','63000000-0000-4000-8000-000000000004',false);
DO $already_guest$
DECLARE v_result jsonb;
BEGIN
    v_result := public.event_ticket_check_in('65000000-0000-4000-8000-000000000002','BM-GUEST-TKT-64000000-0000-4000-8000-000000000004');
    IF v_result->>'status' <> 'already_checked_in' THEN
        RAISE EXCEPTION 'Previously checked-in guest must still read as already checked in: %',v_result;
    END IF;
END;
$already_guest$;
RESET ROLE;

-- Free coupons remain valid through their event calendar date even when a separate
-- event_end_time is earlier; their existing EAT next-midnight cutoff is unchanged.
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.role','authenticated',false);
SELECT set_config('request.jwt.claim.sub','63000000-0000-4000-8000-000000000005',false);
DO $free_coupon$
DECLARE v_result jsonb;
BEGIN
    v_result := public.event_ticket_check_in('65000000-0000-4000-8000-000000000003','FREE-0005');
    IF v_result->>'status' <> 'checked_in' THEN
        RAISE EXCEPTION 'Free coupon must retain event-calendar-day EAT validity: %',v_result;
    END IF;
END;
$free_coupon$;
RESET ROLE;
