-- Align subscription settlement with verified reversal handling.
-- This additive migration repairs databases where the earlier timestamp-alignment
-- migration was already applied and replaced the safer reversal-aware function.
-- A provider reversal is recorded for manual Finance review; it never silently
-- downgrades the verified receipt or automatically suspends subscription access.

BEGIN;

CREATE OR REPLACE FUNCTION public.settle_church_subscription_payment(
    p_merchant_reference text,
    p_tracking_id text,
    p_provider_status text,
    p_provider_transaction_id text,
    p_amount numeric,
    p_currency text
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
    v_subscription public.church_subscriptions%ROWTYPE;
    v_status text := upper(btrim(COALESCE(p_provider_status, '')));
    v_transaction_id text := nullif(btrim(COALESCE(p_provider_transaction_id, '')), '');
BEGIN
    IF COALESCE(auth.role(), '') <> 'service_role' THEN
        RAISE EXCEPTION 'Service role required.' USING ERRCODE = '42501';
    END IF;
    IF p_merchant_reference IS NULL OR p_tracking_id IS NULL
       OR length(p_tracking_id) < 8 OR length(p_tracking_id) > 120 THEN
        RAISE EXCEPTION 'Verified Pesapal identifiers are required.';
    END IF;

    SELECT * INTO v_attempt
      FROM private.church_subscription_checkout_attempts a
     WHERE a.merchant_reference = p_merchant_reference
     FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Subscription payment reference not found.'; END IF;

    SELECT * INTO v_invoice FROM public.church_invoices WHERE id = v_attempt.invoice_id FOR UPDATE;
    SELECT * INTO v_payment FROM public.church_payments WHERE id = v_attempt.payment_id FOR UPDATE;
    SELECT * INTO v_subscription FROM public.church_subscriptions WHERE id = v_attempt.subscription_id FOR UPDATE;

    IF v_attempt.provider_tracking_id IS NOT NULL AND v_attempt.provider_tracking_id <> p_tracking_id THEN
        RAISE EXCEPTION 'Pesapal tracking ID does not match the subscription attempt.';
    END IF;

    IF v_attempt.provider_tracking_id IS NULL THEN
        UPDATE private.church_subscription_checkout_attempts
           SET provider_tracking_id = p_tracking_id,
               updated_at = clock_timestamp()
         WHERE id = v_attempt.id;
        UPDATE public.church_payments
           SET provider_order_id = p_tracking_id,
               updated_at = clock_timestamp()
         WHERE id = v_payment.id
           AND provider_order_id IS NULL;
    END IF;

    -- A verified reversal is more important than the local completed state.
    -- Do not let the completed-payment idempotency shortcut hide a later Pesapal
    -- reversal. Keep subscription access unchanged pending independent review.
    IF v_status = 'REVERSED' THEN
        IF p_amount IS NULL OR p_currency IS NULL THEN
            RAISE EXCEPTION 'Pesapal amount and currency are required for a terminal payment status.';
        END IF;
        IF p_amount IS NOT NULL AND
           (v_invoice.total_amount <> p_amount OR v_payment.amount <> p_amount) THEN
            RAISE EXCEPTION 'Pesapal amount does not match the saved subscription invoice.';
        END IF;
        IF p_currency IS NOT NULL AND
           (upper(v_invoice.currency) <> upper(p_currency) OR upper(v_payment.currency) <> upper(p_currency)) THEN
            RAISE EXCEPTION 'Pesapal currency does not match the saved subscription invoice.';
        END IF;

        IF v_attempt.state = 'review'
           AND v_attempt.last_error = 'Pesapal returned REVERSED; subscription access was not changed.' THEN
            RETURN jsonb_build_object('state', 'review', 'idempotent', true,
                                      'payment_status', 'reversed',
                                      'message', 'The provider reversal is recorded for manual review. Subscription access has not been changed.');
        END IF;

        UPDATE public.church_payments
           SET provider_status = 'REVERSED',
               updated_at = clock_timestamp()
         WHERE id = v_payment.id;

        UPDATE private.church_subscription_checkout_attempts
           SET state = 'review',
               last_error = 'Pesapal returned REVERSED; subscription access was not changed.',
               updated_at = clock_timestamp()
         WHERE id = v_attempt.id;

        INSERT INTO public.subscription_events (
            church_id, subscription_id, invoice_id, event_type,
            description, actor_user_id, metadata
        ) VALUES (
            v_attempt.church_id, v_attempt.subscription_id, v_attempt.invoice_id,
            'subscription_payment_review',
            'Pesapal reported a reversal for a previously completed subscription payment. Access was left unchanged pending independent review.',
            NULL,
            jsonb_build_object(
                'merchant_reference', p_merchant_reference,
                'provider_tracking_id', p_tracking_id,
                'provider_transaction_id', COALESCE(v_transaction_id, p_tracking_id),
                'provider_status', 'REVERSED',
                'payment_record_status', v_payment.status,
                'subscription_access_changed', false
            )
        );

        RETURN jsonb_build_object(
            'state', 'review',
            'payment_status', 'reversed',
            'message', 'Pesapal reported a reversal. The payment is flagged for manual review; subscription access has not been changed.'
        );
    END IF;

    -- A previously flagged reversal must stay in review if a stale completion
    -- notification arrives after it. Only a separate review workflow may resolve it.
    IF v_attempt.state = 'review'
       AND v_attempt.last_error = 'Pesapal returned REVERSED; subscription access was not changed.' THEN
        RETURN jsonb_build_object('state', 'review', 'idempotent', true,
                                  'payment_status', 'reversed',
                                  'message', 'The provider reversal remains under manual review.');
    END IF;

    IF v_attempt.state = 'completed' OR v_payment.status = 'completed' THEN
        RETURN jsonb_build_object('state', 'completed', 'idempotent', true,
                                  'invoice_id', v_invoice.id,
                                  'current_period_end', v_subscription.current_period_end);
    END IF;

    IF v_status = 'PENDING' THEN
        -- A pending provider reply cannot clear a payment already classified
        -- as failed or a checkout that requires manual review.
        IF v_attempt.state = 'review' THEN
            RETURN jsonb_build_object(
                'state', 'review',
                'payment_status', 'review',
                'idempotent', true,
                'message', 'This checkout remains under manual review. A pending provider response does not clear that review. Contact BelieversMeet Support before trying again.'
            );
        END IF;

        IF v_attempt.state = 'failed' OR v_payment.status = 'failed' THEN
            RETURN jsonb_build_object(
                'state', 'failed',
                'payment_status', 'failed',
                'idempotent', true,
                'message', 'This subscription checkout is already recorded as failed. A later pending response did not reopen it. Return to Subscription History to retry the issued invoice; do not submit another payment for this checkout.'
            );
        END IF;

        RETURN jsonb_build_object('state', v_attempt.state, 'payment_status', 'pending',
                                  'message', 'Pesapal is still processing this payment.');
    END IF;

    IF p_amount IS NOT NULL AND
       (v_invoice.total_amount <> p_amount OR v_payment.amount <> p_amount) THEN
        RAISE EXCEPTION 'Pesapal amount does not match the saved subscription invoice.';
    END IF;
    IF p_currency IS NOT NULL AND
       (upper(v_invoice.currency) <> upper(p_currency) OR upper(v_payment.currency) <> upper(p_currency)) THEN
        RAISE EXCEPTION 'Pesapal currency does not match the saved subscription invoice.';
    END IF;
    IF v_status IN ('COMPLETED', 'FAILED') AND (p_amount IS NULL OR p_currency IS NULL) THEN
        RAISE EXCEPTION 'Pesapal amount and currency are required for a terminal payment status.';
    END IF;

    IF v_status = 'INVALID' THEN
        IF v_attempt.state = 'review'
           AND v_attempt.last_error = 'Pesapal returned INVALID; subscription access was not changed.' THEN
            RETURN jsonb_build_object('state', 'review', 'idempotent', true,
                                      'payment_status', 'invalid');
        END IF;
        UPDATE private.church_subscription_checkout_attempts
           SET state = 'review',
               last_error = 'Pesapal returned INVALID; subscription access was not changed.',
               updated_at = clock_timestamp()
         WHERE id = v_attempt.id;
        INSERT INTO public.subscription_events (
            church_id, subscription_id, invoice_id, event_type,
            description, actor_user_id, metadata
        ) VALUES (
            v_attempt.church_id, v_attempt.subscription_id, v_attempt.invoice_id,
            'subscription_payment_review',
            'Pesapal payment requires manual review.',
            NULL,
            jsonb_build_object('merchant_reference', p_merchant_reference,
                               'provider_tracking_id', p_tracking_id,
                               'provider_status', v_status)
        );
        RETURN jsonb_build_object('state', 'review', 'payment_status', 'invalid',
                                  'message', 'Payment requires review. Subscription access has not been changed.');
    ELSIF v_status = 'FAILED' THEN
        IF v_attempt.state = 'failed' AND v_payment.status = 'failed' THEN
            RETURN jsonb_build_object('state', 'failed', 'idempotent', true,
                                      'payment_status', 'failed');
        END IF;
        UPDATE public.church_payments
           SET status = 'failed', provider_status = v_status, updated_at = clock_timestamp()
         WHERE id = v_payment.id AND status = 'pending';
        UPDATE private.church_subscription_checkout_attempts
           SET state = 'failed', last_error = 'Pesapal confirmed that the payment failed.',
               updated_at = clock_timestamp()
         WHERE id = v_attempt.id;
        INSERT INTO public.subscription_events (
            church_id, subscription_id, invoice_id, event_type,
            description, actor_user_id, metadata
        ) VALUES (
            v_attempt.church_id, v_attempt.subscription_id, v_attempt.invoice_id,
            'subscription_payment_failed', 'Pesapal confirmed a failed subscription payment.',
            NULL, jsonb_build_object('merchant_reference', p_merchant_reference,
                                     'provider_tracking_id', p_tracking_id,
                                     'provider_status', v_status)
        );
        RETURN jsonb_build_object('state', 'failed', 'payment_status', 'failed',
                                  'message', 'Payment failed. The current subscription period was not changed.');
    ELSIF v_status <> 'COMPLETED' THEN
        RAISE EXCEPTION 'Unrecognized Pesapal subscription payment status.';
    END IF;

    IF v_attempt.state NOT IN ('ready', 'submitting', 'review') THEN
        RAISE EXCEPTION 'Subscription checkout attempt is not in a payable state.';
    END IF;

    UPDATE public.church_payments
       SET status = 'completed',
           provider_order_id = p_tracking_id,
           provider_transaction_id = COALESCE(v_transaction_id, p_tracking_id),
           provider_status = v_status,
           verified_at = statement_timestamp(),
           updated_at = clock_timestamp()
     WHERE id = v_payment.id
       AND status = 'pending';

    -- The immutable invoice trigger validates the matching completed payment
    -- and stamps paid_at. The invoice is the authoritative period/price snapshot.
    UPDATE public.church_invoices
       SET status = 'paid'
     WHERE id = v_invoice.id
       AND status IN ('issued', 'overdue');

    SELECT * INTO v_subscription
      FROM public.church_subscriptions
     WHERE id = v_attempt.subscription_id
     FOR UPDATE;

    UPDATE public.church_subscriptions
       SET status = CASE
               WHEN status = 'trial' AND trial_ends_at > clock_timestamp() THEN 'trial'
               ELSE 'active'
           END,
           billing_interval = v_invoice.billing_interval,
           current_period_start = CASE
               WHEN current_period_start IS NULL OR status IN ('trial', 'past_due', 'suspended', 'cancelled')
               THEN v_invoice.billing_period_start
               ELSE current_period_start
           END,
           current_period_end = GREATEST(COALESCE(current_period_end, '-infinity'::timestamptz),
                                         v_invoice.billing_period_end),
           next_invoice_at = GREATEST(COALESCE(current_period_end, '-infinity'::timestamptz),
                                      v_invoice.billing_period_end),
           updated_at = clock_timestamp()
     WHERE id = v_subscription.id;

    UPDATE public.churches
       SET subscription_status = CASE
               WHEN v_subscription.status = 'trial' AND v_subscription.trial_ends_at > clock_timestamp() THEN 'trial'
               ELSE 'active'
           END
     WHERE id = v_attempt.church_id;

    UPDATE private.church_subscription_checkout_attempts
       SET state = 'completed', last_error = NULL, updated_at = clock_timestamp()
     WHERE id = v_attempt.id;

    INSERT INTO public.subscription_events (
        church_id, subscription_id, invoice_id, event_type,
        description, actor_user_id, metadata
    ) VALUES (
        v_attempt.church_id, v_attempt.subscription_id, v_attempt.invoice_id,
        'subscription_payment_completed',
        'Subscription invoice paid after server-verified Pesapal payment.',
        v_attempt.created_by,
        jsonb_build_object(
            'merchant_reference', p_merchant_reference,
            'provider_tracking_id', p_tracking_id,
            'provider_transaction_id', COALESCE(v_transaction_id, p_tracking_id),
            'amount', v_invoice.total_amount,
            'currency', v_invoice.currency,
            'billing_interval', v_invoice.billing_interval,
            'billing_period_start', v_invoice.billing_period_start,
            'billing_period_end', v_invoice.billing_period_end
        )
    );

    RETURN jsonb_build_object('state', 'completed', 'payment_status', 'completed',
                              'invoice_id', v_invoice.id,
                              'current_period_end', v_invoice.billing_period_end,
                              'message', 'Subscription payment verified and period updated.');
END;
$function$;

ALTER FUNCTION public.settle_church_subscription_payment(text, text, text, text, numeric, text)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.settle_church_subscription_payment(text, text, text, text, numeric, text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.settle_church_subscription_payment(text, text, text, text, numeric, text)
    TO service_role;

COMMIT;
