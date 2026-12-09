-- Allow a member to recheck the Pesapal status of their own still-pending
-- event-ticket order without granting direct SELECT access to transactions.
-- The RPC returns only the provider tracking ID for the exact buyer-owned order.

BEGIN;

CREATE OR REPLACE FUNCTION public.get_my_event_ticket_pesapal_tracking_id(
    p_merchant_reference TEXT
)
RETURNS TABLE (pesapal_tracking_id TEXT)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT NULLIF(pg_catalog.btrim(t.pesapal_tracking_id), '')
      FROM public.event_ticket_orders AS o
      INNER JOIN public.transactions AS t
        ON t.id = o.transaction_id
     WHERE o.buyer_user_id = auth.uid()
       AND public.is_current_user_active()
       AND o.merchant_reference = NULLIF(pg_catalog.btrim(p_merchant_reference), '')
       AND o.merchant_reference ~* '^BM-TICKET-[0-9a-f-]{36}$'
       AND o.payment_status = 'PENDING'
       AND o.ticket_status = 'NOT_ISSUED'
       AND NULLIF(pg_catalog.btrim(t.pesapal_tracking_id), '') IS NOT NULL
     LIMIT 1;
$function$;

REVOKE ALL ON FUNCTION public.get_my_event_ticket_pesapal_tracking_id(TEXT)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_my_event_ticket_pesapal_tracking_id(TEXT)
    TO authenticated;

COMMENT ON FUNCTION public.get_my_event_ticket_pesapal_tracking_id(TEXT)
IS 'Returns only the Pesapal tracking ID for the authenticated buyer own still-pending event ticket order. Does not expose the transactions table or permit checkout/payment creation.';

COMMIT;
