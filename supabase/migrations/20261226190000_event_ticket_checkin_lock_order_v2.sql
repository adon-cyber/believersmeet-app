-- BelieversMeet Event Ticket Check-in Lock Order V2
-- Serializes paid check-in with verified payment fulfilment and refund lifecycle.
-- Candidate only: replay in disposable PostgreSQL 17 before any Staging rollout.
-- Lock order for paid admission: transaction -> ticket order -> registration.
-- Check-in history is append-only and is never deleted by this migration.

BEGIN;

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Check-in lock-order migration must be installed by postgres.';
    END IF;

    IF to_regclass('public.transactions') IS NULL
       OR to_regclass('public.event_ticket_orders') IS NULL
       OR to_regclass('public.event_registrations') IS NULL
       OR to_regclass('public.events') IS NULL
       OR to_regclass('private.event_checkins') IS NULL
       OR to_regclass('private.event_ticket_refund_requests') IS NULL
       OR to_regprocedure('public.can_manage_event(uuid)') IS NULL
       OR to_regprocedure('auth.uid()') IS NULL THEN
        RAISE EXCEPTION 'Check-in lock-order migration prerequisites are missing.';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'event_registrations'
           AND column_name = 'event_ticket_order_id'
    ) THEN
        RAISE EXCEPTION 'The event registration to ticket-order link is missing.';
    END IF;
END;
$preflight$;

-- A paid ticket that has already admitted an attendee is not eligible for
-- this first-release refund workflow. Lock transaction -> order before checking
-- the immutable check-in history so concurrent admission and request creation
-- serialize on the same rows.
CREATE FUNCTION private.event_ticket_refund_prevent_checked_in_request()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_transaction_id uuid;
BEGIN
    SELECT o.transaction_id
      INTO v_transaction_id
      FROM public.event_ticket_orders AS o
     WHERE o.church_id = NEW.church_id
       AND o.id = NEW.order_id;

    IF NOT FOUND OR v_transaction_id IS NULL THEN
        RAISE EXCEPTION 'The refund request does not reference a ticket order with a payment transaction.'
            USING ERRCODE = '23503';
    END IF;

    PERFORM 1
      FROM public.transactions AS t
     WHERE t.church_id = NEW.church_id
       AND t.id = v_transaction_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The original ticket payment was not found.'
            USING ERRCODE = '23503';
    END IF;

    PERFORM 1
      FROM public.event_ticket_orders AS o
     WHERE o.church_id = NEW.church_id
       AND o.id = NEW.order_id
       AND o.transaction_id = v_transaction_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The original ticket order changed while the refund request was being created.'
            USING ERRCODE = '40001';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM private.event_checkins AS checkin
         WHERE checkin.event_ticket_order_id = NEW.order_id
    ) THEN
        RAISE EXCEPTION 'A ticket already checked in is not eligible for the initial refund workflow.'
            USING ERRCODE = '55000';
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.event_ticket_refund_prevent_checked_in_request() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.event_ticket_refund_prevent_checked_in_request()
    FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER event_ticket_refund_requests_a_checkin_guard_trg
BEFORE INSERT ON private.event_ticket_refund_requests
FOR EACH ROW
EXECUTE FUNCTION private.event_ticket_refund_prevent_checked_in_request();

CREATE OR REPLACE FUNCTION public.event_ticket_check_in(
    p_event_id uuid,
    p_ticket_reference text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_reference text := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_ticket_reference, '')));
    v_registration_id uuid;
    v_candidate record;
    v_transaction_id uuid;
    v_transaction record;
    v_order record;
    v_ticket record;
    v_existing record;
    v_checkin_id uuid;
    v_checked_in_at timestamptz;
    v_paid_locks_acquired boolean := FALSE;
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

    -- Paid passes use BM-TKT-<registration UUID>. Free passes use their
    -- issued coupon number. The first paid lookup is deliberately non-locking:
    -- it discovers the immutable lock keys without taking registration first.
    IF v_reference ~* '^BM-TKT-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
        v_registration_id := pg_catalog.substr(v_reference, 8)::uuid;

        SELECT r.id, r.event_id, r.event_ticket_order_id
          INTO v_candidate
          FROM public.event_registrations AS r
         WHERE r.id = v_registration_id
           AND r.event_id = p_event_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'No valid admission ticket or issued free-event coupon was found for this event.'
                USING ERRCODE = 'P0002';
        END IF;

        IF v_candidate.event_ticket_order_id IS NOT NULL THEN
            -- Discover transaction ID, then acquire the same transaction ->
            -- order -> registration lock order used by verified fulfilment.
            SELECT o.transaction_id
              INTO v_transaction_id
              FROM public.event_ticket_orders AS o
             WHERE o.id = v_candidate.event_ticket_order_id
               AND o.event_id = p_event_id;

            IF NOT FOUND OR v_transaction_id IS NULL THEN
                RAISE EXCEPTION 'The paid ticket order has no linked payment transaction.'
                    USING ERRCODE = '23514';
            END IF;

            SELECT t.id, t.church_id, t.user_id, t.merchant_reference,
                   t.amount, pg_catalog.upper(COALESCE(t.currency, 'UGX')) AS currency,
                   t.payment_type, t.payment_method, t.status
              INTO v_transaction
              FROM public.transactions AS t
             WHERE t.id = v_transaction_id
             FOR UPDATE;

            IF NOT FOUND THEN
                RAISE EXCEPTION 'The paid ticket payment transaction was not found.'
                    USING ERRCODE = '23503';
            END IF;

            SELECT o.id, o.event_id, o.church_id, o.buyer_user_id,
                   o.transaction_id, o.merchant_reference, o.amount,
                   o.currency_code, o.payment_status, o.ticket_status
              INTO v_order
              FROM public.event_ticket_orders AS o
             WHERE o.id = v_candidate.event_ticket_order_id
               AND o.event_id = p_event_id
             FOR UPDATE;

            IF NOT FOUND OR v_order.transaction_id IS DISTINCT FROM v_transaction.id THEN
                RAISE EXCEPTION 'The paid ticket order changed while check-in was being prepared.'
                    USING ERRCODE = '40001';
            END IF;
            v_paid_locks_acquired := TRUE;

            -- Registration is locked only after its payment and order. Re-read
            -- the link under lock so a stale discovery read cannot be admitted.
            SELECT r.id, r.event_id, r.profile_id, r.user_id, r.event_ticket_order_id,
                   r.coupon_number, r.is_free, r.amount_paid, r.attendee_name,
                   e.pricing_type, e.church_id AS event_church_id,
                   e.host_church_id AS event_host_church_id
              INTO v_ticket
              FROM public.event_registrations AS r
              JOIN public.events AS e ON e.id = r.event_id
             WHERE r.id = v_registration_id
               AND r.event_id = p_event_id
             FOR UPDATE OF r;

            IF NOT FOUND
               OR v_ticket.event_ticket_order_id IS DISTINCT FROM v_order.id THEN
                RAISE EXCEPTION 'The paid ticket registration changed while check-in was being prepared.'
                    USING ERRCODE = '40001';
            END IF;
        ELSE
            -- A registration without an order can only pass the free-coupon
            -- branch below; still lock and re-read it before inspecting state.
            SELECT r.id, r.event_id, r.profile_id, r.user_id, r.event_ticket_order_id,
                   r.coupon_number, r.is_free, r.amount_paid, r.attendee_name,
                   e.pricing_type, e.church_id AS event_church_id,
                   e.host_church_id AS event_host_church_id
              INTO v_ticket
              FROM public.event_registrations AS r
              JOIN public.events AS e ON e.id = r.event_id
             WHERE r.id = v_registration_id
               AND r.event_id = p_event_id
             FOR UPDATE OF r;

            IF NOT FOUND THEN
                RAISE EXCEPTION 'No valid admission ticket or issued free-event coupon was found for this event.'
                    USING ERRCODE = 'P0002';
            END IF;
        END IF;
    ELSE
        SELECT r.id, r.event_id, r.profile_id, r.user_id, r.event_ticket_order_id,
               r.coupon_number, r.is_free, r.amount_paid, r.attendee_name,
               e.pricing_type, e.church_id AS event_church_id,
               e.host_church_id AS event_host_church_id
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
        RAISE EXCEPTION 'No valid admission ticket or issued free-event coupon was found for this event.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_ticket.pricing_type = 'paid' THEN
        IF NOT v_paid_locks_acquired
           OR v_registration_id IS NULL
           OR v_ticket.event_ticket_order_id IS NULL THEN
            RAISE EXCEPTION 'A paid admission requires its linked transaction and locked ticket order.'
                USING ERRCODE = '23514';
        END IF;

        IF v_order.payment_status IS DISTINCT FROM 'COMPLETED'
           OR v_order.ticket_status IS DISTINCT FROM 'ISSUED'
           OR v_transaction.status IS DISTINCT FROM 'COMPLETED'
           OR v_transaction.payment_type IS DISTINCT FROM 'event_ticket'
           OR pg_catalog.lower(COALESCE(v_transaction.payment_method, '')) IS DISTINCT FROM 'pesapal'
           OR v_transaction.user_id IS DISTINCT FROM v_order.buyer_user_id
           OR v_transaction.church_id IS DISTINCT FROM v_order.church_id
           OR v_transaction.merchant_reference IS DISTINCT FROM v_order.merchant_reference
           OR v_transaction.amount IS DISTINCT FROM v_order.amount
           OR v_transaction.currency IS DISTINCT FROM pg_catalog.upper(v_order.currency_code)
           OR v_ticket.profile_id IS DISTINCT FROM v_order.buyer_user_id
           OR v_ticket.user_id IS DISTINCT FROM v_order.buyer_user_id
           OR v_order.church_id IS DISTINCT FROM v_ticket.event_church_id
           OR (v_ticket.event_host_church_id IS NOT NULL
               AND v_ticket.event_host_church_id IS DISTINCT FROM v_order.church_id)
           OR v_order.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}$' THEN
            RAISE EXCEPTION 'This paid ticket is not linked to a matching completed Pesapal payment and issued ticket.'
                USING ERRCODE = '23514';
        END IF;

        -- A ticket cannot be admitted while its refund is awaiting a decision,
        -- provider result or settlement reconciliation. The check executes
        -- after transaction/order/registration locks to close the check-in race.
        IF EXISTS (
            SELECT 1
              FROM private.event_ticket_refund_requests AS refund
             WHERE refund.order_id = v_order.id
               AND refund.request_status IN (
                    'requested','approved','provider_pending',
                    'provider_accepted','requires_review'
               )
        ) THEN
            RAISE EXCEPTION 'This ticket has an active refund request and cannot be checked in while the request is being resolved.'
                USING ERRCODE = '55000';
        END IF;

        v_reference := 'BM-TKT-' || v_ticket.id::text;

    ELSIF v_ticket.pricing_type = 'free' THEN
        IF NULLIF(pg_catalog.btrim(v_ticket.coupon_number), '') IS NULL
           OR v_ticket.is_free IS DISTINCT FROM TRUE
           OR COALESCE(v_ticket.amount_paid, 0) <> 0
           OR v_ticket.event_ticket_order_id IS NOT NULL THEN
            RAISE EXCEPTION 'A free admission requires a valid, separately issued free-event coupon.'
                USING ERRCODE = '23514';
        END IF;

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

    INSERT INTO private.event_checkins (
        event_id, event_registration_id, event_ticket_order_id,
        ticket_reference, admission_type, checked_in_by
    ) VALUES (
        p_event_id, v_ticket.id, v_ticket.event_ticket_order_id,
        v_reference,
        CASE WHEN v_ticket.pricing_type = 'paid' THEN 'paid_ticket' ELSE 'free_coupon' END,
        v_actor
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
        'admission_type', CASE WHEN v_ticket.pricing_type = 'paid' THEN 'paid_ticket' ELSE 'free_coupon' END,
        'checked_in_at', v_checked_in_at,
        'checked_in_by', v_actor
    );
END;
$function$;

ALTER FUNCTION public.event_ticket_check_in(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_check_in(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.event_ticket_check_in(uuid, text) TO authenticated;

COMMENT ON FUNCTION public.event_ticket_check_in(uuid, text) IS
    'Checks in one attendee using transaction -> ticket order -> registration lock order. Paid tickets require matching completed Pesapal payment, ISSUED state and no active refund request; successful admission history is append-only.';

COMMIT;
