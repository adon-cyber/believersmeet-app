-- Disposable PostgreSQL 17 fixture for Event Ticket Refund V1.
-- Intentionally models the live Staging permission key restriction.
-- Never use this fixture against Staging or Production.

DO $roles$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='anon') THEN
        EXECUTE 'CREATE ROLE anon NOLOGIN';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='authenticated') THEN
        EXECUTE 'CREATE ROLE authenticated NOLOGIN';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='service_role') THEN
        EXECUTE 'CREATE ROLE service_role NOLOGIN BYPASSRLS';
    END IF;
END;
$roles$;

CREATE SCHEMA auth AUTHORIZATION postgres;
CREATE SCHEMA private AUTHORIZATION postgres;
GRANT USAGE ON SCHEMA auth TO PUBLIC;
GRANT USAGE ON SCHEMA private TO authenticated;

CREATE TABLE auth.users(id uuid PRIMARY KEY);

CREATE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub',true),'')::uuid;
$function$;

CREATE FUNCTION auth.role()
RETURNS text LANGUAGE sql STABLE
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.role',true),'');
$function$;

CREATE TABLE public.churches(
    id uuid PRIMARY KEY,
    status text NOT NULL
);

CREATE TABLE public.profiles(
    id uuid PRIMARY KEY REFERENCES auth.users(id),
    church_id uuid NOT NULL REFERENCES public.churches(id),
    status text NOT NULL,
    is_blocked boolean NOT NULL DEFAULT false,
    full_name text NOT NULL
);

CREATE TABLE public.events(
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL REFERENCES public.churches(id),
    host_church_id uuid,
    title text NOT NULL,
    pricing_type text NOT NULL,
    event_date timestamptz NOT NULL
);

CREATE TABLE public.transactions(
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL REFERENCES public.churches(id),
    user_id uuid REFERENCES auth.users(id),
    merchant_reference text NOT NULL UNIQUE,
    amount numeric(20,4) NOT NULL,
    currency text NOT NULL,
    payment_type text NOT NULL,
    payment_method text,
    status text NOT NULL
);

CREATE TABLE public.event_ticket_orders(
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL REFERENCES public.churches(id),
    event_id uuid NOT NULL REFERENCES public.events(id),
    buyer_user_id uuid REFERENCES auth.users(id),
    merchant_reference text NOT NULL UNIQUE,
    transaction_id uuid UNIQUE REFERENCES public.transactions(id),
    amount numeric(20,4) NOT NULL,
    currency_code text NOT NULL,
    currency_minor_unit_exponent smallint NOT NULL,
    payment_status text NOT NULL,
    ticket_status text NOT NULL,
    ticket_revoked_at timestamptz,
    expires_at timestamptz,
    payment_completed_at timestamptz,
    ticket_issued_at timestamptz,
    fulfillment_error text
);

CREATE TABLE public.event_registrations(
    id uuid PRIMARY KEY,
    event_id uuid NOT NULL REFERENCES public.events(id),
    profile_id uuid REFERENCES public.profiles(id),
    user_id uuid REFERENCES auth.users(id),
    event_ticket_order_id uuid REFERENCES public.event_ticket_orders(id),
    coupon_number text,
    is_free boolean,
    amount_paid numeric(20,4),
    attendee_name text
);

CREATE TABLE public.event_attendees(
    id uuid PRIMARY KEY,
    event_id uuid NOT NULL REFERENCES public.events(id),
    user_id uuid REFERENCES auth.users(id),
    user_email text NOT NULL,
    event_ticket_order_id uuid REFERENCES public.event_ticket_orders(id),
    status varchar(50) DEFAULT 'registered',
    created_at timestamptz DEFAULT pg_catalog.now(),
    updated_at timestamptz DEFAULT pg_catalog.now()
);

CREATE TABLE private.event_checkins(
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    event_id uuid NOT NULL REFERENCES public.events(id),
    event_registration_id uuid NOT NULL UNIQUE REFERENCES public.event_registrations(id),
    event_ticket_order_id uuid REFERENCES public.event_ticket_orders(id),
    ticket_reference text NOT NULL,
    admission_type text NOT NULL,
    checked_in_by uuid NOT NULL REFERENCES auth.users(id),
    checked_in_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

CREATE TABLE public.church_financial_roles(
    id uuid PRIMARY KEY,
    role_code text NOT NULL,
    display_name text NOT NULL,
    is_active boolean NOT NULL DEFAULT true
);

CREATE TABLE public.church_financial_role_permissions(
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    role_id uuid NOT NULL REFERENCES public.church_financial_roles(id),
    permission_key text NOT NULL,
    permission_description text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT church_financial_role_permissions_key_chk
        CHECK (permission_key LIKE 'accounting.%'
           AND pg_catalog.translate(permission_key,'abcdefghijklmnopqrstuvwxyz0123456789_.','')=''),
    UNIQUE(role_id,permission_key)
);

CREATE TABLE public.church_financial_user_roles(
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL REFERENCES public.churches(id),
    user_id uuid NOT NULL REFERENCES public.profiles(id),
    role_id uuid NOT NULL REFERENCES public.church_financial_roles(id),
    revoked_at timestamptz
);

CREATE TABLE public.accounting_currency_catalog(
    currency_code text PRIMARY KEY
);
INSERT INTO public.accounting_currency_catalog(currency_code) VALUES ('UGX');

CREATE TABLE public.accounting_source_events(
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id),
    source_type text NOT NULL DEFAULT 'pesapal_transaction',
    source_transaction_id uuid NOT NULL REFERENCES public.transactions(id),
    event_type text NOT NULL,
    source_event_at timestamptz,
    status text NOT NULL,
    source_reference text NOT NULL,
    source_amount numeric(20,4) NOT NULL,
    source_currency text NOT NULL REFERENCES public.accounting_currency_catalog(currency_code) ON DELETE RESTRICT,
    functional_currency text,
    exchange_rate numeric(20,10),
    functional_amount numeric(20,4),
    source_currency_minor_unit_exponent smallint NOT NULL DEFAULT 0,
    error_message text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    processed_at timestamptz,
    CONSTRAINT accounting_source_events_type_chk
        CHECK (source_type='pesapal_transaction'),
    CONSTRAINT accounting_source_events_event_ticket_chk
        CHECK (event_type IN ('ticket_payment_completed','ticket_payment_reversed','ticket_revenue_recognized')),
    CONSTRAINT accounting_source_events_source_currency_chk
        CHECK (source_currency ~ '^[A-Z]{3}$'),
    CONSTRAINT accounting_source_events_status_chk
        CHECK (status IN ('journal_created','journal_posted','requires_review','voided','no_journal_to_reverse')),
    UNIQUE(church_id,source_type,source_transaction_id,event_type)
);

INSERT INTO public.church_financial_roles(id,role_code,display_name) VALUES
 ('71000000-0000-4000-8000-000000000001','accountant','Accountant'),
 ('71000000-0000-4000-8000-000000000002','budget_manager','Budget Manager'),
 ('71000000-0000-4000-8000-000000000003','finance_administrator','Finance Administrator'),
 ('71000000-0000-4000-8000-000000000004','financial_approver','Financial Approver'),
 ('71000000-0000-4000-8000-000000000005','financial_viewer','Financial Viewer'),
 ('71000000-0000-4000-8000-000000000006','treasurer','Treasurer');

CREATE FUNCTION public.has_church_financial_permission(p_church_id uuid,p_permission_key text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT p_church_id IS NOT NULL
       AND auth.uid() IS NOT NULL
       AND EXISTS (
            SELECT 1
              FROM public.profiles AS profile
              JOIN public.churches AS church ON church.id=profile.church_id
              JOIN public.church_financial_user_roles AS assignment
                ON assignment.user_id=profile.id
               AND assignment.church_id=profile.church_id
              JOIN public.church_financial_roles AS role_row
                ON role_row.id=assignment.role_id
              JOIN public.church_financial_role_permissions AS permission
                ON permission.role_id=role_row.id
             WHERE profile.id=auth.uid()
               AND profile.church_id=p_church_id
               AND profile.status='active'
               AND profile.is_blocked IS FALSE
               AND church.status='approved'
               AND assignment.revoked_at IS NULL
               AND role_row.is_active IS TRUE
               AND permission.permission_key=p_permission_key
       );
$function$;

CREATE FUNCTION public.assert_church_accounting_permission(p_church_id uuid,p_permission_key text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR p_church_id IS NULL
       OR NOT public.has_church_financial_permission(p_church_id,p_permission_key) THEN
        RAISE EXCEPTION 'Required church financial permission is not active.' USING ERRCODE='42501';
    END IF;
END;
$function$;

CREATE FUNCTION public.can_manage_event(p_event_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT auth.uid() IS NOT NULL
       AND EXISTS (SELECT 1 FROM public.events WHERE id=p_event_id);
$function$;

-- The real check-in function is replaced by the refund migration after this stub.
CREATE FUNCTION public.event_ticket_check_in(p_event_id uuid,p_ticket_reference text)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$ SELECT '{}'::jsonb $function$;
GRANT EXECUTE ON FUNCTION public.event_ticket_check_in(uuid,text) TO authenticated;
