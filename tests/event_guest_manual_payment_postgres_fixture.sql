-- Disposable PostgreSQL 17 baseline for compiling the event guest/manual payment migration.
-- This fixture is intentionally minimal and must never be pointed at a real app database.

CREATE ROLE anon NOLOGIN;
CREATE ROLE authenticated NOLOGIN;
CREATE ROLE service_role NOLOGIN;

CREATE SCHEMA auth;
CREATE SCHEMA private;

CREATE TABLE auth.users (
    id uuid PRIMARY KEY
);
CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', TRUE), '')::uuid;
$function$;
CREATE OR REPLACE FUNCTION auth.role()
RETURNS text LANGUAGE sql STABLE
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.role', TRUE), '');
$function$;

CREATE TABLE public.churches (
    id uuid PRIMARY KEY,
    status text NOT NULL DEFAULT 'approved'
);
CREATE TABLE public.events (
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL REFERENCES public.churches(id),
    host_church_id uuid,
    pricing_type text NOT NULL DEFAULT 'paid',
    ticket_price numeric(20,4) NOT NULL DEFAULT 100,
    currency_code text NOT NULL DEFAULT 'UGX',
    event_date timestamptz NOT NULL DEFAULT (pg_catalog.now() + interval '1 day'),
    title text NOT NULL DEFAULT 'Test Event'
);
CREATE TABLE public.profiles (
    id uuid PRIMARY KEY REFERENCES auth.users(id),
    church_id uuid,
    status text NOT NULL DEFAULT 'active',
    is_blocked boolean NOT NULL DEFAULT false,
    full_name text,
    email text,
    avatar_url text
);
CREATE TABLE public.transactions (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    user_id uuid REFERENCES auth.users(id),
    church_id uuid NOT NULL REFERENCES public.churches(id),
    merchant_reference text NOT NULL,
    amount numeric(20,4) NOT NULL,
    currency text NOT NULL DEFAULT 'UGX',
    payment_type text NOT NULL,
    payment_method text NOT NULL,
    status text NOT NULL DEFAULT 'PENDING',
    payer_name text,
    payer_email text,
    payer_phone text,
    description text,
    pesapal_completed_at timestamptz,
    pesapal_reversed_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    UNIQUE (church_id,id)
);
CREATE TABLE public.event_ticket_orders (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id),
    event_id uuid NOT NULL REFERENCES public.events(id),
    buyer_user_id uuid NOT NULL REFERENCES auth.users(id),
    merchant_reference text NOT NULL UNIQUE,
    transaction_id uuid UNIQUE REFERENCES public.transactions(id),
    amount numeric(20,4) NOT NULL,
    currency_code text NOT NULL DEFAULT 'UGX',
    payment_status text NOT NULL DEFAULT 'PENDING',
    ticket_status text NOT NULL DEFAULT 'NOT_ISSUED',
    expires_at timestamptz NOT NULL DEFAULT (pg_catalog.now() + interval '30 minutes'),
    payment_completed_at timestamptz,
    ticket_issued_at timestamptz,
    ticket_revoked_at timestamptz,
    payment_failure_reason text,
    fulfillment_error text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    pesapal_redirect_url text,
    pesapal_submission_started_at timestamptz,
    pesapal_submitted_at timestamptz,
    currency_minor_unit_exponent smallint NOT NULL DEFAULT 0,
    UNIQUE(church_id,id)
);
CREATE TABLE public.event_registrations (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    event_id uuid NOT NULL,
    profile_id uuid NOT NULL,
    registered_at timestamptz,
    amount_paid numeric(20,4),
    coupon_number text,
    is_free boolean,
    attendee_name text,
    attendee_email text,
    photo_url text,
    user_id uuid,
    event_ticket_order_id uuid
);
CREATE TABLE public.event_attendees (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    event_id uuid NOT NULL,
    user_id uuid,
    user_email text,
    status text,
    event_ticket_order_id uuid,
    updated_at timestamptz
);
CREATE TABLE private.event_checkins (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    event_id uuid NOT NULL,
    event_registration_id uuid NOT NULL,
    event_ticket_order_id uuid,
    ticket_reference text,
    admission_type text,
    checked_in_by uuid,
    checked_in_at timestamptz DEFAULT pg_catalog.clock_timestamp(),
    UNIQUE (event_registration_id)
);

CREATE TABLE public.church_financial_roles (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    role_code text NOT NULL,
    is_active boolean NOT NULL DEFAULT true
);
CREATE TABLE public.church_financial_role_permissions (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    role_id uuid NOT NULL REFERENCES public.church_financial_roles(id),
    permission_key text NOT NULL,
    permission_description text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT church_financial_role_permissions_key_chk
        CHECK (permission_key LIKE 'accounting.%' AND pg_catalog.translate(permission_key,'abcdefghijklmnopqrstuvwxyz0123456789_.','')=''),
    UNIQUE(role_id,permission_key)
);

INSERT INTO public.church_financial_roles(role_code) VALUES
('accountant'),('finance_administrator'),('financial_approver'),('treasurer'),('budget_manager'),('financial_viewer');

CREATE TABLE public.accounting_source_events (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id),
    source_type text NOT NULL DEFAULT 'pesapal_transaction',
    source_transaction_id uuid NOT NULL,
    event_type text NOT NULL,
    source_event_at timestamptz,
    status text NOT NULL,
    source_reference text NOT NULL,
    source_amount numeric(20,4) NOT NULL,
    source_currency text NOT NULL,
    functional_currency text,
    exchange_rate numeric(20,10),
    functional_amount numeric(20,4),
    source_currency_minor_unit_exponent smallint NOT NULL DEFAULT 0,
    error_message text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    processed_at timestamptz,
    CONSTRAINT accounting_source_events_type_chk CHECK (source_type='pesapal_transaction'),
    UNIQUE(church_id,source_type,source_transaction_id,event_type)
);


-- Narrow authorization stubs for the disposable contract database only.
-- The real Staging implementations are independently reviewed in the application schema.
CREATE OR REPLACE FUNCTION public.can_manage_event(p_event_id uuid)
RETURNS boolean LANGUAGE sql STABLE SET search_path=''
AS $function$ SELECT TRUE $function$;

CREATE OR REPLACE FUNCTION public.has_church_financial_permission(p_church_id uuid,p_permission_key text)
RETURNS boolean LANGUAGE sql STABLE SET search_path=''
AS $function$ SELECT FALSE $function$;

-- Narrow Accounting helpers required to exercise the venue-order RPC in this disposable fixture.
CREATE OR REPLACE FUNCTION public.accounting_currency_minor_unit(p_currency_code text)
RETURNS smallint LANGUAGE sql STABLE SET search_path=''
AS $function$
    SELECT CASE pg_catalog.upper(p_currency_code) WHEN 'UGX' THEN 0 WHEN 'EUR' THEN 2 WHEN 'USD' THEN 2 ELSE NULL END::smallint;
$function$;

CREATE OR REPLACE FUNCTION public.accounting_event_ticket_checkout_is_ready(
    p_church_id uuid,p_source_currency text,p_source_amount numeric
) RETURNS boolean LANGUAGE sql STABLE SET search_path=''
AS $function$ SELECT TRUE $function$;
),
    UNIQUE(role_id,permission_key)
);
INSERT INTO public.church_financial_roles(role_code) VALUES
('accountant'),('finance_administrator'),('financial_approver'),('treasurer'),('budget_manager'),('financial_viewer');

CREATE TABLE public.accounting_source_events (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id),
    source_type text NOT NULL DEFAULT 'pesapal_transaction',
    source_transaction_id uuid NOT NULL,
    event_type text NOT NULL,
    source_event_at timestamptz,
    status text NOT NULL,
    source_reference text NOT NULL,
    source_amount numeric(20,4) NOT NULL,
    source_currency text NOT NULL,
    functional_currency text,
    exchange_rate numeric(20,10),
    functional_amount numeric(20,4),
    source_currency_minor_unit_exponent smallint NOT NULL DEFAULT 0,
    error_message text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    processed_at timestamptz,
    CONSTRAINT accounting_source_events_type_chk CHECK (source_type='pesapal_transaction'),
    UNIQUE(church_id,source_type,source_transaction_id,event_type)
);


-- Narrow authorization stubs for the disposable contract database only.
-- The real Staging implementations are independently reviewed in the application schema.
CREATE OR REPLACE FUNCTION public.can_manage_event(p_event_id uuid)
RETURNS boolean LANGUAGE sql STABLE SET search_path=''
AS $function$ SELECT TRUE $function$;

CREATE OR REPLACE FUNCTION public.has_church_financial_permission(p_church_id uuid,p_permission_key text)
RETURNS boolean LANGUAGE sql STABLE SET search_path=''
AS $function$ SELECT FALSE $function$;

-- Narrow Accounting helpers required to exercise the venue-order RPC in this disposable fixture.
CREATE OR REPLACE FUNCTION public.accounting_currency_minor_unit(p_currency_code text)
RETURNS smallint LANGUAGE sql STABLE SET search_path=''
AS $function$
    SELECT CASE pg_catalog.upper(p_currency_code) WHEN 'UGX' THEN 0 WHEN 'EUR' THEN 2 WHEN 'USD' THEN 2 ELSE NULL END::smallint;
$function$;

CREATE OR REPLACE FUNCTION public.accounting_event_ticket_checkout_is_ready(
    p_church_id uuid,p_source_currency text,p_source_amount numeric
) RETURNS boolean LANGUAGE sql STABLE SET search_path=''
AS $function$ SELECT TRUE $function$;
