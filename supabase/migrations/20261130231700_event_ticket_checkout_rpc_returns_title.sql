CREATE OR REPLACE FUNCTION public.event_ticket_create_order(p_event_id uuid)
 RETURNS jsonb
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
    v_minor_unit SMALLINT;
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
           e.event_date, e.title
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

    IF v_event.currency_code IS NULL OR v_event.currency_code !~ '^[A-Z]{3}$' THEN
        RAISE EXCEPTION 'The event ticket currency is missing or invalid.'
            USING ERRCODE = '22023';
    END IF;

    v_minor_unit := public.accounting_currency_minor_unit(v_event.currency_code);

    IF NOT EXISTS (
        SELECT 1
          FROM public.accounting_church_currencies cc
         WHERE cc.church_id = v_event.church_id
           AND cc.currency_code = v_event.currency_code
           AND cc.is_enabled IS TRUE
    ) THEN
        RAISE EXCEPTION 'The event currency is not enabled for the receiving church.'
            USING ERRCODE = '22023';
    END IF;

    IF v_minor_unit IS NULL OR v_minor_unit < 0 OR v_minor_unit > 4
       OR v_event.ticket_price <> pg_catalog.round(v_event.ticket_price, v_minor_unit) THEN
        RAISE EXCEPTION 'The event ticket price exceeds the ISO currency precision.'
            USING ERRCODE = '23514';
    END IF;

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

    SELECT o.id, o.church_id, o.event_id, o.buyer_user_id,
           o.merchant_reference, o.transaction_id, o.amount, o.currency_code,
           o.currency_minor_unit_exponent,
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
            'event_title', v_event.title,
            'amount', v_existing.amount,
            'currency_code', v_existing.currency_code,
            'currency_minor_unit_exponent', v_existing.currency_minor_unit_exponent,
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
        merchant_reference, amount, currency_code, currency_minor_unit_exponent
    ) VALUES (
        v_order_id, v_event.church_id, v_event.id, v_buyer,
        v_reference, v_event.ticket_price, v_event.currency_code, v_minor_unit
    );

    RETURN pg_catalog.jsonb_build_object(
        'order_id', v_order_id,
        'merchant_reference', v_reference,
        'church_id', v_event.church_id,
        'event_id', v_event.id,
        'event_title', v_event.title,
        'amount', v_event.ticket_price,
        'currency_code', v_event.currency_code,
        'currency_minor_unit_exponent', v_minor_unit,
        'payment_status', 'PENDING',
        'ticket_status', 'NOT_ISSUED',
        'transaction_id', NULL,
        'expires_at', v_now + INTERVAL '30 minutes',
        'pesapal_redirect_url', NULL,
        'existing_order', FALSE,
        'already_issued', FALSE
    );
END;
$function$;
