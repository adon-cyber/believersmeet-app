-- BelieversMeet Staging candidate: automated subscription invoice issuance,
-- Church Admin billing-preference control, server-only invoice checkout and
-- Super Admin platform collection receipts.
--
-- This migration does not configure a personal payout account. Pesapal settles
-- funds to the merchant settlement destination configured in the platform's
-- Pesapal merchant profile. The designated Super Admin owns platform billing
-- oversight and receives in-app invoice/payment notifications.

BEGIN;

DO $preflight$
BEGIN
    IF current_user IS DISTINCT FROM 'postgres' THEN
        RAISE EXCEPTION 'Refusing subscription billing automation migration: expected postgres owner.';
    END IF;

    IF to_regnamespace('auth') IS NULL
       OR to_regnamespace('private') IS NULL
       OR to_regnamespace('cron') IS NULL THEN
        RAISE EXCEPTION 'Refusing subscription billing automation migration: required auth/private/cron schemas are missing.';
    END IF;

    IF to_regclass('private.platform_admins') IS NULL
       OR to_regclass('private.church_subscription_checkout_attempts') IS NULL
       OR to_regclass('public.notifications') IS NULL THEN
        RAISE EXCEPTION 'Refusing subscription billing automation migration: platform admin, checkout attempt or notification table is missing.';
    END IF;

    IF to_regclass('cron.job') IS NULL
       OR to_regprocedure('cron.schedule(text,text,text)') IS NULL
       OR to_regprocedure('cron.unschedule(bigint)') IS NULL THEN
        RAISE EXCEPTION 'Refusing subscription billing automation migration: pg_cron scheduling functions are unavailable.';
    END IF;

    IF to_regprocedure('public.is_super_admin()') IS NULL
       OR to_regprocedure('auth.uid()') IS NULL
       OR to_regprocedure('auth.role()') IS NULL THEN
        RAISE EXCEPTION 'Refusing subscription billing automation migration: required authorization functions are missing.';
    END IF;

    IF to_regclass('public.churches') IS NULL
       OR to_regclass('public.profiles') IS NULL
       OR to_regclass('public.church_subscriptions') IS NULL
       OR to_regclass('public.subscription_price_catalog') IS NULL
       OR to_regclass('public.church_invoices') IS NULL
       OR to_regclass('public.church_payments') IS NULL
       OR to_regclass('public.subscription_events') IS NULL
       OR to_regclass('auth.users') IS NULL THEN
        RAISE EXCEPTION 'Refusing subscription billing automation migration: required billing relations are missing.';
    END IF;

    IF to_regprocedure('public.begin_church_subscription_checkout(uuid,text,uuid)') IS NULL
       OR to_regprocedure('public.claim_church_subscription_checkout(uuid,uuid)') IS NULL
       OR to_regprocedure('public.settle_church_subscription_payment(text,text,text,text,numeric,text)') IS NULL
       OR to_regprocedure('public.get_my_church_subscription_overview()') IS NULL THEN
        RAISE EXCEPTION 'Refusing subscription billing automation migration: existing subscription checkout workflow is incomplete.';
    END IF;
END;
$preflight$;

-- Church Admins may choose the billing frequency for the next system-issued
-- invoice. This never creates an invoice or payment and cannot rewrite an
-- already-issued invoice.
CREATE OR REPLACE FUNCTION public.set_my_church_subscription_billing_interval(
    p_billing_interval text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_church_id uuid;
    v_subscription public.church_subscriptions%ROWTYPE;
    v_previous_interval text;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    IF p_billing_interval IS NULL
       OR p_billing_interval NOT IN ('monthly', 'annual') THEN
        RAISE EXCEPTION 'Choose monthly or annual billing.';
    END IF;

    SELECT p.church_id
      INTO v_church_id
      FROM public.profiles p
      JOIN public.churches c
        ON c.id = p.church_id
       AND c.status = 'approved'
     WHERE p.id = v_user_id
       AND p.role = 'church_admin'
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'Only an active Church Admin of an approved church can change the billing preference.'
            USING ERRCODE = '42501';
    END IF;

    SELECT s.*
      INTO v_subscription
      FROM public.church_subscriptions s
     WHERE s.church_id = v_church_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The church subscription record is missing.';
    END IF;

    IF v_subscription.status IN ('exempt', 'cancelled', 'suspended')
       OR v_subscription.is_internal_test IS TRUE THEN
        RAISE EXCEPTION 'The billing preference cannot be changed for this subscription status.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.subscription_price_catalog pc
         WHERE pc.currency = v_subscription.currency
           AND pc.is_enabled IS TRUE
    ) THEN
        RAISE EXCEPTION 'Online subscription pricing is not enabled for this church billing currency.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.church_invoices i
         WHERE i.church_id = v_church_id
           AND i.subscription_id = v_subscription.id
           AND i.status IN ('issued', 'overdue')
    ) THEN
        RAISE EXCEPTION 'Pay or resolve the outstanding invoice before changing the next billing frequency.';
    END IF;

    v_previous_interval := v_subscription.billing_interval;

    IF v_previous_interval = p_billing_interval THEN
        RETURN jsonb_build_object(
            'success', true,
            'billing_interval', v_subscription.billing_interval,
            'changed', false,
            'message', 'This billing frequency is already selected.'
        );
    END IF;

    UPDATE public.church_subscriptions
       SET billing_interval = p_billing_interval,
           updated_at = clock_timestamp()
     WHERE id = v_subscription.id;

    INSERT INTO public.subscription_events (
        church_id, subscription_id, event_type, description,
        actor_user_id, metadata
    ) VALUES (
        v_church_id,
        v_subscription.id,
        'billing_interval_changed',
        'Church Admin changed the frequency for the next automatically issued subscription invoice.',
        v_user_id,
        jsonb_build_object(
            'previous_interval', v_previous_interval,
            'new_interval', p_billing_interval,
            'effective_at', clock_timestamp(),
            'applies_to', 'next_automatically_issued_invoice'
        )
    );

    RETURN jsonb_build_object(
        'success', true,
        'billing_interval', p_billing_interval,
        'changed', true,
        'message', 'Billing frequency saved. BelieversMeet will use it for the next automatically issued invoice.'
    );
END;
$function$;

ALTER FUNCTION public.set_my_church_subscription_billing_interval(text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.set_my_church_subscription_billing_interval(text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.set_my_church_subscription_billing_interval(text)
    TO authenticated;

-- Checkout is strictly pay-an-issued-invoice. A browser request can never
-- create or issue a new invoice, choose the amount or move the billing period.
CREATE OR REPLACE FUNCTION public.begin_church_subscription_checkout(
    p_request_id uuid,
    p_billing_interval text,
    p_invoice_id uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_church_id uuid;
    v_subscription public.church_subscriptions%ROWTYPE;
    v_invoice public.church_invoices%ROWTYPE;
    v_payment public.church_payments%ROWTYPE;
    v_attempt private.church_subscription_checkout_attempts%ROWTYPE;
    v_merchant_reference text;
BEGIN
    IF v_user_id IS NULL OR p_request_id IS NULL THEN
        RAISE EXCEPTION 'Sign-in and a valid checkout request ID are required.' USING ERRCODE = '42501';
    END IF;

    IF p_invoice_id IS NULL THEN
        RAISE EXCEPTION 'No invoice was selected. BelieversMeet issues subscription invoices automatically when billing is due; only issued invoices can be paid.';
    END IF;

    IF p_billing_interval IS NULL OR p_billing_interval NOT IN ('monthly', 'annual') THEN
        RAISE EXCEPTION 'Choose the billing frequency shown on the issued invoice.';
    END IF;

    SELECT p.church_id
      INTO v_church_id
      FROM public.profiles p
      JOIN public.churches c
        ON c.id = p.church_id
       AND c.status = 'approved'
     WHERE p.id = v_user_id
       AND p.role = 'church_admin'
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'Only an active Church Admin can pay a church subscription invoice.'
            USING ERRCODE = '42501';
    END IF;

    SELECT s.*
      INTO v_subscription
      FROM public.church_subscriptions s
     WHERE s.church_id = v_church_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The church subscription record is missing. Contact BelieversMeet support.';
    END IF;

    IF v_subscription.status = 'exempt'
       OR v_subscription.is_internal_test IS TRUE THEN
        RAISE EXCEPTION 'This church subscription is not eligible for online payment.';
    END IF;

    -- Idempotent replay: the same request ID never creates another payment.
    SELECT a.*
      INTO v_attempt
      FROM private.church_subscription_checkout_attempts a
     WHERE a.church_id = v_church_id
       AND a.request_id = p_request_id
     FOR UPDATE;

    IF FOUND THEN
        IF v_attempt.state = 'ready' THEN
            RETURN jsonb_build_object(
                'attempt_id', v_attempt.id,
                'state', v_attempt.state,
                'merchant_reference', v_attempt.merchant_reference,
                'redirect_url', v_attempt.redirect_url,
                'provider_tracking_id', v_attempt.provider_tracking_id,
                'invoice_id', v_attempt.invoice_id
            );
        END IF;

        RETURN jsonb_build_object(
            'attempt_id', v_attempt.id,
            'state', v_attempt.state,
            'merchant_reference', v_attempt.merchant_reference,
            'invoice_id', v_attempt.invoice_id,
            'message', CASE
                WHEN v_attempt.state = 'completed' THEN 'This invoice is already paid.'
                WHEN v_attempt.state IN ('submitting', 'review') THEN 'This payment attempt is already being processed or needs reconciliation. Do not pay again.'
                WHEN v_attempt.state = 'failed' THEN 'This attempt failed before payment completion. Start a fresh payment attempt for the same issued invoice.'
                ELSE 'This checkout request is already reserved.'
            END
        );
    END IF;

    SELECT i.*
      INTO v_invoice
      FROM public.church_invoices i
     WHERE i.id = p_invoice_id
       AND i.church_id = v_church_id
       AND i.subscription_id = v_subscription.id
     FOR UPDATE;

    IF NOT FOUND OR v_invoice.status NOT IN ('issued', 'overdue') THEN
        RAISE EXCEPTION 'The selected invoice is not payable for this church.';
    END IF;

    IF v_invoice.currency <> v_subscription.currency
       OR v_invoice.billing_interval <> p_billing_interval THEN
        RAISE EXCEPTION 'Invoice currency or billing frequency does not match this church subscription.';
    END IF;

    -- Reuse an active/ambiguous attempt. Do not create a duplicate provider order.
    SELECT a.*
      INTO v_attempt
      FROM private.church_subscription_checkout_attempts a
     WHERE a.invoice_id = v_invoice.id
       AND a.state IN ('reserved', 'submitting', 'ready', 'review')
     ORDER BY a.created_at DESC
     LIMIT 1
     FOR UPDATE;

    IF FOUND THEN
        RETURN jsonb_build_object(
            'attempt_id', v_attempt.id,
            'state', v_attempt.state,
            'merchant_reference', v_attempt.merchant_reference,
            'redirect_url', v_attempt.redirect_url,
            'provider_tracking_id', v_attempt.provider_tracking_id,
            'invoice_id', v_invoice.id,
            'message', CASE
                WHEN v_attempt.state = 'ready' THEN 'Continue the existing checkout.'
                WHEN v_attempt.state = 'review' THEN 'This payment needs reconciliation. Do not pay again.'
                ELSE 'This payment attempt is already being processed. Do not pay again.'
            END
        );
    END IF;

    IF EXISTS (
        SELECT 1
          FROM public.church_payments cp
         WHERE cp.invoice_id = v_invoice.id
           AND cp.church_id = v_church_id
           AND cp.status = 'pending'
           AND cp.provider_order_id IS NOT NULL
           AND NOT EXISTS (
               SELECT 1
                 FROM private.church_subscription_checkout_attempts a
                WHERE a.payment_id = cp.id
           )
    ) THEN
        RAISE EXCEPTION 'An existing Pesapal order for this invoice needs reconciliation. Do not pay again; contact BelieversMeet support.';
    END IF;

    -- Reuse a pending payment only when it is not already tied to an attempt.
    SELECT cp.*
      INTO v_payment
      FROM public.church_payments cp
     WHERE cp.invoice_id = v_invoice.id
       AND cp.church_id = v_church_id
       AND cp.status = 'pending'
       AND cp.provider_order_id IS NULL
       AND NOT EXISTS (
           SELECT 1
             FROM private.church_subscription_checkout_attempts a
            WHERE a.payment_id = cp.id
       )
     ORDER BY cp.created_at DESC
     LIMIT 1
     FOR UPDATE;

    IF NOT FOUND THEN
        INSERT INTO public.church_payments (
            church_id, invoice_id, provider, amount, currency, status
        ) VALUES (
            v_church_id, v_invoice.id, 'pesapal',
            v_invoice.total_amount, v_invoice.currency, 'pending'
        ) RETURNING * INTO v_payment;
    END IF;

    v_merchant_reference := 'BM-SUB-' || upper(replace(pg_catalog.gen_random_uuid()::text, '-', ''));

    INSERT INTO private.church_subscription_checkout_attempts (
        church_id, subscription_id, invoice_id, payment_id,
        request_id, merchant_reference, created_by
    ) VALUES (
        v_church_id, v_subscription.id, v_invoice.id, v_payment.id,
        p_request_id, v_merchant_reference, v_user_id
    ) RETURNING * INTO v_attempt;

    RETURN jsonb_build_object(
        'attempt_id', v_attempt.id,
        'state', v_attempt.state,
        'merchant_reference', v_attempt.merchant_reference,
        'invoice_id', v_invoice.id,
        'invoice_number', v_invoice.invoice_number,
        'payment_id', v_payment.id,
        'amount', v_invoice.total_amount,
        'currency', v_invoice.currency,
        'billing_interval', v_invoice.billing_interval,
        'billing_period_start', v_invoice.billing_period_start,
        'billing_period_end', v_invoice.billing_period_end
    );
END;
$function$;

ALTER FUNCTION public.begin_church_subscription_checkout(uuid, text, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.begin_church_subscription_checkout(uuid, text, uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.begin_church_subscription_checkout(uuid, text, uuid)
    TO authenticated;

-- The service-role claim RPC returns the church billing identity from its
-- SECURITY DEFINER context. API code must not bypass the restricted table
-- grants by selecting public.churches directly with the service key.
CREATE OR REPLACE FUNCTION public.claim_church_subscription_checkout(
    p_attempt_id uuid,
    p_lease_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_attempt private.church_subscription_checkout_attempts%ROWTYPE;
    v_invoice public.church_invoices%ROWTYPE;
    v_payment public.church_payments%ROWTYPE;
    v_church public.churches%ROWTYPE;
BEGIN
    IF COALESCE(auth.role(), '') <> 'service_role' THEN
        RAISE EXCEPTION 'Service role required.' USING ERRCODE = '42501';
    END IF;

    IF p_attempt_id IS NULL OR p_lease_id IS NULL THEN
        RAISE EXCEPTION 'Attempt and lease IDs are required.';
    END IF;

    SELECT a.*
      INTO v_attempt
      FROM private.church_subscription_checkout_attempts a
     WHERE a.id = p_attempt_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Subscription checkout attempt not found.';
    END IF;

    IF v_attempt.state = 'ready' THEN
        RETURN jsonb_build_object(
            'state', v_attempt.state,
            'redirect_url', v_attempt.redirect_url,
            'provider_tracking_id', v_attempt.provider_tracking_id
        );
    END IF;

    IF v_attempt.state <> 'reserved' THEN
        RETURN jsonb_build_object(
            'state', v_attempt.state,
            'message', 'This attempt has already been claimed. Do not resubmit it.'
        );
    END IF;

    UPDATE private.church_subscription_checkout_attempts
       SET state = 'submitting',
           lease_id = p_lease_id,
           updated_at = clock_timestamp()
     WHERE id = v_attempt.id
     RETURNING * INTO v_attempt;

    SELECT i.* INTO v_invoice
      FROM public.church_invoices i
     WHERE i.id = v_attempt.invoice_id;

    IF NOT FOUND
       OR v_invoice.church_id IS DISTINCT FROM v_attempt.church_id
       OR v_invoice.subscription_id IS DISTINCT FROM v_attempt.subscription_id
       OR v_invoice.status NOT IN ('issued', 'overdue') THEN
        RAISE EXCEPTION 'The invoice attached to this checkout is not an open invoice for this church.';
    END IF;

    SELECT p.* INTO v_payment
      FROM public.church_payments p
     WHERE p.id = v_attempt.payment_id;

    IF NOT FOUND
       OR v_payment.invoice_id IS DISTINCT FROM v_invoice.id
       OR v_payment.church_id IS DISTINCT FROM v_attempt.church_id
       OR v_payment.status IS DISTINCT FROM 'pending'
       OR v_payment.provider_order_id IS NOT NULL
       OR v_payment.amount IS DISTINCT FROM v_invoice.total_amount
       OR v_payment.currency IS DISTINCT FROM v_invoice.currency THEN
        RAISE EXCEPTION 'The payment record attached to this checkout does not match the issued invoice.';
    END IF;

    SELECT c.* INTO v_church
      FROM public.churches c
     WHERE c.id = v_attempt.church_id;

    IF NOT FOUND OR v_church.status <> 'approved' THEN
        RAISE EXCEPTION 'The church attached to this subscription invoice is not approved.';
    END IF;

    RETURN jsonb_build_object(
        'state', v_attempt.state,
        'attempt_id', v_attempt.id,
        'lease_id', v_attempt.lease_id,
        'merchant_reference', v_attempt.merchant_reference,
        'invoice_number', v_invoice.invoice_number,
        'amount', v_invoice.total_amount,
        'currency', v_invoice.currency,
        'billing_period_start', v_invoice.billing_period_start,
        'billing_period_end', v_invoice.billing_period_end,
        'payment_id', v_payment.id,
        'church_id', v_attempt.church_id,
        'church_name', v_church.name,
        'country_code', v_church.country_code
    );
END;
$function$;

ALTER FUNCTION public.claim_church_subscription_checkout(uuid, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.claim_church_subscription_checkout(uuid, uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.claim_church_subscription_checkout(uuid, uuid)
    TO service_role;

-- The Super Admin account in the private platform allowlist is the platform
-- billing owner. This read-only RPC shows that owner and the platform's
-- collection route without exposing provider credentials or payout details.
CREATE OR REPLACE FUNCTION public.super_admin_get_subscription_collection_account()
RETURNS TABLE (
    platform_owner_name text,
    platform_owner_email text,
    collection_provider text,
    collection_account_label text,
    settlement_destination_note text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF NOT public.is_super_admin() THEN
        RAISE EXCEPTION 'Access denied: Super Admin privileges required.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT
        COALESCE(NULLIF(p.full_name, ''), 'BelieversMeet Super Admin')::text,
        u.email::text,
        'Pesapal'::text,
        'BelieversMeet Platform Merchant Account'::text,
        'Bank or mobile-money settlement is configured in the BelieversMeet Pesapal merchant profile. It is not taken from a Church Admin account.'::text
      FROM private.platform_admins pa
      JOIN auth.users u ON u.id = pa.user_id
      LEFT JOIN public.profiles p ON p.id = pa.user_id
     WHERE pa.user_id = auth.uid()
     LIMIT 1;
END;
$function$;

ALTER FUNCTION public.super_admin_get_subscription_collection_account() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.super_admin_get_subscription_collection_account()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.super_admin_get_subscription_collection_account()
    TO authenticated;

-- Issue the next invoice at the scheduled billing date. This function is
-- database-scheduler-only and intentionally never submits a payment order.
CREATE OR REPLACE FUNCTION public.issue_due_church_subscription_invoices()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_now timestamptz := clock_timestamp();
    v_subscription record;
    v_price public.subscription_price_catalog%ROWTYPE;
    v_member_count integer;
    v_additional_members integer;
    v_months integer;
    v_base_fee numeric(18,2);
    v_additional_fee numeric(18,2);
    v_additional_amount numeric(18,2);
    v_subtotal numeric(18,2);
    v_discount_pct numeric(5,2);
    v_discount_amount numeric(18,2);
    v_total numeric(18,2);
    v_period_start timestamptz;
    v_period_end timestamptz;
    v_invoice_number text;
    v_invoice public.church_invoices%ROWTYPE;
    v_issued_count integer := 0;
    v_missing_price_count integer := 0;
BEGIN
    FOR v_subscription IN
        SELECT
            s.id AS subscription_id,
            s.church_id,
            s.currency,
            s.billing_interval,
            s.included_members,
            s.grace_period_days,
            s.trial_ends_at,
            s.current_period_end,
            s.next_invoice_at,
            s.is_internal_test,
            c.name AS church_name
        FROM public.church_subscriptions s
        JOIN public.churches c ON c.id = s.church_id
        WHERE c.status = 'approved'
          AND s.status IN ('trial', 'active', 'past_due')
          AND COALESCE(s.is_internal_test, false) IS FALSE
          AND COALESCE(s.next_invoice_at, s.current_period_end, s.trial_ends_at) <= v_now
          AND NOT EXISTS (
              SELECT 1
                FROM public.church_invoices i
               WHERE i.church_id = s.church_id
                 AND i.subscription_id = s.id
                 AND i.status IN ('issued', 'overdue')
          )
        ORDER BY COALESCE(s.next_invoice_at, s.current_period_end, s.trial_ends_at), s.id
        FOR UPDATE OF s SKIP LOCKED
    LOOP
        v_period_start := COALESCE(
            v_subscription.next_invoice_at,
            v_subscription.current_period_end,
            v_subscription.trial_ends_at
        );

        IF v_period_start IS NULL OR v_period_start > v_now THEN
            CONTINUE;
        END IF;

        IF v_subscription.billing_interval NOT IN ('monthly', 'annual') THEN
            CONTINUE;
        END IF;

        SELECT pc.*
          INTO v_price
          FROM public.subscription_price_catalog pc
         WHERE pc.currency = v_subscription.currency
           AND pc.is_enabled IS TRUE;

        IF NOT FOUND THEN
            v_missing_price_count := v_missing_price_count + 1;
            CONTINUE;
        END IF;

        v_months := CASE WHEN v_subscription.billing_interval = 'annual' THEN 12 ELSE 1 END;

        SELECT count(*)::integer
          INTO v_member_count
          FROM public.profiles p
         WHERE p.church_id = v_subscription.church_id
           AND p.role = 'member'
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) IS FALSE;

        v_additional_members := GREATEST(v_member_count - v_subscription.included_members, 0);
        v_base_fee := v_price.monthly_base_fee * v_months;
        v_additional_fee := v_price.monthly_additional_member_fee * v_months;
        v_additional_amount := v_additional_members * v_additional_fee;
        v_subtotal := v_base_fee + v_additional_amount;
        v_discount_pct := CASE WHEN v_subscription.billing_interval = 'annual' THEN 20 ELSE 0 END;

        IF v_subscription.currency = 'UGX' THEN
            v_discount_amount := round(v_subtotal * v_discount_pct / 100);
            v_total := round(v_subtotal - v_discount_amount);
        ELSE
            v_discount_amount := round(v_subtotal * v_discount_pct / 100, 2);
            v_total := round(v_subtotal - v_discount_amount, 2);
        END IF;

        v_period_end := CASE
            WHEN v_subscription.billing_interval = 'annual' THEN v_period_start + interval '1 year'
            ELSE v_period_start + interval '1 month'
        END;

        -- A prior void invoice for this same period remains part of the audit
        -- history. The unique period index prevents a duplicate replacement.
        IF EXISTS (
            SELECT 1
              FROM public.church_invoices i
             WHERE i.church_id = v_subscription.church_id
               AND i.billing_period_start = v_period_start
               AND i.billing_period_end = v_period_end
        ) THEN
            CONTINUE;
        END IF;

        v_invoice_number := 'BM-SUB-' ||
            upper(substr(replace(pg_catalog.gen_random_uuid()::text, '-', ''), 1, 20));

        INSERT INTO public.church_invoices (
            church_id, subscription_id, invoice_number, currency,
            billing_period_start, billing_period_end, member_count,
            included_members, additional_members, base_fee,
            additional_member_fee, additional_members_amount,
            subtotal_amount, discount_percentage, discount_amount,
            total_amount, status, billing_interval
        ) VALUES (
            v_subscription.church_id, v_subscription.subscription_id,
            v_invoice_number, v_subscription.currency,
            v_period_start, v_period_end, v_member_count,
            v_subscription.included_members, v_additional_members,
            v_base_fee, v_additional_fee, v_additional_amount,
            v_subtotal, v_discount_pct, v_discount_amount,
            v_total, 'issued', v_subscription.billing_interval
        )
        RETURNING * INTO v_invoice;

        UPDATE public.church_subscriptions
           SET status = 'past_due',
               updated_at = clock_timestamp()
         WHERE id = v_subscription.subscription_id;

        UPDATE public.churches
           SET subscription_status = 'past_due'
         WHERE id = v_subscription.church_id;

        INSERT INTO public.subscription_events (
            church_id, subscription_id, invoice_id, event_type,
            description, actor_user_id, metadata
        ) VALUES (
            v_subscription.church_id,
            v_subscription.subscription_id,
            v_invoice.id,
            'subscription_invoice_issued',
            'BelieversMeet automatically issued the subscription invoice at the scheduled billing date.',
            NULL,
            jsonb_build_object(
                'invoice_number', v_invoice.invoice_number,
                'billing_interval', v_invoice.billing_interval,
                'billing_period_start', v_invoice.billing_period_start,
                'billing_period_end', v_invoice.billing_period_end,
                'member_count', v_invoice.member_count,
                'currency', v_invoice.currency,
                'total_amount', v_invoice.total_amount,
                'issued_by', 'believersmeet_billing_scheduler'
            )
        );

        INSERT INTO public.notifications (
            user_id, title, message, is_read, type, content,
            actor_id, church_id, link
        )
        SELECT
            pa.user_id,
            'Subscription invoice issued',
            'BelieversMeet automatically issued invoice ' || v_invoice.invoice_number ||
                ' for ' || v_subscription.church_name || ' (' ||
                v_invoice.currency || ' ' || v_invoice.total_amount::text || ').',
            false,
            'subscription_billing',
            'A church subscription invoice is ready for payment.',
            NULL,
            v_subscription.church_id,
            'super-admin.html#super-admin-billing-section'
        FROM private.platform_admins pa
        JOIN public.profiles p ON p.id = pa.user_id
        WHERE p.status = 'active'
          AND COALESCE(p.is_blocked, false) IS FALSE;

        INSERT INTO public.notifications (
            user_id, title, message, is_read, type, content,
            actor_id, church_id, link
        )
        SELECT
            p.id,
            'Church subscription invoice ready',
            'BelieversMeet issued invoice ' || v_invoice.invoice_number ||
                ' for ' || v_invoice.currency || ' ' || v_invoice.total_amount::text ||
                '. Open Subscriptions & Billing to review and pay.',
            false,
            'subscription_billing',
            'A new church subscription invoice is ready for payment.',
            NULL,
            v_subscription.church_id,
            'subscriptions.html'
        FROM public.profiles p
        WHERE p.church_id = v_subscription.church_id
          AND p.role = 'church_admin'
          AND p.status = 'active'
          AND COALESCE(p.is_blocked, false) IS FALSE;

        v_issued_count := v_issued_count + 1;
    END LOOP;

    RETURN jsonb_build_object(
        'issued_count', v_issued_count,
        'missing_enabled_price_count', v_missing_price_count,
        'checked_at', v_now
    );
END;
$function$;

ALTER FUNCTION public.issue_due_church_subscription_invoices() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.issue_due_church_subscription_invoices()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.issue_due_church_subscription_invoices()
    TO postgres;

-- A completed, verified subscription payment creates an in-app receipt for
-- the platform's designated Super Admin account, in the same transaction.
CREATE OR REPLACE FUNCTION private.notify_platform_admin_on_subscription_payment()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_church_name text;
BEGIN
    IF NEW.status IS DISTINCT FROM 'paid' OR OLD.status = 'paid' THEN
        RETURN NEW;
    END IF;

    SELECT c.name
      INTO v_church_name
      FROM public.churches c
     WHERE c.id = NEW.church_id;

    INSERT INTO public.notifications (
        user_id, title, message, is_read, type, content,
        actor_id, church_id, link
    )
    SELECT
        pa.user_id,
        'Subscription payment received',
        'BelieversMeet confirmed ' || NEW.currency || ' ' ||
            NEW.total_amount::text || ' for ' || COALESCE(v_church_name, 'a church') ||
            '. Invoice ' || NEW.invoice_number || ' is paid.',
        false,
        'subscription_payment',
        'A subscription payment was verified directly with Pesapal.',
        NULL,
        NEW.church_id,
        'super-admin.html#super-admin-billing-section'
    FROM private.platform_admins pa
    JOIN public.profiles p ON p.id = pa.user_id
    WHERE p.status = 'active'
      AND COALESCE(p.is_blocked, false) IS FALSE;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.notify_platform_admin_on_subscription_payment() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.notify_platform_admin_on_subscription_payment()
    FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS trg_notify_platform_admin_subscription_payment
    ON public.church_invoices;

CREATE TRIGGER trg_notify_platform_admin_subscription_payment
AFTER UPDATE OF status ON public.church_invoices
FOR EACH ROW
WHEN (OLD.status IS DISTINCT FROM NEW.status AND NEW.status = 'paid')
EXECUTE FUNCTION private.notify_platform_admin_on_subscription_payment();

-- Correct the known self-serve invoice that never reached Pesapal. It was
-- issued before its future billing period and all linked attempts failed
-- before provider submission. Keep the invoice/payment/attempt records and
-- mark the invoice void, with an immutable audit event instead of deleting
-- financial history.
WITH invalid_early_invoices AS (
    SELECT DISTINCT i.id, i.church_id, i.subscription_id, i.invoice_number,
           i.currency, i.total_amount
      FROM public.church_invoices i
      JOIN private.church_subscription_checkout_attempts a
        ON a.invoice_id = i.id
      JOIN public.church_payments cp
        ON cp.id = a.payment_id
     WHERE i.status = 'issued'
       AND i.issued_at < i.billing_period_start
       AND a.state = 'failed'
       AND a.last_error = 'The church billing identity could not be loaded.'
       AND cp.status = 'failed'
       AND cp.provider_order_id IS NULL
       AND cp.provider_transaction_id IS NULL
       AND NOT EXISTS (
           SELECT 1
             FROM private.church_subscription_checkout_attempts active_attempt
            WHERE active_attempt.invoice_id = i.id
              AND active_attempt.state IN ('reserved', 'submitting', 'ready', 'review')
       )
       AND NOT EXISTS (
           SELECT 1 FROM public.church_payments unsettled
            WHERE unsettled.invoice_id = i.id
              AND (
                  unsettled.status IN ('pending', 'completed')
                  OR unsettled.provider_order_id IS NOT NULL
                  OR unsettled.provider_transaction_id IS NOT NULL
              )
       )
),
voided AS (
    UPDATE public.church_invoices i
       SET status = 'void'
      FROM invalid_early_invoices candidate
     WHERE i.id = candidate.id
    RETURNING i.id, i.church_id, i.subscription_id, i.invoice_number,
              i.currency, i.total_amount
)
INSERT INTO public.subscription_events (
    church_id, subscription_id, invoice_id, event_type,
    description, actor_user_id, metadata
)
SELECT
    v.church_id,
    v.subscription_id,
    v.id,
    'subscription_invoice_voided',
    'An invoice generated by the previous self-serve checkout was voided because no Pesapal order was submitted and the billing period had not started.',
    NULL,
    jsonb_build_object(
        'invoice_number', v.invoice_number,
        'currency', v.currency,
        'total_amount', v.total_amount,
        'reason', 'superseded_by_automatic_invoice_issuance',
        'provider_submission', 'not_submitted',
        'preserved_payment_and_attempt_history', true
    )
FROM voided v;

-- One scheduler job handles all approved non-test subscriptions. It issues
-- database invoices only; Church Admins still initiate each actual payment.
SELECT cron.unschedule(jobid)
  FROM cron.job
 WHERE jobname = 'believersmeet-subscription-invoice-issuance';

SELECT cron.schedule(
    'believersmeet-subscription-invoice-issuance',
    '*/15 * * * *',
    'SELECT public.issue_due_church_subscription_invoices();'
);

NOTIFY pgrst, 'reload schema';
COMMIT;
