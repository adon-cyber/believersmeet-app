BEGIN;

CREATE SCHEMA IF NOT EXISTS private;

-- Preserve the existing authenticated USAGE grant on private. Staging uses
-- narrowly granted private helpers directly from RLS and Storage policies.
-- The new ledger remains inaccessible through its own table-level privileges.
REVOKE ALL ON SCHEMA private
FROM PUBLIC, anon;

CREATE TABLE IF NOT EXISTS private.donation_checkout_attempts (
    request_id uuid PRIMARY KEY,
    request_fingerprint text NOT NULL,
    merchant_reference text NOT NULL UNIQUE,
    state text NOT NULL DEFAULT 'RESERVED',
    lease_id uuid,
    lease_expires_at timestamptz,
    pesapal_tracking_id text,
    redirect_url text,
    last_error text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),

    CONSTRAINT donation_checkout_attempts_fingerprint_check
        CHECK (request_fingerprint ~ '^[0-9a-f]{64}$'),

    CONSTRAINT donation_checkout_attempts_reference_check
        CHECK (merchant_reference ~* '^BM-GIVE-[0-9a-f-]{36}$'),

    CONSTRAINT donation_checkout_attempts_state_check
        CHECK (state IN (
            'RESERVED',
            'SUBMITTING',
            'SUBMITTED',
            'AMBIGUOUS',
            'FAILED_BEFORE_SUBMISSION'
        )),

    CONSTRAINT donation_checkout_attempts_lease_check
        CHECK (
            (state IN ('RESERVED', 'SUBMITTING') AND lease_id IS NOT NULL)
            OR state NOT IN ('RESERVED', 'SUBMITTING')
        ),

    CONSTRAINT donation_checkout_attempts_submitted_data_check
        CHECK (
            state <> 'SUBMITTED'
            OR (
                pesapal_tracking_id IS NOT NULL
                AND redirect_url IS NOT NULL
            )
        )
);

ALTER TABLE private.donation_checkout_attempts ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE private.donation_checkout_attempts
FROM PUBLIC, anon, authenticated, service_role;

CREATE INDEX IF NOT EXISTS
    idx_donation_checkout_attempts_created_at
ON private.donation_checkout_attempts (created_at DESC);

CREATE INDEX IF NOT EXISTS
    idx_donation_checkout_attempts_state_updated_at
ON private.donation_checkout_attempts (state, updated_at);

CREATE OR REPLACE FUNCTION public.begin_donation_checkout_attempt(
    p_request_id uuid,
    p_lease_id uuid,
    p_request_fingerprint text,
    p_merchant_reference text,
    p_user_id uuid,
    p_church_id uuid,
    p_amount numeric,
    p_currency text,
    p_payment_type text,
    p_payer_name text,
    p_payer_email text,
    p_payer_phone text,
    p_payer_country text,
    p_description text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_inserted_request_id uuid;
    v_is_new boolean := false;
    v_attempt private.donation_checkout_attempts%ROWTYPE;
    v_transaction_id public.transactions.id%TYPE;
    v_transaction_status text;
    v_transaction_tracking_id text;
BEGIN
    IF p_request_id IS NULL
       OR p_lease_id IS NULL
       OR p_request_fingerprint IS NULL
       OR p_request_fingerprint !~ '^[0-9a-f]{64}$'
       OR p_merchant_reference IS NULL
       OR p_merchant_reference !~* '^BM-GIVE-[0-9a-f-]{36}$'
       OR p_church_id IS NULL
       OR p_amount IS NULL
       OR p_amount <= 0
       OR p_amount > 1000000000
       OR p_currency IS NULL
       OR p_currency NOT IN ('UGX', 'USD')
       OR (p_currency = 'UGX' AND p_amount <> pg_catalog.trunc(p_amount))
       OR (p_currency = 'USD' AND p_amount <> pg_catalog.round(p_amount, 2))
       OR p_payment_type IS NULL
       OR p_payment_type NOT IN (
           'Tithes',
           'Offerings',
           'Building Fund',
           'Missions & Outreach',
           'Special Seed'
       )
       OR p_payer_name IS NULL
       OR pg_catalog.length(pg_catalog.btrim(p_payer_name)) < 2
       OR p_payer_email IS NULL
       OR p_payer_phone IS NULL
       OR p_payer_country IS NULL
       OR p_payer_country !~ '^[A-Z]{2}$'
       OR p_description IS NULL
    THEN
        RAISE EXCEPTION 'Invalid donation checkout attempt details.';
    END IF;

    -- A short-lived RESERVED lease is proof that provider submission has not
    -- started. A retry can claim an expired reservation without duplicating
    -- an order because the prior lease owner must still pass the mark RPC.
    INSERT INTO private.donation_checkout_attempts (
        request_id,
        request_fingerprint,
        merchant_reference,
        state,
        lease_id,
        lease_expires_at
    )
    VALUES (
        p_request_id,
        p_request_fingerprint,
        p_merchant_reference,
        'RESERVED',
        p_lease_id,
        pg_catalog.now() + interval '2 minutes'
    )
    ON CONFLICT (request_id) DO NOTHING
    RETURNING request_id INTO v_inserted_request_id;

    v_is_new := FOUND;

    SELECT *
    INTO v_attempt
    FROM private.donation_checkout_attempts
    WHERE request_id = p_request_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Donation checkout attempt could not be reserved.';
    END IF;

    IF v_attempt.request_fingerprint <> p_request_fingerprint THEN
        RETURN pg_catalog.jsonb_build_object(
            'state', 'CONFLICT',
            'retry_allowed', false
        );
    END IF;

    IF v_is_new THEN
        INSERT INTO public.transactions (
            user_id,
            church_id,
            merchant_reference,
            amount,
            currency,
            payment_type,
            payment_method,
            status,
            payer_name,
            payer_email,
            payer_phone,
            payer_country,
            description
        )
        VALUES (
            p_user_id,
            p_church_id,
            v_attempt.merchant_reference,
            p_amount,
            p_currency,
            p_payment_type,
            'pesapal',
            'PENDING',
            p_payer_name,
            p_payer_email,
            p_payer_phone,
            p_payer_country,
            p_description
        )
        RETURNING id INTO v_transaction_id;

        RETURN pg_catalog.jsonb_build_object(
            'state', 'SUBMIT',
            'merchant_reference', v_attempt.merchant_reference,
            'transaction_id', v_transaction_id,
            'lease_id', v_attempt.lease_id
        );
    END IF;

    SELECT id, status, pesapal_tracking_id
    INTO v_transaction_id, v_transaction_status, v_transaction_tracking_id
    FROM public.transactions
    WHERE merchant_reference = v_attempt.merchant_reference
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Donation transaction for the reserved attempt was not found.';
    END IF;

    -- A transaction can become terminal through an IPN or status verification
    -- before the browser retries. Never send a completed/reversed/failed gift
    -- back to a reusable payment URL.
    IF v_attempt.state <> 'FAILED_BEFORE_SUBMISSION'
       AND v_transaction_status IN ('COMPLETED', 'FAILED', 'REVERSED')
    THEN
        RETURN pg_catalog.jsonb_build_object(
            'state', 'TERMINAL',
            'merchant_reference', v_attempt.merchant_reference,
            'order_tracking_id', v_transaction_tracking_id,
            'status', v_transaction_status
        );
    END IF;

    IF v_attempt.state = 'SUBMITTED' THEN
        IF v_transaction_status = 'PENDING'
           AND v_attempt.redirect_url IS NOT NULL
           AND v_attempt.pesapal_tracking_id IS NOT NULL
           AND v_transaction_tracking_id = v_attempt.pesapal_tracking_id
        THEN
            RETURN pg_catalog.jsonb_build_object(
                'state', 'SUBMITTED',
                'merchant_reference', v_attempt.merchant_reference,
                'redirect_url', v_attempt.redirect_url,
                'order_tracking_id', v_attempt.pesapal_tracking_id
            );
        END IF;

        IF v_transaction_tracking_id IS NOT NULL THEN
            RETURN pg_catalog.jsonb_build_object(
                'state', 'VERIFY',
                'merchant_reference', v_attempt.merchant_reference,
                'order_tracking_id', v_transaction_tracking_id,
                'status', v_transaction_status
            );
        END IF;

        RETURN pg_catalog.jsonb_build_object(
            'state', 'PENDING',
            'merchant_reference', v_attempt.merchant_reference,
            'retry_allowed', false
        );
    END IF;

    IF v_attempt.state IN ('SUBMITTING', 'AMBIGUOUS') THEN
        IF v_transaction_tracking_id IS NOT NULL THEN
            RETURN pg_catalog.jsonb_build_object(
                'state', 'VERIFY',
                'merchant_reference', v_attempt.merchant_reference,
                'order_tracking_id', v_transaction_tracking_id,
                'status', v_transaction_status
            );
        END IF;

        RETURN pg_catalog.jsonb_build_object(
            'state', 'PENDING',
            'merchant_reference', v_attempt.merchant_reference,
            'retry_allowed', false
        );
    END IF;

    IF v_attempt.state = 'RESERVED' THEN
        IF v_transaction_status <> 'PENDING' THEN
            RETURN pg_catalog.jsonb_build_object(
                'state', 'TERMINAL',
                'merchant_reference', v_attempt.merchant_reference,
                'order_tracking_id', v_transaction_tracking_id,
                'status', v_transaction_status
            );
        END IF;

        IF v_attempt.lease_expires_at IS NOT NULL
           AND v_attempt.lease_expires_at > pg_catalog.now()
        THEN
            RETURN pg_catalog.jsonb_build_object(
                'state', 'RESERVED',
                'merchant_reference', v_attempt.merchant_reference,
                'retry_allowed', false
            );
        END IF;

        UPDATE private.donation_checkout_attempts
        SET
            lease_id = p_lease_id,
            lease_expires_at = pg_catalog.now() + interval '2 minutes',
            updated_at = pg_catalog.now()
        WHERE request_id = p_request_id;

        RETURN pg_catalog.jsonb_build_object(
            'state', 'SUBMIT',
            'merchant_reference', v_attempt.merchant_reference,
            'transaction_id', v_transaction_id,
            'lease_id', p_lease_id
        );
    END IF;

    IF v_attempt.state = 'FAILED_BEFORE_SUBMISSION' THEN
        IF v_transaction_status <> 'FAILED' OR v_transaction_tracking_id IS NOT NULL THEN
            RAISE EXCEPTION
                'Previously failed donation is not in a safe state for retry.';
        END IF;

        -- Preserve the original FAILED transaction as an immutable payment-attempt
        -- record. The accounting trigger intentionally blocks Pesapal
        -- FAILED -> PENDING transitions, so a safe retry receives a new
        -- merchant reference and a new transaction row.
        IF p_merchant_reference = v_attempt.merchant_reference THEN
            RAISE EXCEPTION
                'A fresh merchant reference is required for a safe donation retry.';
        END IF;

        UPDATE private.donation_checkout_attempts
        SET
            merchant_reference = p_merchant_reference,
            state = 'RESERVED',
            lease_id = p_lease_id,
            lease_expires_at = pg_catalog.now() + interval '2 minutes',
            pesapal_tracking_id = NULL,
            redirect_url = NULL,
            last_error = NULL,
            updated_at = pg_catalog.now()
        WHERE request_id = p_request_id;

        INSERT INTO public.transactions (
            user_id, church_id, merchant_reference, amount, currency,
            payment_type, payment_method, status, payer_name, payer_email,
            payer_phone, payer_country, description
        )
        VALUES (
            p_user_id, p_church_id, p_merchant_reference, p_amount, p_currency,
            p_payment_type, 'pesapal', 'PENDING', p_payer_name, p_payer_email,
            p_payer_phone, p_payer_country, p_description
        )
        RETURNING id INTO v_transaction_id;

        RETURN pg_catalog.jsonb_build_object(
            'state', 'SUBMIT',
            'merchant_reference', p_merchant_reference,
            'transaction_id', v_transaction_id,
            'lease_id', p_lease_id
        );
    END IF;

    RAISE EXCEPTION 'Donation checkout attempt has an unsupported state.';
END;
$function$;

CREATE OR REPLACE FUNCTION public.mark_donation_checkout_submitting(
    p_request_id uuid,
    p_merchant_reference text,
    p_lease_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_attempt private.donation_checkout_attempts%ROWTYPE;
BEGIN
    IF p_request_id IS NULL
       OR p_merchant_reference IS NULL
       OR p_lease_id IS NULL
    THEN
        RAISE EXCEPTION 'Donation checkout submission identifiers are required.';
    END IF;

    SELECT *
    INTO v_attempt
    FROM private.donation_checkout_attempts
    WHERE request_id = p_request_id
      AND merchant_reference = p_merchant_reference
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Donation checkout reservation was not found.';
    END IF;

    -- Make the transition idempotent for the same server request. A different
    -- lease owner can never turn the reservation into a second provider order.
    IF v_attempt.state = 'SUBMITTING'
       AND v_attempt.lease_id = p_lease_id
    THEN
        RETURN pg_catalog.jsonb_build_object('state', 'SUBMITTING');
    END IF;

    IF v_attempt.state <> 'RESERVED'
       OR v_attempt.lease_id <> p_lease_id
       OR v_attempt.lease_expires_at IS NULL
       OR v_attempt.lease_expires_at <= pg_catalog.now()
    THEN
        RETURN pg_catalog.jsonb_build_object(
            'state', 'LEASE_LOST',
            'retry_allowed', false
        );
    END IF;

    UPDATE private.donation_checkout_attempts
    SET
        state = 'SUBMITTING',
        lease_expires_at = NULL,
        updated_at = pg_catalog.now()
    WHERE request_id = p_request_id
      AND merchant_reference = p_merchant_reference
      AND state = 'RESERVED'
      AND lease_id = p_lease_id;

    IF NOT FOUND THEN
        RETURN pg_catalog.jsonb_build_object(
            'state', 'LEASE_LOST',
            'retry_allowed', false
        );
    END IF;

    RETURN pg_catalog.jsonb_build_object('state', 'SUBMITTING');
END;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_donation_checkout_attempt(
    p_request_id uuid,
    p_merchant_reference text,
    p_lease_id uuid,
    p_tracking_id text,
    p_redirect_url text,
    p_ambiguous boolean,
    p_error text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_attempt private.donation_checkout_attempts%ROWTYPE;
BEGIN
    IF p_request_id IS NULL
       OR p_merchant_reference IS NULL
       OR p_lease_id IS NULL
    THEN
        RAISE EXCEPTION 'Donation checkout attempt identifiers are required.';
    END IF;

    SELECT *
    INTO v_attempt
    FROM private.donation_checkout_attempts
    WHERE request_id = p_request_id
      AND merchant_reference = p_merchant_reference
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Donation checkout attempt was not found.';
    END IF;

    IF v_attempt.state = 'SUBMITTED' THEN
        RETURN pg_catalog.jsonb_build_object(
            'state', 'SUBMITTED',
            'merchant_reference', v_attempt.merchant_reference
        );
    END IF;

    IF p_tracking_id IS NOT NULL OR p_redirect_url IS NOT NULL THEN
        IF p_tracking_id IS NULL
           OR p_redirect_url IS NULL
           OR v_attempt.state <> 'SUBMITTING'
           OR v_attempt.lease_id <> p_lease_id
        THEN
            RAISE EXCEPTION 'Submitted Pesapal order does not match the active reservation.';
        END IF;

        UPDATE public.transactions
        SET
            pesapal_tracking_id = p_tracking_id,
            updated_at = pg_catalog.now()
        WHERE merchant_reference = p_merchant_reference
          AND status IN ('PENDING', 'COMPLETED', 'FAILED', 'REVERSED')
          AND (
              pesapal_tracking_id IS NULL
              OR pesapal_tracking_id = p_tracking_id
          );

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Donation tracking ID could not be safely saved.';
        END IF;

        UPDATE private.donation_checkout_attempts
        SET
            state = 'SUBMITTED',
            pesapal_tracking_id = p_tracking_id,
            redirect_url = p_redirect_url,
            lease_expires_at = NULL,
            last_error = NULL,
            updated_at = pg_catalog.now()
        WHERE request_id = p_request_id;

        RETURN pg_catalog.jsonb_build_object(
            'state', 'SUBMITTED',
            'merchant_reference', p_merchant_reference
        );
    END IF;

    IF p_ambiguous IS TRUE THEN
        IF v_attempt.state <> 'SUBMITTING'
           OR v_attempt.lease_id <> p_lease_id
        THEN
            RAISE EXCEPTION 'Only the active submitting request can be marked ambiguous.';
        END IF;

        UPDATE private.donation_checkout_attempts
        SET
            state = 'AMBIGUOUS',
            lease_expires_at = NULL,
            last_error = pg_catalog.left(
                COALESCE(p_error, 'Pesapal submission outcome needs reconciliation.'),
                500
            ),
            updated_at = pg_catalog.now()
        WHERE request_id = p_request_id;

        RETURN pg_catalog.jsonb_build_object(
            'state', 'AMBIGUOUS',
            'merchant_reference', p_merchant_reference
        );
    END IF;

    -- A known pre-submission failure is safe only while the caller still owns
    -- a RESERVED lease. Requiring PENDING prevents a terminal payment from
    -- being relabelled as safely retryable.
    IF v_attempt.state <> 'RESERVED'
       OR v_attempt.lease_id <> p_lease_id
    THEN
        RAISE EXCEPTION 'The reservation is no longer owned by this pre-submission request.';
    END IF;

    UPDATE public.transactions
    SET
        status = 'FAILED',
        updated_at = pg_catalog.now()
    WHERE merchant_reference = p_merchant_reference
      AND status = 'PENDING'
      AND pesapal_tracking_id IS NULL;

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'Donation transaction was not in the expected PENDING state during safe finalization.';
    END IF;

    UPDATE private.donation_checkout_attempts
    SET
        state = 'FAILED_BEFORE_SUBMISSION',
        lease_id = NULL,
        lease_expires_at = NULL,
        last_error = pg_catalog.left(
            COALESCE(p_error, 'Checkout failed before Pesapal submission.'),
            500
        ),
        updated_at = pg_catalog.now()
    WHERE request_id = p_request_id;

    RETURN pg_catalog.jsonb_build_object(
        'state', 'FAILED_BEFORE_SUBMISSION',
        'merchant_reference', p_merchant_reference,
        'retry_allowed', true
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.begin_donation_checkout_attempt(
    uuid, uuid, text, text, uuid, uuid, numeric, text, text, text, text, text, text, text
) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.begin_donation_checkout_attempt(
    uuid, uuid, text, text, uuid, uuid, numeric, text, text, text, text, text, text, text
) TO service_role;

REVOKE ALL ON FUNCTION public.mark_donation_checkout_submitting(
    uuid, text, uuid
) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.mark_donation_checkout_submitting(
    uuid, text, uuid
) TO service_role;

REVOKE ALL ON FUNCTION public.finalize_donation_checkout_attempt(
    uuid, text, uuid, text, text, boolean, text
) FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.finalize_donation_checkout_attempt(
    uuid, text, uuid, text, text, boolean, text
) TO service_role;

COMMENT ON TABLE private.donation_checkout_attempts IS
'Private idempotency ledger for donation checkout. Browser roles have no access.';

COMMENT ON FUNCTION public.begin_donation_checkout_attempt(
    uuid, uuid, text, text, uuid, uuid, numeric, text, text, text, text, text, text, text
) IS
'Atomically reserves a donation request with a short-lived lease before provider submission.';

COMMENT ON FUNCTION public.mark_donation_checkout_submitting(
    uuid, text, uuid
) IS
'Moves a live reservation lease to SUBMITTING immediately before contacting Pesapal.';

COMMENT ON FUNCTION public.finalize_donation_checkout_attempt(
    uuid, text, uuid, text, text, boolean, text
) IS
'Finalizes a donation checkout as submitted, ambiguous, or safely failed before Pesapal submission.';

COMMIT;
