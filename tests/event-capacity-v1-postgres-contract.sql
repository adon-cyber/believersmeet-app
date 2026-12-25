\set ON_ERROR_STOP on

-- The preceding event draft workflow contract leaves the baseline fixtures and
-- secure RPC stubs in this disposable PostgreSQL database. Add separate test actors.
INSERT INTO public.churches(id,status)
VALUES ('51000000-0000-4000-8000-000000000001','approved')
ON CONFLICT (id) DO NOTHING;

INSERT INTO auth.users(id)
VALUES
 ('52000000-0000-4000-8000-000000000001'),
 ('52000000-0000-4000-8000-000000000002')
ON CONFLICT (id) DO NOTHING;

INSERT INTO public.profiles(id,church_id,status,is_blocked,full_name,email)
VALUES
 ('52000000-0000-4000-8000-000000000001','51000000-0000-4000-8000-000000000001','active',false,'Capacity Test One','capacity-one@example.test'),
 ('52000000-0000-4000-8000-000000000002','51000000-0000-4000-8000-000000000001','active',false,'Capacity Test Two','capacity-two@example.test')
ON CONFLICT (id) DO NOTHING;

-- The secure draft wrappers must retain a capacity value through save, edit and publish.
SELECT set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000001',false);
SELECT set_config('request.jwt.claim.role','authenticated',false);
SET ROLE authenticated;

DO $draft_capacity$
DECLARE
    v_draft_id uuid;
    v_event_id uuid;
BEGIN
    v_draft_id := public.save_event_draft_with_capacity_secure(
        NULL,
        pg_catalog.jsonb_build_object(
            'title','Capacity draft contract',
            'pricing_type','free',
            'ticket_price','0',
            'currency_code','KES',
            'category','Conference',
            'event_date','2027-01-15T15:00:00Z',
            'location','Capacity test venue',
            'description','Draft used to validate event capacity persistence.',
            'coupon_color','#2563eb',
            'capacity','3'
        )
    );

    IF NOT EXISTS (
        SELECT 1
          FROM public.list_my_event_drafts_secure()
         WHERE id=v_draft_id
           AND payload->>'capacity'='3'
    ) THEN
        RAISE EXCEPTION 'Saving a draft did not preserve its capacity.';
    END IF;

    PERFORM public.save_event_draft_with_capacity_secure(
        v_draft_id,
        pg_catalog.jsonb_build_object(
            'title','Capacity draft contract',
            'pricing_type','free',
            'ticket_price','0',
            'currency_code','KES',
            'category','Conference',
            'event_date','2027-01-15T15:00:00Z',
            'location','Capacity test venue',
            'description','Draft used to validate event capacity persistence.',
            'coupon_color','#2563eb',
            'capacity','4'
        )
    );

    IF NOT EXISTS (
        SELECT 1
          FROM public.list_my_event_drafts_secure()
         WHERE id=v_draft_id
           AND payload->>'capacity'='4'
    ) THEN
        RAISE EXCEPTION 'Editing a draft did not replace its capacity.';
    END IF;

    v_event_id := public.publish_event_draft_with_capacity_secure(v_draft_id);
    IF v_event_id IS NULL THEN
        RAISE EXCEPTION 'Publishing a capacity draft did not return an event ID.';
    END IF;

    IF EXISTS (SELECT 1 FROM public.list_my_event_drafts_secure() WHERE id=v_draft_id) THEN
        RAISE EXCEPTION 'Published capacity draft remained in My Drafts.';
    END IF;
END;
$draft_capacity$;

DO $direct_capacity$
DECLARE
    v_event_id uuid;
BEGIN
    v_event_id := public.create_event_with_capacity_secure(
        'Direct capacity event',
        'Conference',
        '2027-01-16T15:00:00Z'::timestamptz,
        'Capacity test venue',
        'Direct event publication with a bounded attendance limit.',
        '#2563eb',
        NULL,
        'free',
        0,
        'KES',
        5
    );
    IF v_event_id IS NULL THEN
        RAISE EXCEPTION 'Direct capacity publication returned no event ID.';
    END IF;
END;
$direct_capacity$;

RESET ROLE;

DO $published_capacity$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.events
         WHERE title='Capacity draft contract' AND capacity=4
    ) THEN
        RAISE EXCEPTION 'Published draft did not persist its capacity limit.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.events
         WHERE title='Direct capacity event' AND capacity=5
    ) THEN
        RAISE EXCEPTION 'Direct publication did not persist its capacity limit.';
    END IF;
END;
$published_capacity$;

-- Create dedicated events for seat-count, expiry, paid-link and concurrency cases.
INSERT INTO public.events(id,church_id,pricing_type,ticket_price,currency_code,event_date,title,capacity)
VALUES
 ('53000000-0000-4000-8000-000000000001','51000000-0000-4000-8000-000000000001','paid',100,'UGX',pg_catalog.now()+interval '2 days','Capacity mixed admissions',2),
 ('53000000-0000-4000-8000-000000000002','51000000-0000-4000-8000-000000000001','paid',100,'UGX',pg_catalog.now()+interval '2 days','Capacity paid link',1),
 ('53000000-0000-4000-8000-000000000003','51000000-0000-4000-8000-000000000001','paid',100,'UGX',pg_catalog.now()+interval '2 days','Capacity expiry',1),
 ('53000000-0000-4000-8000-000000000004','51000000-0000-4000-8000-000000000001','free',0,'UGX',pg_catalog.now()+interval '2 days','Capacity concurrency',1),
 ('53000000-0000-4000-8000-000000000005','51000000-0000-4000-8000-000000000001','paid',100,'UGX',pg_catalog.now()+interval '2 days','Capacity provider pending hold',1);

-- One free registration and one pending checkout consume the two places.
INSERT INTO public.event_registrations(id,event_id,profile_id,user_id,is_free,amount_paid)
VALUES ('54000000-0000-4000-8000-000000000001','53000000-0000-4000-8000-000000000001','52000000-0000-4000-8000-000000000001','52000000-0000-4000-8000-000000000001',true,0);

INSERT INTO public.event_ticket_orders(
    id,church_id,event_id,buyer_user_id,merchant_reference,amount,currency_code,payment_status,ticket_status,expires_at
)
VALUES (
    '55000000-0000-4000-8000-000000000001',
    '51000000-0000-4000-8000-000000000001',
    '53000000-0000-4000-8000-000000000001',
    '52000000-0000-4000-8000-000000000002',
    'BM-CAPACITY-MIXED-ORDER',
    100,'UGX','PENDING','NOT_ISSUED',pg_catalog.clock_timestamp()+interval '30 minutes'
);

DO $full_event$
DECLARE
    v_denied boolean := false;
    v_count bigint;
BEGIN
    v_count := private.event_capacity_occupied_count('53000000-0000-4000-8000-000000000001');
    IF v_count<>2 THEN
        RAISE EXCEPTION 'Free registration + pending ticket order should occupy two places; got %.',v_count;
    END IF;

    BEGIN
        INSERT INTO public.event_registrations(event_id,profile_id,user_id,is_free,amount_paid)
        VALUES ('53000000-0000-4000-8000-000000000001','52000000-0000-4000-8000-000000000002','52000000-0000-4000-8000-000000000002',true,0);
    EXCEPTION WHEN check_violation THEN
        v_denied := true;
    END;

    IF NOT v_denied THEN
        RAISE EXCEPTION 'A free registration was accepted after all places were reserved.';
    END IF;

    UPDATE public.event_ticket_orders
       SET payment_status='FAILED'
     WHERE id='55000000-0000-4000-8000-000000000001';

    INSERT INTO public.event_registrations(event_id,profile_id,user_id,is_free,amount_paid)
    VALUES ('53000000-0000-4000-8000-000000000001','52000000-0000-4000-8000-000000000002','52000000-0000-4000-8000-000000000002',true,0);

    IF private.event_capacity_occupied_count('53000000-0000-4000-8000-000000000001')<>2 THEN
        RAISE EXCEPTION 'A failed unsubmitted order did not release its reservation.';
    END IF;
END;
$full_event$;

DO $capacity_reduction$
DECLARE
    v_denied boolean := false;
BEGIN
    BEGIN
        UPDATE public.events SET capacity=1
         WHERE id='53000000-0000-4000-8000-000000000001';
    EXCEPTION WHEN check_violation THEN
        v_denied := true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Capacity was reduced below the number of existing registrations.';
    END IF;
END;
$capacity_reduction$;

-- A linked paid registration is an attendee projection of its order, not another seat.
INSERT INTO public.event_ticket_orders(
    id,church_id,event_id,buyer_user_id,merchant_reference,amount,currency_code,payment_status,ticket_status,expires_at,payment_completed_at,ticket_issued_at
)
VALUES (
    '55000000-0000-4000-8000-000000000002',
    '51000000-0000-4000-8000-000000000001',
    '53000000-0000-4000-8000-000000000002',
    '52000000-0000-4000-8000-000000000001',
    'BM-CAPACITY-PAID-LINK',
    100,'UGX','COMPLETED','ISSUED',pg_catalog.clock_timestamp()+interval '30 minutes',pg_catalog.clock_timestamp(),pg_catalog.clock_timestamp()
);

INSERT INTO public.event_registrations(
    event_id,profile_id,user_id,event_ticket_order_id,is_free,amount_paid
)
VALUES (
    '53000000-0000-4000-8000-000000000002',
    '52000000-0000-4000-8000-000000000001',
    '52000000-0000-4000-8000-000000000001',
    '55000000-0000-4000-8000-000000000002',
    false,100
);

DO $paid_link$
DECLARE
    v_denied boolean := false;
BEGIN
    IF private.event_capacity_occupied_count('53000000-0000-4000-8000-000000000002')<>1 THEN
        RAISE EXCEPTION 'Paid order and its linked attendee registration were double-counted.';
    END IF;

    BEGIN
        INSERT INTO public.event_ticket_orders(
            church_id,event_id,buyer_user_id,merchant_reference,amount,currency_code,payment_status,ticket_status,expires_at
        ) VALUES (
            '51000000-0000-4000-8000-000000000001',
            '53000000-0000-4000-8000-000000000002',
            '52000000-0000-4000-8000-000000000002',
            'BM-CAPACITY-PAID-OVERFLOW',
            100,'UGX','PENDING','NOT_ISSUED',pg_catalog.clock_timestamp()+interval '30 minutes'
        );
    EXCEPTION WHEN check_violation THEN
        v_denied := true;
    END;

    IF NOT v_denied THEN
        RAISE EXCEPTION 'A paid ticket order was accepted after capacity was full.';
    END IF;
END;
$paid_link$;

-- Expired, unsubmitted pending orders release their reservation; a fresh pending
-- order still occupies a place immediately.
INSERT INTO public.event_ticket_orders(
    id,church_id,event_id,buyer_user_id,merchant_reference,amount,currency_code,payment_status,ticket_status,expires_at
)
VALUES (
    '55000000-0000-4000-8000-000000000003',
    '51000000-0000-4000-8000-000000000001',
    '53000000-0000-4000-8000-000000000003',
    '52000000-0000-4000-8000-000000000001',
    'BM-CAPACITY-EXPIRED',
    100,'UGX','PENDING','NOT_ISSUED',pg_catalog.clock_timestamp()-interval '1 minute'
);

DO $expiry$
DECLARE
    v_denied boolean := false;
BEGIN
    IF private.event_capacity_occupied_count('53000000-0000-4000-8000-000000000003')<>0 THEN
        RAISE EXCEPTION 'Expired unsubmitted order still occupies an event place.';
    END IF;

    INSERT INTO public.event_ticket_orders(
        church_id,event_id,buyer_user_id,merchant_reference,amount,currency_code,payment_status,ticket_status,expires_at
    ) VALUES (
        '51000000-0000-4000-8000-000000000001',
        '53000000-0000-4000-8000-000000000003',
        '52000000-0000-4000-8000-000000000002',
        'BM-CAPACITY-EXPIRY-REPLACEMENT',
        100,'UGX','PENDING','NOT_ISSUED',pg_catalog.clock_timestamp()+interval '30 minutes'
    );

    BEGIN
        INSERT INTO public.event_registrations(event_id,profile_id,user_id,is_free,amount_paid)
        VALUES ('53000000-0000-4000-8000-000000000003','52000000-0000-4000-8000-000000000001','52000000-0000-4000-8000-000000000001',true,0);
    EXCEPTION WHEN check_violation THEN
        v_denied := true;
    END;

    IF NOT v_denied THEN
        RAISE EXCEPTION 'An active paid checkout reservation did not block an over-capacity free registration.';
    END IF;
END;
$expiry$;

-- A pending checkout already submitted to a provider continues to reserve its place
-- after its original unsubmitted-order expiry timestamp has passed.
INSERT INTO public.transactions(
    id,user_id,church_id,merchant_reference,amount,currency,payment_type,payment_method,status
)
VALUES (
    '56000000-0000-4000-8000-000000000001',
    '52000000-0000-4000-8000-000000000002',
    '51000000-0000-4000-8000-000000000001',
    'BM-CAPACITY-PROVIDER-PENDING',
    100,'UGX','event_ticket','pesapal','PENDING'
);

INSERT INTO public.event_ticket_orders(
    id,church_id,event_id,buyer_user_id,merchant_reference,transaction_id,amount,currency_code,payment_status,ticket_status,expires_at
)
VALUES (
    '55000000-0000-4000-8000-000000000005',
    '51000000-0000-4000-8000-000000000001',
    '53000000-0000-4000-8000-000000000005',
    '52000000-0000-4000-8000-000000000002',
    'BM-CAPACITY-PROVIDER-PENDING',
    '56000000-0000-4000-8000-000000000001',
    100,'UGX','PENDING','NOT_ISSUED',pg_catalog.clock_timestamp()-interval '1 minute'
);

DO $provider_pending$
DECLARE
    v_denied boolean := false;
BEGIN
    IF private.event_capacity_occupied_count('53000000-0000-4000-8000-000000000005')<>1 THEN
        RAISE EXCEPTION 'A pending provider-submitted ticket order released its place when its unsubmitted expiry elapsed.';
    END IF;

    BEGIN
        INSERT INTO public.event_registrations(event_id,profile_id,user_id,is_free,amount_paid)
        VALUES ('53000000-0000-4000-8000-000000000005','52000000-0000-4000-8000-000000000001','52000000-0000-4000-8000-000000000001',true,0);
    EXCEPTION WHEN check_violation THEN
        v_denied := true;
    END;

    IF NOT v_denied THEN
        RAISE EXCEPTION 'A submitted pending provider order did not reserve its place.';
    END IF;
END;
$provider_pending$;

-- The capacity-status RPC exposes only aggregate counts and respects can_view_event.
SELECT set_config('request.jwt.claim.sub','52000000-0000-4000-8000-000000000001',false);
SELECT set_config('request.jwt.claim.role','authenticated',false);
SET ROLE authenticated;

DO $status_rpc$
DECLARE
    v_status record;
BEGIN
    SELECT * INTO v_status
      FROM public.get_event_capacity_status(ARRAY['53000000-0000-4000-8000-000000000001'::uuid])
     LIMIT 1;

    IF v_status.capacity<>2 OR v_status.occupied_count<>2 OR v_status.remaining_count<>0 OR v_status.is_full IS NOT TRUE THEN
        RAISE EXCEPTION 'Capacity status RPC returned unexpected aggregate values: %.',row_to_json(v_status);
    END IF;
END;
$status_rpc$;

RESET ROLE;

-- Parallel inserts on one remaining place. The first transaction retains the
-- advisory lock until after it inserts/sleeps; the second must see the committed
-- reservation with a fresh snapshot and fail the capacity trigger.
CREATE EXTENSION IF NOT EXISTS dblink;

CREATE OR REPLACE FUNCTION public.test_event_capacity_race(
    p_event_id uuid,
    p_profile_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
VOLATILE
SET search_path TO ''
AS $function$
BEGIN
    INSERT INTO public.event_registrations(event_id,profile_id,user_id,is_free,amount_paid)
    VALUES (p_event_id,p_profile_id,p_profile_id,true,0);
    PERFORM pg_catalog.pg_sleep(0.35);
    RETURN true;
EXCEPTION WHEN check_violation THEN
    RETURN false;
END;
$function$;

SELECT dblink_connect('capacity_a','host=127.0.0.1 port=5432 dbname=believersmeet_test user=postgres password=postgres');
SELECT dblink_connect('capacity_b','host=127.0.0.1 port=5432 dbname=believersmeet_test user=postgres password=postgres');

SELECT dblink_send_query('capacity_a',
    $$SELECT public.test_event_capacity_race('53000000-0000-4000-8000-000000000004','52000000-0000-4000-8000-000000000001')$$);
SELECT dblink_send_query('capacity_b',
    $$SELECT public.test_event_capacity_race('53000000-0000-4000-8000-000000000004','52000000-0000-4000-8000-000000000002')$$);

CREATE TEMP TABLE event_capacity_race_results(accepted boolean);
INSERT INTO event_capacity_race_results
SELECT accepted FROM dblink_get_result('capacity_a') AS result(accepted boolean);
INSERT INTO event_capacity_race_results
SELECT accepted FROM dblink_get_result('capacity_b') AS result(accepted boolean);

SELECT dblink_disconnect('capacity_a');
SELECT dblink_disconnect('capacity_b');

DO $race_assertion$
DECLARE
    v_accepted integer;
    v_count bigint;
BEGIN
    SELECT count(*) FILTER (WHERE accepted) INTO v_accepted
      FROM event_capacity_race_results;

    SELECT private.event_capacity_occupied_count('53000000-0000-4000-8000-000000000004')
      INTO v_count;

    IF v_accepted<>1 OR v_count<>1 THEN
        RAISE EXCEPTION 'Concurrent capacity reservation failed: accepted %, occupied %; expected one each.',v_accepted,v_count;
    END IF;
END;
$race_assertion$;

DROP FUNCTION public.test_event_capacity_race(uuid,uuid);

SELECT 'EVENT CAPACITY V1 POSTGRESQL 17 CONTRACT PASSED' AS result;
