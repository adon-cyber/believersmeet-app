-- Disposable PostgreSQL 17 fixture for event-end ticket issuance and check-in.
-- This fixture runs only in the CI PostgreSQL service; it never touches Staging or Production.

DO $roles$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN BYPASSRLS; END IF;
END;
$roles$;

CREATE SCHEMA auth AUTHORIZATION postgres;
CREATE SCHEMA private AUTHORIZATION postgres;
GRANT USAGE ON SCHEMA auth TO anon, authenticated, service_role;
GRANT USAGE ON SCHEMA private TO authenticated, service_role;

CREATE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql
STABLE
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', TRUE), '')::uuid;
$function$;

CREATE FUNCTION auth.role()
RETURNS text
LANGUAGE sql
STABLE
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.role', TRUE), '');
$function$;

GRANT EXECUTE ON FUNCTION auth.uid() TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION auth.role() TO anon, authenticated, service_role;

CREATE TABLE public.events (
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL,
    host_church_id uuid,
    title text NOT NULL,
    pricing_type text NOT NULL,
    event_date timestamptz NOT NULL,
    event_start_time time without time zone,
    event_end_time time without time zone
);

CREATE TABLE public.transactions (
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL,
    user_id uuid,
    merchant_reference text NOT NULL UNIQUE,
    amount numeric(20,4) NOT NULL,
    currency text NOT NULL,
    payment_type text NOT NULL,
    payment_method text,
    status text NOT NULL,
    pesapal_completed_at timestamptz,
    pesapal_reversed_at timestamptz
);

CREATE TABLE public.event_ticket_orders (
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL,
    event_id uuid NOT NULL REFERENCES public.events(id),
    buyer_user_id uuid,
    merchant_reference text NOT NULL UNIQUE,
    transaction_id uuid NOT NULL UNIQUE REFERENCES public.transactions(id),
    amount numeric(20,4) NOT NULL,
    currency_code text NOT NULL,
    payment_status text NOT NULL,
    ticket_status text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    payment_completed_at timestamptz,
    ticket_issued_at timestamptz,
    ticket_revoked_at timestamptz,
    payment_failure_reason text,
    fulfillment_error text
);

CREATE TABLE public.event_registrations (
    id uuid PRIMARY KEY,
    event_id uuid NOT NULL REFERENCES public.events(id),
    profile_id uuid,
    user_id uuid,
    event_ticket_order_id uuid,
    coupon_number text,
    is_free boolean NOT NULL DEFAULT false,
    amount_paid numeric(20,4) NOT NULL DEFAULT 0,
    attendee_name text
);

CREATE TABLE public.event_attendees (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    event_id uuid NOT NULL,
    user_id uuid,
    user_email text,
    status text,
    event_ticket_order_id uuid,
    updated_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE private.event_checkins (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    event_id uuid NOT NULL,
    event_registration_id uuid NOT NULL UNIQUE,
    event_ticket_order_id uuid,
    ticket_reference text NOT NULL,
    admission_type text NOT NULL,
    checked_in_by uuid,
    checked_in_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE private.event_ticket_guest_attendees (
    order_id uuid PRIMARY KEY,
    event_id uuid NOT NULL,
    attendee_name text NOT NULL,
    attendee_email text
);

CREATE TABLE private.event_ticket_guest_checkins (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    event_id uuid NOT NULL,
    order_id uuid NOT NULL UNIQUE,
    ticket_reference text NOT NULL,
    attendee_name text NOT NULL,
    checked_in_by uuid,
    checked_in_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE private.event_ticket_manual_payments (
    order_id uuid NOT NULL,
    transaction_id uuid NOT NULL,
    status text NOT NULL,
    payment_method text NOT NULL,
    church_id uuid NOT NULL,
    event_id uuid NOT NULL,
    amount numeric(20,4) NOT NULL,
    currency_code text NOT NULL,
    PRIMARY KEY (order_id, transaction_id)
);

CREATE TABLE public.event_ticket_sync_calls (
    order_id uuid PRIMARY KEY,
    called_at timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE FUNCTION public.event_ticket_sync_registration(p_order_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    INSERT INTO public.event_ticket_sync_calls(order_id)
    VALUES (p_order_id)
    ON CONFLICT (order_id) DO NOTHING;
    RETURN pg_catalog.jsonb_build_object('registration_synced', true, 'order_id', p_order_id);
END;
$function$;

CREATE FUNCTION public.can_manage_event(p_event_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
AS $function$
    SELECT p_event_id IS NOT NULL;
$function$;

CREATE FUNCTION public.event_ticket_process_verified_transaction(p_transaction_id uuid)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT pg_catalog.jsonb_build_object('stub', true);
$function$;

CREATE FUNCTION public.event_ticket_check_in(p_event_id uuid, p_ticket_reference text)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT pg_catalog.jsonb_build_object('stub', true);
$function$;

ALTER FUNCTION public.event_ticket_sync_registration(uuid) OWNER TO postgres;
ALTER FUNCTION public.can_manage_event(uuid) OWNER TO postgres;
ALTER FUNCTION public.event_ticket_process_verified_transaction(uuid) OWNER TO postgres;
ALTER FUNCTION public.event_ticket_check_in(uuid,text) OWNER TO postgres;
