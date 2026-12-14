-- Live Staging trigger function for event-ticket accounting snapshot currency precision.
-- Captured 2026-12-14. REFERENCE ONLY; not an executable migration.
-- Owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false

CREATE OR REPLACE FUNCTION public.accounting_event_ticket_snapshot_currency_precision_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_order RECORD;
BEGIN
    SELECT o.church_id, o.transaction_id, o.amount, o.currency_code,
           o.currency_minor_unit_exponent
      INTO v_order
      FROM public.event_ticket_orders o
     WHERE o.id = NEW.order_id
       AND o.church_id = NEW.church_id
     FOR SHARE;

    IF NOT FOUND OR v_order.transaction_id IS DISTINCT FROM NEW.transaction_id THEN
        RAISE EXCEPTION 'The ticket accounting snapshot must reference the matching immutable ticket order and transaction.'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.source_amount IS DISTINCT FROM v_order.amount
       OR NEW.source_currency IS DISTINCT FROM v_order.currency_code THEN
        RAISE EXCEPTION 'The ticket accounting snapshot source amount and currency must match the immutable ticket order.'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.source_currency_minor_unit_exponent IS NULL THEN
        NEW.source_currency_minor_unit_exponent := v_order.currency_minor_unit_exponent;
    ELSIF NEW.source_currency_minor_unit_exponent IS DISTINCT FROM v_order.currency_minor_unit_exponent THEN
        RAISE EXCEPTION 'The ticket accounting snapshot precision must match the immutable ticket order.'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.source_currency_minor_unit_exponent IS NULL
       OR NEW.source_currency_minor_unit_exponent < 0
       OR NEW.source_currency_minor_unit_exponent > 4
       OR NEW.source_amount <> pg_catalog.round(
            NEW.source_amount, NEW.source_currency_minor_unit_exponent
       ) THEN
        RAISE EXCEPTION 'The ticket accounting snapshot amount does not match its order-time ISO currency precision.'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$function$

;

ALTER FUNCTION public.accounting_event_ticket_snapshot_currency_precision_guard() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_event_ticket_snapshot_currency_precision_guard() FROM PUBLIC, anon, authenticated, service_role;
