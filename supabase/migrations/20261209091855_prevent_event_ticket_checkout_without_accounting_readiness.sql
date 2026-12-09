-- Prevent a Paid ticket order from reaching Pesapal unless its deferred-revenue
-- accounting path is ready for the event currency and current church-local date.
-- The verified-payment accounting routine remains authoritative and repeats its
-- checks against the actual provider-confirmed payment date.

BEGIN;

CREATE OR REPLACE FUNCTION public.accounting_event_ticket_checkout_is_ready(
    p_church_id UUID,
    p_source_currency TEXT,
    p_source_amount NUMERIC
)
RETURNS BOOLEAN
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_settings RECORD;
    v_mapping RECORD;
    v_source_currency TEXT := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_source_currency, '')));
    v_functional_currency TEXT;
    v_business_date DATE;
    v_source_scale SMALLINT;
    v_functional_scale SMALLINT;
    v_rate NUMERIC(20, 10) := 1;
    v_rate_id UUID;
    v_functional_amount NUMERIC;
BEGIN
    IF p_church_id IS NULL
       OR v_source_currency !~ '^[A-Z]{3}$'
       OR p_source_amount IS NULL
       OR p_source_amount <= 0
       OR p_source_amount > 1000000000
       OR p_source_amount::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
        RETURN FALSE;
    END IF;

    SELECT s.functional_currency, s.timezone_name, s.setup_completed_at
      INTO v_settings
      FROM public.accounting_settings AS s
     WHERE s.church_id = p_church_id
     FOR SHARE;

    IF NOT FOUND
       OR v_settings.setup_completed_at IS NULL
       OR v_settings.functional_currency NOT IN ('UGX', 'USD')
       OR NULLIF(pg_catalog.btrim(v_settings.timezone_name), '') IS NULL THEN
        RETURN FALSE;
    END IF;

    v_functional_currency := pg_catalog.upper(v_settings.functional_currency);
    v_business_date := (
        pg_catalog.clock_timestamp() AT TIME ZONE v_settings.timezone_name
    )::DATE;

    v_source_scale := public.accounting_currency_minor_unit(v_source_currency);
    v_functional_scale := public.accounting_currency_minor_unit(v_functional_currency);

    IF v_source_scale IS NULL OR v_source_scale < 0 OR v_source_scale > 4
       OR v_functional_scale IS NULL OR v_functional_scale < 0 OR v_functional_scale > 4
       OR p_source_amount <> pg_catalog.round(p_source_amount, v_source_scale) THEN
        RETURN FALSE;
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.accounting_church_currencies AS cc
         WHERE cc.church_id = p_church_id
           AND cc.currency_code = v_source_currency
           AND cc.is_enabled IS TRUE
    ) OR NOT EXISTS (
        SELECT 1
          FROM public.accounting_church_currencies AS cc
         WHERE cc.church_id = p_church_id
           AND cc.currency_code = v_functional_currency
           AND cc.is_enabled IS TRUE
    ) THEN
        RETURN FALSE;
    END IF;

    IF v_source_currency <> v_functional_currency THEN
        SELECT r.rate_id, r.rate_value
          INTO v_rate_id, v_rate
          FROM public.accounting_select_approved_exchange_rate(
              p_church_id,
              v_source_currency,
              v_functional_currency,
              v_business_date,
              'spot'
          ) AS r;

        IF NOT FOUND
           OR v_rate IS NULL
           OR v_rate <= 0
           OR v_rate::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
            RETURN FALSE;
        END IF;
    END IF;

    v_functional_amount := pg_catalog.round(
        p_source_amount * v_rate,
        v_functional_scale
    );

    IF v_functional_amount IS NULL
       OR v_functional_amount <= 0
       OR v_functional_amount::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
        RETURN FALSE;
    END IF;

    SELECT m.*
      INTO v_mapping
      FROM public.accounting_event_ticket_mappings AS m
     WHERE m.church_id = p_church_id
       AND m.is_active IS TRUE
     FOR SHARE;

    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    -- The eventual deferred-revenue journal must belong to exactly one open
    -- period on the church-local business date; preflight this before payment.
    IF (
        SELECT pg_catalog.count(*)
          FROM public.accounting_periods AS p
         WHERE p.church_id = p_church_id
           AND p.status = 'open'
           AND p.start_date <= v_business_date
           AND p.end_date >= v_business_date
    ) <> 1 THEN
        RETURN FALSE;
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.accounting_accounts AS a
         WHERE a.church_id = p_church_id
           AND a.id = v_mapping.clearing_account_id
           AND a.account_type = 'asset'
           AND a.normal_balance = 'debit'
           AND a.currency_code = v_functional_currency
           AND a.is_active IS TRUE
           AND a.allow_direct_posting IS TRUE
    ) OR NOT EXISTS (
        SELECT 1
          FROM public.accounting_accounts AS a
         WHERE a.church_id = p_church_id
           AND a.id = v_mapping.deferred_revenue_account_id
           AND a.account_type = 'liability'
           AND a.normal_balance = 'credit'
           AND a.currency_code = v_functional_currency
           AND a.is_active IS TRUE
           AND a.allow_direct_posting IS TRUE
    ) OR NOT EXISTS (
        SELECT 1
          FROM public.accounting_accounts AS a
         WHERE a.church_id = p_church_id
           AND a.id = v_mapping.ticket_income_account_id
           AND a.account_type = 'income'
           AND a.normal_balance = 'credit'
           AND a.currency_code = v_functional_currency
           AND a.is_active IS TRUE
           AND a.allow_direct_posting IS TRUE
    ) OR NOT EXISTS (
        SELECT 1
          FROM public.accounting_funds AS f
         WHERE f.church_id = p_church_id
           AND f.id = v_mapping.fund_id
           AND f.is_active IS TRUE
    ) OR (
        v_mapping.department_id IS NOT NULL
        AND NOT EXISTS (
            SELECT 1
              FROM public.accounting_departments AS d
             WHERE d.church_id = p_church_id
               AND d.id = v_mapping.department_id
               AND d.is_active IS TRUE
        )
    ) THEN
        RETURN FALSE;
    END IF;

    RETURN TRUE;
EXCEPTION
    -- Missing configuration, stale schema, invalid timezone, or any other
    -- preflight failure must block payment rather than become an unaccounted sale.
    WHEN OTHERS THEN
        RETURN FALSE;
END;
$function$;

REVOKE ALL ON FUNCTION public.accounting_event_ticket_checkout_is_ready(UUID, TEXT, NUMERIC)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.accounting_event_ticket_checkout_is_ready(UUID, TEXT, NUMERIC)
    TO service_role;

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

    -- Fail closed before creating a new payable order when deferred-revenue
    -- accounting cannot process this event currency on today's church-local date.
    -- The API repeats this check immediately before attaching a transaction or
    -- contacting Pesapal, so stale pending orders cannot bypass the guard.
    IF NOT public.accounting_event_ticket_checkout_is_ready(
        v_event.church_id,
        v_event.currency_code,
        v_event.ticket_price
    ) THEN
        RAISE EXCEPTION
            'EVENT_TICKET_ACCOUNTING_NOT_READY: The receiving church deferred-revenue accounting is not ready for this currency and business date. No payment has been submitted. Contact the church Finance Officer.'
            USING ERRCODE = '55000';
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


COMMENT ON FUNCTION public.accounting_event_ticket_checkout_is_ready(UUID, TEXT, NUMERIC)
IS 'Read-only fail-closed preflight for event ticket deferred-revenue accounting on the church-local current date. Does not create payment or ledger records.';

COMMIT;
