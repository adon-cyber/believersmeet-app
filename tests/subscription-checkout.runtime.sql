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
    is_enabled boolean NOT NULL DEFAULT false,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now()
);

-- Mirror the canonical subscription currencies available in Staging. The
-- regional prices are initially unconfigured until the price-catalogue migration.
CREATE TABLE public.accounting_currency_catalog (
    currency_code text PRIMARY KEY,
    currency_name text NOT NULL,
    minor_unit_exponent smallint NOT NULL,
    is_current boolean NOT NULL,
    is_platform_supported boolean NOT NULL
);

INSERT INTO public.accounting_currency_catalog
    (currency_code,currency_name,minor_unit_exponent,is_current,is_platform_supported)
VALUES
    ('UGX','Uganda Shilling',0,true,true),
    ('KES','Kenyan Shilling',2,true,true),
    ('TZS','Tanzanian Shilling',2,true,true),
    ('USD','US Dollar',2,true,true);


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

ALTER TABLE public.church_subscriptions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.church_invoices ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.church_payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.subscription_price_catalog ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.subscription_events ENABLE ROW LEVEL SECURITY;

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
               AND p.verified_at <= pg_catalog.statement_timestamp()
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
VALUES
    ('UGX',30000,150,true),
    ('KES',NULL,NULL,false),
    ('TZS',NULL,NULL,false),
    ('USD',NULL,NULL,false);

INSERT INTO public.churches(id,name,status,billing_currency,country_code,subscription_status) VALUES
('10000000-0000-4000-8000-000000000001','Active Renewal Test Church','approved','UGX','UG','active'),
('10000000-0000-4000-8000-000000000002','Trial Test Church','approved','UGX','UG','trial');

INSERT INTO auth.users(id,email,phone,email_confirmed_at) VALUES
('20000000-0000-4000-8000-000000000001','admin1@example.test','+256700000001',now()),
('20000000-0000-4000-8000-000000000002','admin2@example.test','+256700000002',now()),
('20000000-0000-4000-8000-000000000003','member@example.test',NULL,now()),
('20000000-0000-4000-8000-000000000004','admin3@example.test','+256700000004',now());

INSERT INTO public.profiles(id,church_id,role,status,is_blocked,full_name,email,phone) VALUES
('20000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001','church_admin','active',false,'Church Admin One','admin1@example.test','+256700000001'),
('20000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000002','church_admin','active',false,'Church Admin Two','admin2@example.test','+256700000002'),
('20000000-0000-4000-8000-000000000003','10000000-0000-4000-8000-000000000001','member','active',false,'Ordinary Member','member@example.test',NULL),
('20000000-0000-4000-8000-000000000004','10000000-0000-4000-8000-000000000001','church_admin','active',false,'Church Admin Two','admin3@example.test','+256700000004');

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
-- Each profile has its required Auth identity, matching the live FK contract.
CREATE TEMP TABLE subscription_test_members (
    id uuid PRIMARY KEY,
    member_number integer NOT NULL
) ON COMMIT PRESERVE ROWS;

INSERT INTO subscription_test_members(id,member_number)
SELECT gen_random_uuid(),g FROM generate_series(1,110) g;

INSERT INTO auth.users(id,email,phone,email_confirmed_at)
SELECT id,'member-' || member_number || '@example.test',NULL,now()
  FROM subscription_test_members;

INSERT INTO public.profiles(id,church_id,role,status,is_blocked,full_name,email)
SELECT id,'10000000-0000-4000-8000-000000000001','member','active',false,
       'Active Member ' || member_number,'member-' || member_number || '@example.test'
  FROM subscription_test_members;

\ir ../supabase/migrations/20261219132512_church_subscription_checkout_and_renewal.sql
\ir ../supabase/migrations/20261220184350_subscription_verified_at_statement_timestamp_alignment.sql
\ir ../supabase/migrations/20261228140000_fix_completed_subscription_reversal_review.sql
\ir ../supabase/migrations/20261228170000_fix_subscription_stale_pending_response_contract.sql

-- Church Admin can read pricing and checkout even while the current plan is active.
BEGIN;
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
    IF (v_result->>'amount')::numeric <> 303840 THEN
        RAISE EXCEPTION 'Annual amount must be 302400 UGX after the 20%% discount; got %.', v_result->>'amount';
    END IF;

    SELECT * INTO v_invoice
      FROM public.church_invoices
     WHERE id=(v_result->>'invoice_id')::uuid;
    IF v_invoice.status <> 'issued'
       OR v_invoice.discount_percentage <> 20
       OR v_invoice.subtotal_amount <> 379800
       OR v_invoice.discount_amount <> 75960
       OR v_invoice.total_amount <> 303840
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

-- Verify early renewal prepayment. Pending payment leaves the active period intact;
-- only a server-verified COMPLETED status extends access.
BEGIN;
SELECT set_config('request.jwt.claim.sub','20000000-0000-4000-8000-000000000001',true);
SELECT set_config('request.jwt.claim.role','authenticated',true);
DO $settlement$
DECLARE
    v_result jsonb;
    v_claim jsonb;
    v_finalized jsonb;
    v_pending jsonb;
    v_completed jsonb;
    v_again jsonb;
    v_reversed jsonb;
    v_stale_completed jsonb;
    v_review_attempt_state text;
    v_payment_status text;
    v_provider_status text;
    v_events_before integer;
    v_events_after integer;
    v_missing_reversal_details_rejected boolean := false;
    v_attempt uuid;
    v_invoice_id uuid;
    v_lease uuid := gen_random_uuid();
    v_before_end timestamptz;
    v_after_end timestamptz;
    v_amount numeric;
    v_invoice_end timestamptz;
    v_attempt_view jsonb;
    v_cross_church_denied boolean := false;
BEGIN
    SELECT current_period_end INTO v_before_end
      FROM public.church_subscriptions
     WHERE church_id='10000000-0000-4000-8000-000000000001';

    v_result := public.begin_church_subscription_checkout(
        '40000000-0000-4000-8000-000000000010','annual',NULL
    );
    v_attempt := (v_result->>'attempt_id')::uuid;
    v_invoice_id := (v_result->>'invoice_id')::uuid;

    SELECT total_amount, billing_period_end
      INTO v_amount, v_invoice_end
      FROM public.church_invoices WHERE id=v_invoice_id;

    PERFORM set_config('request.jwt.claim.role','service_role',true);
    v_claim := public.claim_church_subscription_checkout(v_attempt,v_lease);
    IF v_claim->>'state' <> 'submitting' THEN
        RAISE EXCEPTION 'Expected service-role claim, got %.', v_claim;
    END IF;

    v_finalized := public.finalize_church_subscription_checkout(
        v_attempt,v_lease,'TRACK-ANNUAL-000001',
        'https://cybqa.pesapal.com/pesapaliframe/PesapalIframe3/Index/?OrderTrackingId=TRACK-ANNUAL-000001'
    );
    IF v_finalized->>'state' <> 'ready' THEN
        RAISE EXCEPTION 'Expected ready checkout, got %.', v_finalized;
    END IF;

    -- A second active Church Admin of the same church can safely resume
    -- the church-owned checkout even though the first admin created it.
    PERFORM set_config('request.jwt.claim.sub','20000000-0000-4000-8000-000000000004',true);
    v_attempt_view := public.get_my_subscription_checkout_attempt(v_attempt);
    IF v_attempt_view->>'attempt_id' <> v_attempt::text
       OR v_attempt_view->>'merchant_reference' <> v_result->>'merchant_reference'
       OR v_attempt_view->>'provider_tracking_id' <> 'TRACK-ANNUAL-000001' THEN
        RAISE EXCEPTION 'A second authorised Church Admin must be able to resume the same church checkout.';
    END IF;

    -- A Church Admin belonging to another church must not see this invoice.
    PERFORM set_config('request.jwt.claim.sub','20000000-0000-4000-8000-000000000002',true);
    BEGIN
        PERFORM public.get_my_subscription_checkout_attempt(v_attempt);
    EXCEPTION WHEN insufficient_privilege THEN
        v_cross_church_denied := true;
    END;
    IF NOT v_cross_church_denied THEN
        RAISE EXCEPTION 'A Church Admin from another church must not read this checkout attempt.';
    END IF;

    -- Restore the creator context for the rest of this simulated settlement.
    PERFORM set_config('request.jwt.claim.sub','20000000-0000-4000-8000-000000000001',true);

    v_pending := public.settle_church_subscription_payment(
        (v_result->>'merchant_reference'),
        'TRACK-ANNUAL-000001','PENDING',NULL,NULL,NULL
    );
    IF v_pending->>'payment_status' <> 'pending' THEN
        RAISE EXCEPTION 'PENDING provider response must remain pending.';
    END IF;

    SELECT current_period_end INTO v_after_end
      FROM public.church_subscriptions
     WHERE church_id='10000000-0000-4000-8000-000000000001';
    IF v_after_end IS DISTINCT FROM v_before_end THEN
        RAISE EXCEPTION 'Pending Pesapal payment must not extend subscription access.';
    END IF;
    IF (SELECT status FROM public.church_invoices WHERE id=v_invoice_id) <> 'issued' THEN
        RAISE EXCEPTION 'Pending payment must not mark invoice paid.';
    END IF;

    v_completed := public.settle_church_subscription_payment(
        (v_result->>'merchant_reference'),
        'TRACK-ANNUAL-000001','COMPLETED','CONFIRM-ANNUAL-000001',v_amount,'UGX'
    );
    IF v_completed->>'state' <> 'completed' THEN
        RAISE EXCEPTION 'Expected completed provider settlement, got %.',v_completed;
    END IF;

    SELECT current_period_end INTO v_after_end
      FROM public.church_subscriptions
     WHERE church_id='10000000-0000-4000-8000-000000000001';
    IF v_after_end IS DISTINCT FROM v_invoice_end OR v_after_end <= v_before_end THEN
        RAISE EXCEPTION 'Verified early renewal must extend current access to the paid invoice end.';
    END IF;
    IF (SELECT status FROM public.church_invoices WHERE id=v_invoice_id) <> 'paid'
       OR (SELECT status FROM public.church_payments WHERE invoice_id=v_invoice_id) <> 'completed'
       OR (SELECT verified_at FROM public.church_payments WHERE invoice_id=v_invoice_id) IS NULL THEN
        RAISE EXCEPTION 'Verified Pesapal payment must settle both payment and invoice.';
    END IF;

    v_again := public.settle_church_subscription_payment(
        (v_result->>'merchant_reference'),
        'TRACK-ANNUAL-000001','COMPLETED','CONFIRM-ANNUAL-000001',v_amount,'UGX'
    );
    IF v_again->>'idempotent' <> 'true' THEN
        RAISE EXCEPTION 'Duplicate completed notification must be idempotent.';
    END IF;

    -- A verified Pesapal reversal after a previously completed renewal must
    -- not be hidden by the completed-payment idempotency shortcut.
    SELECT count(*)::integer INTO v_events_before
      FROM public.subscription_events
     WHERE invoice_id=v_invoice_id
       AND event_type='subscription_payment_review';

    BEGIN
        PERFORM public.settle_church_subscription_payment(
            v_result->>'merchant_reference',
            'TRACK-ANNUAL-000001','REVERSED','CONFIRM-ANNUAL-000001',NULL,NULL
        );
    EXCEPTION WHEN OTHERS THEN
        IF SQLERRM = 'Pesapal amount and currency are required for a terminal payment status.' THEN
            v_missing_reversal_details_rejected := true;
        ELSE
            RAISE;
        END IF;
    END;
    IF v_missing_reversal_details_rejected IS NOT TRUE THEN
        RAISE EXCEPTION 'A provider reversal without amount and currency must be rejected before changing payment state.';
    END IF;

    v_reversed := public.settle_church_subscription_payment(
        v_result->>'merchant_reference',
        'TRACK-ANNUAL-000001','REVERSED','CONFIRM-ANNUAL-000001',v_amount,'UGX'
    );
    IF v_reversed->>'state' <> 'review'
       OR v_reversed->>'payment_status' <> 'reversed' THEN
        RAISE EXCEPTION 'A reversal after completion must enter manual review, got %.',v_reversed;
    END IF;

    SELECT status,provider_status INTO v_payment_status,v_provider_status
      FROM public.church_payments WHERE invoice_id=v_invoice_id;
    IF v_payment_status IS DISTINCT FROM 'completed' OR v_provider_status IS DISTINCT FROM 'REVERSED' THEN
        RAISE EXCEPTION 'Reversal review must preserve the verified receipt while recording the provider reversal; payment status %, provider status %.',
            v_payment_status,v_provider_status;
    END IF;
    SELECT state INTO v_review_attempt_state
      FROM private.church_subscription_checkout_attempts
     WHERE id=v_attempt;
    IF v_review_attempt_state IS DISTINCT FROM 'review' THEN
        RAISE EXCEPTION 'Reversed completed checkout attempt must move to review, got %.',v_review_attempt_state;
    END IF;

    SELECT current_period_end INTO v_after_end
      FROM public.church_subscriptions
     WHERE church_id='10000000-0000-4000-8000-000000000001';
    IF v_after_end IS DISTINCT FROM v_invoice_end THEN
        RAISE EXCEPTION 'A reversal report must not silently change subscription access before independent review.';
    END IF;

    v_stale_completed := public.settle_church_subscription_payment(
        v_result->>'merchant_reference',
        'TRACK-ANNUAL-000001','COMPLETED','CONFIRM-ANNUAL-000001',v_amount,'UGX'
    );
    IF v_stale_completed->>'state' <> 'review'
       OR v_stale_completed->>'payment_status' <> 'reversed' THEN
        RAISE EXCEPTION 'A stale COMPLETED callback must not clear a previously reported reversal, got %.',v_stale_completed;
    END IF;

    v_again := public.settle_church_subscription_payment(
        v_result->>'merchant_reference',
        'TRACK-ANNUAL-000001','REVERSED','CONFIRM-ANNUAL-000001',v_amount,'UGX'
    );
    IF v_again->>'state' <> 'review' OR v_again->>'idempotent' <> 'true' THEN
        RAISE EXCEPTION 'Duplicate reversal notification must remain idempotent, got %.',v_again;
    END IF;

    SELECT count(*)::integer INTO v_events_after
      FROM public.subscription_events
     WHERE invoice_id=v_invoice_id
       AND event_type='subscription_payment_review';
    IF v_events_after <> v_events_before + 1 THEN
        RAISE EXCEPTION 'Repeated reversal callbacks must create one review audit event, found % events.',v_events_after - v_events_before;
    END IF;
END;
$settlement$;
ROLLBACK;

-- A failed payment for a trial church leaves trial/access dates unchanged.
BEGIN;
SELECT set_config('request.jwt.claim.sub','20000000-0000-4000-8000-000000000002',true);
SELECT set_config('request.jwt.claim.role','authenticated',true);
DO $failed_payment$
DECLARE
    v_result jsonb;
    v_claim jsonb;
    v_finalized jsonb;
    v_failed jsonb;
    v_stale_pending jsonb;
    v_invalid_review jsonb;
    v_pending_after_review jsonb;
    v_attempt uuid;
    v_lease uuid := gen_random_uuid();
    v_invoice_id uuid;
    v_amount numeric;
    v_trial_end timestamptz;
BEGIN
    SELECT trial_ends_at INTO v_trial_end
      FROM public.church_subscriptions
     WHERE church_id='10000000-0000-4000-8000-000000000002';
    v_result := public.begin_church_subscription_checkout(
        '40000000-0000-4000-8000-000000000020','monthly',NULL
    );
    v_attempt := (v_result->>'attempt_id')::uuid;
    v_invoice_id := (v_result->>'invoice_id')::uuid;
    v_amount := (v_result->>'amount')::numeric;

    PERFORM set_config('request.jwt.claim.role','service_role',true);
    v_claim := public.claim_church_subscription_checkout(v_attempt,v_lease);
    v_finalized := public.finalize_church_subscription_checkout(
        v_attempt,v_lease,'TRACK-MONTHLY-000002',
        'https://cybqa.pesapal.com/pesapaliframe/PesapalIframe3/Index/?OrderTrackingId=TRACK-MONTHLY-000002'
    );
    v_failed := public.settle_church_subscription_payment(
        v_result->>'merchant_reference',
        'TRACK-MONTHLY-000002','FAILED','TRACK-MONTHLY-000002',v_amount,'UGX'
    );
    IF v_failed->>'state' <> 'failed' THEN
        RAISE EXCEPTION 'Expected failed payment state, got %.',v_failed;
    END IF;

    -- A stale PENDING provider reply must not make a saved failed checkout
    -- appear pending to the signed-in payment-return page.
    v_stale_pending := public.settle_church_subscription_payment(
        v_result->>'merchant_reference',
        'TRACK-MONTHLY-000002','PENDING',NULL,NULL,NULL
    );
    IF v_stale_pending->>'state' <> 'failed'
       OR v_stale_pending->>'payment_status' <> 'failed' THEN
        RAISE EXCEPTION 'A stale PENDING response must report the previously saved failed state, got %.',v_stale_pending;
    END IF;

    -- INVALID moves the attempt to manual review. A later PENDING response
    -- must preserve that review state rather than showing the member it is pending.
    v_invalid_review := public.settle_church_subscription_payment(
        v_result->>'merchant_reference',
        'TRACK-MONTHLY-000002','INVALID','TRACK-MONTHLY-000002',v_amount,'UGX'
    );
    IF v_invalid_review->>'state' <> 'review'
       OR v_invalid_review->>'payment_status' <> 'invalid' THEN
        RAISE EXCEPTION 'INVALID subscription status must enter manual review, got %.',v_invalid_review;
    END IF;

    v_pending_after_review := public.settle_church_subscription_payment(
        v_result->>'merchant_reference',
        'TRACK-MONTHLY-000002','PENDING',NULL,NULL,NULL
    );
    IF v_pending_after_review->>'state' <> 'review'
       OR v_pending_after_review->>'payment_status' <> 'review' THEN
        RAISE EXCEPTION 'A stale PENDING response must preserve the saved review state, got %.',v_pending_after_review;
    END IF;

    IF (SELECT status FROM public.church_invoices WHERE id=v_invoice_id) <> 'issued'
       OR (SELECT status FROM public.church_payments WHERE invoice_id=v_invoice_id) <> 'failed'
       OR (SELECT status FROM public.church_subscriptions WHERE church_id='10000000-0000-4000-8000-000000000002') <> 'trial'
       OR (SELECT current_period_end FROM public.church_subscriptions WHERE church_id='10000000-0000-4000-8000-000000000002') IS NOT NULL
       OR (SELECT trial_ends_at FROM public.church_subscriptions WHERE church_id='10000000-0000-4000-8000-000000000002') IS DISTINCT FROM v_trial_end THEN
        RAISE EXCEPTION 'Failed payment must not change trial or subscription access.';
    END IF;
END;
$failed_payment$;
ROLLBACK;

-- A paid period can be prepaid during a trial without ending the remaining trial.
-- The future paid period becomes entitled automatically when its start date arrives.
BEGIN;
SELECT set_config('request.jwt.claim.sub','20000000-0000-4000-8000-000000000002',true);
SELECT set_config('request.jwt.claim.role','authenticated',true);
DO $trial_prepayment$
DECLARE
    v_result jsonb;
    v_claim jsonb;
    v_finalized jsonb;
    v_completed jsonb;
    v_attempt uuid;
    v_lease uuid := gen_random_uuid();
    v_trial_end timestamptz;
    v_period_start timestamptz;
    v_period_end timestamptz;
    v_amount numeric;
    v_entitled boolean;
    v_effective_status text;
BEGIN
    SELECT trial_ends_at INTO v_trial_end
      FROM public.church_subscriptions
     WHERE church_id='10000000-0000-4000-8000-000000000002';

    v_result := public.begin_church_subscription_checkout(
        '40000000-0000-4000-8000-000000000030','monthly',NULL
    );
    IF (v_result->>'billing_period_start')::timestamptz IS DISTINCT FROM v_trial_end THEN
        RAISE EXCEPTION 'Trial prepayment must begin when the original trial ends.';
    END IF;
    v_amount := (v_result->>'amount')::numeric;
    v_attempt := (v_result->>'attempt_id')::uuid;

    PERFORM set_config('request.jwt.claim.role','service_role',true);
    v_claim := public.claim_church_subscription_checkout(v_attempt,v_lease);
    v_finalized := public.finalize_church_subscription_checkout(
        v_attempt,v_lease,'TRACK-TRIAL-000003',
        'https://cybqa.pesapal.com/pesapaliframe/PesapalIframe3/Index/?OrderTrackingId=TRACK-TRIAL-000003'
    );
    v_completed := public.settle_church_subscription_payment(
        v_result->>'merchant_reference',
        'TRACK-TRIAL-000003','COMPLETED','CONFIRM-TRIAL-000003',v_amount,'UGX'
    );

    SELECT status,current_period_start,current_period_end
      INTO v_effective_status,v_period_start,v_period_end
      FROM public.church_subscriptions
     WHERE church_id='10000000-0000-4000-8000-000000000002';
    IF v_effective_status <> 'trial'
       OR v_period_start IS DISTINCT FROM v_trial_end
       OR v_period_end IS DISTINCT FROM (v_result->>'billing_period_end')::timestamptz THEN
        RAISE EXCEPTION 'A trial prepayment must preserve the trial status and queue the paid period after trial.';
    END IF;

    IF NOT private.church_has_subscription_entitlement(
        '10000000-0000-4000-8000-000000000002',clock_timestamp()
    ) THEN
        RAISE EXCEPTION 'The remaining free-trial period must keep its existing entitlement.';
    END IF;
    IF NOT private.church_has_subscription_entitlement(
        '10000000-0000-4000-8000-000000000002',v_trial_end + interval '1 second'
    ) THEN
        RAISE EXCEPTION 'The prepaid period must grant entitlement automatically after trial expiry.';
    END IF;

    -- Simulate the clock after the trial ends and verify the public entitlement
    -- RPC reports the queued paid period as Active.
    UPDATE public.church_subscriptions
       SET trial_ends_at = clock_timestamp() - interval '1 second',
           current_period_start = clock_timestamp() - interval '1 second'
     WHERE church_id='10000000-0000-4000-8000-000000000002';

    SELECT has_subscription_entitlement,subscription_status
      INTO v_entitled,v_effective_status
      FROM public.get_my_subscription_entitlement();
    IF v_entitled IS NOT TRUE OR v_effective_status <> 'active' THEN
        RAISE EXCEPTION 'After trial expiry, the prepaid subscription must be reported as active.';
    END IF;
END;
$trial_prepayment$;
ROLLBACK;

-- Ordinary members cannot start a subscription checkout.
BEGIN;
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
