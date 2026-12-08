-- Secure, one-time check-in for paid event tickets and issued free-event coupons.
-- Additive: does not alter payment or ticket issuance state.

CREATE UNIQUE INDEX IF NOT EXISTS event_registrations_event_coupon_number_uidx
    ON public.event_registrations (event_id, pg_catalog.upper(pg_catalog.btrim(coupon_number)))
    WHERE coupon_number IS NOT NULL
      AND pg_catalog.btrim(coupon_number) <> '';

CREATE TABLE IF NOT EXISTS private.event_checkins (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    event_id uuid NOT NULL REFERENCES public.events(id) ON DELETE RESTRICT,
    event_registration_id uuid NOT NULL UNIQUE
        REFERENCES public.event_registrations(id) ON DELETE RESTRICT,
    event_ticket_order_id uuid
        REFERENCES public.event_ticket_orders(id) ON DELETE RESTRICT,
    ticket_reference text NOT NULL CHECK (pg_catalog.btrim(ticket_reference) <> ''),
    admission_type text NOT NULL
        CHECK (admission_type IN ('paid_ticket', 'free_coupon')),
    checked_in_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    checked_in_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT event_checkins_admission_order_chk CHECK (
        (admission_type = 'paid_ticket' AND event_ticket_order_id IS NOT NULL)
        OR
        (admission_type = 'free_coupon' AND event_ticket_order_id IS NULL)
    )
);

CREATE INDEX IF NOT EXISTS event_checkins_event_checked_at_idx
    ON private.event_checkins (event_id, checked_in_at DESC);

ALTER TABLE private.event_checkins ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.event_checkins FROM PUBLIC, anon, authenticated;

COMMENT ON TABLE private.event_checkins IS
    'Private append-only record of successful event admissions. One row per event registration.';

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
    v_ticket record;
    v_order record;
    v_existing record;
    v_checkin_id uuid;
    v_checked_in_at timestamptz;
    v_admission_type text;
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
    -- issued coupon number. Bare free registrations are never admission proof.
    IF v_reference ~* '^BM-TKT-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
        v_registration_id := pg_catalog.substr(v_reference, 8)::uuid;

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
    ELSE
        SELECT r.id, r.event_id, r.event_ticket_order_id, r.coupon_number,
               r.is_free, r.amount_paid, r.attendee_name, e.pricing_type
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
               t.payment_type, t.payment_method, t.status AS transaction_status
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
           OR pg_catalog.lower(COALESCE(v_order.payment_method, '')) IS DISTINCT FROM 'pesapal'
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
           OR v_order.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}
            RAISE EXCEPTION 'This paid ticket is not linked to a matching completed Pesapal payment and issued ticket.'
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

REVOKE ALL ON FUNCTION public.event_ticket_check_in(uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.event_ticket_check_in(uuid, text) FROM anon;
GRANT EXECUTE ON FUNCTION public.event_ticket_check_in(uuid, text) TO authenticated;

COMMENT ON FUNCTION public.event_ticket_check_in(uuid, text) IS
    'Atomically checks in one attendee for an event manager. Paid tickets require completed payment and issued-ticket state; free admission requires an issued coupon.';
 THEN
            RAISE EXCEPTION 'This paid ticket is not linked to a matching completed Pesapal payment and issued ticket.'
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

REVOKE ALL ON FUNCTION public.event_ticket_check_in(uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.event_ticket_check_in(uuid, text) FROM anon;
GRANT EXECUTE ON FUNCTION public.event_ticket_check_in(uuid, text) TO authenticated;

COMMENT ON FUNCTION public.event_ticket_check_in(uuid, text) IS
    'Atomically checks in one attendee for an event manager. Paid tickets require completed payment and issued-ticket state; free admission requires an issued coupon.';
