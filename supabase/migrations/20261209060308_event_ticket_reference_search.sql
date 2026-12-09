-- Allow authorised event organisers to find admission references by attendee details.
-- The existing lookup remains limited to the signed-in user's registrations or events
-- they are authorised to manage. No admission or payment state is changed.

CREATE OR REPLACE FUNCTION public.search_event_coupons(p_search text DEFAULT NULL::text)
RETURNS TABLE(
    id uuid,
    event_id uuid,
    profile_id uuid,
    registered_at timestamp with time zone,
    amount_paid numeric,
    coupon_number text,
    is_free boolean,
    attendee_name text,
    attendee_email text,
    photo_url text,
    user_id uuid,
    events jsonb
)
LANGUAGE sql
STABLE
SECURITY DEFINER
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
            'location', e.location,
            'coupon_color', e.coupon_color,
            'pricing_type', e.pricing_type,
            'ticket_price', e.ticket_price,
            'currency_code', e.currency_code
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

REVOKE ALL ON FUNCTION public.search_event_coupons(text) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.search_event_coupons(text) FROM anon;
GRANT EXECUTE ON FUNCTION public.search_event_coupons(text) TO authenticated;
