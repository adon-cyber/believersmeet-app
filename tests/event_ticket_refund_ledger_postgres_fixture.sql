-- Minimal, disposable PostgreSQL 17 fixture for the refund-ledger migration.
-- This is a contract harness, not a replacement for the complete Staging schema.
BEGIN;

DO $roles$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'anon') THEN
        CREATE ROLE anon NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'authenticated') THEN
        CREATE ROLE authenticated NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = 'service_role') THEN
        CREATE ROLE service_role NOLOGIN BYPASSRLS;
    END IF;
END;
$roles$;

CREATE SCHEMA auth;
CREATE SCHEMA private;

CREATE TABLE auth.users (
    id UUID PRIMARY KEY
);

CREATE FUNCTION auth.uid()
RETURNS UUID
LANGUAGE SQL
STABLE
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', TRUE), '')::UUID;
$function$;

CREATE FUNCTION auth.role()
RETURNS TEXT
LANGUAGE SQL
STABLE
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.role', TRUE), '');
$function$;

GRANT USAGE ON SCHEMA auth TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION auth.uid() TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION auth.role() TO anon, authenticated, service_role;

CREATE TABLE public.churches (
    id UUID PRIMARY KEY,
    status TEXT NOT NULL DEFAULT 'approved'
);

CREATE TABLE public.events (
    id UUID PRIMARY KEY,
    church_id UUID NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT
);

CREATE TABLE public.transactions (
    id UUID PRIMARY KEY,
    church_id UUID NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    merchant_reference TEXT NOT NULL,
    amount NUMERIC(20,4) NOT NULL,
    currency TEXT NOT NULL,
    payment_type TEXT NOT NULL,
    payment_method TEXT NOT NULL,
    status TEXT NOT NULL,
    CONSTRAINT transactions_accounting_church_id_id_uk UNIQUE (church_id,id)
);

CREATE TABLE public.event_ticket_orders (
    id UUID PRIMARY KEY,
    church_id UUID NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    event_id UUID NOT NULL REFERENCES public.events(id) ON DELETE RESTRICT,
    buyer_user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    merchant_reference TEXT NOT NULL,
    transaction_id UUID NOT NULL UNIQUE REFERENCES public.transactions(id) ON DELETE RESTRICT,
    amount NUMERIC(20,4) NOT NULL,
    currency_code TEXT NOT NULL,
    currency_minor_unit_exponent SMALLINT NOT NULL,
    payment_status TEXT NOT NULL,
    ticket_status TEXT NOT NULL,
    CONSTRAINT event_ticket_orders_church_id_id_uk UNIQUE (church_id,id)
);

CREATE TABLE public.profiles (
    id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    church_id UUID REFERENCES public.churches(id) ON DELETE SET NULL,
    status TEXT NOT NULL DEFAULT 'active',
    is_blocked BOOLEAN NOT NULL DEFAULT FALSE
);

INSERT INTO public.profiles(id,church_id,status,is_blocked) VALUES
('10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','active',FALSE),
('10000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001','active',FALSE),
('10000000-0000-4000-8000-000000000003','20000000-0000-4000-8000-000000000002','inactive',FALSE),
('10000000-0000-4000-8000-000000000004','20000000-0000-4000-8000-000000000002','active',FALSE),
('10000000-0000-4000-8000-000000000005','20000000-0000-4000-8000-000000000001','active',FALSE);

CREATE TABLE public.test_church_financial_permissions (
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    church_id UUID NOT NULL REFERENCES public.churches(id) ON DELETE CASCADE,
    permission_key TEXT NOT NULL,
    PRIMARY KEY (user_id,church_id,permission_key)
);

CREATE FUNCTION public.has_church_financial_permission(
    p_church_id UUID,
    p_permission_key TEXT
)
RETURNS BOOLEAN
LANGUAGE SQL
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        p_church_id IS NOT NULL
        AND auth.uid() IS NOT NULL
        AND EXISTS (
            SELECT 1
              FROM public.profiles profile
              JOIN public.churches church
                ON church.id = profile.church_id
              JOIN public.test_church_financial_permissions permission
                ON permission.user_id = profile.id
               AND permission.church_id = profile.church_id
             WHERE profile.id = auth.uid()
               AND profile.church_id = p_church_id
               AND profile.status = 'active'
               AND profile.is_blocked IS FALSE
               AND church.status = 'approved'
               AND permission.permission_key = pg_catalog.btrim(p_permission_key)
       );
$function$;

CREATE FUNCTION public.assert_church_accounting_permission(
    p_church_id UUID,
    p_permission_key TEXT
)
RETURNS VOID
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF NOT public.has_church_financial_permission(p_church_id,p_permission_key) THEN
        RAISE EXCEPTION 'Required church financial permission is missing.' USING ERRCODE = '42501';
    END IF;
END;
$function$;

GRANT EXECUTE ON FUNCTION public.has_church_financial_permission(UUID,TEXT) TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.assert_church_accounting_permission(UUID,TEXT) TO anon, authenticated, service_role;

COMMIT;
