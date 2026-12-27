-- Provide event managers with guest-ticket pass details without exposing
-- private guest records through direct table access or issuing credentials
-- for pending, failed, or revoked orders.

CREATE OR REPLACE FUNCTION public.search_event_guest_ticket_passes(
    p_event_id uuid,
    p_search text DEFAULT NULL
)
RETURNS TABLE (
    order_id uuid,
    attendee_name text,
    attendee_email text,
    ticket_reference text,
    payment_status text,
    ticket_status text,
    ticket_issued_at timestamptz,
    ticket_revoked_at timestamptz,
    payment_method text,
    amount numeric,
    currency_code text,
    event_title text,
    event_date timestamptz,
    event_location text,
    coupon_color text,
    church_name text,
    church_logo_url text,
    checked_in_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
    v_query text := NULLIF(pg_catalog.btrim(COALESCE(p_search, '')), '');
BEGIN
    IF auth.uid() IS NULL OR p_event_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and event are required.'
            USING ERRCODE = '42501';
    END IF;

    SELECT e.church_id
      INTO v_church_id
      FROM public.events e
     WHERE e.id = p_event_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Event not found.'
            USING ERRCODE = 'P0002';
    END IF;

    IF NOT public.can_manage_event(p_event_id)
       AND NOT (
           public.has_church_financial_permission(v_church_id, 'events.payments.read')
           OR public.has_church_financial_permission(v_church_id, 'events.payments.approve')
       ) THEN
        RAISE EXCEPTION 'You are not authorised to view guest tickets.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT
        g.order_id,
        g.attendee_name,
        g.attendee_email,
        CASE
            WHEN o.payment_status = 'COMPLETED'
             AND o.ticket_status = 'ISSUED'
             AND o.ticket_issued_at IS NOT NULL
             AND o.ticket_revoked_at IS NULL
             AND t.status = 'COMPLETED'
             AND t.payment_type = 'event_ticket'
             AND pg_catalog.lower(COALESCE(t.payment_method, '')) IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other')
             AND t.user_id IS NULL
             AND t.church_id IS NOT DISTINCT FROM o.church_id
             AND t.merchant_reference IS NOT DISTINCT FROM o.merchant_reference
             AND t.amount IS NOT DISTINCT FROM o.amount
             AND pg_catalog.upper(COALESCE(t.currency, 'UGX')) IS NOT DISTINCT FROM o.currency_code
             AND o.church_id IS NOT DISTINCT FROM e.church_id
             AND (e.host_church_id IS NULL OR e.host_church_id IS NOT DISTINCT FROM o.church_id)
             AND o.merchant_reference ~* '^BM-TICKET-[0-9a-f-]{36}
            ELSE NULL
        END AS ticket_reference,
        o.payment_status,
        o.ticket_status,
        o.ticket_issued_at,
        o.ticket_revoked_at,
        t.payment_method,
        o.amount,
        o.currency_code,
        e.title AS event_title,
        e.event_date,
        e.location AS event_location,
        e.coupon_color,
        cd.name AS church_name,
        cd.logo_url AS church_logo_url,
        c.checked_in_at
    FROM private.event_ticket_guest_attendees g
    JOIN public.event_ticket_orders o
      ON o.id = g.order_id
     AND o.event_id = g.event_id
    JOIN public.events e
      ON e.id = g.event_id
    LEFT JOIN public.transactions t
      ON t.id = o.transaction_id
    LEFT JOIN private.event_ticket_guest_checkins c
      ON c.order_id = o.id
    LEFT JOIN public.church_directory cd
      ON cd.id = e.church_id
    WHERE g.event_id = p_event_id
      AND o.buyer_user_id IS NULL
      AND (
          v_query IS NULL
          OR g.attendee_name ILIKE '%' || v_query || '%'
          OR COALESCE(g.attendee_email, '') ILIKE '%' || v_query || '%'
          OR COALESCE(g.attendee_phone, '') ILIKE '%' || v_query || '%'
          OR o.merchant_reference ILIKE '%' || v_query || '%'
          OR ('BM-GUEST-TKT-' || o.id::text) ILIKE '%' || v_query || '%'
      )
    ORDER BY o.created_at DESC;
END;
$function$;

REVOKE ALL ON FUNCTION public.search_event_guest_ticket_passes(uuid, text)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.search_event_guest_ticket_passes(uuid, text)
    TO authenticated;

COMMENT ON FUNCTION public.search_event_guest_ticket_passes(uuid, text) IS
    'Authorised event/finance lookup for guest ticket display. Returns admission references only for completed, issued, non-revoked guest orders.';

             AND EXISTS (
                 SELECT 1
                   FROM private.event_ticket_manual_payments mp
                  WHERE mp.order_id = o.id
                    AND mp.transaction_id = t.id
                    AND mp.status = 'approved'
                    AND mp.payment_method IS NOT DISTINCT FROM t.payment_method
                    AND mp.church_id IS NOT DISTINCT FROM o.church_id
                    AND mp.event_id IS NOT DISTINCT FROM o.event_id
                    AND mp.amount IS NOT DISTINCT FROM o.amount
                    AND mp.currency_code IS NOT DISTINCT FROM o.currency_code
             )
            THEN 'BM-GUEST-TKT-' || o.id::text
            ELSE NULL
        END AS ticket_reference,
        o.payment_status,
        o.ticket_status,
        o.ticket_issued_at,
        o.ticket_revoked_at,
        t.payment_method,
        o.amount,
        o.currency_code,
        e.title AS event_title,
        e.event_date,
        e.location AS event_location,
        e.coupon_color,
        cd.name AS church_name,
        cd.logo_url AS church_logo_url,
        c.checked_in_at
    FROM private.event_ticket_guest_attendees g
    JOIN public.event_ticket_orders o
      ON o.id = g.order_id
     AND o.event_id = g.event_id
    JOIN public.events e
      ON e.id = g.event_id
    LEFT JOIN public.transactions t
      ON t.id = o.transaction_id
    LEFT JOIN private.event_ticket_guest_checkins c
      ON c.order_id = o.id
    LEFT JOIN public.church_directory cd
      ON cd.id = e.church_id
    WHERE g.event_id = p_event_id
      AND o.buyer_user_id IS NULL
      AND (
          v_query IS NULL
          OR g.attendee_name ILIKE '%' || v_query || '%'
          OR COALESCE(g.attendee_email, '') ILIKE '%' || v_query || '%'
          OR COALESCE(g.attendee_phone, '') ILIKE '%' || v_query || '%'
          OR o.merchant_reference ILIKE '%' || v_query || '%'
          OR ('BM-GUEST-TKT-' || o.id::text) ILIKE '%' || v_query || '%'
      )
    ORDER BY o.created_at DESC;
END;
$function$;

REVOKE ALL ON FUNCTION public.search_event_guest_ticket_passes(uuid, text)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.search_event_guest_ticket_passes(uuid, text)
    TO authenticated;

COMMENT ON FUNCTION public.search_event_guest_ticket_passes(uuid, text) IS
    'Authorised event/finance lookup for guest ticket display. Returns admission references only for completed, issued, non-revoked guest orders.';
