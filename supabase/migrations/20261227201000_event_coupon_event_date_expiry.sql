-- Event free coupons expire at the end of the event's calendar date and remain one-use admissions.
-- Check-in records in private.event_checkins are the durable redemption ledger; a second check-in
-- for the same registration is already rejected by the existing unique-key / conflict-safe path.

CREATE OR REPLACE FUNCTION public.issue_event_coupon(p_event_id uuid, p_attendee_email text, p_attendee_name text, p_coupon_number text, p_amount_paid numeric, p_is_free boolean, p_photo_url text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_profile_id uuid;
    v_profile_name text;
    v_profile_email text;
    v_registration_id uuid;
    v_match_count integer;
    v_pricing_type text;
    v_event_date timestamptz;
    v_amount numeric;
BEGIN
    IF NOT public.can_manage_event(p_event_id) THEN
        RAISE EXCEPTION 'You are not authorised to issue coupons for this event.' USING ERRCODE = '42501';
    END IF;

    SELECT e.pricing_type, e.event_date
      INTO v_pricing_type, v_event_date
      FROM public.events AS e
     WHERE e.id = p_event_id
     FOR SHARE OF e;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Event not found.' USING ERRCODE = 'P0002';
    END IF;

    IF pg_catalog.clock_timestamp() >= (((v_event_date AT TIME ZONE 'Africa/Kampala')::date + 1)::timestamp AT TIME ZONE 'Africa/Kampala') THEN
        RAISE EXCEPTION 'This event has expired. New coupons can no longer be issued.'
            USING ERRCODE = '55000';
    END IF;

    IF v_pricing_type = 'legacy_unpriced' THEN
        RAISE EXCEPTION 'This event must be assigned Free or Paid pricing before coupons can be issued.' USING ERRCODE = '55000';
    ELSIF v_pricing_type = 'paid' THEN
        RAISE EXCEPTION 'Paid-event coupons can only be issued after verified payment. Paid-ticket checkout is not yet enabled.' USING ERRCODE = '55000';
    ELSIF v_pricing_type IS DISTINCT FROM 'free' THEN
        RAISE EXCEPTION 'This event has an invalid pricing configuration.' USING ERRCODE = '55000';
    END IF;

    IF COALESCE(p_is_free, false) IS NOT TRUE
       OR COALESCE(p_amount_paid, 0) <> 0 THEN
        RAISE EXCEPTION 'Coupons for a Free event must be marked free with an amount paid of zero.' USING ERRCODE = '22023';
    END IF;

    IF NULLIF(BTRIM(p_attendee_email), '') IS NULL
       OR NULLIF(BTRIM(p_coupon_number), '') IS NULL THEN
        RAISE EXCEPTION 'Attendee email and coupon number are required.';
    END IF;

    v_amount := 0;

    SELECT COUNT(*) INTO v_match_count
    FROM public.profiles AS p
    WHERE lower(BTRIM(p.email)) = lower(BTRIM(p_attendee_email))
      AND p.status = 'active'
      AND p.is_approved IS TRUE
      AND COALESCE(p.is_blocked, false) = false;

    IF v_match_count <> 1 THEN
        RAISE EXCEPTION 'The attendee email must match exactly one approved active account.';
    END IF;

    SELECT p.id, p.full_name, p.email
      INTO v_profile_id, v_profile_name, v_profile_email
      FROM public.profiles AS p
     WHERE lower(BTRIM(p.email)) = lower(BTRIM(p_attendee_email))
       AND p.status = 'active'
       AND p.is_approved IS TRUE
       AND COALESCE(p.is_blocked, false) = false;

    IF EXISTS (
        SELECT 1 FROM public.event_registrations AS r
        WHERE r.event_id = p_event_id
          AND upper(r.coupon_number) = upper(BTRIM(p_coupon_number))
          AND r.profile_id <> v_profile_id
    ) THEN
        RAISE EXCEPTION 'This coupon number is already used for another attendee.';
    END IF;

    UPDATE public.event_registrations AS r
       SET user_id = v_profile_id,
           attendee_name = COALESCE(NULLIF(BTRIM(p_attendee_name), ''), v_profile_name, 'Member'),
           attendee_email = v_profile_email,
           coupon_number = BTRIM(p_coupon_number),
           amount_paid = v_amount,
           is_free = true,
           photo_url = COALESCE(NULLIF(p_photo_url, ''), r.photo_url)
     WHERE r.event_id = p_event_id
       AND r.profile_id = v_profile_id
    RETURNING r.id INTO v_registration_id;

    IF v_registration_id IS NULL THEN
        INSERT INTO public.event_registrations (
            event_id, profile_id, user_id, attendee_name, attendee_email,
            coupon_number, amount_paid, is_free, photo_url
        ) VALUES (
            p_event_id, v_profile_id, v_profile_id,
            COALESCE(NULLIF(BTRIM(p_attendee_name), ''), v_profile_name, 'Member'),
            v_profile_email, BTRIM(p_coupon_number), v_amount, true, p_photo_url
        )
        RETURNING id INTO v_registration_id;
    END IF;

    RETURN v_registration_id;
END;
$function$;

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
               mp.event_id AS approved_event_id,mp.amount AS approved_amount,mp.currency_code AS approved_currency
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
               e.host_church_id AS event_host_church_id, e.event_date
          INTO v_ticket
          FROM public.event_registrations AS r
          JOIN public.events AS e ON e.id = r.event_id
         WHERE r.id = v_registration_id
           AND r.event_id = p_event_id
         FOR UPDATE OF r;
    ELSE
        SELECT r.id, r.event_id, r.event_ticket_order_id, r.coupon_number,
               r.is_free, r.amount_paid, r.attendee_name, e.pricing_type, e.event_date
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
        IF v_ticket.event_date IS NULL
           OR pg_catalog.clock_timestamp() >= (((v_ticket.event_date AT TIME ZONE 'Africa/Kampala')::date + 1)::timestamp AT TIME ZONE 'Africa/Kampala') THEN
            RAISE EXCEPTION 'This event has expired. Its free admission coupons are no longer valid.'
                USING ERRCODE = '55000';
        END IF;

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

CREATE OR REPLACE FUNCTION public.search_event_coupons(p_search text DEFAULT NULL::text)
 RETURNS TABLE(id uuid, event_id uuid, profile_id uuid, registered_at timestamp with time zone, amount_paid numeric, coupon_number text, is_free boolean, attendee_name text, attendee_email text, photo_url text, user_id uuid, events jsonb)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
    SELECT
        r.id,
        r.event_id,
        r.profile_id,
        r.registered_at,
        r.amount_paid,
        r.coupon_number,
        r.is_free,
        r.attendee_name,
        r.attendee_email,
        r.photo_url,
        r.user_id,
        pg_catalog.jsonb_build_object(
            'id', e.id,
            'title', e.title,
            'event_date', e.event_date,
            'event_start_time', e.event_start_time,
            'event_end_time', e.event_end_time,
            'location', e.location,
            'coupon_color', e.coupon_color,
            'pricing_type', e.pricing_type,
            'ticket_price', e.ticket_price,
            'currency_code', e.currency_code,
            'coupon_redeemed', EXISTS (
                SELECT 1 FROM private.event_checkins AS c
                 WHERE c.event_registration_id = r.id
                   AND c.event_id = e.id
                   AND c.admission_type = 'free_coupon'
            ),
            'coupon_redeemed_at', (
                SELECT c.checked_in_at FROM private.event_checkins AS c
                 WHERE c.event_registration_id = r.id
                   AND c.event_id = e.id
                   AND c.admission_type = 'free_coupon'
                 LIMIT 1
            )
        )
    FROM public.event_registrations AS r
    JOIN public.events AS e ON e.id = r.event_id
    WHERE (
        (r.profile_id = auth.uid() AND public.is_current_user_active())
        OR public.can_manage_event(r.event_id)
    )
      AND (
          NULLIF(pg_catalog.btrim(p_search), '') IS NULL
          OR r.attendee_name ILIKE '%' || pg_catalog.btrim(p_search) || '%'
          OR r.attendee_email ILIKE '%' || pg_catalog.btrim(p_search) || '%'
          OR r.coupon_number ILIKE '%' || pg_catalog.btrim(p_search) || '%'
          OR r.id::text ILIKE '%' || pg_catalog.btrim(p_search) || '%'
          OR ('BM-TKT-' || pg_catalog.upper(r.id::text))
                ILIKE '%' || pg_catalog.upper(pg_catalog.btrim(p_search)) || '%'
      )
    ORDER BY r.registered_at DESC;
$function$;

REVOKE ALL ON FUNCTION public.issue_event_coupon(uuid, text, text, text, numeric, boolean, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.issue_event_coupon(uuid, text, text, text, numeric, boolean, text) TO authenticated;
REVOKE ALL ON FUNCTION public.event_ticket_check_in(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.event_ticket_check_in(uuid, text) TO authenticated;
REVOKE ALL ON FUNCTION public.search_event_coupons(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.search_event_coupons(text) TO authenticated;

COMMENT ON FUNCTION public.issue_event_coupon(uuid, text, text, text, numeric, boolean, text) IS
    'Issues a zero-value coupon only for a free event whose event calendar date has not expired.';
COMMENT ON FUNCTION public.event_ticket_check_in(uuid, text) IS
    'Atomically checks in one attendee. Free coupons expire at the end of the event calendar date and cannot be redeemed more than once.';
COMMENT ON FUNCTION public.search_event_coupons(text) IS
    'Returns only account-owned or event-manager-visible registrations, including the free coupon redemption state and timestamp.';