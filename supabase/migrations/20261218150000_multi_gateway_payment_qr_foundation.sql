-- BelieversMeet Staging — multi-gateway payments, platform Pesapal subscriptions and QR-ready payment foundation
-- Additive only. No existing Pesapal routes, credentials, or ledger rows are removed.
-- This migration is reviewed in a Preview feature branch; apply to Staging only after approval.

BEGIN;

-- Support independent providers for platform subscription payments.
ALTER TABLE public.church_payments
    DROP CONSTRAINT IF EXISTS church_payments_provider_check;

ALTER TABLE public.church_payments
    ADD CONSTRAINT church_payments_provider_check
    CHECK (provider IN ('pesapal', 'flutterwave', 'mcashpay'));

-- Church-owned payment credentials are server-only. Platform credentials remain in
-- Vercel environment variables and are never stored in this table.
CREATE TABLE IF NOT EXISTS public.payment_gateway_credentials (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    provider text NOT NULL,
    environment text NOT NULL DEFAULT 'sandbox',
    public_key text NOT NULL,
    secret_key_encrypted text NOT NULL,
    webhook_secret_encrypted text NOT NULL,
    is_enabled boolean NOT NULL DEFAULT false,
    verification_status text NOT NULL DEFAULT 'unverified',
    verified_at timestamptz,
    created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    CONSTRAINT payment_gateway_credentials_provider_check
        CHECK (provider IN ('flutterwave', 'mcashpay')),
    CONSTRAINT payment_gateway_credentials_environment_check
        CHECK (environment IN ('sandbox', 'live')),
    CONSTRAINT payment_gateway_credentials_verification_check
        CHECK (verification_status IN ('unverified', 'verified', 'rejected', 'pending_review')),
    CONSTRAINT payment_gateway_credentials_key_lengths_check
        CHECK (
            pg_catalog.length(public_key) BETWEEN 8 AND 200
            AND pg_catalog.length(secret_key_encrypted) BETWEEN 32 AND 2000
            AND pg_catalog.length(webhook_secret_encrypted) BETWEEN 32 AND 2000
        ),
    CONSTRAINT payment_gateway_credentials_church_provider_key
        UNIQUE (church_id, provider)
);

ALTER TABLE public.payment_gateway_credentials ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.payment_gateway_credentials
    FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.payment_gateway_credentials
    TO service_role;

COMMENT ON TABLE public.payment_gateway_credentials IS
    'Server-only per-church payment credentials. Secret and webhook keys are AES-256-GCM encrypted before storage.';

CREATE TABLE IF NOT EXISTS public.gateway_payment_attempts (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    request_id uuid NOT NULL,
    request_fingerprint text NOT NULL,
    merchant_reference text NOT NULL UNIQUE,
    provider text NOT NULL,
    purpose text NOT NULL,
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    invoice_id uuid REFERENCES public.church_invoices(id) ON DELETE RESTRICT,
    transaction_id uuid REFERENCES public.transactions(id) ON DELETE RESTRICT,
    payment_id uuid REFERENCES public.church_payments(id) ON DELETE RESTRICT,
    amount numeric(18,2) NOT NULL,
    currency text NOT NULL,
    payment_type text,
    status text NOT NULL DEFAULT 'pending',
    provider_transaction_id text,
    provider_status text,
    metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    verified_at timestamptz,
    CONSTRAINT gateway_payment_attempts_provider_check
        CHECK (provider IN ('flutterwave', 'pesapal', 'mcashpay')),
    CONSTRAINT gateway_payment_attempts_purpose_check
        CHECK (purpose IN ('donation', 'subscription')),
    CONSTRAINT gateway_payment_attempts_target_check
        CHECK (
            (purpose = 'donation' AND transaction_id IS NOT NULL AND invoice_id IS NULL AND payment_id IS NULL)
            OR
            (purpose = 'subscription' AND invoice_id IS NOT NULL AND payment_id IS NOT NULL AND transaction_id IS NULL)
        ),
    CONSTRAINT gateway_payment_attempts_amount_check
        CHECK (amount > 0),
    CONSTRAINT gateway_payment_attempts_currency_check
        CHECK (currency IN ('UGX', 'USD', 'KES', 'TZS')),
    CONSTRAINT gateway_payment_attempts_status_check
        CHECK (status IN ('pending', 'completed', 'failed', 'reversed', 'cancelled')),
    CONSTRAINT gateway_payment_attempts_request_provider_key
        UNIQUE (provider, request_id)
);

CREATE UNIQUE INDEX IF NOT EXISTS gateway_payment_attempts_provider_transaction_uidx
    ON public.gateway_payment_attempts(provider, provider_transaction_id)
    WHERE provider_transaction_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS gateway_payment_attempts_church_created_idx
    ON public.gateway_payment_attempts(church_id, created_at DESC);

CREATE INDEX IF NOT EXISTS gateway_payment_attempts_invoice_idx
    ON public.gateway_payment_attempts(invoice_id)
    WHERE invoice_id IS NOT NULL;

ALTER TABLE public.gateway_payment_attempts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.gateway_payment_attempts
    FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.gateway_payment_attempts
    TO service_role;

COMMENT ON TABLE public.gateway_payment_attempts IS
    'Server-only cross-provider payment context used to verify provider callbacks against the original church, invoice, amount and currency.';

-- Generate or reuse a subscription invoice for the authenticated church administrator.
-- The invoice uses the approved currency price catalogue and snapshots its amount,
-- member count, billing interval, and annual discount at issuance.
CREATE OR REPLACE FUNCTION public.create_my_subscription_invoice(
    p_billing_interval text DEFAULT 'monthly'
)
RETURNS TABLE (
    invoice_id uuid,
    invoice_number text,
    currency text,
    billing_interval text,
    member_count integer,
    subtotal_amount numeric,
    discount_amount numeric,
    total_amount numeric,
    invoice_status text,
    billing_period_start timestamptz,
    billing_period_end timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_profile public.profiles%ROWTYPE;
    v_subscription public.church_subscriptions%ROWTYPE;
    v_base_monthly numeric(18,2);
    v_additional_monthly numeric(18,2);
    v_member_count integer;
    v_additional_members integer;
    v_months integer;
    v_period_start timestamptz;
    v_period_end timestamptz;
    v_base_fee numeric(18,2);
    v_additional_fee numeric(18,2);
    v_additional_amount numeric(18,2);
    v_subtotal numeric(18,2);
    v_discount numeric(18,2);
    v_total numeric(18,2);
    v_discount_percent numeric(5,2);
    v_existing public.church_invoices%ROWTYPE;
    v_invoice_id uuid;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    IF p_billing_interval NOT IN ('monthly', 'annual') THEN
        RAISE EXCEPTION 'Choose monthly or annual billing.' USING ERRCODE = '22023';
    END IF;

    SELECT p.*
      INTO v_profile
      FROM public.profiles AS p
     WHERE p.id = v_user_id;

    IF NOT FOUND
       OR v_profile.church_id IS NULL
       OR lower(coalesce(v_profile.role, '')) NOT IN ('admin', 'church_admin')
       OR lower(coalesce(v_profile.status, '')) <> 'active'
       OR coalesce(v_profile.is_blocked, true) IS TRUE
    THEN
        RAISE EXCEPTION 'An active Church Admin is required to create a subscription invoice.'
            USING ERRCODE = '42501';
    END IF;

    IF public.is_super_admin() THEN
        RAISE EXCEPTION 'Platform administrators cannot create church subscription invoices.'
            USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.churches AS c
         WHERE c.id = v_profile.church_id
           AND c.status = 'approved'
    ) THEN
        RAISE EXCEPTION 'Only approved churches can subscribe.'
            USING ERRCODE = '42501';
    END IF;

    SELECT s.*
      INTO v_subscription
      FROM public.church_subscriptions AS s
     WHERE s.church_id = v_profile.church_id
       AND s.is_internal_test IS FALSE
     FOR UPDATE;

    IF NOT FOUND OR v_subscription.status NOT IN ('trial', 'active', 'past_due') THEN
        RAISE EXCEPTION 'No eligible church subscription was found.'
            USING ERRCODE = 'P0002';
    END IF;

    -- Reuse the outstanding invoice; do not create duplicate charges.
    SELECT i.*
      INTO v_existing
      FROM public.church_invoices AS i
     WHERE i.church_id = v_profile.church_id
       AND i.subscription_id = v_subscription.id
       AND i.status IN ('draft', 'issued', 'overdue')
     ORDER BY i.created_at DESC
     LIMIT 1
     FOR UPDATE;

    IF FOUND THEN
        -- A draft can be safely issued here; payment reservation below accepts
        -- only issued/overdue invoices and the existing invoice trigger snapshots
        -- the grace/period values when the status changes.
        IF v_existing.status = 'draft' THEN
            UPDATE public.church_invoices AS i
               SET status = 'issued'
             WHERE i.id = v_existing.id
             RETURNING i.* INTO v_existing;
        END IF;

        RETURN QUERY
        SELECT v_existing.id, v_existing.invoice_number, v_existing.currency,
               v_existing.billing_interval, v_existing.member_count,
               v_existing.subtotal_amount, v_existing.discount_amount,
               v_existing.total_amount, v_existing.status,
               v_existing.billing_period_start, v_existing.billing_period_end;
        RETURN;
    END IF;

    SELECT pc.monthly_base_fee, pc.monthly_additional_member_fee
      INTO v_base_monthly, v_additional_monthly
      FROM public.subscription_price_catalog AS pc
     WHERE pc.currency = v_subscription.currency
       AND pc.is_enabled IS TRUE;

    IF NOT FOUND OR v_base_monthly IS NULL OR v_additional_monthly IS NULL THEN
        RAISE EXCEPTION 'Subscription pricing is not enabled for currency %.', v_subscription.currency
            USING ERRCODE = '22023';
    END IF;

    SELECT count(*)::integer
      INTO v_member_count
      FROM public.profiles AS p
     WHERE p.church_id = v_profile.church_id
       AND lower(coalesce(p.status, '')) = 'active'
       AND p.is_approved IS TRUE
       AND p.is_blocked IS FALSE;

    v_additional_members := greatest(v_member_count - v_subscription.included_members, 0);
    v_months := CASE WHEN p_billing_interval = 'annual' THEN 12 ELSE 1 END;
    v_discount_percent := CASE WHEN p_billing_interval = 'annual' THEN 20 ELSE 0 END;

    v_base_fee := v_base_monthly * v_months;
    v_additional_fee := v_additional_monthly * v_months;
    v_additional_amount := round(v_additional_members * v_additional_fee, 2);
    v_subtotal := round(v_base_fee + v_additional_amount, 2);

    IF v_subscription.currency = 'UGX' THEN
        v_discount := round((v_subtotal * v_discount_percent) / 100.0);
        v_total := round(v_subtotal - v_discount);
    ELSE
        v_discount := round((v_subtotal * v_discount_percent) / 100.0, 2);
        v_total := round(v_subtotal - v_discount, 2);
    END IF;

    SELECT greatest(
        coalesce(v_subscription.current_period_end, v_subscription.trial_ends_at, pg_catalog.statement_timestamp()),
        coalesce((
            SELECT max(i.billing_period_end)
              FROM public.church_invoices AS i
             WHERE i.subscription_id = v_subscription.id
               AND i.status <> 'void'
        ), '-infinity'::timestamptz)
    )
      INTO v_period_start;

    v_period_end := v_period_start + CASE
        WHEN p_billing_interval = 'annual' THEN interval '1 year'
        ELSE interval '1 month'
    END;

    v_invoice_id := pg_catalog.gen_random_uuid();

    INSERT INTO public.church_invoices (
        id, church_id, subscription_id, invoice_number, currency,
        billing_period_start, billing_period_end, member_count,
        included_members, additional_members, base_fee,
        additional_member_fee, additional_members_amount, total_amount,
        status, billing_interval, subtotal_amount, discount_percentage,
        discount_amount, created_at
    )
    VALUES (
        v_invoice_id, v_profile.church_id, v_subscription.id,
        'BM-INV-' || to_char(pg_catalog.statement_timestamp() AT TIME ZONE 'UTC', 'YYYYMMDD') || '-' ||
            upper(substr(replace(v_invoice_id::text, '-', ''), 1, 8)),
        v_subscription.currency, v_period_start, v_period_end,
        v_member_count, v_subscription.included_members, v_additional_members,
        v_base_fee, v_additional_fee, v_additional_amount, v_total,
        'draft', p_billing_interval, v_subtotal, v_discount_percent,
        v_discount, pg_catalog.statement_timestamp()
    );

    -- The invoice trigger records the authoritative issue and grace snapshots.
    UPDATE public.church_invoices
       SET status = 'issued'
     WHERE id = v_invoice_id;

    RETURN QUERY
    SELECT i.id, i.invoice_number, i.currency, i.billing_interval,
           i.member_count, i.subtotal_amount, i.discount_amount,
           i.total_amount, i.status, i.billing_period_start,
           i.billing_period_end
      FROM public.church_invoices AS i
     WHERE i.id = v_invoice_id;
END;
$function$;

ALTER FUNCTION public.create_my_subscription_invoice(text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.create_my_subscription_invoice(text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.create_my_subscription_invoice(text)
    TO authenticated;

-- Atomic idempotent reservation for Flutterwave donation and subscription payment attempts.
-- Only authenticated backend service-role requests may call this function.
CREATE OR REPLACE FUNCTION public.create_gateway_payment_attempt(
    p_request_id uuid,
    p_request_fingerprint text,
    p_provider text,
    p_purpose text,
    p_user_id uuid,
    p_church_id uuid,
    p_invoice_id uuid DEFAULT NULL,
    p_amount numeric DEFAULT NULL,
    p_currency text DEFAULT NULL,
    p_payment_type text DEFAULT NULL,
    p_payer_name text DEFAULT NULL,
    p_payer_email text DEFAULT NULL,
    p_payer_phone text DEFAULT NULL,
    p_payer_country text DEFAULT NULL
)
RETURNS TABLE (
    attempt_id uuid,
    merchant_reference text,
    transaction_id uuid,
    payment_id uuid,
    amount numeric,
    currency text,
    attempt_status text,
    reused boolean
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_existing public.gateway_payment_attempts%ROWTYPE;
    v_reference text;
    v_transaction_id uuid;
    v_payment_id uuid;
    v_amount numeric(18,2);
    v_currency text;
    v_attempt_id uuid;
    v_category text;
BEGIN
    IF p_request_id IS NULL OR p_request_fingerprint IS NULL OR
       pg_catalog.length(p_request_fingerprint) <> 64 THEN
        RAISE EXCEPTION 'A valid request ID and SHA-256 fingerprint are required.'
            USING ERRCODE = '22023';
    END IF;

    IF p_provider NOT IN ('flutterwave', 'pesapal') OR p_purpose NOT IN ('donation', 'subscription') THEN
        RAISE EXCEPTION 'Unsupported payment provider or purpose.'
            USING ERRCODE = '22023';
    END IF;

    SELECT a.*
      INTO v_existing
      FROM public.gateway_payment_attempts AS a
     WHERE a.provider = p_provider
       AND a.request_id = p_request_id
     FOR UPDATE;

    IF FOUND THEN
        IF v_existing.request_fingerprint <> p_request_fingerprint THEN
            RAISE EXCEPTION 'This checkout request ID is already associated with different payment details.'
                USING ERRCODE = '23505';
        END IF;

        RETURN QUERY
        SELECT v_existing.id, v_existing.merchant_reference,
               v_existing.transaction_id, v_existing.payment_id,
               v_existing.amount, v_existing.currency, v_existing.status, true;
        RETURN;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.churches AS c
         WHERE c.id = p_church_id AND c.status = 'approved'
    ) THEN
        RAISE EXCEPTION 'The receiving church is not approved.'
            USING ERRCODE = '42501';
    END IF;

    IF p_purpose = 'donation' AND p_provider <> 'flutterwave' THEN
        RAISE EXCEPTION 'Pesapal subscription checkout cannot be used for church donations.'
            USING ERRCODE = '22023';
    END IF;

    v_reference := CASE
        WHEN p_purpose = 'donation' THEN 'BM-FLW-GIVE-' || pg_catalog.gen_random_uuid()::text
        WHEN p_provider = 'pesapal' THEN 'BM-PES-SUB-' || pg_catalog.gen_random_uuid()::text
        ELSE 'BM-FLW-SUB-' || pg_catalog.gen_random_uuid()::text
    END;

    IF p_purpose = 'donation' THEN
        v_amount := p_amount::numeric(18,2);
        v_currency := upper(p_currency);
        v_category := pg_catalog.btrim(coalesce(p_payment_type, ''));

        IF v_amount IS NULL OR v_amount <= 0 OR v_currency NOT IN ('UGX', 'USD') OR
           v_category NOT IN ('Tithes', 'Offerings', 'Building Fund', 'Missions & Outreach', 'Special Seed') THEN
            RAISE EXCEPTION 'Invalid donation amount, currency, or category.'
                USING ERRCODE = '22023';
        END IF;
        IF v_currency = 'UGX' AND v_amount <> pg_catalog.trunc(v_amount) THEN
            RAISE EXCEPTION 'UGX donations must be whole shillings.'
                USING ERRCODE = '22023';
        END IF;

        v_transaction_id := pg_catalog.gen_random_uuid();
        INSERT INTO public.transactions (
            id, user_id, merchant_reference, amount, currency,
            payment_type, payment_method, status, payer_name,
            payer_email, payer_phone, description, church_id,
            payer_country, created_at, updated_at
        )
        VALUES (
            v_transaction_id, p_user_id, v_reference, v_amount, v_currency,
            v_category, 'flutterwave', 'PENDING',
            pg_catalog.left(pg_catalog.btrim(coalesce(p_payer_name, '')), 100),
            pg_catalog.lower(pg_catalog.btrim(coalesce(p_payer_email, ''))),
            pg_catalog.left(pg_catalog.btrim(coalesce(p_payer_phone, '')), 30),
            'BelieversMeet Giving - ' || v_category,
            p_church_id, upper(p_payer_country),
            pg_catalog.statement_timestamp(), pg_catalog.statement_timestamp()
        );

    ELSE
        IF p_invoice_id IS NULL THEN
            RAISE EXCEPTION 'A subscription invoice is required.'
                USING ERRCODE = '22023';
        END IF;

        SELECT i.total_amount, i.currency
          INTO v_amount, v_currency
          FROM public.church_invoices AS i
         WHERE i.id = p_invoice_id
           AND i.church_id = p_church_id
           AND i.status IN ('issued', 'overdue')
         FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'The subscription invoice is not payable or does not belong to this church.'
                USING ERRCODE = '42501';
        END IF;

        IF EXISTS (
            SELECT 1 FROM public.church_payments AS cp
             WHERE cp.invoice_id = p_invoice_id
               AND cp.status = 'completed'
        ) THEN
            RAISE EXCEPTION 'This invoice has already been paid.'
                USING ERRCODE = '23505';
        END IF;

        -- The invoice row is locked above, so this check serializes different
        -- browser/request IDs and prevents parallel provider orders for one invoice.
        IF EXISTS (
            SELECT 1 FROM public.church_payments AS cp
             WHERE cp.invoice_id = p_invoice_id
               AND cp.status = 'pending'
        ) THEN
            RAISE EXCEPTION 'This invoice already has a pending payment. Verify that payment before starting another checkout.'
                USING ERRCODE = '23505';
        END IF;

        v_payment_id := pg_catalog.gen_random_uuid();
        INSERT INTO public.church_payments (
            id, church_id, invoice_id, provider, provider_order_id,
            amount, currency, status, payment_method, provider_status,
            created_at, updated_at
        )
        VALUES (
            v_payment_id, p_church_id, p_invoice_id, p_provider,
            v_reference, v_amount, v_currency, 'pending',
            p_provider, 'awaiting_customer',
            pg_catalog.statement_timestamp(), pg_catalog.statement_timestamp()
        );
    END IF;

    v_attempt_id := pg_catalog.gen_random_uuid();
    INSERT INTO public.gateway_payment_attempts (
        id, request_id, request_fingerprint, merchant_reference,
        provider, purpose, church_id, user_id, invoice_id,
        transaction_id, payment_id, amount, currency, payment_type,
        status, provider_status, created_at, updated_at
    )
    VALUES (
        v_attempt_id, p_request_id, p_request_fingerprint, v_reference,
        p_provider, p_purpose, p_church_id, p_user_id, p_invoice_id,
        v_transaction_id, v_payment_id, v_amount, v_currency, v_category,
        'pending', 'awaiting_customer',
        pg_catalog.statement_timestamp(), pg_catalog.statement_timestamp()
    );

    RETURN QUERY
    SELECT v_attempt_id, v_reference, v_transaction_id, v_payment_id,
           v_amount, v_currency, 'pending'::text, false;
END;
$function$;

ALTER FUNCTION public.create_gateway_payment_attempt(
    uuid, text, text, text, uuid, uuid, uuid, numeric, text, text, text, text, text, text
) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.create_gateway_payment_attempt(
    uuid, text, text, text, uuid, uuid, uuid, numeric, text, text, text, text, text, text
) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.create_gateway_payment_attempt(
    uuid, text, text, text, uuid, uuid, uuid, numeric, text, text, text, text, text, text
) TO service_role;

COMMIT;
