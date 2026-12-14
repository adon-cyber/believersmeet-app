-- Live Staging source-event precision guard.
-- Captured 2026-12-14. REFERENCE ONLY; not an executable migration.
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=false; service_role=false

CREATE OR REPLACE FUNCTION public.accounting_source_event_currency_precision_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_minor_unit SMALLINT;
    v_order_amount NUMERIC;
    v_order_currency TEXT;
    v_verified_event_at TIMESTAMPTZ;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        -- Source identity and payment-time amount/currency are evidence, not
        -- mutable processing state. Only workflow fields may evolve. The one
        -- deliberate exception is a first-time provider timestamp fill for a
        -- donation/payment source event: the existing donation processor uses
        -- COALESCE(source_event_at, verified_provider_timestamp) when an earlier
        -- callback arrived before Pesapal supplied its completion/reversal time.
        IF NEW.church_id IS DISTINCT FROM OLD.church_id
           OR NEW.source_type IS DISTINCT FROM OLD.source_type
           OR NEW.source_transaction_id IS DISTINCT FROM OLD.source_transaction_id
           OR NEW.event_type IS DISTINCT FROM OLD.event_type
           OR NEW.source_reference IS DISTINCT FROM OLD.source_reference
           OR NEW.source_amount IS DISTINCT FROM OLD.source_amount
           OR NEW.source_currency IS DISTINCT FROM OLD.source_currency
           OR NEW.source_currency_minor_unit_exponent IS DISTINCT FROM OLD.source_currency_minor_unit_exponent THEN
            RAISE EXCEPTION 'Accounting source-event identity, amount, currency and precision snapshots are immutable.'
                USING ERRCODE = '55000';
        END IF;

        IF NEW.source_event_at IS DISTINCT FROM OLD.source_event_at THEN
            IF OLD.source_event_at IS NOT NULL
               OR NEW.source_event_at IS NULL
               OR NEW.event_type NOT IN ('payment_completed', 'payment_reversed') THEN
                RAISE EXCEPTION 'A source-event timestamp is immutable once set; only its first verified donation/payment timestamp may be filled.'
                    USING ERRCODE = '55000';
            END IF;

            SELECT CASE NEW.event_type
                       WHEN 'payment_completed' THEN t.pesapal_completed_at
                       WHEN 'payment_reversed' THEN t.pesapal_reversed_at
                   END
              INTO v_verified_event_at
              FROM public.transactions t
             WHERE t.church_id = NEW.church_id
               AND t.id = NEW.source_transaction_id
               AND pg_catalog.lower(COALESCE(t.payment_method, '')) = 'pesapal'
               AND t.payment_type IS DISTINCT FROM 'event_ticket';

            IF NOT FOUND
               OR v_verified_event_at IS NULL
               OR NEW.source_event_at IS DISTINCT FROM v_verified_event_at THEN
                RAISE EXCEPTION 'The first source-event timestamp must match the transaction''s verified Pesapal timestamp.'
                    USING ERRCODE = '23514';
            END IF;
        END IF;
        RETURN NEW;
    END IF;

    IF NEW.event_type IN (
        'ticket_payment_completed',
        'ticket_payment_reversed',
        'ticket_revenue_recognized'
    ) THEN
        SELECT o.currency_minor_unit_exponent, o.amount, o.currency_code
          INTO v_minor_unit, v_order_amount, v_order_currency
          FROM public.event_ticket_orders o
         WHERE o.church_id = NEW.church_id
           AND o.transaction_id = NEW.source_transaction_id
         FOR SHARE;

        IF NOT FOUND OR v_minor_unit IS NULL THEN
            RAISE EXCEPTION 'A ticket source event requires its immutable ticket-order currency precision snapshot.'
                USING ERRCODE = '23514';
        END IF;

        IF NEW.source_currency IS DISTINCT FROM v_order_currency
           OR NEW.source_amount IS DISTINCT FROM v_order_amount THEN
            RAISE EXCEPTION 'Ticket source-event amount and currency must match the immutable ticket order.'
                USING ERRCODE = '23514';
        END IF;
    ELSE
        -- Existing giving/payment source-event types remain UGX/USD-only under
        -- the source-event constraint; this helper only adds their precision snapshot.
        v_minor_unit := public.accounting_currency_minor_unit(NEW.source_currency);
    END IF;

    IF NEW.source_currency_minor_unit_exponent IS NULL THEN
        NEW.source_currency_minor_unit_exponent := v_minor_unit;
    ELSIF NEW.source_currency_minor_unit_exponent IS DISTINCT FROM v_minor_unit THEN
        RAISE EXCEPTION 'Source-event precision does not match the authoritative currency precision snapshot.'
            USING ERRCODE = '23514';
    END IF;

    IF NEW.source_amount IS NULL OR NEW.source_amount <= 0
       OR NEW.source_amount::TEXT IN ('NaN','Infinity','-Infinity')
       OR NEW.source_currency_minor_unit_exponent < 0
       OR NEW.source_currency_minor_unit_exponent > 4
       OR NEW.source_amount <> pg_catalog.round(
            NEW.source_amount, NEW.source_currency_minor_unit_exponent
       ) THEN
        RAISE EXCEPTION 'Source-event amount does not match its ISO currency minor-unit precision.'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$function$
;

ALTER FUNCTION public.accounting_source_event_currency_precision_guard() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_source_event_currency_precision_guard() FROM PUBLIC, anon, authenticated, service_role;
