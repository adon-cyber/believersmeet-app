\set ON_ERROR_STOP on

DO $roles$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN BYPASSRLS; END IF;
END;
$roles$;

CREATE SCHEMA IF NOT EXISTS auth;
CREATE SCHEMA IF NOT EXISTS private;

CREATE TABLE auth.users (
    id uuid PRIMARY KEY,
    email text
);

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql
STABLE
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::uuid
$function$;

CREATE TABLE public.profiles (
    id uuid PRIMARY KEY REFERENCES auth.users(id),
    role text NOT NULL,
    status text NOT NULL,
    is_blocked boolean NOT NULL DEFAULT false
);

CREATE TABLE private.platform_admins (
    user_id uuid PRIMARY KEY REFERENCES auth.users(id)
);

CREATE OR REPLACE FUNCTION public.is_super_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
          FROM private.platform_admins AS pa
          JOIN public.profiles AS p ON p.id=pa.user_id
         WHERE pa.user_id=auth.uid()
           AND p.role='super_admin'
           AND p.status='active'
           AND COALESCE(p.is_blocked,false)=false
    )
$function$;

CREATE TABLE public.accounting_currency_catalog (
    currency_code text PRIMARY KEY,
    currency_name text NOT NULL,
    minor_unit_exponent smallint NOT NULL,
    is_current boolean NOT NULL,
    is_platform_supported boolean NOT NULL
);

CREATE TABLE public.subscription_price_catalog (
    currency text PRIMARY KEY,
    monthly_base_fee numeric(18,2),
    monthly_additional_member_fee numeric(18,2),
    is_enabled boolean NOT NULL DEFAULT false,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);
ALTER TABLE public.subscription_price_catalog ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.subscription_price_catalog FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.subscription_price_catalog TO service_role;

CREATE TABLE public.church_subscriptions (
    church_id uuid PRIMARY KEY,
    currency text NOT NULL,
    base_fee numeric(18,2) NOT NULL,
    included_members integer NOT NULL DEFAULT 100,
    additional_member_fee numeric(18,2) NOT NULL
);

INSERT INTO public.accounting_currency_catalog
    (currency_code,currency_name,minor_unit_exponent,is_current,is_platform_supported)
VALUES
    ('UGX','Uganda Shilling',0,true,true),
    ('KES','Kenyan Shilling',2,true,true),
    ('TZS','Tanzanian Shilling',2,true,true),
    ('USD','US Dollar',2,true,true),
    ('RWF','Rwanda Franc',0,true,true),
    ('ZMW','Zambian Kwacha',2,true,true);

INSERT INTO public.subscription_price_catalog(currency,monthly_base_fee,monthly_additional_member_fee,is_enabled)
VALUES
    ('UGX',30000,150,true),
    ('KES',NULL,NULL,false),
    ('TZS',NULL,NULL,false),
    ('USD',NULL,NULL,false);

INSERT INTO auth.users(id,email) VALUES
    ('10000000-0000-4000-8000-000000000001','superadmin@example.test'),
    ('10000000-0000-4000-8000-000000000002','ordinary@example.test');
INSERT INTO public.profiles(id,role,status,is_blocked) VALUES
    ('10000000-0000-4000-8000-000000000001','super_admin','active',false),
    ('10000000-0000-4000-8000-000000000002','church_admin','active',false);
INSERT INTO private.platform_admins(user_id)
VALUES ('10000000-0000-4000-8000-000000000001');

INSERT INTO public.church_subscriptions(church_id,currency,base_fee,additional_member_fee)
VALUES ('20000000-0000-4000-8000-000000000001','UGX',30000,150);

\ir ../supabase/migrations/20261220210000_super_admin_subscription_price_catalog_controls.sql

DO $tests$
DECLARE
    v_denied boolean;
    v_count integer;
    v_row record;
    v_audit_count integer;
    v_price_version integer;
BEGIN
    -- An ordinary authenticated user must not read the price catalogue RPC.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',true);
    v_denied := false;
    BEGIN
        PERFORM * FROM public.super_admin_list_subscription_price_catalog();
    EXCEPTION WHEN OTHERS THEN
        v_denied := true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Ordinary authenticated user unexpectedly read price catalogue.'; END IF;

    -- An ordinary authenticated user must not write prices.
    v_denied := false;
    BEGIN
        PERFORM * FROM public.super_admin_set_subscription_price_catalog('KES',3500,20,false,NULL);
    EXCEPTION WHEN OTHERS THEN
        v_denied := true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Ordinary authenticated user unexpectedly changed price catalogue.'; END IF;

    -- Authorized Super Admin sees supported catalog currencies and precision.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',true);
    SELECT pg_catalog.count(*) INTO v_count FROM public.super_admin_list_subscription_price_catalog();
    IF v_count <> 4 THEN RAISE EXCEPTION 'Expected four subscription catalogue currencies, got %.', v_count; END IF;

    SELECT * INTO v_row
      FROM public.super_admin_list_subscription_price_catalog()
     WHERE currency='UGX';
    IF v_row.minor_unit_exponent <> 0 OR v_row.monthly_base_fee <> 30000
       OR v_row.monthly_additional_member_fee <> 150 OR NOT v_row.is_enabled THEN
        RAISE EXCEPTION 'UGX catalogue values or ISO precision changed unexpectedly.';
    END IF;

    SELECT * INTO v_row
      FROM public.super_admin_list_subscription_price_catalog()
     WHERE currency='KES';
    IF v_row.minor_unit_exponent <> 2 OR v_row.monthly_base_fee <> 1500.00
       OR v_row.monthly_additional_member_fee <> 3.00 OR v_row.is_enabled THEN
        RAISE EXCEPTION 'KES regional price must be seeded and remain disabled with two-decimal precision.';
    END IF;

    SELECT pricing_version INTO v_price_version
      FROM public.subscription_price_catalog WHERE currency='KES';
    IF v_price_version <> 1 THEN
        RAISE EXCEPTION 'Initial KES regional catalogue version must be 1.';
    END IF;

    SELECT * INTO v_row
      FROM public.super_admin_list_subscription_price_catalog()
     WHERE currency='TZS';
    IF v_row.minor_unit_exponent <> 2 OR v_row.monthly_base_fee <> 40000.00
       OR v_row.monthly_additional_member_fee <> 150.00 OR v_row.is_enabled THEN
        RAISE EXCEPTION 'TZS regional price must be seeded and remain disabled with two-decimal precision.';
    END IF;

    SELECT pricing_version INTO v_price_version
      FROM public.subscription_price_catalog WHERE currency='TZS';
    IF v_price_version <> 1 THEN
        RAISE EXCEPTION 'Initial TZS regional catalogue version must be 1.';
    END IF;

    SELECT * INTO v_row
      FROM public.super_admin_list_subscription_price_catalog()
     WHERE currency='USD';
    IF v_row.minor_unit_exponent <> 2 OR v_row.monthly_base_fee <> 9.99
       OR v_row.monthly_additional_member_fee <> 0.05 OR v_row.is_enabled THEN
        RAISE EXCEPTION 'USD regional price must be seeded and remain disabled with two-decimal precision.';
    END IF;

    SELECT pricing_version INTO v_price_version
      FROM public.subscription_price_catalog WHERE currency='USD';
    IF v_price_version <> 1 THEN
        RAISE EXCEPTION 'Initial USD regional catalogue version must be 1.';
    END IF;

    SELECT pg_catalog.count(*) INTO v_audit_count
      FROM private.platform_settings_audit_log
     WHERE setting_key='subscription_currency_price'
       AND setting_identifier IN ('KES','TZS','USD')
       AND changed_by IS NULL;
    IF v_audit_count <> 3 THEN
        RAISE EXCEPTION 'Expected one auditable initial regional-price seed per currency, got %.',v_audit_count;
    END IF;

    -- Price entry is permitted while the currency remains disabled.
    SELECT * INTO v_row
      FROM public.super_admin_set_subscription_price_catalog('KES',3500.00,20.00,false,NULL);
    IF v_row.is_enabled OR v_row.monthly_base_fee <> 3500 OR v_row.monthly_additional_member_fee <> 20 THEN
        RAISE EXCEPTION 'KES draft price did not save while remaining disabled.';
    END IF;

    SELECT pricing_version INTO v_price_version
      FROM public.subscription_price_catalog WHERE currency='KES';
    IF v_price_version <> 2 THEN
        RAISE EXCEPTION 'A changed KES rate must increment its catalogue version exactly once.';
    END IF;

    -- Enabling a non-UGX currency without Pesapal merchant confirmation is rejected.
    v_denied := false;
    BEGIN
        PERFORM * FROM public.super_admin_set_subscription_price_catalog('KES',3500.00,20.00,true,NULL);
    EXCEPTION WHEN OTHERS THEN
        v_denied := SQLERRM LIKE '%Pesapal API 3/live merchant support confirmation%';
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'KES was enabled without Pesapal confirmation reference.'; END IF;

    -- Non-UGX precision follows the ISO currency catalogue, not a hardcoded 2dp guess.
    v_denied := false;
    BEGIN
        PERFORM * FROM public.super_admin_set_subscription_price_catalog('TZS',4000.123,50.00,false,NULL);
    EXCEPTION WHEN OTHERS THEN
        v_denied := SQLERRM LIKE '%no more than 2 decimal places%';
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'TZS price accepted precision beyond the ISO exponent.'; END IF;

    v_denied := false;
    BEGIN
        PERFORM * FROM public.super_admin_set_subscription_price_catalog('UGX',30000.50,150,false,NULL);
    EXCEPTION WHEN OTHERS THEN
        v_denied := SQLERRM LIKE '%no more than 0 decimal places%';
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'UGX price accepted fractional shillings.'; END IF;

    -- Direct SQL writes cannot enable a non-UGX row without a complete
    -- provider-confirmation snapshot, even if an operator bypasses the RPC.
    UPDATE public.subscription_price_catalog
       SET monthly_base_fee=10.00, monthly_additional_member_fee=1.00
     WHERE currency='USD';
    v_denied := false;
    BEGIN
        UPDATE public.subscription_price_catalog
           SET is_enabled=true
         WHERE currency='USD';
    EXCEPTION WHEN check_violation THEN
        v_denied := true;
    END;
    IF NOT v_denied THEN
        RAISE EXCEPTION 'Database constraint allowed USD activation without provider-confirmation metadata.';
    END IF;

    -- A reference is recorded with actor and timestamp when non-UGX is enabled.
    SELECT * INTO v_row
      FROM public.super_admin_set_subscription_price_catalog(
        'KES',3500.00,20.00,true,'Pesapal merchant support case UG-2026-123'
      );
    IF NOT v_row.is_enabled
       OR v_row.provider_confirmation_reference <> 'Pesapal merchant support case UG-2026-123'
       OR v_row.provider_confirmed_at IS NULL
       OR v_row.provider_confirmed_by <> '10000000-0000-4000-8000-000000000001'::uuid THEN
        RAISE EXCEPTION 'KES enablement did not preserve the Pesapal confirmation audit metadata.';
    END IF;

    SELECT pricing_version INTO v_price_version
      FROM public.subscription_price_catalog WHERE currency='KES';
    IF v_price_version <> 2 THEN
        RAISE EXCEPTION 'Enabling an unchanged KES rate must not increment its price version.';
    END IF;

    SELECT pg_catalog.count(*) INTO v_audit_count
      FROM private.platform_settings_audit_log
     WHERE setting_key='subscription_currency_price' AND setting_identifier='KES';
    IF v_audit_count <> 3 THEN RAISE EXCEPTION 'Expected one seed plus two KES price-control audit entries, got %.', v_audit_count; END IF;

    -- Catalogue edits must never rewrite existing subscription fee snapshots.
    IF NOT EXISTS (
        SELECT 1 FROM public.church_subscriptions
         WHERE church_id='20000000-0000-4000-8000-000000000001'
           AND currency='UGX' AND base_fee=30000 AND additional_member_fee=150
           AND pricing_version=0
    ) THEN
        RAISE EXCEPTION 'Existing subscription price snapshot was modified.';
    END IF;

    -- Updates (including approval upserts) cannot rewrite agreed pricing,
    -- currency, included-member allowance or the historic pricing version.
    UPDATE public.church_subscriptions
       SET currency='KES',
           base_fee=99999,
           included_members=200,
           additional_member_fee=999,
           pricing_version=99
     WHERE church_id='20000000-0000-4000-8000-000000000001';

    IF NOT EXISTS (
        SELECT 1 FROM public.church_subscriptions
         WHERE church_id='20000000-0000-4000-8000-000000000001'
           AND currency='UGX'
           AND base_fee=30000
           AND included_members=100
           AND additional_member_fee=150
           AND pricing_version=0
    ) THEN
        RAISE EXCEPTION 'An update rewrote an existing subscription commercial snapshot.';
    END IF;

    -- A new subscription gets the then-current catalogue version.
    INSERT INTO public.church_subscriptions(
        church_id,currency,base_fee,included_members,additional_member_fee
    ) VALUES (
        '20000000-0000-4000-8000-000000000002','KES',3500,100,20
    );
    SELECT pricing_version INTO v_price_version
      FROM public.church_subscriptions
     WHERE church_id='20000000-0000-4000-8000-000000000002';
    IF v_price_version <> 2 THEN
        RAISE EXCEPTION 'New subscription did not snapshot the current KES catalogue version.';
    END IF;

    -- The private audit ledger is closed to application and service roles.
    IF pg_catalog.has_table_privilege('anon','private.platform_settings_audit_log','SELECT')
       OR pg_catalog.has_table_privilege('authenticated','private.platform_settings_audit_log','SELECT')
       OR pg_catalog.has_table_privilege('service_role','private.platform_settings_audit_log','SELECT') THEN
        RAISE EXCEPTION 'Private platform settings audit ledger is directly readable by an application role.';
    END IF;

    IF pg_catalog.has_function_privilege('anon','public.super_admin_set_subscription_price_catalog(text,numeric,numeric,boolean,text)','EXECUTE')
       OR pg_catalog.has_function_privilege('service_role','public.super_admin_set_subscription_price_catalog(text,numeric,numeric,boolean,text)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated','public.super_admin_set_subscription_price_catalog(text,numeric,numeric,boolean,text)','EXECUTE') THEN
        RAISE EXCEPTION 'Subscription price RPC grants do not match the least-privilege contract.';
    END IF;
END;
$tests$;

SELECT 'subscription-price-catalog-controls-runtime: PASS' AS result;
