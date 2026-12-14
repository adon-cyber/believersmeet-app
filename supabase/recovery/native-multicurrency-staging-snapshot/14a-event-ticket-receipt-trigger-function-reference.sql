-- Live Staging event-ticket receipt trigger function.
-- Captured 2026-12-14. REFERENCE ONLY; not an executable migration.
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false

CREATE OR REPLACE FUNCTION public.accounting_event_ticket_receipt_posted_trigger()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_transaction_id UUID;
BEGIN
    IF NEW.status = 'posted'
       AND OLD.status IS DISTINCT FROM NEW.status
       AND NEW.source_type = 'event_ticket_payment'
       AND NEW.source_event_id IS NOT NULL THEN
        SELECT e.source_transaction_id INTO v_transaction_id
          FROM public.accounting_source_events e
         WHERE e.church_id = NEW.church_id AND e.id = NEW.source_event_id
           AND e.event_type = 'ticket_payment_completed';
        IF v_transaction_id IS NOT NULL THEN
            BEGIN
                PERFORM public.accounting_event_ticket_try_recognize_order(v_transaction_id);
            EXCEPTION WHEN OTHERS THEN
                RAISE WARNING 'Event-ticket revenue recognition retry failed for transaction %: %',
                    v_transaction_id, SQLERRM;
            END;
        END IF;
    END IF;
    RETURN NEW;
END;
$function$
;

ALTER FUNCTION public.accounting_event_ticket_receipt_posted_trigger() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_event_ticket_receipt_posted_trigger() FROM PUBLIC, anon, authenticated, service_role;
