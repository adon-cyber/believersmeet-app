-- BelieversMeet — Event Ticketing Tranche 2A
-- Authenticated order creation + service-only verified-payment fulfillment.
-- Staging candidate. Do not execute in Production.
-- This migration does NOT call Pesapal and does NOT create accounting journals.

BEGIN
;

DO $preflight$
BEGIN
    IF to_regclass('public.event_ticket_orders') IS NULL
       OR to_regclass('public.events') IS NULL
       OR to_regclass('public.transactions') IS NULL
       OR to_regclass('public.profiles') IS NULL
       OR to_regclass('public.churches') IS NULL THEN
        RAISE EXCEPTION 'Event-ticket Tranche 2A preflight failed: required foundation tables are missing.';
    END IF;

    IF to_regprocedure('public.is_current_user_active()') IS NULL
       OR to_regprocedure('public.can_view_event(uuid)') IS NULL
       OR to_regprocedure('auth.uid()') IS NULL
       OR to_regprocedure('auth.role()') IS NULL THEN
        RAISE EXCEPTION 'Event-ticket Tranche 2A preflight failed: required authentication/visibility helpers are missing.';
    END IF;

    IF to_regprocedure('public.event_ticket_create_order(uuid)') IS NOT NULL
       OR to_regprocedure('public.event_ticket_process_verified_transaction(uuid)') IS NOT NULL
       OR to_regprocedure('public.event_ticket_attach_transaction(uuid,text,text,text,text)') IS NOT NULL
       OR to_regprocedure('public.event_ticket_mark_fulfillment_failed(uuid,text)') IS NOT NULL
       OR EXISTS (
            SELECT 1 FROM information_schema.columns
            WHERE table_schema = 'public' AND table_name = 'event_ticket_orders'
              AND column_name IN ('pesapal_redirect_url', 'pesapal_submission_started_at', 'pesapal_submitted_at')
       ) THEN
        RAISE EXCEPTION 'Event-ticket Tranche 2A objects already exist; refusing to replace them.';
    END IF;

    IF EXISTS (
        SELECT required.column_name
        FROM (VALUES
            ('church_id'), ('event_id'), ('buyer_user_id'), ('merchant_reference'),
            ('transaction_id'), ('amount'), ('currency_code'), ('payment_status'),
            ('ticket_status'), ('expires_at'), ('payment_completed_at'),
            ('ticket_issued_at'), ('ticket_revoked_at'), ('fulfillment_error')
        ) AS required(column_name)
        WHERE NOT EXISTS (
            SELECT 1 FROM information_schema.columns c
            WHERE c.table_schema = 'public'
              AND c.table_name = 'event_ticket_orders'
              AND c.column_name = required.column_name
        )
    ) THEN
        RAISE EXCEPTION 'Event-ticket Tranche 2A preflight failed: event_ticket_orders does not match Tranche 1.';
    END IF;

    IF EXISTS (
        SELECT required.column_name
        FROM (VALUES
            ('church_id'), ('user_id'), ('merchant_reference'), ('amount'),
            ('currency'), ('payment_type'), ('payment_method'), ('status'),
            ('pesapal_tracking_id'), ('pesapal_completed_at'), ('pesapal_reversed_at'),
            ('payer_name'), ('payer_email'), ('payer_phone'), ('payer_country'), ('description')
        ) AS required(column_name)
        WHERE NOT EXISTS (
            SELECT 1 FROM information_schema.columns c
            WHERE c.table_schema = 'public'
              AND c.table_name = 'transactions'
              AND c.column_name = required.column_name
        )
    ) THEN
        RAISE EXCEPTION 'Event-ticket Tranche 2A preflight failed: transactions does not match the audited schema.';
    END IF;

    IF EXISTS (
        SELECT required.column_name
        FROM (VALUES
            ('id'), ('church_id'), ('host_church_id'), ('pricing_type'),
            ('ticket_price'), ('currency_code'), ('event_date')
        ) AS required(column_name)
        WHERE NOT EXISTS (
            SELECT 1 FROM information_schema.columns c
            WHERE c.table_schema = 'public'
              AND c.table_name = 'events'
              AND c.column_name = required.column_name
        )
    ) THEN
        RAISE EXCEPTION 'Event-ticket Tranche 2A preflight failed: events does not match the audited schema.';
    END IF;

    IF EXISTS (
        SELECT required.column_name
        FROM (VALUES
            ('id'), ('status'), ('pesapal_consumer_key'), ('pesapal_consumer_secret')
        ) AS required(column_name)
        WHERE NOT EXISTS (
            SELECT 1 FROM information_schema.columns c
            WHERE c.table_schema = 'public'
              AND c.table_name = 'churches'
              AND c.column_name = required.column_name
        )
    ) THEN
        RAISE EXCEPTION 'Event-ticket Tranche 2A preflight failed: churches does not match the audited Pesapal setup schema.';
    END IF;
END;
$preflight$
;

-- The checkout URL is retained so a member can resume the same pending attempt
-- after a page refresh. The tracking ID remains on transactions.
ALTER TABLE public.event_ticket_orders
    ADD COLUMN pesapal_redirect_url TEXT,
    ADD COLUMN pesapal_submission_started_at TIMESTAMPTZ,
    ADD COLUMN pesapal_submitted_at TIMESTAMPTZ
;

ALTER TABLE public.event_ticket_orders
    ADD CONSTRAINT event_ticket_orders_pesapal_redirect_url_chk
    CHECK (
        pesapal_redirect_url IS NULL
        OR (
            pg_catalog.length(pesapal_redirect_url) <= 2048
            AND pg_catalog.left(pg_catalog.lower(pg_catalog.btrim(pesapal_redirect_url)), 8) = 'https://'
        )
    )
;

COMMENT ON COLUMN public.event_ticket_orders.pesapal_redirect_url IS
    'Validated HTTPS Pesapal redirect URL for resuming the same pending checkout attempt.'
;

COMMENT ON COLUMN public.event_ticket_orders.pesapal_submission_started_at IS
    'Set immediately before submitting the order to Pesapal; prevents a second provider submission after an uncertain network outcome.'
;

COMMENT ON COLUMN public.event_ticket_orders.pesapal_submitted_at IS
    'Timestamp when the checkout endpoint successfully received and saved a Pesapal order response.'
;

-- This authenticated RPC creates an order from the event price, never from a
-- client-supplied amount. Existing unresolved attempts are returned, not duplicated.
CREATE FUNCTION public.event_ticket_create_order(p_event_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_buyer UUID := auth.uid();
    v_event RECORD;
    v_existing RECORD;
    v_order_id UUID;
    v_reference TEXT;
    v_now TIMESTAMPTZ := pg_catalog.clock_timestamp();
    v_event_deadline TIMESTAMPTZ;
BEGIN
    IF v_buyer IS NULL OR NOT public.is_current_user_active() THEN
        RAISE EXCEPTION 'An active, unblocked signed-in member is required to purchase an event ticket.'
            USING ERRCODE = '42501';
    END IF;

    IF p_event_id IS NULL THEN
        RAISE EXCEPTION 'An event is required.' USING ERRCODE = '22023';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_event_id::TEXT || ':' || v_buyer::TEXT, 0)
    );

    SELECT e.id, e.church_id, e.host_church_id, e.pricing_type,
           e.ticket_price, pg_catalog.upper(e.currency_code) AS currency_code,
           e.event_date
      INTO v_event
      FROM public.events e
     WHERE e.id = p_event_id
       AND public.can_view_event(e.id)
     FOR SHARE OF e;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'You are not authorised to purchase a ticket for this event.'
            USING ERRCODE = '42501';
    END IF;

    IF v_event.pricing_type IS DISTINCT FROM 'paid'
       OR v_event.ticket_price IS NULL
       OR v_event.ticket_price <= 0
       OR v_event.ticket_price > 1000000000 THEN
        RAISE EXCEPTION 'Ticket checkout is available only for positively priced paid events.'
            USING ERRCODE = '55000';
    END IF;

    IF v_event.event_date IS NULL THEN
        RAISE EXCEPTION 'This event has no valid event date; ticket checkout cannot proceed.'
            USING ERRCODE = '23514';
    END IF;

    IF v_event.church_id IS NULL THEN
        RAISE EXCEPTION 'This event does not have a configured revenue-recipient church.'
            USING ERRCODE = '23514';
    END IF;

    IF v_event.host_church_id IS NOT NULL
       AND v_event.host_church_id IS DISTINCT FROM v_event.church_id THEN
        RAISE EXCEPTION 'Ticket checkout is disabled because the event host and revenue-recipient church differ.'
            USING ERRCODE = '23514';
    END IF;

    IF v_event.currency_code IS NULL
       OR v_event.currency_code NOT IN ('UGX', 'USD') THEN
        RAISE EXCEPTION 'Event ticket checkout currently supports UGX and USD only.'
            USING ERRCODE = '22023';
    END IF;

    IF (v_event.currency_code = 'UGX'
        AND v_event.ticket_price <> pg_catalog.trunc(v_event.ticket_price))
       OR (v_event.currency_code = 'USD'
        AND v_event.ticket_price <> pg_catalog.round(v_event.ticket_price, 2)) THEN
        RAISE EXCEPTION 'The event ticket price exceeds the supported currency precision.'
            USING ERRCODE = '23514';
    END IF;

    -- Match the registration cutoff rule: registration closes at midnight UTC
    -- immediately after the event's UTC calendar day.
    v_event_deadline :=
        (((v_event.event_date AT TIME ZONE 'UTC')::DATE + 1)::TIMESTAMP AT TIME ZONE 'UTC');
    IF v_now >= v_event_deadline THEN
        RAISE EXCEPTION 'Ticket checkout is closed because this event has ended.'
            USING ERRCODE = '55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.churches c
        WHERE c.id = v_event.church_id
          AND pg_catalog.lower(COALESCE(c.status, '')) = 'approved'
          AND NULLIF(pg_catalog.btrim(c.pesapal_consumer_key), '') IS NOT NULL
          AND NULLIF(pg_catalog.btrim(c.pesapal_consumer_secret), '') IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'The event church is not approved or has not completed Pesapal setup.'
            USING ERRCODE = '55000';
    END IF;

    -- Never release an expired PENDING attempt based only on its local TTL.
    -- Its Pesapal state must first be verified by the server. Reuse the same
    -- order when safe; this avoids issuing duplicate provider payment requests.
    SELECT o.id, o.church_id, o.event_id, o.buyer_user_id,
           o.merchant_reference, o.transaction_id, o.amount, o.currency_code,
           o.payment_status, o.ticket_status, o.expires_at,
           o.pesapal_redirect_url, o.pesapal_submitted_at
      INTO v_existing
      FROM public.event_ticket_orders o
     WHERE o.event_id = p_event_id
       AND o.buyer_user_id = v_buyer
       AND o.payment_status IN ('PENDING', 'COMPLETED')
     ORDER BY o.created_at DESC
     LIMIT 1
     FOR UPDATE;

    IF FOUND THEN
        IF v_existing.payment_status = 'PENDING'
           AND v_existing.transaction_id IS NULL THEN
            UPDATE public.event_ticket_orders o
               SET expires_at = v_now + INTERVAL '30 minutes'
             WHERE o.id = v_existing.id;
            SELECT o.expires_at INTO v_existing.expires_at
              FROM public.event_ticket_orders o WHERE o.id = v_existing.id;
        END IF;

        RETURN pg_catalog.jsonb_build_object(
            'order_id', v_existing.id,
            'merchant_reference', v_existing.merchant_reference,
            'church_id', v_existing.church_id,
            'event_id', v_existing.event_id,
            'amount', v_existing.amount,
            'currency_code', v_existing.currency_code,
            'payment_status', v_existing.payment_status,
            'ticket_status', v_existing.ticket_status,
            'transaction_id', v_existing.transaction_id,
            'expires_at', v_existing.expires_at,
            'pesapal_redirect_url', v_existing.pesapal_redirect_url,
            'existing_order', TRUE,
            'already_issued', (v_existing.ticket_status = 'ISSUED')
        );
    END IF;

    v_order_id := gen_random_uuid();
    v_reference := 'BM-TICKET-' || gen_random_uuid()::TEXT;

    INSERT INTO public.event_ticket_orders (
        id, church_id, event_id, buyer_user_id,
        merchant_reference, amount, currency_code
    ) VALUES (
        v_order_id, v_event.church_id, v_event.id, v_buyer,
        v_reference, v_event.ticket_price, v_event.currency_code
    );

    RETURN pg_catalog.jsonb_build_object(
        'order_id', v_order_id,
        'merchant_reference', v_reference,
        'church_id', v_event.church_id,
        'event_id', v_event.id,
        'amount', v_event.ticket_price,
        'currency_code', v_event.currency_code,
        'payment_status', 'PENDING',
        'ticket_status', 'NOT_ISSUED',
        'transaction_id', NULL,
        'expires_at', v_now + INTERVAL '30 minutes',
        'pesapal_redirect_url', NULL,
        'existing_order', FALSE,
        'already_issued', FALSE
    );
END;
$function$
;

REVOKE ALL ON FUNCTION public.event_ticket_create_order(UUID) FROM PUBLIC, anon
;

GRANT EXECUTE ON FUNCTION public.event_ticket_create_order(UUID) TO authenticated
;

-- Attach exactly one server-created transaction to an order. The service role
-- can call this only after it has authenticated the member and matched the order
-- owner. The order lock makes parallel checkout requests idempotent.
CREATE FUNCTION public.event_ticket_attach_transaction(
    p_order_id UUID,
    p_payer_name TEXT,
    p_payer_email TEXT,
    p_payer_phone TEXT,
    p_payer_country TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_role TEXT := COALESCE(
        auth.role(),
        pg_catalog.current_setting('request.jwt.claim.role', TRUE),
        ''
    );
    v_order RECORD;
    v_transaction_id UUID;
    v_name TEXT := pg_catalog.regexp_replace(pg_catalog.btrim(COALESCE(p_payer_name, '')), '[[:space:]]+', ' ', 'g');
    v_email TEXT := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_payer_email, '')));
    v_phone TEXT := pg_catalog.btrim(COALESCE(p_payer_phone, ''));
    v_country TEXT := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_payer_country, '')));
    v_digits TEXT;
    v_description TEXT;
BEGIN
    IF v_role IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Only the trusted server checkout integration may attach ticket payment transactions.'
            USING ERRCODE = '42501';
    END IF;

    IF p_order_id IS NULL THEN
        RAISE EXCEPTION 'A ticket order ID is required.' USING ERRCODE = '22023';
    END IF;

    SELECT o.id, o.church_id, o.event_id, o.buyer_user_id,
           o.merchant_reference, o.transaction_id, o.amount, o.currency_code,
           o.payment_status, e.title
      INTO v_order
      FROM public.event_ticket_orders o
      JOIN public.events e ON e.id = o.event_id
     WHERE o.id = p_order_id
     FOR UPDATE OF o;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The event-ticket order was not found.' USING ERRCODE = 'P0002';
    END IF;

    IF v_order.transaction_id IS NOT NULL THEN
        RETURN pg_catalog.jsonb_build_object(
            'order_id', v_order.id,
            'transaction_id', v_order.transaction_id,
            'merchant_reference', v_order.merchant_reference,
            'amount', v_order.amount,
            'currency', v_order.currency_code,
            'existing_transaction', TRUE
        );
    END IF;

    IF v_order.payment_status IS DISTINCT FROM 'PENDING' THEN
        RAISE EXCEPTION 'Only a pending ticket order without a transaction can be attached.'
            USING ERRCODE = '55000';
    END IF;

    IF pg_catalog.length(v_name) NOT BETWEEN 2 AND 100 THEN
        RAISE EXCEPTION 'Enter a payer name between 2 and 100 characters.' USING ERRCODE = '22023';
    END IF;
    IF pg_catalog.length(v_email) > 254
       OR v_email !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$' THEN
        RAISE EXCEPTION 'Enter a valid payer email address.' USING ERRCODE = '22023';
    END IF;
    IF pg_catalog.length(v_phone) > 20
       OR v_phone !~ '^[+0-9[:space:]().-]+$' THEN
        RAISE EXCEPTION 'Enter a valid payer phone number.' USING ERRCODE = '22023';
    END IF;
    v_digits := pg_catalog.regexp_replace(v_phone, '[^0-9]', '', 'g');
    IF pg_catalog.length(v_digits) NOT BETWEEN 7 AND 15 THEN
        RAISE EXCEPTION 'Payer phone number must contain between 7 and 15 digits.' USING ERRCODE = '22023';
    END IF;
    IF v_country NOT IN (
        'UG', 'US', 'GB', 'CA', 'AU', 'DE', 'FR', 'NL', 'IE',
        'ZA', 'KE', 'TZ', 'RW', 'NG', 'GH'
    ) THEN
        RAISE EXCEPTION 'Choose a supported payer country.' USING ERRCODE = '22023';
    END IF;
    IF v_order.amount > 1000000000 THEN
        RAISE EXCEPTION 'The event ticket amount exceeds the currently supported Pesapal checkout limit.'
            USING ERRCODE = '22023';
    END IF;

    v_description := pg_catalog.left(
        'BelieversMeet Event Ticket - ' || COALESCE(v_order.title, 'Event'),
        100
    );

    INSERT INTO public.transactions (
        user_id, church_id, merchant_reference, amount, currency,
        payment_type, payment_method, status, payer_name, payer_email,
        payer_phone, payer_country, description
    ) VALUES (
        v_order.buyer_user_id, v_order.church_id, v_order.merchant_reference,
        v_order.amount, v_order.currency_code, 'event_ticket', 'pesapal', 'PENDING',
        v_name, v_email, v_phone, v_country, v_description
    )
    RETURNING id INTO v_transaction_id;

    UPDATE public.event_ticket_orders o
       SET transaction_id = v_transaction_id
     WHERE o.id = v_order.id;

    RETURN pg_catalog.jsonb_build_object(
        'order_id', v_order.id,
        'transaction_id', v_transaction_id,
        'merchant_reference', v_order.merchant_reference,
        'amount', v_order.amount,
        'currency', v_order.currency_code,
        'existing_transaction', FALSE
    );
END;
$function$
;

REVOKE ALL ON FUNCTION public.event_ticket_attach_transaction(UUID, TEXT, TEXT, TEXT, TEXT) FROM PUBLIC, anon, authenticated
;

GRANT EXECUTE ON FUNCTION public.event_ticket_attach_transaction(UUID, TEXT, TEXT, TEXT, TEXT) TO service_role
;

-- Idempotent payment-to-ticket fulfillment. The only accepted source of truth
-- is the already-saved transaction row updated by verified Pesapal server code.
CREATE FUNCTION public.event_ticket_process_verified_transaction(p_transaction_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_role TEXT := COALESCE(
        auth.role(),
        pg_catalog.current_setting('request.jwt.claim.role', TRUE),
        ''
    );
    v_transaction RECORD;
    v_order RECORD;
    v_now TIMESTAMPTZ := pg_catalog.clock_timestamp();
BEGIN
    IF v_role IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Only the trusted server payment integration may fulfill event tickets.'
            USING ERRCODE = '42501';
    END IF;

    IF p_transaction_id IS NULL THEN
        RAISE EXCEPTION 'A payment transaction ID is required.' USING ERRCODE = '22023';
    END IF;

    SELECT t.id, t.church_id, t.user_id, t.merchant_reference,
           t.amount, pg_catalog.upper(COALESCE(t.currency, 'UGX')) AS currency,
           t.payment_type, t.payment_method, t.status,
           t.pesapal_completed_at, t.pesapal_reversed_at
      INTO v_transaction
      FROM public.transactions t
     WHERE t.id = p_transaction_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The payment transaction was not found.' USING ERRCODE = 'P0002';
    END IF;

    IF v_transaction.payment_type IS DISTINCT FROM 'event_ticket'
       OR pg_catalog.lower(COALESCE(v_transaction.payment_method, '')) IS DISTINCT FROM 'pesapal'
       OR v_transaction.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}$' THEN
        RAISE EXCEPTION 'The transaction is not a valid Pesapal event-ticket payment.'
            USING ERRCODE = '23514';
    END IF;

    IF v_transaction.status NOT IN ('COMPLETED', 'FAILED', 'REVERSED') THEN
        RAISE EXCEPTION 'Only verified COMPLETED, FAILED or REVERSED transactions can change ticket status.'
            USING ERRCODE = '55000';
    END IF;

    SELECT o.id, o.church_id, o.event_id, o.buyer_user_id,
           o.merchant_reference, o.transaction_id, o.amount,
           o.currency_code, o.payment_status, o.ticket_status,
           o.payment_completed_at, o.ticket_issued_at, o.ticket_revoked_at
      INTO v_order
      FROM public.event_ticket_orders o
     WHERE o.transaction_id = p_transaction_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'No event-ticket order is linked to this payment transaction.'
            USING ERRCODE = '23503';
    END IF;

    IF v_order.church_id IS DISTINCT FROM v_transaction.church_id
       OR v_order.buyer_user_id IS DISTINCT FROM v_transaction.user_id
       OR v_order.merchant_reference IS DISTINCT FROM v_transaction.merchant_reference
       OR v_order.amount IS DISTINCT FROM v_transaction.amount
       OR v_order.currency_code IS DISTINCT FROM v_transaction.currency THEN
        RAISE EXCEPTION 'The event-ticket order does not match the verified payment transaction.'
            USING ERRCODE = '23514';
    END IF;

    IF v_transaction.status = 'FAILED' THEN
        IF v_order.payment_status IN ('COMPLETED', 'REVERSED', 'REFUNDED')
           OR v_order.ticket_status IN ('ISSUED', 'REVOKED') THEN
            RAISE EXCEPTION 'A terminal ticket order cannot be downgraded to a failed payment.'
                USING ERRCODE = '55000';
        END IF;

        UPDATE public.event_ticket_orders o
           SET payment_status = 'FAILED',
               payment_failure_reason = 'Pesapal verified that the payment failed or was invalid.',
               fulfillment_error = NULL
         WHERE o.id = v_order.id;

        RETURN pg_catalog.jsonb_build_object(
            'order_id', v_order.id,
            'transaction_id', p_transaction_id,
            'payment_status', 'FAILED',
            'ticket_status', v_order.ticket_status,
            'idempotent_replay', FALSE
        );
    END IF;

    IF v_transaction.status = 'COMPLETED' THEN
        IF v_order.payment_status IN ('REVERSED', 'REFUNDED')
           OR v_order.ticket_status = 'REVOKED' THEN
            RAISE EXCEPTION 'A reversed or revoked ticket order cannot be reactivated by a completion notification.'
                USING ERRCODE = '55000';
        END IF;

        IF v_order.payment_status = 'COMPLETED'
           AND v_order.ticket_status = 'ISSUED' THEN
            RETURN pg_catalog.jsonb_build_object(
                'order_id', v_order.id,
                'transaction_id', p_transaction_id,
                'payment_status', 'COMPLETED',
                'ticket_status', 'ISSUED',
                'idempotent_replay', TRUE
            );
        END IF;

        UPDATE public.event_ticket_orders o
           SET payment_status = 'COMPLETED',
               payment_completed_at = COALESCE(
                   o.payment_completed_at,
                   v_transaction.pesapal_completed_at,
                   v_now
               ),
               ticket_status = 'ISSUED',
               ticket_issued_at = COALESCE(o.ticket_issued_at, v_now),
               ticket_revoked_at = NULL,
               fulfillment_error = NULL,
               payment_failure_reason = NULL
         WHERE o.id = v_order.id;

        RETURN pg_catalog.jsonb_build_object(
            'order_id', v_order.id,
            'transaction_id', p_transaction_id,
            'payment_status', 'COMPLETED',
            'ticket_status', 'ISSUED',
            'idempotent_replay', FALSE
        );
    END IF;

    -- A verified reversal revokes the ticket, even if the notification arrives
    -- before fulfillment. The order and transaction remain in the audit trail.
    IF v_order.payment_status = 'REVERSED'
       AND v_order.ticket_status = 'REVOKED' THEN
        RETURN pg_catalog.jsonb_build_object(
            'order_id', v_order.id,
            'transaction_id', p_transaction_id,
            'payment_status', 'REVERSED',
            'ticket_status', 'REVOKED',
            'idempotent_replay', TRUE
        );
    END IF;

    UPDATE public.event_ticket_orders o
       SET payment_status = 'REVERSED',
           ticket_status = 'REVOKED',
           ticket_revoked_at = COALESCE(o.ticket_revoked_at, v_now),
           fulfillment_error = NULL
     WHERE o.id = v_order.id;

    RETURN pg_catalog.jsonb_build_object(
        'order_id', v_order.id,
        'transaction_id', p_transaction_id,
        'payment_status', 'REVERSED',
        'ticket_status', 'REVOKED',
        'idempotent_replay', FALSE
    );
END;
$function$
;

REVOKE ALL ON FUNCTION public.event_ticket_process_verified_transaction(UUID) FROM PUBLIC, anon, authenticated
;

GRANT EXECUTE ON FUNCTION public.event_ticket_process_verified_transaction(UUID) TO service_role
;

-- Preserve COMPLETED payment status when ticket fulfillment fails. The caller
-- supplies a bounded diagnostic, never a payment status or ticket status.
CREATE FUNCTION public.event_ticket_mark_fulfillment_failed(
    p_transaction_id UUID,
    p_error TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_role TEXT := COALESCE(
        auth.role(),
        pg_catalog.current_setting('request.jwt.claim.role', TRUE),
        ''
    );
    v_transaction_status TEXT;
    v_order RECORD;
    v_message TEXT;
BEGIN
    IF v_role IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Only the trusted server payment integration may record ticket-fulfillment failure.'
            USING ERRCODE = '42501';
    END IF;

    IF p_transaction_id IS NULL THEN
        RAISE EXCEPTION 'A payment transaction ID is required.' USING ERRCODE = '22023';
    END IF;

    v_message := pg_catalog.left(
        COALESCE(NULLIF(pg_catalog.btrim(p_error), ''), 'Ticket fulfillment requires manual review.'),
        1000
    );

    SELECT t.status INTO v_transaction_status
      FROM public.transactions t
     WHERE t.id = p_transaction_id
       AND t.payment_type = 'event_ticket'
       AND pg_catalog.lower(COALESCE(t.payment_method, '')) = 'pesapal'
     FOR UPDATE;

    IF NOT FOUND OR v_transaction_status <> 'COMPLETED' THEN
        RAISE EXCEPTION 'Only a verified completed event-ticket payment can be marked as fulfillment failed.'
            USING ERRCODE = '55000';
    END IF;

    SELECT o.id, o.payment_status, o.ticket_status
      INTO v_order
      FROM public.event_ticket_orders o
     WHERE o.transaction_id = p_transaction_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'No event-ticket order is linked to this payment transaction.' USING ERRCODE = '23503';
    END IF;

    IF v_order.ticket_status = 'ISSUED' THEN
        RETURN pg_catalog.jsonb_build_object(
            'order_id', v_order.id,
            'payment_status', v_order.payment_status,
            'ticket_status', v_order.ticket_status,
            'already_issued', TRUE
        );
    END IF;

    IF v_order.payment_status IN ('REVERSED', 'REFUNDED')
       OR v_order.ticket_status = 'REVOKED' THEN
        RAISE EXCEPTION 'A reversed or revoked ticket cannot be marked as a fulfillment failure.'
            USING ERRCODE = '55000';
    END IF;

    UPDATE public.event_ticket_orders o
       SET payment_status = 'COMPLETED',
           payment_completed_at = COALESCE(
               o.payment_completed_at,
               (SELECT t.pesapal_completed_at FROM public.transactions t WHERE t.id = p_transaction_id),
               pg_catalog.clock_timestamp()
           ),
           ticket_status = 'FULFILLMENT_FAILED',
           fulfillment_error = v_message
     WHERE o.id = v_order.id;

    RETURN pg_catalog.jsonb_build_object(
        'order_id', v_order.id,
        'payment_status', 'COMPLETED',
        'ticket_status', 'FULFILLMENT_FAILED',
        'already_issued', FALSE
    );
END;
$function$
;

REVOKE ALL ON FUNCTION public.event_ticket_mark_fulfillment_failed(UUID, TEXT) FROM PUBLIC, anon, authenticated
;

GRANT EXECUTE ON FUNCTION public.event_ticket_mark_fulfillment_failed(UUID, TEXT) TO service_role
;

COMMIT
;
