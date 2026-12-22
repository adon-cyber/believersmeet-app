-- Disposable PostgreSQL contract setup for secure event drafts.
-- Run only after event_guest_manual_payment_postgres_fixture.sql,
-- the guest/manual migration, the Pesapal capability supplement/migration,
-- and the Pesapal capability runtime test.

INSERT INTO public.profiles (id, church_id, status, is_blocked)
VALUES
 ('00000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','active',false),
 ('00000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000002','active',false);

CREATE OR REPLACE FUNCTION public.can_create_event(
    p_church_id uuid,
    p_host_church_id uuid,
    p_created_by uuid,
    p_user_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT public.is_super_admin()
        OR EXISTS (
            SELECT 1
            FROM public.profiles AS profile
            WHERE profile.id = auth.uid()
              AND profile.status = 'active'
              AND COALESCE(profile.is_blocked,false) IS FALSE
              AND profile.church_id = p_church_id
              AND (p_created_by IS NULL OR p_created_by = auth.uid())
              AND (p_user_id IS NULL OR p_user_id = auth.uid())
        );
$function$;

CREATE OR REPLACE FUNCTION public.create_event_secure(
    p_title text,
    p_category text,
    p_event_date timestamptz,
    p_location text,
    p_description text,
    p_coupon_color text,
    p_image_url text,
    p_pricing_type text,
    p_ticket_price numeric,
    p_currency_code text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
    v_event_id uuid;
BEGIN
    SELECT profile.church_id INTO v_church_id
    FROM public.profiles AS profile
    WHERE profile.id = auth.uid()
      AND profile.status = 'active'
      AND COALESCE(profile.is_blocked,false) IS FALSE;

    IF NOT FOUND OR NOT public.can_create_event(v_church_id,NULL,auth.uid(),auth.uid()) THEN
        RAISE EXCEPTION 'Not authorised to create this event.' USING ERRCODE = '42501';
    END IF;

    INSERT INTO public.events (
        id,church_id,title,event_date,pricing_type,ticket_price,currency_code
    ) VALUES (
        gen_random_uuid(),v_church_id,p_title,p_event_date,p_pricing_type,p_ticket_price,p_currency_code
    )
    RETURNING id INTO v_event_id;

    RETURN v_event_id;
END;
$function$;
