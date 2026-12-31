-- Disposable PostgreSQL 17 contract for M2 branch-scoped Kampala event schedules.
-- Run only against the workflow's isolated PostgreSQL service.
CREATE ROLE anon NOLOGIN;
CREATE ROLE authenticated NOLOGIN;
CREATE ROLE service_role NOLOGIN;

CREATE SCHEMA auth;
CREATE SCHEMA private;

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql
STABLE
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::uuid;
$function$;

CREATE TABLE public.events (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    title text NOT NULL,
    category text NOT NULL,
    event_date timestamptz NOT NULL,
    location text NOT NULL,
    description text NOT NULL,
    coupon_color text NOT NULL DEFAULT '#2563eb',
    image_url text,
    pricing_type text NOT NULL,
    ticket_price numeric NOT NULL,
    currency_code text NOT NULL,
    church_id uuid,
    capacity integer,
    event_start_time time without time zone,
    event_end_time time without time zone,
    CONSTRAINT events_schedule_times_order_chk CHECK (
        (event_start_time IS NULL AND event_end_time IS NULL)
        OR (event_start_time IS NOT NULL AND event_end_time IS NOT NULL AND event_start_time < event_end_time)
    )
);

CREATE TABLE private.event_drafts (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid,
    created_by uuid NOT NULL,
    payload jsonb NOT NULL,
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

CREATE TABLE public.profiles (
    id uuid PRIMARY KEY,
    status text NOT NULL DEFAULT 'active',
    is_blocked boolean NOT NULL DEFAULT false
);

INSERT INTO public.profiles(id) VALUES
    ('bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'),
    ('cccccccc-cccc-cccc-cccc-cccccccccccc');

CREATE OR REPLACE FUNCTION public.can_create_event(
    p_church_id uuid, p_host_church_id uuid, p_created_by uuid, p_user_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1 FROM public.profiles AS profile
         WHERE profile.id = auth.uid()
           AND profile.status = 'active'
           AND COALESCE(profile.is_blocked, false) = false
           AND p_church_id = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid
    );
$function$;

CREATE OR REPLACE FUNCTION public.is_super_admin()
RETURNS boolean
LANGUAGE sql
STABLE
AS $function$
    SELECT false;
$function$;

CREATE TABLE public.transactions (
    id uuid PRIMARY KEY,
    user_id uuid,
    merchant_reference text NOT NULL,
    amount numeric NOT NULL,
    currency text NOT NULL,
    payment_type text NOT NULL,
    status text NOT NULL,
    payment_method text
);

CREATE TABLE public.event_ticket_orders (
    id uuid PRIMARY KEY,
    event_id uuid NOT NULL REFERENCES public.events(id),
    buyer_user_id uuid NOT NULL,
    amount numeric NOT NULL,
    payment_status text NOT NULL,
    ticket_status text NOT NULL,
    created_at timestamptz NOT NULL,
    transaction_id uuid NOT NULL REFERENCES public.transactions(id),
    merchant_reference text NOT NULL,
    currency_code text NOT NULL
);

CREATE TABLE private.event_ticket_manual_payments (
    order_id uuid NOT NULL,
    transaction_id uuid NOT NULL,
    status text NOT NULL
);

CREATE TABLE public.event_registrations (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    event_id uuid NOT NULL REFERENCES public.events(id),
    profile_id uuid NOT NULL,
    user_id uuid NOT NULL,
    event_ticket_order_id uuid,
    is_free boolean,
    coupon_number text,
    amount_paid numeric
);

CREATE OR REPLACE FUNCTION private.event_ticket_admission_end_at(
    p_event_date timestamptz,
    p_event_end_time time without time zone
)
RETURNS timestamptz
LANGUAGE sql
IMMUTABLE
SET search_path TO ''
AS $function$
    SELECT CASE
        WHEN p_event_date IS NULL THEN NULL::timestamptz
        WHEN p_event_end_time IS NOT NULL THEN
            (((p_event_date AT TIME ZONE 'Africa/Kampala')::date + p_event_end_time) AT TIME ZONE 'Africa/Kampala')
        ELSE
            ((((p_event_date AT TIME ZONE 'Africa/Kampala')::date + 1)::timestamp) AT TIME ZONE 'Africa/Kampala')
    END;
$function$;

CREATE OR REPLACE FUNCTION public.check_event_active_before_registration()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    RETURN NEW;
END;
$function$;

CREATE TRIGGER trg_event_registration_schedule_guard
BEFORE INSERT OR UPDATE ON public.event_registrations
FOR EACH ROW EXECUTE FUNCTION public.check_event_active_before_registration();

CREATE OR REPLACE FUNCTION public.create_event_with_capacity_for_branch_secure(
    p_church_id uuid, p_title text, p_category text, p_event_date timestamptz,
    p_location text, p_description text, p_coupon_color text, p_image_url text,
    p_pricing_type text, p_ticket_price numeric, p_currency_code text, p_capacity integer
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_id uuid;
BEGIN
    IF auth.uid() IS NULL OR p_church_id IS DISTINCT FROM 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid THEN
        RAISE EXCEPTION 'Not authorised for this branch.' USING ERRCODE = '42501';
    END IF;
    INSERT INTO public.events (
        title,category,event_date,location,description,coupon_color,image_url,
        pricing_type,ticket_price,currency_code,church_id,capacity
    ) VALUES (
        p_title,p_category,p_event_date,p_location,p_description,p_coupon_color,p_image_url,
        p_pricing_type,p_ticket_price,p_currency_code,p_church_id,p_capacity
    ) RETURNING id INTO v_id;
    RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.save_event_draft_with_capacity_for_branch_secure(
    p_church_id uuid, p_draft_id uuid, p_payload jsonb
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_id uuid;
BEGIN
    IF auth.uid() IS NULL OR p_church_id IS DISTINCT FROM 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid THEN
        RAISE EXCEPTION 'Not authorised for this branch.' USING ERRCODE = '42501';
    END IF;
    IF p_draft_id IS NULL THEN
        INSERT INTO private.event_drafts(church_id,created_by,payload)
        VALUES(p_church_id,auth.uid(),p_payload)
        RETURNING id INTO v_id;
    ELSE
        IF NOT public.can_create_event(p_church_id,NULL,auth.uid(),auth.uid()) THEN
            RAISE EXCEPTION 'Not authorised for this branch.' USING ERRCODE = '42501';
        END IF;
        UPDATE private.event_drafts
           SET payload=p_payload,updated_at=pg_catalog.clock_timestamp()
         WHERE id=p_draft_id AND church_id=p_church_id
        RETURNING id INTO v_id;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Draft not found or not owned by this branch.' USING ERRCODE = '42501';
        END IF;
    END IF;
    RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.publish_event_draft_with_capacity_for_branch_secure(
    p_church_id uuid, p_draft_id uuid
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_payload jsonb;
    v_id uuid;
BEGIN
    IF auth.uid() IS NULL OR NOT public.can_create_event(p_church_id,NULL,auth.uid(),auth.uid()) THEN
        RAISE EXCEPTION 'Not authorised for this branch.' USING ERRCODE = '42501';
    END IF;
    SELECT payload INTO v_payload
      FROM private.event_drafts
     WHERE id=p_draft_id AND church_id=p_church_id
     FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Draft not found or not authorised.' USING ERRCODE = '42501';
    END IF;
    INSERT INTO public.events(
        title,category,event_date,location,description,coupon_color,image_url,
        pricing_type,ticket_price,currency_code,church_id,capacity
    ) VALUES(
        v_payload->>'title',
        v_payload->>'category',
        (v_payload->>'event_date')::timestamptz,
        v_payload->>'location',
        v_payload->>'description',
        COALESCE(v_payload->>'coupon_color','#2563eb'),
        v_payload->>'image_url',
        v_payload->>'pricing_type',
        (v_payload->>'ticket_price')::numeric,
        v_payload->>'currency_code',
        p_church_id,
        NULLIF(v_payload->>'capacity','')::integer
    ) RETURNING id INTO v_id;
    DELETE FROM private.event_drafts WHERE id=p_draft_id;
    RETURN v_id;
END;
$function$;

-- The migration is applied by psql relative to this tests/ file.
\ir ../supabase/migrations/20261231130000_m2_branch_event_eat_schedule.sql

SELECT pg_catalog.set_config('request.jwt.claim.sub','bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',false);

DO $contract$
DECLARE
    v_event_id uuid;
    v_draft_id uuid;
    v_published_id uuid;
    v_deadline timestamptz;
    v_start time;
    v_end time;
    v_count integer;
BEGIN
    -- EAT day boundary: midnight EAT on 31 Dec has its following midnight at
    -- 00:00 EAT on 1 Jan, not the next UTC midnight.
    v_deadline := private.event_ticket_admission_end_at('2026-12-30 21:00:00+00'::timestamptz,NULL);
    IF v_deadline AT TIME ZONE 'Africa/Kampala' <> timestamp '2027-01-01 00:00:00' THEN
        RAISE EXCEPTION 'EAT next-midnight helper returned %, expected 2027-01-01 00:00 EAT', v_deadline;
    END IF;

    v_event_id := public.create_event_with_schedule_for_branch_secure(
        'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,
        'M2 EAT branch event',
        'Fellowship',
        '2027-01-01 21:00:00+00'::timestamptz,
        'Main Hall',
        'Schedule runtime contract',
        '#2563eb',
        NULL,
        'free',
        0,
        'UGX',
        250,
        '09:30',
        '11:45'
    );

    SELECT event_start_time,event_end_time,capacity
      INTO v_start,v_end,v_count
      FROM public.events WHERE id=v_event_id;
    IF v_start <> time '09:30' OR v_end <> time '11:45' OR v_count <> 250 THEN
        RAISE EXCEPTION 'Direct branch event schedule/capacity did not persist.';
    END IF;

    BEGIN
        PERFORM public.create_event_with_schedule_for_branch_secure(
            'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,
            'Invalid EAT event','Fellowship','2027-01-01 21:00:00+00',
            'Main Hall','Invalid schedule','#2563eb',NULL,'free',0,'UGX',NULL,
            '12:00','12:00'
        );
        RAISE EXCEPTION 'Expected equal start/end times to be rejected.';
    EXCEPTION WHEN SQLSTATE '22023' THEN
        NULL;
    END;

    v_draft_id := public.save_event_draft_with_schedule_for_branch_secure(
        'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,
        NULL,
        pg_catalog.jsonb_build_object(
            'title','M2 EAT draft',
            'category','Fellowship',
            'event_date','2027-01-02T21:00:00.000Z',
            'location','Main Hall',
            'description','Draft schedule contract',
            'coupon_color','#2563eb',
            'pricing_type','free',
            'ticket_price','0',
            'currency_code','UGX',
            'capacity','100',
            'event_start_time','14:00',
            'event_end_time','16:15'
        )
    );

    SELECT (payload->>'event_start_time')::time,(payload->>'event_end_time')::time
      INTO v_start,v_end FROM private.event_drafts WHERE id=v_draft_id;
    IF v_start <> time '14:00' OR v_end <> time '16:15' THEN
        RAISE EXCEPTION 'Branch draft did not persist its EAT start/end times.';
    END IF;

    v_published_id := public.publish_event_draft_with_schedule_for_branch_secure(
        'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,v_draft_id
    );
    SELECT event_start_time,event_end_time INTO v_start,v_end
      FROM public.events WHERE id=v_published_id;
    IF v_start <> time '14:00' OR v_end <> time '16:15' THEN
        RAISE EXCEPTION 'Published branch event did not retain its EAT schedule.';
    END IF;
    IF EXISTS (SELECT 1 FROM private.event_drafts WHERE id=v_draft_id) THEN
        RAISE EXCEPTION 'Published event draft was not consumed.';
    END IF;

    -- A different church cannot publish the draft for the first branch.
    v_draft_id := public.save_event_draft_with_schedule_for_branch_secure(
        'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,NULL,
        pg_catalog.jsonb_build_object(
            'title','Branch-bound draft','category','Fellowship',
            'event_date','2027-01-02T21:00:00.000Z',
            'location','Main Hall','description','Branch boundary',
            'coupon_color','#2563eb','pricing_type','free','ticket_price','0',
            'currency_code','UGX','event_start_time','10:00','event_end_time','11:00'
        )
    );
    BEGIN
        PERFORM public.publish_event_draft_with_schedule_for_branch_secure(
            'cccccccc-cccc-cccc-cccc-cccccccccccc'::uuid,v_draft_id
        );
        RAISE EXCEPTION 'Expected a mismatched branch to be rejected.';
    EXCEPTION WHEN SQLSTATE '42501' THEN
        NULL;
    END;

    -- A second authorised administrator on the same branch can edit and
    -- publish a shared branch draft created by the first administrator.
    v_draft_id := public.save_event_draft_with_schedule_for_branch_secure(
        'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,NULL,
        pg_catalog.jsonb_build_object(
            'title','Shared branch draft','category','Fellowship',
            'event_date','2027-01-03T21:00:00.000Z',
            'location','Main Hall','description','Shared branch draft contract',
            'coupon_color','#2563eb','pricing_type','free','ticket_price','0',
            'currency_code','UGX','capacity','100',
            'event_start_time','09:00','event_end_time','10:00'
        )
    );
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','cccccccc-cccc-cccc-cccc-cccccccccccc',false);

    v_draft_id := public.save_event_draft_with_schedule_for_branch_secure(
        'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,v_draft_id,
        pg_catalog.jsonb_build_object(
            'title','Shared branch draft updated','category','Fellowship',
            'event_date','2027-01-03T21:00:00.000Z',
            'location','Main Hall','description','Updated by another branch administrator',
            'coupon_color','#2563eb','pricing_type','free','ticket_price','0',
            'currency_code','UGX','capacity','125',
            'event_start_time','13:00','event_end_time','14:45'
        )
    );
    v_published_id := public.publish_event_draft_with_schedule_for_branch_secure(
        'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'::uuid,v_draft_id
    );
    SELECT event_start_time,event_end_time,capacity
      INTO v_start,v_end,v_count
      FROM public.events WHERE id=v_published_id;
    IF v_start <> time '13:00' OR v_end <> time '14:45' OR v_count <> 125 THEN
        RAISE EXCEPTION 'Another authorised branch administrator could not update and publish a shared branch draft.';
    END IF;

    PERFORM pg_catalog.set_config('request.jwt.claim.sub','bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',false);

    -- Registration closes at the EAT next-midnight boundary for free entries.
    INSERT INTO public.events(
        id,title,category,event_date,location,description,pricing_type,ticket_price,currency_code,church_id
    ) VALUES(
        'dddddddd-dddd-dddd-dddd-dddddddddddd',
        'Expired free event','Fellowship','2026-12-20 21:00:00+00','Hall','Expired','free',0,'UGX',
        'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
    );

    BEGIN
        INSERT INTO public.event_registrations(event_id,profile_id,user_id,is_free,amount_paid)
        VALUES(
            'dddddddd-dddd-dddd-dddd-dddddddddddd',
            'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',
            'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',
            true,0
        );
        RAISE EXCEPTION 'Expected a free registration after the EAT deadline to be rejected.';
    EXCEPTION WHEN raise_exception THEN
        IF SQLERRM NOT LIKE 'Registration closed:%' THEN RAISE; END IF;
    END;

    -- Preserve an already completed and issued paid ticket's registration-sync
    -- exception after the EAT deadline.
    INSERT INTO public.transactions(
        id,user_id,merchant_reference,amount,currency,payment_type,status,payment_method
    ) VALUES(
        'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee',
        'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',
        'BM-EAT-PAID-001',12000,'UGX','event_ticket','COMPLETED','pesapal'
    );
    INSERT INTO public.event_ticket_orders(
        id,event_id,buyer_user_id,amount,payment_status,ticket_status,created_at,
        transaction_id,merchant_reference,currency_code
    ) VALUES(
        'ffffffff-ffff-ffff-ffff-ffffffffffff',
        'dddddddd-dddd-dddd-dddd-dddddddddddd',
        'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',
        12000,'COMPLETED','ISSUED','2026-12-20 12:00:00+00',
        'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee','BM-EAT-PAID-001','UGX'
    );
    INSERT INTO public.event_registrations(
        event_id,profile_id,user_id,event_ticket_order_id,is_free,coupon_number,amount_paid
    ) VALUES(
        'dddddddd-dddd-dddd-dddd-dddddddddddd',
        'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',
        'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',
        'ffffffff-ffff-ffff-ffff-ffffffffffff',
        false,NULL,12000
    );
END;
$contract$;

DO $permissions$
BEGIN
    IF NOT has_function_privilege('authenticated',
        'public.create_event_with_schedule_for_branch_secure(uuid,text,text,timestamptz,text,text,text,text,text,numeric,text,integer,time,time)',
        'EXECUTE') THEN
        RAISE EXCEPTION 'Authenticated role cannot execute the branch schedule create RPC.';
    END IF;
    IF has_function_privilege('anon',
        'public.create_event_with_schedule_for_branch_secure(uuid,text,text,timestamptz,text,text,text,text,text,numeric,text,integer,time,time)',
        'EXECUTE') THEN
        RAISE EXCEPTION 'Anonymous role can execute the branch schedule create RPC.';
    END IF;
    IF has_function_privilege('service_role',
        'public.create_event_with_schedule_for_branch_secure(uuid,text,text,timestamptz,text,text,text,text,text,numeric,text,integer,time,time)',
        'EXECUTE') THEN
        RAISE EXCEPTION 'Service role should not have direct execute on the branch schedule create RPC.';
    END IF;
END;
$permissions$;
