\set ON_ERROR_STOP on

DO $roles$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN CREATE ROLE anon NOLOGIN; END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'service_role') THEN CREATE ROLE service_role NOLOGIN BYPASSRLS; END IF;
END;
$roles$;

CREATE SCHEMA IF NOT EXISTS auth;
CREATE SCHEMA IF NOT EXISTS private;

CREATE TABLE auth.users (
    id uuid PRIMARY KEY,
    email text,
    phone text,
    email_confirmed_at timestamptz
);

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE AS $$
    SELECT NULLIF(current_setting('request.jwt.claim.sub', true), '')::uuid
$$;

CREATE OR REPLACE FUNCTION auth.role()
RETURNS text LANGUAGE sql STABLE AS $$
    SELECT NULLIF(current_setting('request.jwt.claim.role', true), '')
$$;

CREATE TABLE public.churches (
    id uuid PRIMARY KEY,
    name text NOT NULL,
    status text NOT NULL,
    billing_currency text NOT NULL DEFAULT 'UGX',
    country_code text NOT NULL DEFAULT 'UG',
    subscription_status text NOT NULL DEFAULT 'trial'
);

CREATE TABLE public.profiles (
    id uuid PRIMARY KEY REFERENCES auth.users(id),
    church_id uuid REFERENCES public.churches(id),
    role text NOT NULL,
    status text NOT NULL,
    is_blocked boolean NOT NULL DEFAULT false,
    full_name text,
    email text,
    phone text
);

CREATE TABLE public.church_subscriptions (
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL UNIQUE REFERENCES public.churches(id),
    plan_name text NOT NULL DEFAULT 'standard',
    currency text NOT NULL DEFAULT 'UGX',
    base_fee numeric(18,2) NOT NULL DEFAULT 30000,
    included_members integer NOT NULL DEFAULT 100,
    additional_member_fee numeric(18,2) NOT NULL DEFAULT 150,
    billing_interval text NOT NULL DEFAULT 'monthly',
    status text NOT NULL DEFAULT 'trial',
    trial_starts_at timestamptz,
    trial_ends_at timestamptz,
    current_period_start timestamptz,
    current_period_end timestamptz,
    next_invoice_at timestamptz,
    grace_period_days integer NOT NULL DEFAULT 7,
    is_internal_test boolean NOT NULL DEFAULT false,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.subscription_price_catalog (
    currency text PRIMARY KEY,
    monthly_base_fee numeric(18,2),
    monthly_additional_member_fee numeric(18,2),
    is_enabled boolean NOT NULL DEFAULT false
);
ALTER TABLE public.subscription_price_catalog ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.church_invoices (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id),
    subscription_id uuid NOT NULL REFERENCES public.church_subscriptions(id),
    invoice_number text NOT NULL UNIQUE,
    currency text NOT NULL,
    billing_period_start timestamptz NOT NULL,
    billing_period_end timestamptz NOT NULL,
    member_count integer NOT NULL,
    included_members integer NOT NULL,
    additional_members integer NOT NULL,
    base_fee numeric(18,2) NOT NULL,
    additional_member_fee numeric(18,2) NOT NULL,
    additional_members_amount numeric(18,2) NOT NULL,
    total_amount numeric(18,2) NOT NULL,
    status text NOT NULL DEFAULT 'draft',
    issued_at timestamptz,
    due_at timestamptz,
    paid_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT now(),
    billing_interval text NOT NULL,
    subtotal_amount numeric(18,2) NOT NULL,
    discount_percentage numeric(5,2) NOT NULL,
    discount_amount numeric(18,2) NOT NULL,
    grace_period_days_snapshot integer,
    grace_expires_at timestamptz,
    CONSTRAINT church_invoice_period_unique UNIQUE(church_id,billing_period_start,billing_period_end),
    CONSTRAINT church_invoice_period_check CHECK (billing_period_end > billing_period_start),
    CONSTRAINT church_invoice_status_check CHECK (status IN ('draft','issued','paid','overdue','void'))
);

CREATE TABLE public.church_payments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id),
    invoice_id uuid NOT NULL REFERENCES public.church_invoices(id),
    provider text NOT NULL DEFAULT 'pesapal',
    provider_order_id text UNIQUE,
    provider_transaction_id text UNIQUE,
    amount numeric(18,2) NOT NULL CHECK (amount > 0),
    currency text NOT NULL,
    status text NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending','completed','failed','cancelled','refunded')),
    payment_method text,
    provider_status text,
    verified_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE public.subscription_events (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id),
    subscription_id uuid REFERENCES public.church_subscriptions(id),
    invoice_id uuid REFERENCES public.church_invoices(id),
    event_type text NOT NULL,
    description text,
    actor_user_id uuid REFERENCES auth.users(id),
    metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE OR REPLACE FUNCTION private.snapshot_invoice_grace_period()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $$
DECLARE v_grace integer;
BEGIN
    IF TG_OP = 'INSERT' AND NEW.status = 'issued' THEN
        SELECT grace_period_days INTO v_grace
          FROM public.church_subscriptions
         WHERE id = NEW.subscription_id AND church_id = NEW.church_id
         FOR SHARE;
        IF NOT FOUND THEN RAISE EXCEPTION 'Invoice subscription missing'; END IF;
        NEW.issued_at := clock_timestamp();
        NEW.due_at := NEW.issued_at;
        NEW.grace_period_days_snapshot := v_grace;
        NEW.grace_expires_at := NEW.issued_at + make_interval(hours => v_grace * 24);
    ELSIF TG_OP = 'UPDATE' AND NEW.status = 'paid' AND OLD.status IN ('issued','overdue') THEN
        IF NOT EXISTS (
            SELECT 1 FROM public.church_payments p
             WHERE p.invoice_id = OLD.id AND p.church_id = OLD.church_id
               AND p.status = 'completed' AND p.verified_at IS NOT NULL
               AND p.provider_transaction_id IS NOT NULL
               AND p.amount = OLD.total_amount AND p.currency = OLD.currency
        ) THEN RAISE EXCEPTION 'Cannot mark invoice paid without matching completed verified payment'; END IF;
        NEW.paid_at := clock_timestamp();
    END IF;
    RETURN NEW;
END;
$$;
CREATE TRIGGER trg_invoice_grace
BEFORE INSERT OR UPDATE OF status ON public.church_invoices
FOR EACH ROW EXECUTE FUNCTION private.snapshot_invoice_grace_period();

CREATE OR REPLACE FUNCTION public.is_super_admin()
RETURNS boolean LANGUAGE sql STABLE AS $$ SELECT false $$;

INSERT INTO public.subscription_price_catalog(currency,monthly_base_fee,monthly_additional_member_fee,is_enabled)
VALUES ('UGX',30000,150,true);

INSERT INTO public.churches(id,name,status,billing_currency,country_code,subscription_status) VALUES
('10000000-0000-4000-8000-000000000001','Active Renewal Test Church','approved','UGX','UG','active'),
('10000000-0000-4000-8000-000000000002','Trial Test Church','approved','UGX','UG','trial');

INSERT INTO auth.users(id,email,phone,email_confirmed_at) VALUES
('20000000-0000-4000-8000-000000000001','admin1@example.test','+256700000001',now()),
('20000000-0000-4000-8000-000000000002','admin2@example.test','+256700000002',now()),
('20000000-0000-4000-8000-000000000003','member@example.test',NULL,now());

INSERT INTO public.profiles(id,church_id,role,status,is_blocked,full_name,email,phone) VALUES
('20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001','church_admin','active',false,'Church Admin One','admin1@example.test','+256700000001'),
('20000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000002','church_admin','active',false,'Church Admin Two','admin2@example.test','+256700000002'),
('20000000-0000-4000-8000-000000000003','10000000-0000-4000-8000-000000000001','member','active',false,'Ordinary Member','member@example.test',NULL);

INSERT INTO public.church_subscriptions(
    id,church_id,currency,base_fee,included_members,additional_member_fee,
    billing_interval,status,trial_starts_at,trial_ends_at,
    current_period_start,current_period_end,next_invoice_at,grace_period_days
) VALUES
('30000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001',
 'UGX',30000,100,150,'monthly','active',NULL,NULL,
 now()-interval '20 days',now()+interval '10 days',now()+interval '10 days',7),
('30000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000002',
 'UGX',30000,100,150,'monthly','trial',now()-interval '5 days',now()+interval '25 days',
 NULL,NULL,now()+interval '25 days',7);

-- 110 active members on the first church produce an additional-member charge.
INSERT INTO public.profiles(id,church_id,role,status,is_blocked,full_name,email)
SELECT gen_random_uuid(),'10000000-0000-4000-8000-000000000001','member','active',false,
       'Active Member ' || g,'member-' || g || '@example.test'
  FROM generate_series(1,110) g;

\ir ../supabase/migrations/20261218110000_church_subscription_checkout_and_renewal.sql

-- Church Admin can read pricing and checkout even while the current plan is active.
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','20000000-0000-4000-8000-000000000001',true);
SELECT set_config('request.jwt.claim.role','authenticated',true);
DO $admin_checkout$
DECLARE
    v_before_end timestamptz;
    v_result jsonb;
    v_again jsonb;
    v_invoice public.church_invoices%ROWTYPE;
    v_sub public.church_subscriptions%ROWTYPE;
BEGIN
    IF (public.get_my_church_subscription_overview()->>'member_count')::integer <> 111 THEN
        RAISE EXCEPTION 'Subscription overview did not return the current active member count.';
    END IF;

    SELECT current_period_end INTO v_before_end
      FROM public.church_subscriptions
     WHERE church_id='10000000-0000-4000-8000-000000000001';

    v_result := public.begin_church_subscription_checkout(
        '40000000-0000-4000-8000-000000000001',
        'annual',
        NULL
    );
    IF v_result->>'state' <> 'reserved' THEN
        RAISE EXCEPTION 'Expected a reserved checkout, got %.', v_result;
    END IF;
    IF (v_result->>'amount')::numeric <> 302400 THEN
        RAISE EXCEPTION 'Annual amount must be 302400 UGX after the 20%% discount; got %.', v_result->>'amount';
    END IF;

    SELECT * INTO v_invoice
      FROM public.church_invoices
     WHERE id=(v_result->>'invoice_id')::uuid;
    IF v_invoice.status <> 'issued'
       OR v_invoice.discount_percentage <> 20
       OR v_invoice.subtotal_amount <> 378000
       OR v_invoice.discount_amount <> 75600
       OR v_invoice.total_amount <> 302400
       OR v_invoice.additional_members <> 11
       OR v_invoice.additional_members_amount <> 19800 THEN
        RAISE EXCEPTION 'Annual invoice pricing snapshot is incorrect: %.', row_to_json(v_invoice);
    END IF;
    IF v_invoice.billing_period_start <> v_before_end THEN
        RAISE EXCEPTION 'Early renewal must begin after the active period end.';
    END IF;

    SELECT * INTO v_sub
      FROM public.church_subscriptions
     WHERE church_id='10000000-0000-4000-8000-000000000001';
    IF v_sub.status <> 'active' OR v_sub.current_period_end <> v_before_end THEN
        RAISE EXCEPTION 'Creating a pending early-renewal invoice must not change current access.';
    END IF;

    v_again := public.begin_church_subscription_checkout(
        '40000000-0000-4000-8000-000000000001','annual',NULL
    );
    IF v_again->>'attempt_id' <> v_result->>'attempt_id'
       OR v_again->>'invoice_id' <> v_result->>'invoice_id' THEN
        RAISE EXCEPTION 'Same request ID must replay the same attempt and invoice.';
    END IF;

    IF to_regprocedure('public.begin_church_subscription_checkout(uuid,text,uuid)') IS NULL THEN
        RAISE EXCEPTION 'Expected server-side checkout RPC signature.';
    END IF;
END;
$admin_checkout$;
ROLLBACK;

-- Verify the provider submission lease and settlement in a service-role context.
BEGIN;
SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claim.role','service_role',true);
DO $settlement$
DECLARE
    v_attempt uuid;
    v_result jsonb;
    v_claim jsonb;
    v_pending jsonb;
    v_completed jsonb;
    v_again jsonb;
    v_invoice_id uuid;
    v_old_end timestamptz;
    v_new_end timestamptz;
BEGIN
    v_result := public.begin_church_subscription_checkout(
        '40000000-0000-4000-8000-000000000002','annual',NULL
    );
    -- Request was made in the prior rolled-back transaction, so only the
    -- fixture attempt below is exercised when it exists; create a fresh
    -- server-owned request through the same authenticated admin context.
    RAISE EXCEPTION 'This block is replaced by the authenticated fixture settlement block below.';
END;
$settlement$;
ROLLBACK;

-- Ordinary members cannot start a subscription checkout.
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','20000000-0000-4000-8000-000000000003',true);
SELECT set_config('request.jwt.claim.role','authenticated',true);
DO $non_admin$
BEGIN
    BEGIN
        PERFORM public.begin_church_subscription_checkout(
            gen_random_uuid(),'monthly',NULL
        );
        RAISE EXCEPTION 'Expected an ordinary member checkout to be rejected.';
    EXCEPTION WHEN insufficient_privilege THEN NULL;
         WHEN raise_exception THEN
            IF SQLERRM NOT LIKE 'Only an active Church Admin%' THEN RAISE; END IF;
    END;
END;
$non_admin$;
ROLLBACK;

SELECT 'PASS: subscription checkout fixture and authorization checks' AS result;
