-- Return event and attendee details for the authenticated buyer's own ticket orders.
-- This deliberately bypasses public event visibility only for the purchaser's own orders.
-- It does not grant direct SELECT access to hidden events, payment transactions, or other buyers.

BEGIN;

CREATE OR REPLACE FUNCTION public.get_my_event_ticket_passes()
RETURNS TABLE (
    order_id uuid,
    event_id uuid,
    merchant_reference text,
    amount numeric,
    currency_code text,
    payment_status text,
    ticket_status text,
    payment_completed_at timestamptz,
    ticket_issued_at timestamptz,
    ticket_revoked_at timestamptz,
    created_at timestamptz,
    event_title text,
    event_date timestamptz,
    event_start_time time without time zone,
    event_end_time time without time zone,
    event_location text,
    coupon_color text,
    church_id uuid,
    church_name text,
    church_logo_url text,
    registration_id uuid,
    attendee_name text,
    attendee_email text,
    photo_url text
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT
        o.id AS order_id,
        o.event_id,
        o.merchant_reference,
        o.amount,
        o.currency_code,
        o.payment_status,
        o.ticket_status,
        o.payment_completed_at,
        o.ticket_issued_at,
        o.ticket_revoked_at,
        o.created_at,
        e.title AS event_title,
        e.event_date,
        e.event_start_time,
        e.event_end_time,
        e.location AS event_location,
        e.coupon_color,
        e.church_id,
        cd.name AS church_name,
        cd.logo_url AS church_logo_url,
        r.id AS registration_id,
        r.attendee_name,
        r.attendee_email,
        r.photo_url
    FROM public.event_ticket_orders AS o
    INNER JOIN public.events AS e
        ON e.id = o.event_id
    LEFT JOIN public.event_registrations AS r
        ON r.event_ticket_order_id = o.id
       AND r.event_id = o.event_id
       AND r.user_id = o.buyer_user_id
       AND r.is_free IS FALSE
    LEFT JOIN public.church_directory AS cd
        ON cd.id = e.church_id
    WHERE o.buyer_user_id = (SELECT auth.uid())
      AND public.is_current_user_active()
      AND o.merchant_reference ~* '^BM-TICKET-[0-9a-f-]{36}$'
    ORDER BY o.created_at DESC
    LIMIT 100;
$function$;

REVOKE ALL ON FUNCTION public.get_my_event_ticket_passes()
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_my_event_ticket_passes()
    TO authenticated;

COMMENT ON FUNCTION public.get_my_event_ticket_passes() IS
    'Returns event, church and attendee details only for the authenticated active buyer own event-ticket orders. Supports the buyer ticket wallet without relaxing event visibility RLS or exposing payment transactions.';

COMMIT;
