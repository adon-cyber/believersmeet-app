\set ON_ERROR_STOP on

CREATE ROLE anon NOLOGIN;
CREATE ROLE authenticated NOLOGIN;
CREATE ROLE service_role NOLOGIN;
CREATE SCHEMA auth;
CREATE SCHEMA private;

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE
AS $$ SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::uuid $$;
GRANT EXECUTE ON FUNCTION auth.uid() TO authenticated, anon;

CREATE TABLE public.church_directory(
    id uuid PRIMARY KEY,
    name text NOT NULL,
    logo_url text
);

CREATE TABLE public.events(
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    title text NOT NULL,
    event_date timestamptz NOT NULL,
    location text,
    description text,
    coupon_color text,
    pricing_type text,
    ticket_price numeric,
    currency_code text,
    church_id uuid,
    host_church_id uuid,
    capacity integer
);

CREATE TABLE public.event_ticket_orders(
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    event_id uuid NOT NULL REFERENCES public.events(id),
    buyer_user_id uuid NOT NULL
);

CREATE TABLE public.event_registrations(
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    event_id uuid NOT NULL REFERENCES public.events(id),
    profile_id uuid,
    registered_at timestamptz NOT NULL DEFAULT now(),
    amount_paid numeric,
    coupon_number text,
    is_free boolean NOT NULL DEFAULT false,
    attendee_name text,
    attendee_email text,
    photo_url text,
    user_id uuid
);

CREATE TABLE private.event_drafts(
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    created_by uuid NOT NULL,
    payload jsonb NOT NULL DEFAULT '{}'::jsonb,
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE private.event_checkins(
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    event_id uuid NOT NULL REFERENCES public.events(id)
);

CREATE OR REPLACE FUNCTION public.is_current_user_active()
RETURNS boolean LANGUAGE sql STABLE
AS $$ SELECT auth.uid() IS NOT NULL $$;

CREATE OR REPLACE FUNCTION public.can_manage_event(p_event_id uuid)
RETURNS boolean LANGUAGE sql STABLE
AS $$ SELECT false $$;

CREATE OR REPLACE FUNCTION private.parse_event_capacity(p_value text)
RETURNS integer LANGUAGE plpgsql IMMUTABLE SET search_path TO ''
AS $$
DECLARE
    v_value text := NULLIF(pg_catalog.btrim(p_value), '');
BEGIN
    IF v_value IS NULL THEN RETURN NULL; END IF;
    IF v_value !~ '^[0-9]{1,7}$' OR v_value::integer NOT BETWEEN 1 AND 1000000 THEN
        RAISE EXCEPTION 'Invalid capacity.' USING ERRCODE='22023';
    END IF;
    RETURN v_value::integer;
END;
$$;

-- Legacy secure event API contract retained for older single-branch clients.
CREATE OR REPLACE FUNCTION public.create_event_with_capacity_secure(
    p_title text,
    p_category text,
    p_event_date timestamptz,
    p_location text,
    p_description text,
    p_coupon_color text,
    p_image_url text,
    p_pricing_type text,
    p_ticket_price numeric,
    p_currency_code text,
    p_capacity integer
)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE
    v_id uuid;
BEGIN
    INSERT INTO public.events(title,event_date,location,description,coupon_color,pricing_type,ticket_price,currency_code,capacity)
    VALUES(p_title,p_event_date,p_location,p_description,p_coupon_color,p_pricing_type,p_ticket_price,p_currency_code,p_capacity)
    RETURNING id INTO v_id;
    RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.save_event_draft_secure(p_draft_id uuid,p_payload jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_id uuid;
BEGIN
    IF p_draft_id IS NULL THEN
        INSERT INTO private.event_drafts(created_by,payload)
        VALUES(auth.uid(),p_payload)
        RETURNING id INTO v_id;
    ELSE
        UPDATE private.event_drafts
           SET payload=p_payload,updated_at=clock_timestamp()
         WHERE id=p_draft_id AND created_by=auth.uid()
        RETURNING id INTO v_id;
        IF v_id IS NULL THEN RAISE EXCEPTION 'Draft unavailable.' USING ERRCODE='42501'; END IF;
    END IF;
    RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.publish_event_draft_secure(p_draft_id uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $$
DECLARE v_payload jsonb; v_id uuid;
BEGIN
    SELECT payload INTO v_payload
      FROM private.event_drafts
     WHERE id=p_draft_id AND created_by=auth.uid()
     FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Draft unavailable.' USING ERRCODE='42501'; END IF;

    INSERT INTO public.events(title,event_date,location,description,coupon_color,pricing_type,ticket_price,currency_code)
    VALUES(
        v_payload->>'title',
        (v_payload->>'event_date')::timestamptz,
        v_payload->>'location',
        v_payload->>'description',
        COALESCE(v_payload->>'coupon_color','#2563eb'),
        v_payload->>'pricing_type',
        NULLIF(v_payload->>'ticket_price','')::numeric,
        v_payload->>'currency_code'
    )
    RETURNING id INTO v_id;

    DELETE FROM private.event_drafts WHERE id=p_draft_id;
    RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.save_event_draft_with_capacity_secure(p_draft_id uuid,p_payload jsonb)
RETURNS uuid LANGUAGE sql AS $$ SELECT NULL::uuid $$;

CREATE OR REPLACE FUNCTION public.publish_event_draft_with_capacity_secure(p_draft_id uuid)
RETURNS uuid LANGUAGE sql AS $$ SELECT NULL::uuid $$;

INSERT INTO public.church_directory(id,name,logo_url)
VALUES('20000000-0000-0000-0000-000000000001','Test Church','https://example.test/church.png');

INSERT INTO public.events(id,title,event_date,location,coupon_color,pricing_type,ticket_price,currency_code,church_id)
VALUES
 ('30000000-0000-0000-0000-000000000001','Own Paid Event','2026-12-30 10:00:00+03','Main Hall','#2563eb','paid',25000,'UGX','20000000-0000-0000-0000-000000000001'),
 ('30000000-0000-0000-0000-000000000002','Other Paid Event','2026-12-30 11:00:00+03','Other Hall','#2563eb','paid',10000,'UGX','20000000-0000-0000-0000-000000000001'),
 ('30000000-0000-0000-0000-000000000003','Expired Event','2026-12-27 10:00:00+03','Old Hall','#2563eb','free',0,'UGX','20000000-0000-0000-0000-000000000001'),
 ('30000000-0000-0000-0000-000000000004','Future Event','2026-12-31 10:00:00+03','New Hall','#2563eb','free',0,'UGX','20000000-0000-0000-0000-000000000001');

INSERT INTO public.event_ticket_orders(event_id,buyer_user_id) VALUES
 ('30000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001'),
 ('30000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000002');

INSERT INTO public.event_registrations(event_id,profile_id,amount_paid,coupon_number,is_free,attendee_name,attendee_email,user_id) VALUES
 ('30000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001',25000,'BM-OWN-0001',false,'Own Attendee','own@example.test','10000000-0000-0000-0000-000000000001'),
 ('30000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000002',10000,'BM-OTHER-0002',false,'Other Attendee','other@example.test','10000000-0000-0000-0000-000000000002');

-- Registration trigger is part of the event workflow; the forward migration
-- refreshes its function body with the authoritative Kampala-midnight rule.
CREATE TRIGGER trg_test_event_registration_eat_guard
BEFORE INSERT ON public.event_registrations
FOR EACH ROW EXECUTE FUNCTION public.check_event_active_before_registration();

\ir ../supabase/migrations/20261229301000_event_coupon_qr_eat_schedule_forward.sql

-- The function was created by the migration; bind it to the existing registration
-- trigger as the deployed prerequisite migration does in the live schema.
DROP TRIGGER trg_test_event_registration_eat_guard ON public.event_registrations;
CREATE TRIGGER trg_test_event_registration_eat_guard
BEFORE INSERT ON public.event_registrations
FOR EACH ROW EXECUTE FUNCTION public.check_event_active_before_registration();

SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',false);

DO $forward_eat_tests$
DECLARE
    v_event uuid;
    v_draft uuid;
    v_published uuid;
    v_coupon_rows bigint;
    v_ticket_rows bigint;
BEGIN
    -- Legacy single-branch clients can still create, now with a validated end time.
    v_event := public.create_event_with_capacity_secure(
        'Forward EAT Event','Conference','2026-12-31 10:00:00+03',
        'Main Hall','Description','#2563eb',NULL,'free',0,'UGX',500,time '18:30'
    );
    IF NOT EXISTS(
        SELECT 1 FROM public.events
         WHERE id=v_event AND event_end_time=time '18:30' AND capacity=500
    ) THEN
        RAISE EXCEPTION 'Legacy EAT creation did not persist capacity and end time.';
    END IF;

    -- Legacy drafts retain EAT end time and capacity through save and publication.
    v_draft := public.save_event_draft_with_capacity_secure(
        NULL,
        jsonb_build_object(
            'title','Forward Draft','category','Conference',
            'event_date','2026-12-31 10:00:00+03','event_end_time','18:45',
            'location','Main Hall','description','Draft schedule.',
            'coupon_color','#2563eb','pricing_type','free','ticket_price','0',
            'currency_code','UGX','capacity','75'
        )
    );
    IF NOT EXISTS(
        SELECT 1 FROM private.event_drafts
         WHERE id=v_draft AND payload->>'capacity'='75'
           AND payload->>'event_end_time'='18:45:00'
    ) THEN
        RAISE EXCEPTION 'Legacy EAT draft did not retain its schedule.';
    END IF;

    v_published := public.publish_event_draft_with_capacity_secure(v_draft);
    IF NOT EXISTS(
        SELECT 1 FROM public.events
         WHERE id=v_published AND event_end_time=time '18:45' AND capacity=75
    ) OR EXISTS(SELECT 1 FROM private.event_drafts WHERE id=v_draft) THEN
        RAISE EXCEPTION 'Legacy EAT draft did not publish with schedule and capacity.';
    END IF;

    -- Paid-ticket metadata is visible only where the signed-in user owns an order.
    SELECT count(*) INTO v_ticket_rows
      FROM public.get_my_event_ticket_event_details(ARRAY[
        '30000000-0000-0000-0000-000000000001'::uuid,
        '30000000-0000-0000-0000-000000000002'::uuid
      ]);
    IF v_ticket_rows<>1 THEN
        RAISE EXCEPTION 'Buyer-scoped event details returned another buyer''s event.';
    END IF;

    -- Coupon search exposes only the current member's own registration when no
    -- event-management permission exists, and includes canonical event metadata.
    SELECT count(*) INTO v_coupon_rows
      FROM public.search_event_coupons(NULL)
     WHERE coupon_number='BM-OWN-0001'
       AND events->>'title'='Own Paid Event'
       AND events->>'event_end_time' IS NULL;
    IF v_coupon_rows<>1 THEN
        RAISE EXCEPTION 'Coupon search did not return buyer-owned event metadata.';
    END IF;
    IF EXISTS(SELECT 1 FROM public.search_event_coupons(NULL) WHERE coupon_number='BM-OTHER-0002') THEN
        RAISE EXCEPTION 'Coupon search exposed another member''s registration.';
    END IF;

    -- Kampala-midnight registration closure is server enforced.
    BEGIN
        INSERT INTO public.event_registrations(event_id,profile_id,coupon_number,is_free)
        VALUES('30000000-0000-0000-0000-000000000003',auth.uid(),'BM-EXPIRED-0003',true);
        RAISE EXCEPTION 'Registration for an expired event was allowed.';
    EXCEPTION WHEN SQLSTATE '22023' THEN
        NULL;
    END;

    INSERT INTO public.event_registrations(event_id,profile_id,coupon_number,is_free)
    VALUES('30000000-0000-0000-0000-000000000004',auth.uid(),'BM-FUTURE-0004',true);

    -- Check-in expiry is also enforced by the database trigger, independently
    -- of the browser clock or QR rendering.
    BEGIN
        INSERT INTO private.event_checkins(event_id)
        VALUES('30000000-0000-0000-0000-000000000003');
        RAISE EXCEPTION 'An expired admission pass was checked in.';
    EXCEPTION WHEN SQLSTATE '22023' THEN
        NULL;
    END;

    INSERT INTO private.event_checkins(event_id)
    VALUES('30000000-0000-0000-0000-000000000004');

    -- EAT schedule constraint rejects an end time at/before the start time.
    BEGIN
        INSERT INTO public.events(title,event_date,event_end_time,location)
        VALUES('Invalid EAT schedule','2026-12-31 10:00:00+03',time '09:30','Invalid Hall');
        RAISE EXCEPTION 'Invalid event end time was accepted.';
    EXCEPTION WHEN check_violation THEN
        NULL;
    END;
END;
$forward_eat_tests$;

DO $privilege_tests$
BEGIN
    IF NOT pg_catalog.has_function_privilege(
        'authenticated',
        'public.get_my_event_ticket_event_details(uuid[])',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'Authenticated members cannot call their buyer-scoped event detail RPC.';
    END IF;

    IF pg_catalog.has_function_privilege(
        'anon',
        'public.get_my_event_ticket_event_details(uuid[])',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'Anonymous users can call the buyer-scoped event detail RPC.';
    END IF;

    IF pg_catalog.has_function_privilege(
        'authenticated',
        'private.enforce_event_checkin_eat_expiry()',
        'EXECUTE'
    ) THEN
        RAISE EXCEPTION 'The private check-in trigger function is directly executable by authenticated users.';
    END IF;
END;
$privilege_tests$;

SELECT 'QR/EAT forward migration acceptance passed' AS result;
