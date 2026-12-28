-- Close event-ticket fulfilment and check-in at the scheduled event end in Africa/Kampala.
-- Free coupons retain their existing calendar-day expiry; already-recorded check-ins
-- remain readable. Verified payment records are never reversed or deleted by this guard.

BEGIN;
DO $preflight$
BEGIN
    IF current_user <> 'postgres'
       OR to_regprocedure('public.event_ticket_process_verified_transaction(uuid)') IS NULL
       OR to_regprocedure('public.event_ticket_check_in(uuid,text)') IS NULL
       OR to_regclass('public.event_ticket_orders') IS NULL
       OR to_regclass('public.events') IS NULL
       OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='events' AND column_name='event_end_time')
       OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='events' AND column_name='event_date') THEN
        RAISE EXCEPTION 'Event ticket event-end admission guard preflight failed; reviewed functions/tables/date fields are required and installer must be postgres.';
    END IF;
END;
$preflight$;

CREATE OR REPLACE FUNCTION private.event_ticket_admission_end_at(
    p_event_date timestamptz,
    p_event_end_time time without time zone
)
RETURNS timestamptz
LANGUAGE sql
IMMUTABLE
SET search_path TO ''
AS $function$
    SELECT CASE
        WHEN p_event_date IS NULL THEN NULL::timestamptz
        WHEN p_event_end_time IS NOT NULL THEN
            (((p_event_date AT TIME ZONE 'Africa/Kampala')::date + p_event_end_time) AT TIME ZONE 'Africa/Kampala')
        ELSE
            ((((p_event_date AT TIME ZONE 'Africa/Kampala')::date + 1)::timestamp) AT TIME ZONE 'Africa/Kampala')
    END;
$function$;

ALTER FUNCTION private.event_ticket_admission_end_at(timestamptz,time without time zone) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.event_ticket_admission_end_at(timestamptz,time without time zone)
    FROM PUBLIC, anon, authenticated, service_role;


CREATE OR REPLACE FUNCTION public.event_ticket_process_verified_transaction(p_transaction_id UUID)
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
    v_sync_result JSONB;
    v_error TEXT;
    v_sqlstate TEXT;
    v_was_issued BOOLEAN := FALSE;
    v_cleanup_error TEXT;
    v_already_reversed BOOLEAN := FALSE;
    v_event_end_at TIMESTAMPTZ;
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
           o.payment_completed_at, o.ticket_issued_at, o.ticket_revoked_at,
           e.event_date, e.event_end_time
      INTO v_order
      FROM public.event_ticket_orders o
      JOIN public.events e ON e.id = o.event_id
     WHERE o.transaction_id = p_transaction_id
     FOR UPDATE OF o;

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

        v_was_issued := v_order.payment_status = 'COMPLETED'
                        AND v_order.ticket_status = 'ISSUED';

        -- Preserve already-issued passes on duplicate callbacks, but do not
        -- create a new admission after the event end in Africa/Kampala time.
        v_event_end_at := private.event_ticket_admission_end_at(v_order.event_date, v_order.event_end_time);
        IF NOT v_was_issued
           AND (v_event_end_at IS NULL OR pg_catalog.clock_timestamp() >= v_event_end_at) THEN
            UPDATE public.event_ticket_orders o
               SET payment_status = 'COMPLETED',
                   payment_completed_at = COALESCE(o.payment_completed_at, v_transaction.pesapal_completed_at, v_now),
                   payment_failure_reason = NULL,
                   ticket_status = 'FULFILLMENT_FAILED',
                   fulfillment_error = 'Payment was confirmed after the event ended in Africa/Kampala time. No admission pass was issued. Contact the receiving church Finance team for review.'
             WHERE o.id = v_order.id;

            RETURN pg_catalog.jsonb_build_object(
                'order_id', v_order.id,
                'transaction_id', p_transaction_id,
                'payment_status', 'COMPLETED',
                'ticket_status', 'FULFILLMENT_FAILED',
                'idempotent_replay', FALSE,
                'retry_required', FALSE,
                'event_ended', TRUE,
                'admission_review_required', TRUE,
                'message', 'Payment is verified, but the event has ended. No admission pass was issued; Finance review is required.'
            );
        END IF;

        -- This update is deliberately outside the exception sub-block below.
        UPDATE public.event_ticket_orders o
           SET payment_status = 'COMPLETED',
               payment_completed_at = COALESCE(
                   o.payment_completed_at,
                   v_transaction.pesapal_completed_at,
                   v_now
               ),
               payment_failure_reason = NULL
         WHERE o.id = v_order.id;

        BEGIN
            UPDATE public.event_ticket_orders o
               SET ticket_status = 'ISSUED',
                   ticket_issued_at = COALESCE(o.ticket_issued_at, v_now),
                   ticket_revoked_at = NULL,
                   fulfillment_error = NULL
             WHERE o.id = v_order.id;

            v_sync_result := public.event_ticket_sync_registration(v_order.id);
        EXCEPTION WHEN OTHERS THEN
            GET STACKED DIAGNOSTICS
                v_error = MESSAGE_TEXT,
                v_sqlstate = RETURNED_SQLSTATE;

            UPDATE public.event_ticket_orders o
               SET payment_status = 'COMPLETED',
                   ticket_status = 'FULFILLMENT_FAILED',
                   fulfillment_error = pg_catalog.left(
                       'Attendee registration integration failed [' || COALESCE(v_sqlstate, 'unknown') || ']: ' ||
                       COALESCE(v_error, 'Unknown registration integration error.'),
                       1000
                   )
             WHERE o.id = v_order.id;

            RETURN pg_catalog.jsonb_build_object(
                'order_id', v_order.id,
                'transaction_id', p_transaction_id,
                'payment_status', 'COMPLETED',
                'ticket_status', 'FULFILLMENT_FAILED',
                'idempotent_replay', FALSE,
                'retry_required', TRUE,
                'fulfillment_error', pg_catalog.left(COALESCE(v_error, 'Registration integration failed.'), 1000)
            );
        END;

        RETURN pg_catalog.jsonb_build_object(
            'order_id', v_order.id,
            'transaction_id', p_transaction_id,
            'payment_status', 'COMPLETED',
            'ticket_status', 'ISSUED',
            'idempotent_replay', v_was_issued,
            'retry_required', FALSE,
            'registration', v_sync_result
        );
    END IF;

    -- A verified reversal revokes the order and removes only the attendee rows
    -- linked to this order. The transaction/payment audit record is untouched.
    v_already_reversed := v_order.payment_status = 'REVERSED'
                          AND v_order.ticket_status = 'REVOKED';

    UPDATE public.event_ticket_orders o
       SET payment_status = 'REVERSED',
           ticket_status = 'REVOKED',
           ticket_revoked_at = COALESCE(o.ticket_revoked_at, v_now),
           fulfillment_error = NULL
     WHERE o.id = v_order.id;

    BEGIN
        DELETE FROM public.event_registrations r
         WHERE r.event_ticket_order_id = v_order.id;

        UPDATE public.event_attendees a
           SET status = 'revoked',
               updated_at = pg_catalog.clock_timestamp()
         WHERE a.event_ticket_order_id = v_order.id;
    EXCEPTION WHEN OTHERS THEN
        GET STACKED DIAGNOSTICS
            v_cleanup_error = MESSAGE_TEXT;
        UPDATE public.event_ticket_orders o
           SET fulfillment_error = pg_catalog.left(
               'Ticket is revoked; attendee-roster cleanup requires review: ' ||
               COALESCE(v_cleanup_error, 'Unknown cleanup error.'),
               1000
           )
         WHERE o.id = v_order.id;
    END;

    RETURN pg_catalog.jsonb_build_object(
        'order_id', v_order.id,
        'transaction_id', p_transaction_id,
        'payment_status', 'REVERSED',
        'ticket_status', 'REVOKED',
        'idempotent_replay', v_already_reversed,
        'attendee_cleanup_required', EXISTS (
            SELECT 1 FROM public.event_registrations r
            WHERE r.event_ticket_order_id = v_order.id
        ) OR EXISTS (
            SELECT 1 FROM public.event_attendees a
            WHERE a.event_ticket_order_id = v_order.id
              AND a.status IS DISTINCT FROM 'revoked'
        )
    );
END;
$function$
;

ALTER FUNCTION public.event_ticket_process_verified_transaction(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_process_verified_transaction(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.event_ticket_process_verified_transaction(uuid) TO service_role;

CREATE OR REPLACE FUNCTION public.event_ticket_check_in(p_event_id uuid, p_ticket_reference text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_reference text := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_ticket_reference, '')));
    v_registration_id uuid;
    v_ticket record;
    v_order record;
    v_existing record;
    v_checkin_id uuid;
    v_checked_in_at timestamptz;
    v_admission_type text;
    v_guest_order_id uuid;
    v_guest record;
    v_guest_existing record;
    v_guest_checkin_id uuid;
    v_guest_checked_in_at timestamptz;
    v_event_end_at timestamptz;
BEGIN
    IF v_actor IS NULL OR p_event_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and an event are required for check-in.'
            USING ERRCODE = '42501';
    END IF;

    IF pg_catalog.length(v_reference) NOT BETWEEN 1 AND 120 THEN
        RAISE EXCEPTION 'Enter a valid ticket reference or coupon number.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT public.can_manage_event(p_event_id) THEN
        RAISE EXCEPTION 'You are not authorized to check attendees in for this event.'
            USING ERRCODE = '42501';
    END IF;


    IF v_reference ~* '^BM-GUEST-TKT-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
        v_guest_order_id := pg_catalog.substr(v_reference,14)::uuid;
        SELECT o.id,o.event_id,o.church_id,o.buyer_user_id,o.merchant_reference,o.amount,o.currency_code,
               o.payment_status,o.ticket_status,e.church_id AS event_church_id,e.host_church_id AS event_host_church_id,
               g.attendee_name,t.user_id AS transaction_user_id,t.church_id AS transaction_church_id,
               t.merchant_reference AS transaction_reference,t.amount AS transaction_amount,
               pg_catalog.upper(COALESCE(t.currency,'UGX')) AS transaction_currency,
               t.payment_type,t.payment_method,t.status AS transaction_status,
               mp.payment_method AS approved_payment_method,mp.church_id AS approved_church_id,
               mp.event_id AS approved_event_id,mp.amount AS approved_amount,mp.currency_code AS approved_currency,
               e.event_date,e.event_end_time
          INTO v_guest
          FROM private.event_ticket_guest_attendees g
          JOIN public.event_ticket_orders o ON o.id=g.order_id
          JOIN public.events e ON e.id=o.event_id
          JOIN public.transactions t ON t.id=o.transaction_id
          JOIN private.event_ticket_manual_payments mp ON mp.order_id=o.id AND mp.transaction_id=t.id
         WHERE o.id=v_guest_order_id AND o.event_id=p_event_id AND g.event_id=p_event_id
           AND o.buyer_user_id IS NULL AND mp.status='approved'
         FOR UPDATE OF o,t,mp;
        IF NOT FOUND
           OR v_guest.payment_status IS DISTINCT FROM 'COMPLETED'
           OR v_guest.ticket_status IS DISTINCT FROM 'ISSUED'
           OR v_guest.transaction_status IS DISTINCT FROM 'COMPLETED'
           OR v_guest.payment_type IS DISTINCT FROM 'event_ticket'
           OR pg_catalog.lower(COALESCE(v_guest.payment_method,'')) NOT IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other')
           OR v_guest.approved_payment_method IS DISTINCT FROM v_guest.payment_method
           OR v_guest.approved_church_id IS DISTINCT FROM v_guest.church_id
           OR v_guest.approved_event_id IS DISTINCT FROM v_guest.event_id
           OR v_guest.approved_amount IS DISTINCT FROM v_guest.amount
           OR v_guest.approved_currency IS DISTINCT FROM v_guest.currency_code
           OR v_guest.transaction_user_id IS NOT NULL
           OR v_guest.transaction_church_id IS DISTINCT FROM v_guest.church_id
           OR v_guest.transaction_reference IS DISTINCT FROM v_guest.merchant_reference
           OR v_guest.transaction_amount IS DISTINCT FROM v_guest.amount
           OR v_guest.transaction_currency IS DISTINCT FROM v_guest.currency_code
           OR v_guest.church_id IS DISTINCT FROM v_guest.event_church_id
           OR (v_guest.event_host_church_id IS NOT NULL AND v_guest.event_host_church_id IS DISTINCT FROM v_guest.church_id)
           OR v_guest.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}$' THEN
            RAISE EXCEPTION 'Guest ticket is not linked to an approved completed manual payment and issued admission.' USING ERRCODE='23514';
        END IF;

        SELECT c.id,c.checked_in_at,c.checked_in_by,c.ticket_reference INTO v_guest_existing
          FROM private.event_ticket_guest_checkins c WHERE c.order_id=v_guest_order_id;
        IF FOUND THEN
            RETURN pg_catalog.jsonb_build_object('status','already_checked_in','event_id',p_event_id,
                'order_id',v_guest_order_id,'attendee_name',v_guest.attendee_name,
                'ticket_reference',v_reference,'admission_type','guest_paid_ticket',
                'checked_in_at',v_guest_existing.checked_in_at,'checked_in_by',v_guest_existing.checked_in_by);
        END IF;

        v_event_end_at := private.event_ticket_admission_end_at(v_guest.event_date,v_guest.event_end_time);
        IF v_event_end_at IS NULL OR pg_catalog.clock_timestamp() >= v_event_end_at THEN
            RAISE EXCEPTION 'This event has ended in Africa/Kampala time. New guest admissions can no longer be checked in.'
                USING ERRCODE = '55000';
        END IF;

        INSERT INTO private.event_ticket_guest_checkins(event_id,order_id,ticket_reference,attendee_name,checked_in_by)
        VALUES(p_event_id,v_guest_order_id,v_reference,v_guest.attendee_name,v_actor)
        ON CONFLICT(order_id) DO NOTHING
        RETURNING id,checked_in_at INTO v_guest_checkin_id,v_guest_checked_in_at;
        IF v_guest_checkin_id IS NULL THEN
            SELECT c.id,c.checked_in_at,c.checked_in_by INTO v_guest_existing
              FROM private.event_ticket_guest_checkins c WHERE c.order_id=v_guest_order_id;
            RETURN pg_catalog.jsonb_build_object('status','already_checked_in','event_id',p_event_id,
                'order_id',v_guest_order_id,'attendee_name',v_guest.attendee_name,
                'ticket_reference',v_reference,'admission_type','guest_paid_ticket',
                'checked_in_at',v_guest_existing.checked_in_at,'checked_in_by',v_guest_existing.checked_in_by);
        END IF;
        RETURN pg_catalog.jsonb_build_object('status','checked_in','event_id',p_event_id,
            'order_id',v_guest_order_id,'attendee_name',v_guest.attendee_name,
            'ticket_reference',v_reference,'admission_type','guest_paid_ticket',
            'checked_in_at',v_guest_checked_in_at,'checked_in_by',v_actor);
    END IF;

    -- Paid passes use BM-TKT-<registration UUID>. Free passes use their
    -- issued coupon number. Bare free registrations are never admission proof.
    IF v_reference ~* '^BM-TKT-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
        v_registration_id := pg_catalog.substr(v_reference, 8)::uuid;

        SELECT r.id, r.event_id, r.profile_id, r.user_id, r.event_ticket_order_id,
               r.coupon_number, r.is_free, r.amount_paid, r.attendee_name,
               e.pricing_type, e.church_id AS event_church_id,
               e.host_church_id AS event_host_church_id, e.event_date,e.event_end_time
          INTO v_ticket
          FROM public.event_registrations AS r
          JOIN public.events AS e ON e.id = r.event_id
         WHERE r.id = v_registration_id
           AND r.event_id = p_event_id
         FOR UPDATE OF r;
    ELSE
        SELECT r.id, r.event_id, r.event_ticket_order_id, r.coupon_number,
               r.is_free, r.amount_paid, r.attendee_name, e.pricing_type, e.event_date, e.event_end_time
          INTO v_ticket
          FROM public.event_registrations AS r
          JOIN public.events AS e ON e.id = r.event_id
         WHERE r.event_id = p_event_id
           AND e.pricing_type = 'free'
           AND NULLIF(pg_catalog.btrim(r.coupon_number), '') IS NOT NULL
           AND pg_catalog.upper(pg_catalog.btrim(r.coupon_number)) = v_reference
         FOR UPDATE OF r;
    END IF;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'No valid admission ticket or issued coupon was found for this event.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_ticket.pricing_type = 'paid' THEN
        IF v_registration_id IS NULL OR v_ticket.event_ticket_order_id IS NULL THEN
            RAISE EXCEPTION 'A paid admission requires its verified ticket reference.'
                USING ERRCODE = '23514';
        END IF;

        SELECT o.id, o.event_id, o.church_id, o.buyer_user_id,
               o.merchant_reference, o.amount, o.currency_code,
               o.payment_status, o.ticket_status,
               t.user_id AS transaction_user_id,
               t.church_id AS transaction_church_id,
               t.merchant_reference AS transaction_reference,
               t.amount AS transaction_amount,
               pg_catalog.upper(COALESCE(t.currency, 'UGX')) AS transaction_currency,
               t.payment_type, t.payment_method, t.status AS transaction_status,
               EXISTS(SELECT 1 FROM private.event_ticket_manual_payments mp WHERE mp.order_id=o.id AND mp.transaction_id=t.id AND mp.status='approved') AS manual_payment_approved
          INTO v_order
          FROM public.event_ticket_orders AS o
          JOIN public.transactions AS t ON t.id = o.transaction_id
         WHERE o.id = v_ticket.event_ticket_order_id
           AND o.event_id = p_event_id
         FOR SHARE OF o, t;

        IF NOT FOUND
           OR v_order.payment_status IS DISTINCT FROM 'COMPLETED'
           OR v_order.ticket_status IS DISTINCT FROM 'ISSUED'
           OR v_order.transaction_status IS DISTINCT FROM 'COMPLETED'
           OR v_order.payment_type IS DISTINCT FROM 'event_ticket'
           OR (pg_catalog.lower(COALESCE(v_order.payment_method, '')) IS DISTINCT FROM 'pesapal'
               AND NOT (pg_catalog.lower(COALESCE(v_order.payment_method, '')) IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other') AND v_order.manual_payment_approved IS TRUE))
           OR v_order.transaction_user_id IS DISTINCT FROM v_order.buyer_user_id
           OR v_order.transaction_church_id IS DISTINCT FROM v_order.church_id
           OR v_order.transaction_reference IS DISTINCT FROM v_order.merchant_reference
           OR v_order.transaction_amount IS DISTINCT FROM v_order.amount
           OR v_order.transaction_currency IS DISTINCT FROM v_order.currency_code
           OR v_ticket.profile_id IS DISTINCT FROM v_order.buyer_user_id
           OR v_ticket.user_id IS DISTINCT FROM v_order.buyer_user_id
           OR v_order.church_id IS DISTINCT FROM v_ticket.event_church_id
           OR (v_ticket.event_host_church_id IS NOT NULL
               AND v_ticket.event_host_church_id IS DISTINCT FROM v_order.church_id)
           OR v_order.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}$' THEN
            RAISE EXCEPTION 'This paid ticket is not linked to a matching verified completed payment and issued ticket.'
                USING ERRCODE = '23514';
        END IF;

        v_admission_type := 'paid_ticket';
        v_reference := 'BM-TKT-' || v_ticket.id::text;

    ELSIF v_ticket.pricing_type = 'free' THEN
        IF NULLIF(pg_catalog.btrim(v_ticket.coupon_number), '') IS NULL
           OR v_ticket.is_free IS DISTINCT FROM TRUE
           OR COALESCE(v_ticket.amount_paid, 0) <> 0
           OR v_ticket.event_ticket_order_id IS NOT NULL THEN
            RAISE EXCEPTION 'A free admission requires a valid, separately issued free-event coupon.'
                USING ERRCODE = '23514';
        END IF;

        v_admission_type := 'free_coupon';
        v_reference := pg_catalog.upper(pg_catalog.btrim(v_ticket.coupon_number));

    ELSE
        RAISE EXCEPTION 'This event does not have an active Free or Paid admission type.'
            USING ERRCODE = '55000';
    END IF;

    SELECT c.id, c.checked_in_at, c.checked_in_by, c.admission_type, c.ticket_reference
      INTO v_existing
      FROM private.event_checkins AS c
     WHERE c.event_registration_id = v_ticket.id;

    IF FOUND THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_checked_in',
            'event_id', p_event_id,
            'registration_id', v_ticket.id,
            'attendee_name', v_ticket.attendee_name,
            'ticket_reference', v_existing.ticket_reference,
            'admission_type', v_existing.admission_type,
            'checked_in_at', v_existing.checked_in_at,
            'checked_in_by', v_existing.checked_in_by
        );
    END IF;

    -- Already-recorded check-ins are returned above. Only new admissions are
    -- subject to the event-end cutoff. Free coupons retain the existing next-day
    -- EAT expiry; paid-member tickets use the scheduled EAT end time.
    IF v_admission_type = 'free_coupon' THEN
        IF v_ticket.event_date IS NULL
           OR pg_catalog.clock_timestamp() >= private.event_ticket_admission_end_at(v_ticket.event_date,NULL) THEN
            RAISE EXCEPTION 'This event has expired. Its free admission coupons are no longer valid.'
                USING ERRCODE = '55000';
        END IF;
    ELSIF v_admission_type = 'paid_ticket' THEN
        v_event_end_at := private.event_ticket_admission_end_at(v_ticket.event_date,v_ticket.event_end_time);
        IF v_event_end_at IS NULL OR pg_catalog.clock_timestamp() >= v_event_end_at THEN
            RAISE EXCEPTION 'This event has ended in Africa/Kampala time. New paid admissions can no longer be checked in.'
                USING ERRCODE = '55000';
        END IF;
    END IF;

    INSERT INTO private.event_checkins (
        event_id, event_registration_id, event_ticket_order_id,
        ticket_reference, admission_type, checked_in_by
    ) VALUES (
        p_event_id, v_ticket.id, v_ticket.event_ticket_order_id,
        v_reference, v_admission_type, v_actor
    )
    ON CONFLICT (event_registration_id) DO NOTHING
    RETURNING id, checked_in_at
         INTO v_checkin_id, v_checked_in_at;

    IF v_checkin_id IS NULL THEN
        SELECT c.id, c.checked_in_at, c.checked_in_by, c.admission_type, c.ticket_reference
          INTO v_existing
          FROM private.event_checkins AS c
         WHERE c.event_registration_id = v_ticket.id;

        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_checked_in',
            'event_id', p_event_id,
            'registration_id', v_ticket.id,
            'attendee_name', v_ticket.attendee_name,
            'ticket_reference', v_existing.ticket_reference,
            'admission_type', v_existing.admission_type,
            'checked_in_at', v_existing.checked_in_at,
            'checked_in_by', v_existing.checked_in_by
        );
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'status', 'checked_in',
        'event_id', p_event_id,
        'registration_id', v_ticket.id,
        'attendee_name', v_ticket.attendee_name,
        'ticket_reference', v_reference,
        'admission_type', v_admission_type,
        'checked_in_at', v_checked_in_at,
        'checked_in_by', v_actor
    );
END;
$function$;
ALTER FUNCTION public.event_ticket_check_in(uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_check_in(uuid,text)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.event_ticket_check_in(uuid,text) TO authenticated;

COMMENT ON FUNCTION public.event_ticket_process_verified_transaction(uuid) IS
    'Fulfils verified Pesapal event tickets only before the scheduled Africa/Kampala event end. A paid after-event settlement remains COMPLETED but does not receive an admission pass and requires Finance review.';
COMMENT ON FUNCTION public.event_ticket_check_in(uuid,text) IS
    'Checks in verified paid and approved guest admissions only before the scheduled Africa/Kampala event end. Free coupons retain the EAT event-calendar-day expiry; previously recorded check-ins remain readable.';
COMMIT;
