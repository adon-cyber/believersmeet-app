-- BelieversMeet — multi-month church subscription billing terms
-- Adds 1, 2, 3, 6 and 12 month billing terms to the existing invoice-only
-- subscription flow. The annual 12-month term retains its existing 20% discount;
-- shorter multi-month terms use the saved monthly price multiplied by term length.
-- Preference changes never create invoices or initiate Pesapal checkout.

BEGIN;

DO $preflight$
BEGIN
    IF current_user IS DISTINCT FROM 'postgres' THEN
        RAISE EXCEPTION 'Refusing multi-month subscription migration: expected postgres owner.';
    END IF;
    IF to_regclass('public.church_subscriptions') IS NULL
       OR to_regclass('public.church_invoices') IS NULL
       OR to_regclass('public.subscription_events') IS NULL
       OR to_regclass('public.church_payments') IS NULL
       OR to_regclass('private.church_subscription_checkout_attempts') IS NULL THEN
        RAISE EXCEPTION 'Refusing multi-month subscription migration: required billing tables are missing.';
    END IF;
    IF to_regprocedure('public.set_my_church_subscription_billing_interval(text)') IS NULL
       OR to_regprocedure('public.issue_due_church_subscription_invoices()') IS NULL
       OR to_regprocedure('public.begin_church_subscription_checkout(uuid,text,uuid)') IS NULL
       OR to_regprocedure('public.settle_church_subscription_payment(text,text,text,text,numeric,text)') IS NULL
       OR to_regprocedure('public.get_my_church_subscription_overview()') IS NULL THEN
        RAISE EXCEPTION 'Refusing multi-month subscription migration: required subscription RPCs are missing.';
    END IF;
    IF EXISTS (SELECT 1 FROM public.church_subscriptions WHERE billing_interval NOT IN ('monthly','annual'))
       OR EXISTS (SELECT 1 FROM public.church_invoices WHERE billing_interval NOT IN ('monthly','annual')) THEN
        RAISE EXCEPTION 'Refusing multi-month subscription migration: unexpected existing billing interval requires review.';
    END IF;
END;
$preflight$;

ALTER TABLE public.church_subscriptions
    DROP CONSTRAINT IF EXISTS church_subscriptions_billing_interval_check;
ALTER TABLE public.church_subscriptions
    ADD CONSTRAINT church_subscriptions_billing_interval_check
    CHECK (billing_interval IN ('monthly','two_months','quarterly','six_months','annual'));

ALTER TABLE public.church_invoices
    DROP CONSTRAINT IF EXISTS church_invoices_billing_interval_check;
ALTER TABLE public.church_invoices
    ADD CONSTRAINT church_invoices_billing_interval_check
    CHECK (billing_interval IN ('monthly','two_months','quarterly','six_months','annual'));

ALTER TABLE public.church_invoices
    DROP CONSTRAINT IF EXISTS church_invoices_discount_percentage_check;
ALTER TABLE public.church_invoices
    ADD CONSTRAINT church_invoices_discount_percentage_check
    CHECK (
        (billing_interval = 'annual' AND discount_percentage = 20)
        OR
        (billing_interval IN ('monthly','two_months','quarterly','six_months')
         AND discount_percentage = 0)
    );

CREATE OR REPLACE FUNCTION public.set_my_church_subscription_billing_interval(p_billing_interval text)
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
       OR p_billing_interval NOT IN ('monthly', 'two_months', 'quarterly', 'six_months', 'annual') THEN
        RAISE EXCEPTION 'Choose a billing term of 1, 2, 3, 6 or 12 months.';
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
            'billing_period_months', CASE v_subscription.billing_interval WHEN 'monthly' THEN 1 WHEN 'two_months' THEN 2 WHEN 'quarterly' THEN 3 WHEN 'six_months' THEN 6 WHEN 'annual' THEN 12 END,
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
            'previous_period_months', CASE v_previous_interval WHEN 'monthly' THEN 1 WHEN 'two_months' THEN 2 WHEN 'quarterly' THEN 3 WHEN 'six_months' THEN 6 WHEN 'annual' THEN 12 END,
            'new_interval', p_billing_interval,
            'new_period_months', CASE p_billing_interval WHEN 'monthly' THEN 1 WHEN 'two_months' THEN 2 WHEN 'quarterly' THEN 3 WHEN 'six_months' THEN 6 WHEN 'annual' THEN 12 END,
            'effective_at', clock_timestamp(),
            'applies_to', 'next_automatically_issued_invoice'
        )
    );

    RETURN jsonb_build_object(
        'success', true,
        'billing_interval', p_billing_interval,
        'billing_period_months', CASE p_billing_interval WHEN 'monthly' THEN 1 WHEN 'two_months' THEN 2 WHEN 'quarterly' THEN 3 WHEN 'six_months' THEN 6 WHEN 'annual' THEN 12 END,
        'changed', true,
        'message', 'Billing term saved. BelieversMeet will use it for the next automatically issued invoice.'
    );
END;
$function$;


CREATE OR REPLACE FUNCTION public.issue_due_church_subscription_invoices()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_now timestamptz := clock_timestamp();
    v_subscription record;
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
    v_missing_snapshot_count integer := 0;
BEGIN
    FOR v_subscription IN
        SELECT
            s.id AS subscription_id,
            s.church_id,
            s.currency,
            s.base_fee,
            s.additional_member_fee,
            s.pricing_version,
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

        IF v_subscription.billing_interval NOT IN ('monthly', 'two_months', 'quarterly', 'six_months', 'annual') THEN
            CONTINUE;
        END IF;

        IF v_subscription.base_fee IS NULL
           OR v_subscription.base_fee <= 0
           OR v_subscription.additional_member_fee IS NULL
           OR v_subscription.additional_member_fee < 0
        THEN
            v_missing_snapshot_count := v_missing_snapshot_count + 1;
            CONTINUE;
        END IF;

        v_months := CASE v_subscription.billing_interval
            WHEN 'monthly' THEN 1
            WHEN 'two_months' THEN 2
            WHEN 'quarterly' THEN 3
            WHEN 'six_months' THEN 6
            WHEN 'annual' THEN 12
            ELSE NULL
        END;

        IF v_months IS NULL THEN
            CONTINUE;
        END IF;

        SELECT count(*)::integer
          INTO v_member_count
          FROM public.profiles p
         WHERE p.church_id = v_subscription.church_id
           AND p.role = 'member'
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) IS FALSE;

        v_additional_members := GREATEST(v_member_count - v_subscription.included_members, 0);
        v_base_fee := v_subscription.base_fee * v_months;
        v_additional_fee := v_subscription.additional_member_fee * v_months;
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

        v_period_end := v_period_start + pg_catalog.make_interval(months => v_months);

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
            church_id, subscription_id, invoice_number, currency, pricing_version,
            billing_period_start, billing_period_end, member_count,
            included_members, additional_members, base_fee,
            additional_member_fee, additional_members_amount,
            subtotal_amount, discount_percentage, discount_amount,
            total_amount, status, billing_interval
        ) VALUES (
            v_subscription.church_id, v_subscription.subscription_id,
            v_invoice_number, v_subscription.currency, v_subscription.pricing_version,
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
                'billing_period_months', v_months,
                'billing_period_start', v_invoice.billing_period_start,
                'billing_period_end', v_invoice.billing_period_end,
                'member_count', v_invoice.member_count,
                'currency', v_invoice.currency,
                'pricing_version', v_invoice.pricing_version,
                'total_amount', v_invoice.total_amount,
                'issued_by', 'believersmeet_billing_scheduler',
                'pricing_source', 'subscription_fee_snapshot'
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
        -- Retain the existing response key for callers that already read it.
        'missing_enabled_price_count', v_missing_snapshot_count,
        'missing_price_snapshot_count', v_missing_snapshot_count,
        'checked_at', v_now
    );
END;
$function$;


CREATE OR REPLACE FUNCTION public.begin_church_subscription_checkout(p_request_id uuid, p_billing_interval text, p_invoice_id uuid DEFAULT NULL::uuid)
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

    IF p_billing_interval IS NULL OR p_billing_interval NOT IN ('monthly', 'two_months', 'quarterly', 'six_months', 'annual') THEN
        RAISE EXCEPTION 'Choose the billing term shown on the issued invoice.';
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


CREATE OR REPLACE FUNCTION public.get_my_church_subscription_overview()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_profile public.profiles%ROWTYPE;
    v_church public.churches%ROWTYPE;
    v_subscription public.church_subscriptions%ROWTYPE;
    v_member_count integer := 0;
    v_invoices jsonb := '[]'::jsonb;
    v_payments jsonb := '[]'::jsonb;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    SELECT p.* INTO v_profile
      FROM public.profiles p
     WHERE p.id = v_user_id;

    IF NOT FOUND
       OR v_profile.role <> 'church_admin'
       OR v_profile.status <> 'active'
       OR COALESCE(v_profile.is_blocked, false)
       OR v_profile.church_id IS NULL THEN
        RAISE EXCEPTION 'An active Church Admin account is required.' USING ERRCODE = '42501';
    END IF;

    SELECT c.* INTO v_church
      FROM public.churches c
     WHERE c.id = v_profile.church_id;

    IF NOT FOUND OR v_church.status <> 'approved' THEN
        RAISE EXCEPTION 'Only an approved church can manage its subscription.' USING ERRCODE = '42501';
    END IF;

    SELECT s.* INTO v_subscription
      FROM public.church_subscriptions s
     WHERE s.church_id = v_church.id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The church subscription record is not available. Contact BelieversMeet support.';
    END IF;

    SELECT count(*)::integer INTO v_member_count
      FROM public.profiles p
     WHERE p.church_id = v_church.id
       AND p.role = 'member'
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) IS FALSE;

    SELECT COALESCE(
               jsonb_agg(
                   to_jsonb(x)
                   ORDER BY x.issued_at DESC NULLS LAST, x.created_at DESC
               ),
               '[]'::jsonb
           )
      INTO v_invoices
      FROM (
        SELECT i.id, i.invoice_number, i.currency, i.pricing_version,
               i.billing_interval,
               CASE i.billing_interval WHEN 'monthly' THEN 1 WHEN 'two_months' THEN 2 WHEN 'quarterly' THEN 3 WHEN 'six_months' THEN 6 WHEN 'annual' THEN 12 END AS billing_period_months,
               i.billing_period_start, i.billing_period_end,
               i.member_count, i.included_members, i.additional_members,
               i.subtotal_amount, i.discount_percentage, i.discount_amount,
               i.total_amount, i.status, i.issued_at, i.due_at, i.paid_at,
               i.grace_expires_at, i.created_at
          FROM public.church_invoices i
         WHERE i.church_id = v_church.id
           AND i.subscription_id = v_subscription.id
         ORDER BY i.issued_at DESC NULLS LAST, i.created_at DESC
         LIMIT 20
      ) x;

    SELECT COALESCE(
               jsonb_agg(to_jsonb(x) ORDER BY x.created_at DESC),
               '[]'::jsonb
           )
      INTO v_payments
      FROM (
        SELECT cp.id, cp.invoice_id, i.invoice_number, cp.provider,
               cp.amount, cp.currency, cp.status, cp.payment_method,
               cp.provider_status, cp.verified_at, cp.created_at
          FROM public.church_payments cp
          JOIN public.church_invoices i ON i.id = cp.invoice_id
         WHERE cp.church_id = v_church.id
         ORDER BY cp.created_at DESC
         LIMIT 20
      ) x;

    RETURN jsonb_build_object(
        'church', jsonb_build_object(
            'id', v_church.id,
            'name', v_church.name,
            'status', v_church.status,
            'billing_currency', v_subscription.currency,
            'country_code', v_church.country_code
        ),
        'subscription', jsonb_build_object(
            'id', v_subscription.id,
            'plan_name', v_subscription.plan_name,
            'currency', v_subscription.currency,
            'base_fee', v_subscription.base_fee,
            'included_members', v_subscription.included_members,
            'additional_member_fee', v_subscription.additional_member_fee,
            'pricing_version', v_subscription.pricing_version,
            'billing_interval', v_subscription.billing_interval,
            'billing_period_months', CASE v_subscription.billing_interval WHEN 'monthly' THEN 1 WHEN 'two_months' THEN 2 WHEN 'quarterly' THEN 3 WHEN 'six_months' THEN 6 WHEN 'annual' THEN 12 END,
            'supported_billing_terms', pg_catalog.jsonb_build_array('monthly','two_months','quarterly','six_months','annual'),
            'status', CASE
                WHEN v_subscription.status = 'trial'
                     AND v_subscription.trial_ends_at <= clock_timestamp()
                     AND v_subscription.current_period_start <= clock_timestamp()
                     AND v_subscription.current_period_end > clock_timestamp()
                THEN 'active'
                ELSE v_subscription.status
            END,
            'trial_starts_at', v_subscription.trial_starts_at,
            'trial_ends_at', v_subscription.trial_ends_at,
            'current_period_start', v_subscription.current_period_start,
            'current_period_end', v_subscription.current_period_end,
            'next_invoice_at', v_subscription.next_invoice_at,
            'grace_period_days', v_subscription.grace_period_days
        ),
        'member_count', v_member_count,
        'pricing', jsonb_build_object(
            'currency', v_subscription.currency,
            'monthly_base_fee', v_subscription.base_fee,
            'monthly_additional_member_fee', v_subscription.additional_member_fee,
            'is_enabled', true,
            'included_members', v_subscription.included_members,
            'pricing_version', v_subscription.pricing_version
        ),
        'invoices', v_invoices,
        'payments', v_payments
    );
END;
$function$;


REVOKE ALL ON FUNCTION public.set_my_church_subscription_billing_interval(text)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.set_my_church_subscription_billing_interval(text)
    TO authenticated;

REVOKE ALL ON FUNCTION public.begin_church_subscription_checkout(uuid,text,uuid)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.begin_church_subscription_checkout(uuid,text,uuid)
    TO authenticated;

COMMENT ON FUNCTION public.set_my_church_subscription_billing_interval(text) IS
    'Church Admin may save a 1, 2, 3, 6 or 12 month term for the next automatically issued invoice. Saving never creates an invoice or payment.';

COMMENT ON FUNCTION public.issue_due_church_subscription_invoices() IS
    'Scheduler-only invoice issuer. Bills the saved subscription monthly fee snapshot for 1, 2, 3, 6 or 12 months; only the 12-month annual term receives 20% off.';

COMMIT;
