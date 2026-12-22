-- Disposable PostgreSQL 17 fixture for the merchant verification communications migration.
CREATE EXTENSION IF NOT EXISTS pgcrypto;

DO $roles$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN BYPASSRLS; END IF;
END;
$roles$;

CREATE SCHEMA auth;
CREATE SCHEMA private;
CREATE SCHEMA storage;

CREATE TABLE auth.users (id uuid PRIMARY KEY);
CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE
SET search_path TO ''
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::uuid;
$function$;

CREATE TABLE private.platform_admins (
    user_id uuid PRIMARY KEY REFERENCES auth.users(id),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

CREATE TABLE public.churches (
    id uuid PRIMARY KEY,
    name text NOT NULL,
    status text NOT NULL
);

CREATE TABLE public.profiles (
    id uuid PRIMARY KEY REFERENCES auth.users(id),
    church_id uuid REFERENCES public.churches(id),
    role text NOT NULL,
    status text NOT NULL DEFAULT 'active',
    is_blocked boolean NOT NULL DEFAULT false,
    full_name text,
    display_name text
);

CREATE TABLE public.accounting_currency_catalog (
    currency_code text PRIMARY KEY,
    currency_name text NOT NULL,
    minor_unit_exponent smallint NOT NULL,
    is_current boolean NOT NULL DEFAULT true,
    is_platform_supported boolean NOT NULL DEFAULT true,
    iso_item_type text NOT NULL DEFAULT 'currency',
    is_fund boolean NOT NULL DEFAULT false,
    valid_from date,
    valid_to date
);

CREATE TABLE public.accounting_church_currencies (
    church_id uuid NOT NULL REFERENCES public.churches(id),
    currency_code text NOT NULL REFERENCES public.accounting_currency_catalog(currency_code),
    is_enabled boolean NOT NULL DEFAULT false,
    PRIMARY KEY (church_id,currency_code)
);

CREATE TABLE public.notifications (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL REFERENCES auth.users(id),
    church_id uuid,
    title text NOT NULL,
    message text NOT NULL,
    type text,
    is_read boolean NOT NULL DEFAULT false,
    actor_id uuid,
    link text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

CREATE TABLE storage.buckets (
    id text PRIMARY KEY,
    name text NOT NULL,
    public boolean NOT NULL DEFAULT false,
    file_size_limit bigint,
    allowed_mime_types text[]
);

CREATE TABLE storage.objects (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    bucket_id text NOT NULL REFERENCES storage.buckets(id),
    name text NOT NULL,
    owner_id uuid
);
ALTER TABLE storage.objects ENABLE ROW LEVEL SECURITY;
GRANT USAGE ON SCHEMA storage TO authenticated;
GRANT SELECT, INSERT, DELETE ON storage.objects TO authenticated;

CREATE OR REPLACE FUNCTION storage.foldername(p_name text)
RETURNS text[]
LANGUAGE sql IMMUTABLE
SET search_path TO ''
AS $function$
    SELECT CASE
        WHEN pg_catalog.array_length(pg_catalog.string_to_array(p_name, '/'), 1) > 1
        THEN (pg_catalog.string_to_array(p_name, '/'))[
            1:pg_catalog.array_length(pg_catalog.string_to_array(p_name, '/'), 1) - 1
        ]
        ELSE ARRAY[]::text[]
    END;
$function$;

CREATE OR REPLACE FUNCTION public.is_super_admin()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT auth.uid() IS NOT NULL
       AND EXISTS (
           SELECT 1 FROM private.platform_admins AS platform_admin
           WHERE platform_admin.user_id = auth.uid()
       );
$function$;

-- The base event multicurrency migration is represented by an empty table so the
-- runtime contract can prove that evidence acceptance does not enable a currency.
CREATE TABLE private.church_pesapal_currency_capabilities (
    church_id uuid NOT NULL,
    currency_code text NOT NULL,
    is_enabled boolean NOT NULL DEFAULT false,
    PRIMARY KEY (church_id,currency_code)
);

CREATE TABLE private.church_pesapal_currency_capability_test_audit (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL,
    currency_code text NOT NULL,
    is_enabled boolean NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);

CREATE FUNCTION public.super_admin_set_church_pesapal_currency_capability(
    p_church_id uuid,
    p_currency_code text,
    p_is_enabled boolean,
    p_evidence_reference text,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL OR NOT COALESCE(public.is_super_admin(), false) THEN
        RAISE EXCEPTION 'Only an allowlisted Super Admin may change church Pesapal currency capabilities.'
            USING ERRCODE = '42501';
    END IF;
    INSERT INTO private.church_pesapal_currency_capabilities (
        church_id, currency_code, is_enabled
    ) VALUES (
        p_church_id, pg_catalog.upper(pg_catalog.btrim(p_currency_code)), p_is_enabled
    )
    ON CONFLICT (church_id, currency_code)
    DO UPDATE SET is_enabled = EXCLUDED.is_enabled;
    INSERT INTO private.church_pesapal_currency_capability_test_audit (
        church_id, currency_code, is_enabled
    ) VALUES (
        p_church_id, pg_catalog.upper(pg_catalog.btrim(p_currency_code)), p_is_enabled
    );
    RETURN pg_catalog.jsonb_build_object(
        'church_id', p_church_id,
        'currency_code', pg_catalog.upper(pg_catalog.btrim(p_currency_code)),
        'is_enabled', p_is_enabled,
        'audit_recorded', true
    );
END;
$function$;
ALTER FUNCTION public.super_admin_set_church_pesapal_currency_capability(uuid, text, boolean, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.super_admin_set_church_pesapal_currency_capability(uuid, text, boolean, text, text)
FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.super_admin_set_church_pesapal_currency_capability(uuid, text, boolean, text, text)
TO authenticated;

INSERT INTO auth.users (id) VALUES
('10000000-0000-4000-8000-000000000001'),
('20000000-0000-4000-8000-000000000001'),
('30000000-0000-4000-8000-000000000001'),
('40000000-0000-4000-8000-000000000001');

INSERT INTO public.churches (id,name,status) VALUES
('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Amen Miracle Uganda','approved'),
('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','Second Church','approved');

INSERT INTO public.profiles (id,church_id,role,status,is_blocked,full_name) VALUES
('10000000-0000-4000-8000-000000000001',NULL,'super_admin','active',false,'Platform Administrator'),
('20000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','church_admin','active',false,'Amen Miracle Uganda'),
('30000000-0000-4000-8000-000000000001','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','church_admin','active',false,'Second Church'),
('40000000-0000-4000-8000-000000000001','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','member','active',false,'Ordinary Member');

INSERT INTO private.platform_admins (user_id)
VALUES ('10000000-0000-4000-8000-000000000001');

INSERT INTO public.accounting_currency_catalog (
    currency_code,currency_name,minor_unit_exponent,is_current,is_platform_supported,iso_item_type,is_fund
) VALUES
('UGX','Uganda Shilling',0,true,true,'currency',false),
('USD','US Dollar',2,true,true,'currency',false),
('KES','Kenyan Shilling',2,true,true,'currency',false);

INSERT INTO public.accounting_church_currencies (church_id,currency_code,is_enabled) VALUES
('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','UGX',true),
('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','USD',true),
('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','KES',true);
