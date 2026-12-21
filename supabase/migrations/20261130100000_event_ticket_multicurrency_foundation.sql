-- BelieversMeet Tranche 3A: event-ticket native-currency precision foundation
-- REVIEW CANDIDATE ONLY. Do not execute until the full package is approved.
-- Target: BelieversMeet Staging only. Never run against Production.
--
-- Scope:
--   * Native ticket currency may use current platform-supported ISO currencies
--     enabled for the receiving church.
--   * Order-time precision is snapshotted and immutable.
--   * Functional accounting currency remains UGX/USD in this tranche.
--   * Existing donation/payment source-event types remain UGX/USD-only.
--   * Donation processing may fill a missing provider timestamp exactly once;
--     the trigger validates it against the linked Pesapal transaction.
--   * Existing immutable snapshots are NOT updated or backfilled.
--   * transactions.amount widens to NUMERIC(14,4); non-ticket payment types
--     remain limited to two decimal places by a dedicated CHECK constraint.
--   * Pesapal merchant currency eligibility remains a separate API policy;
--     this migration does not claim all ISO currencies are accepted by Pesapal.

BEGIN
;

SET LOCAL lock_timeout = '5s'
;

SET LOCAL statement_timeout = '90s'
;

DO $preflight$
DECLARE
    v_bad_orders BIGINT;
    v_bad_source_events BIGINT;
BEGIN
    IF to_regprocedure('public.accounting_currency_minor_unit(text)') IS NULL
       OR to_regprocedure('public.accounting_select_approved_exchange_rate(uuid,text,text,date,text)') IS NULL
       OR to_regprocedure('public.guard_event_ticket_order()') IS NULL
       OR to_regprocedure('public.event_ticket_create_order(uuid)') IS NULL
       OR to_regprocedure('public.accounting_process_event_ticket_transaction(uuid)') IS NULL THEN
        RAISE EXCEPTION 'Tranche 3A preflight failed: one or more expected Staging accounting/ticket functions are missing.';
    END IF;

    SELECT count(*) INTO v_bad_orders
      FROM public.event_ticket_orders o
      LEFT JOIN public.accounting_currency_catalog c
        ON c.currency_code = pg_catalog.upper(o.currency_code)
       AND c.is_current IS TRUE
       AND c.is_platform_supported IS TRUE
       AND c.iso_item_type = 'currency'
       AND c.is_fund IS FALSE
       AND c.minor_unit_exponent BETWEEN 0 AND 4
     WHERE c.currency_code IS NULL
        OR o.amount <> pg_catalog.round(o.amount, c.minor_unit_exponent);
    IF v_bad_orders > 0 THEN
        RAISE EXCEPTION 'Tranche 3A preflight failed: % existing ticket orders have no current supported currency precision or fail precision validation.', v_bad_orders;
    END IF;

    SELECT count(*) INTO v_bad_source_events
      FROM public.accounting_source_events e
      LEFT JOIN public.accounting_currency_catalog c
        ON c.currency_code = pg_catalog.upper(e.source_currency)
     WHERE c.currency_code IS NULL;
    IF v_bad_source_events > 0 THEN
        RAISE EXCEPTION 'Tranche 3A preflight failed: % accounting source events reference a currency missing from the ISO catalogue.', v_bad_source_events;
    END IF;
END;
$preflight$
;

-- The shared transaction table is also the immutable payment record used by
-- ticket fulfillment and donation accounting. Widen only its fractional scale,
-- preserving the existing ten-digit integer capacity:
--   old NUMERIC(12,2) -> new NUMERIC(14,4)
-- Non-ticket payments retain their previous maximum two-decimal input scale.
-- Event-ticket transactions may use up to four decimals; their exact scale is
-- enforced against the immutable ticket-order exponent by the order guard and
-- the event-ticket accounting processor.
DO $transaction_amount_preflight$
DECLARE
    v_precision INTEGER;
    v_scale INTEGER;
    v_precision_guard_exists BOOLEAN;
BEGIN
    SELECT numeric_precision, numeric_scale
      INTO v_precision, v_scale
      FROM information_schema.columns
     WHERE table_schema = 'public'
       AND table_name = 'transactions'
       AND column_name = 'amount';

    IF v_precision IS DISTINCT FROM 12 OR v_scale IS DISTINCT FROM 2 THEN
        RAISE EXCEPTION
            'Tranche 3A stopped: expected public.transactions.amount NUMERIC(12,2), found NUMERIC(%,%). Review the live schema before proceeding.',
            v_precision, v_scale;
    END IF;

    SELECT EXISTS (
        SELECT 1
          FROM pg_catalog.pg_constraint c
         WHERE c.conrelid = 'public.transactions'::regclass
           AND c.conname = 'transactions_amount_precision_by_payment_type_chk'
    ) INTO v_precision_guard_exists;

    IF v_precision_guard_exists THEN
        RAISE EXCEPTION
            'Tranche 3A stopped: transactions_amount_precision_by_payment_type_chk already exists. The database may already contain a partial or later installation.';
    END IF;
END;
$transaction_amount_preflight$
;

ALTER TABLE public.transactions
    ALTER COLUMN amount TYPE NUMERIC(14,4)
    USING amount::NUMERIC(14,4)
;

ALTER TABLE public.transactions
    ADD CONSTRAINT transactions_amount_precision_by_payment_type_chk
    CHECK (
        payment_type = 'event_ticket'
        OR amount = pg_catalog.round(amount, 2)
    ) NOT VALID
;

ALTER TABLE public.transactions
    VALIDATE CONSTRAINT transactions_amount_precision_by_payment_type_chk
;

-- 1. Add precision snapshot columns. Historical ticket orders and source events
--    can be backfilled from the catalogue because these tables permit the needed
--    metadata update. Existing accounting snapshots are immutable, so their new
--    column deliberately remains NULL for legacy UGX/USD snapshots.
ALTER TABLE public.event_ticket_orders
    ADD COLUMN IF NOT EXISTS currency_minor_unit_exponent smallint
;

ALTER TABLE public.accounting_source_events
    ADD COLUMN IF NOT EXISTS source_currency_minor_unit_exponent smallint
;

ALTER TABLE public.accounting_event_ticket_accounting_snapshots
    ADD COLUMN IF NOT EXISTS source_currency_minor_unit_exponent smallint
;

UPDATE public.event_ticket_orders o
   SET currency_minor_unit_exponent = c.minor_unit_exponent
  FROM public.accounting_currency_catalog c
 WHERE c.currency_code = pg_catalog.upper(o.currency_code)
   AND c.is_current IS TRUE
   AND c.is_platform_supported IS TRUE
   AND c.iso_item_type = 'currency'
   AND c.is_fund IS FALSE
   AND c.minor_unit_exponent BETWEEN 0 AND 4
   AND o.currency_minor_unit_exponent IS DISTINCT FROM c.minor_unit_exponent
;

UPDATE public.accounting_source_events e
   SET source_currency_minor_unit_exponent = c.minor_unit_exponent
  FROM public.accounting_currency_catalog c
 WHERE c.currency_code = pg_catalog.upper(e.source_currency)
   AND c.is_current IS TRUE
   AND c.is_platform_supported IS TRUE
   AND c.iso_item_type = 'currency'
   AND c.is_fund IS FALSE
   AND c.minor_unit_exponent BETWEEN 0 AND 4
   AND e.source_currency_minor_unit_exponent IS DISTINCT FROM c.minor_unit_exponent
;

DO $backfill_check$
DECLARE
    v_missing_orders BIGINT;
    v_missing_events BIGINT;
BEGIN
    SELECT count(*) INTO v_missing_orders
      FROM public.event_ticket_orders
     WHERE currency_minor_unit_exponent IS NULL;
    SELECT count(*) INTO v_missing_events
      FROM public.accounting_source_events
     WHERE source_currency_minor_unit_exponent IS NULL;
    IF v_missing_orders > 0 OR v_missing_events > 0 THEN
        RAISE EXCEPTION 'Tranche 3A stopped: precision backfill incomplete (orders %, source events %).',
            v_missing_orders, v_missing_events;
    END IF;
END;
$backfill_check$
;

ALTER TABLE public.event_ticket_orders
    ALTER COLUMN currency_minor_unit_exponent SET NOT NULL
;

ALTER TABLE public.accounting_source_events
    ALTER COLUMN source_currency_minor_unit_exponent SET NOT NULL
;

-- 2. Replace native-ticket currency/precision constraints. Functional-currency
--    constraints on ticket snapshots and accounting source events are preserved.
ALTER TABLE public.event_ticket_orders
    DROP CONSTRAINT IF EXISTS event_ticket_orders_currency_chk,
    DROP CONSTRAINT IF EXISTS event_ticket_orders_currency_precision_chk
;

ALTER TABLE public.event_ticket_orders
    ADD CONSTRAINT event_ticket_orders_currency_chk
        CHECK (currency_code ~ '^[A-Z]{3}$'),
    ADD CONSTRAINT event_ticket_orders_currency_precision_chk
        CHECK (
            currency_minor_unit_exponent BETWEEN 0 AND 4
            AND amount = pg_catalog.round(amount, currency_minor_unit_exponent)
        )
;

ALTER TABLE public.event_ticket_orders
    ADD CONSTRAINT event_ticket_orders_currency_catalog_fk
    FOREIGN KEY (currency_code)
    REFERENCES public.accounting_currency_catalog(currency_code)
    ON DELETE RESTRICT NOT VALID
;

ALTER TABLE public.event_ticket_orders
    VALIDATE CONSTRAINT event_ticket_orders_currency_catalog_fk
;

ALTER TABLE public.accounting_source_events
    DROP CONSTRAINT IF EXISTS accounting_source_events_source_currency_chk,
    DROP CONSTRAINT IF EXISTS accounting_source_events_source_precision_chk
;

ALTER TABLE public.accounting_source_events
    ADD CONSTRAINT accounting_source_events_source_currency_chk
        CHECK (
            (
                event_type IN (
                    'ticket_payment_completed',
                    'ticket_payment_reversed',
                    'ticket_revenue_recognized'
                )
                AND source_currency ~ '^[A-Z]{3}$'
            )
            OR (
                event_type IN ('payment_completed', 'payment_reversed')
                AND source_currency IN ('UGX', 'USD')
            )
        ),
    ADD CONSTRAINT accounting_source_events_source_precision_chk
        CHECK (
            source_currency_minor_unit_exponent BETWEEN 0 AND 4
            AND source_amount = pg_catalog.round(
                source_amount, source_currency_minor_unit_exponent
            )
        )
;

ALTER TABLE public.accounting_source_events
    ADD CONSTRAINT accounting_source_events_source_currency_catalog_fk
    FOREIGN KEY (source_currency)
    REFERENCES public.accounting_currency_catalog(currency_code)
    ON DELETE RESTRICT NOT VALID
;

ALTER TABLE public.accounting_source_events
    VALIDATE CONSTRAINT accounting_source_events_source_currency_catalog_fk
;

-- Legacy snapshots remain untouched and may have NULL precision only for the
-- historical UGX/USD scope. Every new snapshot will receive precision from its
-- immutable event-ticket order through the INSERT trigger below.
ALTER TABLE public.accounting_event_ticket_accounting_snapshots
    DROP CONSTRAINT IF EXISTS accounting_event_ticket_snapshots_source_currency_chk,
    DROP CONSTRAINT IF EXISTS accounting_event_ticket_snapshots_source_amount_chk
;

ALTER TABLE public.accounting_event_ticket_accounting_snapshots
    ADD CONSTRAINT accounting_event_ticket_snapshots_source_currency_chk
        CHECK (source_currency ~ '^[A-Z]{3}$'),
    ADD CONSTRAINT accounting_event_ticket_snapshots_source_amount_chk
        CHECK (
            source_amount > 0
            AND source_amount::text NOT IN ('NaN', 'Infinity', '-Infinity')
            AND (
                (
                    source_currency_minor_unit_exponent IS NULL
                    AND source_currency IN ('UGX', 'USD')
                    AND (
                        (source_currency = 'UGX' AND source_amount = pg_catalog.trunc(source_amount))
                        OR (source_currency = 'USD' AND source_amount = pg_catalog.round(source_amount, 2))
                    )
                )
                OR (
                    source_currency_minor_unit_exponent IS NOT NULL
                    AND source_currency_minor_unit_exponent BETWEEN 0 AND 4
                    AND source_amount = pg_catalog.round(
                        source_amount, source_currency_minor_unit_exponent
                    )
                )
            )
        )
;

ALTER TABLE public.accounting_event_ticket_accounting_snapshots
    ADD CONSTRAINT accounting_event_ticket_snapshots_source_currency_catalog_fk
    FOREIGN KEY (source_currency)
    REFERENCES public.accounting_currency_catalog(currency_code)
    ON DELETE RESTRICT NOT VALID
;

ALTER TABLE public.accounting_event_ticket_accounting_snapshots
    VALIDATE CONSTRAINT accounting_event_ticket_snapshots_source_currency_catalog_fk
;

-- 3. Trigger-side precision snapshot protections. These do not alter or disable
--    the existing snapshot UPDATE/DELETE immutability trigger.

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

DROP TRIGGER IF EXISTS accounting_source_events_currency_precision_guard_trg
    ON public.accounting_source_events
;

CREATE TRIGGER accounting_source_events_currency_precision_guard_trg
BEFORE INSERT OR UPDATE ON public.accounting_source_events
FOR EACH ROW
EXECUTE FUNCTION public.accounting_source_event_currency_precision_guard()
;

DROP TRIGGER IF EXISTS accounting_event_ticket_snapshot_currency_precision_guard_trg
    ON public.accounting_event_ticket_accounting_snapshots
;

CREATE TRIGGER accounting_event_ticket_snapshot_currency_precision_guard_trg
BEFORE INSERT ON public.accounting_event_ticket_accounting_snapshots
FOR EACH ROW
EXECUTE FUNCTION public.accounting_event_ticket_snapshot_currency_precision_guard()
;

REVOKE ALL ON FUNCTION public.accounting_source_event_currency_precision_guard() FROM PUBLIC, anon, authenticated
;

REVOKE ALL ON FUNCTION public.accounting_event_ticket_snapshot_currency_precision_guard() FROM PUBLIC, anon, authenticated
;

-- 4. Replace the order guard. Existing order identity/transaction-link protections
--    remain; precision is added as another immutable identity snapshot.

CREATE OR REPLACE FUNCTION public.guard_event_ticket_order()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_event_church_id UUID;
    v_host_church_id UUID;
    v_pricing_type TEXT;
    v_ticket_price NUMERIC;
    v_event_currency TEXT;
    v_currency_minor_unit SMALLINT;

    v_transaction_church_id UUID;
    v_transaction_user_id UUID;
    v_transaction_reference TEXT;
    v_transaction_amount NUMERIC;
    v_transaction_currency TEXT;
    v_transaction_type TEXT;
BEGIN
    IF TG_OP = 'UPDATE' THEN
        IF NEW.id IS DISTINCT FROM OLD.id
           OR NEW.church_id IS DISTINCT FROM OLD.church_id
           OR NEW.event_id IS DISTINCT FROM OLD.event_id
           OR NEW.buyer_user_id IS DISTINCT FROM OLD.buyer_user_id
           OR NEW.merchant_reference IS DISTINCT FROM OLD.merchant_reference
           OR NEW.amount IS DISTINCT FROM OLD.amount
           OR NEW.currency_code IS DISTINCT FROM OLD.currency_code
           OR NEW.currency_minor_unit_exponent IS DISTINCT FROM OLD.currency_minor_unit_exponent
           OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
            RAISE EXCEPTION 'Event-ticket order identity and price snapshots are immutable.'
                USING ERRCODE = '55000';
        END IF;

        IF OLD.transaction_id IS NOT NULL
           AND NEW.transaction_id IS DISTINCT FROM OLD.transaction_id THEN
            RAISE EXCEPTION 'An event-ticket order transaction link cannot be replaced.'
                USING ERRCODE = '55000';
        END IF;
    ELSE
        SELECT e.church_id, e.host_church_id, e.pricing_type, e.ticket_price, e.currency_code
          INTO v_event_church_id, v_host_church_id, v_pricing_type, v_ticket_price, v_event_currency
          FROM public.events e
         WHERE e.id = NEW.event_id
         FOR KEY SHARE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'The event for this ticket order does not exist.' USING ERRCODE = '23503';
        END IF;

        IF v_event_church_id IS NULL OR NEW.church_id IS DISTINCT FROM v_event_church_id THEN
            RAISE EXCEPTION 'Ticket revenue must belong to the event''s configured church.' USING ERRCODE = '23514';
        END IF;

        IF v_host_church_id IS NOT NULL AND v_host_church_id IS DISTINCT FROM v_event_church_id THEN
            RAISE EXCEPTION 'Ticket checkout is disabled when the event host and revenue-recipient church differ.'
                USING ERRCODE = '23514';
        END IF;

        IF v_pricing_type IS DISTINCT FROM 'paid'
           OR v_ticket_price IS NULL OR v_ticket_price <= 0 THEN
            RAISE EXCEPTION 'Only positively priced paid events can have ticket orders.' USING ERRCODE = '23514';
        END IF;

        IF v_event_currency IS NULL OR v_event_currency !~ '^[A-Z]{3}$' THEN
            RAISE EXCEPTION 'The event ticket currency is missing or invalid.' USING ERRCODE = '22023';
        END IF;

        v_currency_minor_unit := public.accounting_currency_minor_unit(v_event_currency);
        IF NOT EXISTS (
            SELECT 1 FROM public.accounting_church_currencies cc
             WHERE cc.church_id = v_event_church_id
               AND cc.currency_code = v_event_currency
               AND cc.is_enabled IS TRUE
        ) THEN
            RAISE EXCEPTION 'The event currency is not enabled for the receiving church.' USING ERRCODE = '22023';
        END IF;

        IF NEW.currency_minor_unit_exponent IS DISTINCT FROM v_currency_minor_unit
           OR v_ticket_price <> pg_catalog.round(v_ticket_price, v_currency_minor_unit) THEN
            RAISE EXCEPTION 'Ticket order precision must match the current platform-supported ISO currency precision.'
                USING ERRCODE = '23514';
        END IF;

        IF NEW.amount IS DISTINCT FROM v_ticket_price
           OR NEW.currency_code IS DISTINCT FROM v_event_currency THEN
            RAISE EXCEPTION 'Ticket order amount and currency must match the event price snapshot.'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    -- A transaction may be attached at creation or linked once after it is created.
    IF NEW.transaction_id IS NOT NULL
       AND (TG_OP = 'INSERT' OR NEW.transaction_id IS DISTINCT FROM OLD.transaction_id) THEN
        SELECT t.church_id, t.user_id, t.merchant_reference, t.amount, t.currency, t.payment_type
          INTO v_transaction_church_id, v_transaction_user_id, v_transaction_reference,
               v_transaction_amount, v_transaction_currency, v_transaction_type
          FROM public.transactions t
         WHERE t.id = NEW.transaction_id
         FOR KEY SHARE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'The linked payment transaction does not exist.' USING ERRCODE = '23503';
        END IF;

        IF v_transaction_church_id IS DISTINCT FROM NEW.church_id
           OR v_transaction_user_id IS DISTINCT FROM NEW.buyer_user_id
           OR v_transaction_reference IS DISTINCT FROM NEW.merchant_reference
           OR v_transaction_amount IS DISTINCT FROM NEW.amount
           OR pg_catalog.upper(v_transaction_currency) IS DISTINCT FROM NEW.currency_code
           OR v_transaction_type IS DISTINCT FROM 'event_ticket' THEN
            RAISE EXCEPTION 'The linked transaction does not match this event-ticket order.'
                USING ERRCODE = '23514';
        END IF;
    END IF;

    NEW.updated_at := pg_catalog.clock_timestamp();
    RETURN NEW;
END;
$function$
;

-- 5. Update the authenticated order-creation RPC. It uses the ISO catalogue,
--    requires the currency to be enabled for the revenue-recipient church, and
--    records the resolved order-time minor-unit exponent.
CREATE OR REPLACE FUNCTION public.event_ticket_create_order(p_event_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_buyer UUID := auth.uid();
    v_event RECORD;
    v_existing RECORD;
    v_order_id UUID;
    v_reference TEXT;
    v_now TIMESTAMPTZ := pg_catalog.clock_timestamp();
    v_event_deadline TIMESTAMPTZ;
    v_minor_unit SMALLINT;
BEGIN
    IF v_buyer IS NULL OR NOT public.is_current_user_active() THEN
        RAISE EXCEPTION 'An active, unblocked signed-in member is required to purchase an event ticket.'
            USING ERRCODE = '42501';
    END IF;

    IF p_event_id IS NULL THEN
        RAISE EXCEPTION 'An event is required.' USING ERRCODE = '22023';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_event_id::TEXT || ':' || v_buyer::TEXT, 0)
    );

    SELECT e.id, e.church_id, e.host_church_id, e.pricing_type,
           e.ticket_price, pg_catalog.upper(e.currency_code) AS currency_code,
           e.event_date
      INTO v_event
      FROM public.events e
     WHERE e.id = p_event_id
       AND public.can_view_event(e.id)
     FOR SHARE OF e;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'You are not authorised to purchase a ticket for this event.'
            USING ERRCODE = '42501';
    END IF;

    IF v_event.pricing_type IS DISTINCT FROM 'paid'
       OR v_event.ticket_price IS NULL
       OR v_event.ticket_price <= 0
       OR v_event.ticket_price > 1000000000 THEN
        RAISE EXCEPTION 'Ticket checkout is available only for positively priced paid events.'
            USING ERRCODE = '55000';
    END IF;

    IF v_event.event_date IS NULL THEN
        RAISE EXCEPTION 'This event has no valid event date; ticket checkout cannot proceed.'
            USING ERRCODE = '23514';
    END IF;

    IF v_event.church_id IS NULL THEN
        RAISE EXCEPTION 'This event does not have a configured revenue-recipient church.'
            USING ERRCODE = '23514';
    END IF;

    IF v_event.host_church_id IS NOT NULL
       AND v_event.host_church_id IS DISTINCT FROM v_event.church_id THEN
        RAISE EXCEPTION 'Ticket checkout is disabled because the event host and revenue-recipient church differ.'
            USING ERRCODE = '23514';
    END IF;

    IF v_event.currency_code IS NULL OR v_event.currency_code !~ '^[A-Z]{3}$' THEN
        RAISE EXCEPTION 'The event ticket currency is missing or invalid.'
            USING ERRCODE = '22023';
    END IF;

    -- Resolve precision from the installed ISO 4217 catalogue. This helper
    -- rejects currencies that are not current and platform-supported.
    v_minor_unit := public.accounting_currency_minor_unit(v_event.currency_code);

    -- A currency must also be explicitly enabled by the receiving church.
    IF NOT EXISTS (
        SELECT 1
          FROM public.accounting_church_currencies cc
         WHERE cc.church_id = v_event.church_id
           AND cc.currency_code = v_event.currency_code
           AND cc.is_enabled IS TRUE
    ) THEN
        RAISE EXCEPTION 'The event currency is not enabled for the receiving church.'
            USING ERRCODE = '22023';
    END IF;

    IF v_minor_unit IS NULL OR v_minor_unit < 0 OR v_minor_unit > 4
       OR v_event.ticket_price <> pg_catalog.round(v_event.ticket_price, v_minor_unit) THEN
        RAISE EXCEPTION 'The event ticket price exceeds the ISO currency precision.'
            USING ERRCODE = '23514';
    END IF;

    -- Match the registration cutoff rule: registration closes at midnight UTC
    -- immediately after the event's UTC calendar day.
    v_event_deadline :=
        (((v_event.event_date AT TIME ZONE 'UTC')::DATE + 1)::TIMESTAMP AT TIME ZONE 'UTC');
    IF v_now >= v_event_deadline THEN
        RAISE EXCEPTION 'Ticket checkout is closed because this event has ended.'
            USING ERRCODE = '55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM public.churches c
        WHERE c.id = v_event.church_id
          AND pg_catalog.lower(COALESCE(c.status, '')) = 'approved'
          AND NULLIF(pg_catalog.btrim(c.pesapal_consumer_key), '') IS NOT NULL
          AND NULLIF(pg_catalog.btrim(c.pesapal_consumer_secret), '') IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'The event church is not approved or has not completed Pesapal setup.'
            USING ERRCODE = '55000';
    END IF;

    -- Never release an expired PENDING attempt based only on its local TTL.
    -- Its Pesapal state must first be verified by the server. Reuse the same
    -- order when safe; this avoids issuing duplicate provider payment requests.
    SELECT o.id, o.church_id, o.event_id, o.buyer_user_id,
           o.merchant_reference, o.transaction_id, o.amount, o.currency_code,
           o.currency_minor_unit_exponent,
           o.payment_status, o.ticket_status, o.expires_at,
           o.pesapal_redirect_url, o.pesapal_submitted_at
      INTO v_existing
      FROM public.event_ticket_orders o
     WHERE o.event_id = p_event_id
       AND o.buyer_user_id = v_buyer
       AND o.payment_status IN ('PENDING', 'COMPLETED')
     ORDER BY o.created_at DESC
     LIMIT 1
     FOR UPDATE;

    IF FOUND THEN
        IF v_existing.payment_status = 'PENDING'
           AND v_existing.transaction_id IS NULL THEN
            UPDATE public.event_ticket_orders o
               SET expires_at = v_now + INTERVAL '30 minutes'
             WHERE o.id = v_existing.id;
            SELECT o.expires_at INTO v_existing.expires_at
              FROM public.event_ticket_orders o WHERE o.id = v_existing.id;
        END IF;

        RETURN pg_catalog.jsonb_build_object(
            'order_id', v_existing.id,
            'merchant_reference', v_existing.merchant_reference,
            'church_id', v_existing.church_id,
            'event_id', v_existing.event_id,
            'amount', v_existing.amount,
            'currency_code', v_existing.currency_code,
            'currency_minor_unit_exponent', v_existing.currency_minor_unit_exponent,
            'payment_status', v_existing.payment_status,
            'ticket_status', v_existing.ticket_status,
            'transaction_id', v_existing.transaction_id,
            'expires_at', v_existing.expires_at,
            'pesapal_redirect_url', v_existing.pesapal_redirect_url,
            'existing_order', TRUE,
            'already_issued', (v_existing.ticket_status = 'ISSUED')
        );
    END IF;

    v_order_id := gen_random_uuid();
    v_reference := 'BM-TICKET-' || gen_random_uuid()::TEXT;

    INSERT INTO public.event_ticket_orders (
        id, church_id, event_id, buyer_user_id,
        merchant_reference, amount, currency_code, currency_minor_unit_exponent
    ) VALUES (
        v_order_id, v_event.church_id, v_event.id, v_buyer,
        v_reference, v_event.ticket_price, v_event.currency_code, v_minor_unit
    );

    RETURN pg_catalog.jsonb_build_object(
        'order_id', v_order_id,
        'merchant_reference', v_reference,
        'church_id', v_event.church_id,
        'event_id', v_event.id,
        'amount', v_event.ticket_price,
        'currency_code', v_event.currency_code,
        'currency_minor_unit_exponent', v_minor_unit,
        'payment_status', 'PENDING',
        'ticket_status', 'NOT_ISSUED',
        'transaction_id', NULL,
        'expires_at', v_now + INTERVAL '30 minutes',
        'pesapal_redirect_url', NULL,
        'existing_order', FALSE,
        'already_issued', FALSE
    );
END;
$function$
;

-- 6. Update the service-role accounting processor. Source precision is checked
--    against the order-time snapshot; functional-currency conversion and journal
--    creation remain the existing UGX/USD accounting workflow.
CREATE OR REPLACE FUNCTION public.accounting_process_event_ticket_transaction(p_transaction_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_role TEXT := COALESCE(auth.role(), pg_catalog.current_setting('request.jwt.claim.role', TRUE), '');
    v_tx RECORD;
    v_order RECORD;
    v_event_type TEXT;
    v_source_event_id UUID;
    v_receipt_source_event_id UUID;
    v_source_event_status TEXT;
    v_event_at TIMESTAMPTZ;
    v_functional_currency TEXT;
    v_timezone TEXT;
    v_threshold NUMERIC(20,4);
    v_rate NUMERIC(20,10);
    v_rate_id UUID;
    v_functional_amount NUMERIC(20,4);
    v_scale SMALLINT;
    v_source_scale SMALLINT;
    v_transaction_date DATE;
    v_mapping RECORD;
    v_snapshot RECORD;
    v_snapshot_exists BOOLEAN := FALSE;
    v_journal_id UUID;
    v_journal_type TEXT;
    v_journal_result JSONB;
    v_setup_completed_at TIMESTAMPTZ;
    v_revenue_journal RECORD;
BEGIN
    IF v_role IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Only the trusted server payment integration may capture event-ticket accounting events.' USING ERRCODE = '42501';
    END IF;
    IF p_transaction_id IS NULL THEN
        RAISE EXCEPTION 'A payment transaction ID is required.' USING ERRCODE = '22023';
    END IF;

    SELECT t.id, t.church_id, t.user_id, t.merchant_reference, t.amount,
           pg_catalog.upper(COALESCE(t.currency,'UGX')) AS currency,
           t.payment_type, t.payment_method, t.status,
           t.pesapal_completed_at, t.pesapal_reversed_at
      INTO v_tx
      FROM public.transactions t
     WHERE t.id = p_transaction_id
     FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'The Pesapal transaction was not found.' USING ERRCODE = 'P0002';
    END IF;

    IF v_tx.payment_type IS DISTINCT FROM 'event_ticket'
       OR pg_catalog.lower(COALESCE(v_tx.payment_method,'')) IS DISTINCT FROM 'pesapal'
       OR v_tx.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}$' THEN
        RAISE EXCEPTION 'This is not a valid BelieversMeet Pesapal event-ticket transaction.' USING ERRCODE = '23514';
    END IF;

    IF v_tx.status NOT IN ('COMPLETED','REVERSED') THEN
        RAISE EXCEPTION 'Only verified COMPLETED or REVERSED ticket payments can be captured.' USING ERRCODE = '55000';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_tx.church_id::TEXT, 0));

    SELECT o.id, o.church_id, o.event_id, o.buyer_user_id, o.merchant_reference,
           o.amount, o.currency_code, o.currency_minor_unit_exponent,
           o.payment_status, o.ticket_status
      INTO v_order
      FROM public.event_ticket_orders o
     WHERE o.transaction_id = p_transaction_id
     FOR UPDATE;
    IF NOT FOUND
       OR v_order.church_id IS DISTINCT FROM v_tx.church_id
       OR v_order.buyer_user_id IS DISTINCT FROM v_tx.user_id
       OR v_order.merchant_reference IS DISTINCT FROM v_tx.merchant_reference
       OR v_order.amount IS DISTINCT FROM v_tx.amount
       OR v_order.currency_code IS DISTINCT FROM v_tx.currency THEN
        RAISE EXCEPTION 'The Pesapal transaction does not match its event-ticket order.' USING ERRCODE = '23514';
    END IF;

    -- Use the immutable order-time exponent, not today's catalogue value.
    v_source_scale := v_order.currency_minor_unit_exponent;
    IF v_source_scale IS NULL OR v_source_scale < 0 OR v_source_scale > 4
       OR v_tx.amount IS NULL OR v_tx.amount <= 0
       OR v_tx.amount::TEXT IN ('NaN','Infinity','-Infinity')
       OR v_tx.amount <> pg_catalog.round(v_tx.amount, v_source_scale) THEN
        RAISE EXCEPTION 'The ticket transaction amount does not match its order-time ISO currency precision.'
            USING ERRCODE = '23514';
    END IF;

    v_event_type := CASE v_tx.status
        WHEN 'COMPLETED' THEN 'ticket_payment_completed'
        ELSE 'ticket_payment_reversed'
    END;
    v_event_at := CASE v_event_type
        WHEN 'ticket_payment_completed' THEN v_tx.pesapal_completed_at
        ELSE v_tx.pesapal_reversed_at
    END;

    INSERT INTO public.accounting_source_events (
        church_id, source_type, source_transaction_id, event_type,
        source_event_at, status, source_reference, source_amount, source_currency,
        source_currency_minor_unit_exponent
    ) VALUES (
        v_tx.church_id, 'pesapal_transaction', p_transaction_id, v_event_type,
        v_event_at, 'requires_review', v_tx.merchant_reference,
        v_tx.amount, v_tx.currency, v_source_scale
    )
    ON CONFLICT (church_id, source_type, source_transaction_id, event_type) DO NOTHING;

    SELECT e.id, e.status, e.source_event_at
      INTO v_source_event_id, v_source_event_status, v_event_at
      FROM public.accounting_source_events e
     WHERE e.church_id = v_tx.church_id
       AND e.source_type = 'pesapal_transaction'
       AND e.source_transaction_id = p_transaction_id
       AND e.event_type = v_event_type
     FOR UPDATE;

    IF v_tx.status = 'REVERSED' THEN
        SELECT e.id, j.id, j.status
          INTO v_receipt_source_event_id, v_journal_id, v_journal_type
          FROM public.accounting_source_events e
          JOIN public.accounting_journals j
            ON j.church_id = e.church_id AND j.source_event_id = e.id
         WHERE e.church_id = v_tx.church_id
           AND e.source_type = 'pesapal_transaction'
           AND e.source_transaction_id = p_transaction_id
           AND e.event_type = 'ticket_payment_completed'
           AND j.source_type = 'event_ticket_payment'
         FOR UPDATE OF e, j;

        IF v_journal_id IS NULL THEN
            IF v_tx.pesapal_completed_at IS NOT NULL THEN
                INSERT INTO public.accounting_source_events (
                    church_id, source_type, source_transaction_id, event_type,
                    source_event_at, status, source_reference, source_amount,
                    source_currency, source_currency_minor_unit_exponent,
                    error_message, processed_at
                ) VALUES (
                    v_tx.church_id, 'pesapal_transaction', p_transaction_id,
                    'ticket_payment_completed', v_tx.pesapal_completed_at,
                    'requires_review', v_tx.merchant_reference, v_tx.amount,
                    v_tx.currency, v_source_scale,
                    'Payment completion preceded reversal, but no deferred-revenue receipt journal was captured.',
                    pg_catalog.clock_timestamp()
                )
                ON CONFLICT (church_id, source_type, source_transaction_id, event_type) DO NOTHING;

                SELECT e.id INTO v_receipt_source_event_id
                  FROM public.accounting_source_events e
                 WHERE e.church_id = v_tx.church_id
                   AND e.source_type = 'pesapal_transaction'
                   AND e.source_transaction_id = p_transaction_id
                   AND e.event_type = 'ticket_payment_completed'
                 FOR UPDATE;

                IF v_receipt_source_event_id IS NOT NULL THEN
                    PERFORM public.accounting_mark_source_event_review(
                        v_tx.church_id, v_receipt_source_event_id,
                        'The payment completed before reversal, but its receipt journal is missing. Reconcile the payment and settlement before closing the completion event.',
                        'Completed event-ticket payment has no matching deferred-revenue receipt journal.',
                        pg_catalog.jsonb_build_object('transaction_id',p_transaction_id,'merchant_reference',v_tx.merchant_reference)
                    );
                END IF;
            END IF;

            PERFORM public.accounting_mark_source_event_review(
                v_tx.church_id, v_source_event_id,
                'A provider-verified ticket payment reversal has no captured receipt journal. Manual payment and settlement reconciliation is required.',
                'Event-ticket Pesapal reversal arrived without a matching receipt journal.',
                pg_catalog.jsonb_build_object('transaction_id',p_transaction_id,'merchant_reference',v_tx.merchant_reference)
            );
            RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review','automatic_reversal',FALSE);
        END IF;

        IF v_journal_type IN ('draft','submitted','approved') THEN
            UPDATE public.accounting_journals
               SET status = 'voided',
                   voided_by = NULL,
                   voided_at = pg_catalog.clock_timestamp(),
                   void_reason = 'Provider-verified Pesapal reversal before ledger posting; manual settlement/refund reconciliation remains required.'
             WHERE church_id = v_tx.church_id AND id = v_journal_id;
        END IF;

        PERFORM public.accounting_mark_source_event_review(
            v_tx.church_id, v_source_event_id,
            'The ticket payment was reversed by Pesapal. Reconcile provider settlement/refund records; posted receipt or revenue journals must be reversed through the approved accounting workflow.',
            'Provider-verified event-ticket payment reversal requires settlement/refund reconciliation.',
            pg_catalog.jsonb_build_object('transaction_id',p_transaction_id,'receipt_journal_id',v_journal_id,'receipt_journal_status',v_journal_type,'receipt_source_event_id',v_receipt_source_event_id)
        );

        UPDATE public.accounting_source_events
           SET status = 'requires_review',
               error_message = 'Payment reversal requires manual settlement/refund review.',
               processed_at = pg_catalog.clock_timestamp()
         WHERE church_id = v_tx.church_id
           AND source_type = 'pesapal_transaction'
           AND source_transaction_id = p_transaction_id
           AND event_type = 'ticket_payment_completed';

        -- A reversal must also stop any not-yet-posted revenue-recognition
        -- journal. Merely flagging its source event is insufficient because the
        -- standard journal-posting RPC does not use source-event review state as
        -- a posting gate. Void only draft/submitted/approved recognition journals;
        -- a posted journal is immutable and requires the normal approved reversal.
        FOR v_revenue_journal IN
            SELECT e.id AS source_event_id, j.id AS journal_id, j.status AS journal_status
              FROM public.accounting_source_events e
              JOIN public.accounting_journals j
                ON j.church_id = e.church_id
               AND j.source_event_id = e.id
             WHERE e.church_id = v_tx.church_id
               AND e.source_type = 'pesapal_transaction'
               AND e.source_transaction_id = p_transaction_id
               AND e.event_type = 'ticket_revenue_recognized'
             FOR UPDATE OF e, j
        LOOP
            IF v_revenue_journal.journal_status IN ('draft','submitted','approved') THEN
                UPDATE public.accounting_journals
                   SET status = 'voided',
                       voided_by = NULL,
                       voided_at = pg_catalog.clock_timestamp(),
                       void_reason = 'Provider-verified ticket payment reversal before revenue-recognition journal posting; manual settlement/refund reconciliation remains required.'
                 WHERE church_id = v_tx.church_id
                   AND id = v_revenue_journal.journal_id;

                INSERT INTO public.accounting_audit_log (
                    church_id, actor_user_id, action, entity_type, entity_id,
                    description, metadata
                ) VALUES (
                    v_tx.church_id, NULL, 'journal_voided', 'journal', v_revenue_journal.journal_id,
                    'Unposted event-ticket revenue-recognition journal voided after provider-verified payment reversal.',
                    pg_catalog.jsonb_build_object(
                        'transaction_id', p_transaction_id,
                        'merchant_reference', v_tx.merchant_reference,
                        'source_event_id', v_revenue_journal.source_event_id,
                        'receipt_journal_id', v_journal_id
                    )
                );
            END IF;

            UPDATE public.accounting_source_events
               SET status = 'requires_review',
                   error_message = CASE
                       WHEN v_revenue_journal.journal_status = 'posted'
                           THEN 'Payment reversal occurred after ticket revenue was posted; an approved reversing journal and settlement/refund review are required.'
                       ELSE 'Payment reversal voided the unposted ticket revenue-recognition journal; settlement/refund review is required.'
                   END,
                   processed_at = pg_catalog.clock_timestamp()
             WHERE church_id = v_tx.church_id
               AND id = v_revenue_journal.source_event_id;
        END LOOP;

        RETURN pg_catalog.jsonb_build_object(
            'event_id',v_source_event_id,
            'journal_id',v_journal_id,
            'status','requires_review',
            'automatic_reversal',FALSE
        );
    END IF;

    IF v_event_at IS NULL THEN
        PERFORM public.accounting_mark_source_event_review(
            v_tx.church_id, v_source_event_id,
            'No first-verified Pesapal completion timestamp exists. Manual accounting-date review is required.',
            'Event-ticket payment has no reliable provider completion timestamp.',
            pg_catalog.jsonb_build_object('merchant_reference',v_tx.merchant_reference)
        );
        RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
    END IF;

    IF v_source_event_status IN ('journal_created','journal_posted') THEN
        SELECT j.id INTO v_journal_id
          FROM public.accounting_journals j
         WHERE j.church_id = v_tx.church_id AND j.source_event_id = v_source_event_id;
        RETURN pg_catalog.jsonb_build_object(
            'event_id',v_source_event_id,
            'journal_id',v_journal_id,
            'status',v_source_event_status,
            'idempotent_replay',TRUE
        );
    END IF;

    SELECT s.functional_currency, s.timezone_name, s.journal_approval_threshold, s.setup_completed_at
      INTO v_functional_currency, v_timezone, v_threshold, v_setup_completed_at
      FROM public.accounting_settings s
     WHERE s.church_id = v_tx.church_id
     FOR SHARE;
    IF NOT FOUND OR v_setup_completed_at IS NULL THEN
        PERFORM public.accounting_mark_source_event_review(
            v_tx.church_id, v_source_event_id,
            'Church accounting setup has not been completed.',
            'Verified event-ticket payment requires initialized church accounting.',
            pg_catalog.jsonb_build_object('merchant_reference',v_tx.merchant_reference)
        );
        RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
    END IF;

    IF v_functional_currency NOT IN ('UGX','USD')
       OR v_source_scale IS NULL OR v_source_scale < 0 OR v_source_scale > 4
       OR v_tx.amount IS NULL OR v_tx.amount <= 0
       OR v_tx.amount::TEXT IN ('NaN','Infinity','-Infinity')
       OR v_tx.amount <> pg_catalog.round(v_tx.amount, v_source_scale) THEN
        PERFORM public.accounting_mark_source_event_review(
            v_tx.church_id, v_source_event_id,
            'Ticket payment functional currency or source amount precision is outside the supported accounting scope.',
            'Event-ticket payment failed source currency/amount precision validation.',
            pg_catalog.jsonb_build_object('source_currency',v_tx.currency,'source_amount',v_tx.amount,'functional_currency',v_functional_currency)
        );
        RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
    END IF;

    v_transaction_date := (v_event_at AT TIME ZONE v_timezone)::DATE;
    v_scale := public.accounting_currency_minor_unit(v_functional_currency);
    IF v_scale IS NULL THEN
        PERFORM public.accounting_mark_source_event_review(
            v_tx.church_id, v_source_event_id,
            'Functional-currency precision metadata is missing.',
            'Event-ticket payment cannot resolve functional-currency precision.',
            pg_catalog.jsonb_build_object('functional_currency',v_functional_currency)
        );
        RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
    END IF;

    SELECT s.* INTO v_snapshot
      FROM public.accounting_event_ticket_accounting_snapshots s
     WHERE s.transaction_id = p_transaction_id
     FOR UPDATE;
    v_snapshot_exists := FOUND;

    IF NOT v_snapshot_exists THEN
        SELECT m.* INTO v_mapping
          FROM public.accounting_event_ticket_mappings m
         WHERE m.church_id = v_tx.church_id AND m.is_active IS TRUE
         FOR SHARE;
        IF NOT FOUND THEN
            PERFORM public.accounting_mark_source_event_review(
                v_tx.church_id, v_source_event_id,
                'No active event-ticket accounting mapping is configured for this church.',
                'Verified event-ticket payment has no active deferred-revenue mapping.',
                pg_catalog.jsonb_build_object('church_id',v_tx.church_id)
            );
            RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
        END IF;

        IF v_tx.currency = v_functional_currency THEN
            v_rate := 1;
            v_rate_id := NULL;
        ELSE
            SELECT r.rate_id, r.rate_value INTO v_rate_id, v_rate
              FROM public.accounting_select_approved_exchange_rate(
                  v_tx.church_id, v_tx.currency, v_functional_currency, v_transaction_date, 'spot'
              ) r;
            IF NOT FOUND OR v_rate IS NULL OR v_rate <= 0
               OR v_rate::TEXT IN ('NaN','Infinity','-Infinity') THEN
                PERFORM public.accounting_mark_source_event_review(
                    v_tx.church_id, v_source_event_id,
                    'No approved effective spot rate exists for the ticket payment currency on its verified payment date.',
                    'Event-ticket payment requires an approved transaction-date spot rate.',
                    pg_catalog.jsonb_build_object('source_currency',v_tx.currency,'functional_currency',v_functional_currency,'transaction_date',v_transaction_date)
                );
                RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
            END IF;
        END IF;

        v_functional_amount := pg_catalog.round(v_tx.amount * v_rate, v_scale);
        IF v_functional_amount <= 0 OR v_functional_amount::TEXT IN ('NaN','Infinity','-Infinity') THEN
            PERFORM public.accounting_mark_source_event_review(
                v_tx.church_id, v_source_event_id,
                'Converted ticket payment amount is invalid or rounds to zero.',
                'Event-ticket payment produced an invalid functional-currency amount.',
                pg_catalog.jsonb_build_object('source_amount',v_tx.amount,'exchange_rate',v_rate)
            );
            RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
        END IF;

        IF NOT EXISTS (
            SELECT 1 FROM public.accounting_accounts a
             WHERE a.church_id = v_tx.church_id AND a.id = v_mapping.clearing_account_id
               AND a.account_type='asset' AND a.normal_balance='debit'
               AND a.currency_code=v_functional_currency AND a.is_active IS TRUE AND a.allow_direct_posting IS TRUE
        ) OR NOT EXISTS (
            SELECT 1 FROM public.accounting_accounts a
             WHERE a.church_id = v_tx.church_id AND a.id = v_mapping.deferred_revenue_account_id
               AND a.account_type='liability' AND a.normal_balance='credit'
               AND a.currency_code=v_functional_currency AND a.is_active IS TRUE AND a.allow_direct_posting IS TRUE
        ) OR NOT EXISTS (
            SELECT 1 FROM public.accounting_accounts a
             WHERE a.church_id = v_tx.church_id AND a.id = v_mapping.ticket_income_account_id
               AND a.account_type='income' AND a.normal_balance='credit'
               AND a.currency_code=v_functional_currency AND a.is_active IS TRUE AND a.allow_direct_posting IS TRUE
        ) OR NOT EXISTS (
            SELECT 1 FROM public.accounting_funds f
             WHERE f.church_id = v_tx.church_id AND f.id = v_mapping.fund_id AND f.is_active IS TRUE
        ) OR (v_mapping.department_id IS NOT NULL AND NOT EXISTS (
            SELECT 1 FROM public.accounting_departments d
             WHERE d.church_id = v_tx.church_id AND d.id = v_mapping.department_id AND d.is_active IS TRUE
        )) THEN
            PERFORM public.accounting_mark_source_event_review(
                v_tx.church_id, v_source_event_id,
                'The ticket accounting mapping contains an inactive, non-postable or unsuitable account/fund/department.',
                'Event-ticket deferred-revenue mapping failed live ledger validation.',
                pg_catalog.jsonb_build_object('mapping_id',v_mapping.id,'mapping_version',v_mapping.mapping_version)
            );
            RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
        END IF;

        INSERT INTO public.accounting_event_ticket_accounting_snapshots (
            transaction_id, church_id, order_id, payment_source_event_id,
            mapping_id, mapping_version, clearing_account_id,
            deferred_revenue_account_id, ticket_income_account_id,
            fund_id, department_id, source_amount, source_currency,
            source_currency_minor_unit_exponent,
            functional_currency, exchange_rate, exchange_rate_id, functional_amount
        ) VALUES (
            p_transaction_id, v_tx.church_id, v_order.id, v_source_event_id,
            v_mapping.id, v_mapping.mapping_version, v_mapping.clearing_account_id,
            v_mapping.deferred_revenue_account_id, v_mapping.ticket_income_account_id,
            v_mapping.fund_id, v_mapping.department_id, v_tx.amount, v_tx.currency,
            v_source_scale, v_functional_currency, v_rate, v_rate_id, v_functional_amount
        )
        ON CONFLICT (transaction_id) DO NOTHING;

        SELECT s.* INTO v_snapshot
          FROM public.accounting_event_ticket_accounting_snapshots s
         WHERE s.transaction_id = p_transaction_id
         FOR UPDATE;
    END IF;

    IF v_snapshot.church_id IS DISTINCT FROM v_tx.church_id
       OR v_snapshot.order_id IS DISTINCT FROM v_order.id
       OR v_snapshot.payment_source_event_id IS DISTINCT FROM v_source_event_id
       OR v_snapshot.source_amount IS DISTINCT FROM v_tx.amount
       OR v_snapshot.source_currency IS DISTINCT FROM v_tx.currency
       OR (v_snapshot.source_currency_minor_unit_exponent IS NOT NULL
           AND v_snapshot.source_currency_minor_unit_exponent IS DISTINCT FROM v_source_scale)
       OR (v_snapshot.source_currency_minor_unit_exponent IS NULL
           AND v_tx.currency NOT IN ('UGX','USD'))
       OR v_snapshot.functional_currency IS DISTINCT FROM v_functional_currency THEN
        PERFORM public.accounting_mark_source_event_review(
            v_tx.church_id, v_source_event_id,
            'The immutable ticket accounting snapshot does not match the verified payment transaction.',
            'Event-ticket payment snapshot integrity validation failed.',
            pg_catalog.jsonb_build_object('transaction_id',p_transaction_id)
        );
        RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'status','requires_review');
    END IF;

    UPDATE public.accounting_source_events
       SET functional_currency = v_snapshot.functional_currency,
           exchange_rate = v_snapshot.exchange_rate,
           functional_amount = v_snapshot.functional_amount,
           error_message = NULL
     WHERE church_id = v_tx.church_id AND id = v_source_event_id;

    SELECT j.id, j.source_type INTO v_journal_id, v_journal_type
      FROM public.accounting_journals j
     WHERE j.church_id = v_tx.church_id AND j.source_event_id = v_source_event_id;
    IF FOUND THEN
        IF v_journal_type IS DISTINCT FROM 'event_ticket_payment' THEN
            PERFORM public.accounting_mark_source_event_review(
                v_tx.church_id, v_source_event_id,
                'An accounting journal exists for this source event but has an unexpected journal source type.',
                'Event-ticket payment source event is linked to an unexpected journal type.',
                pg_catalog.jsonb_build_object('journal_id',v_journal_id,'journal_source_type',v_journal_type)
            );
            RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'journal_id',v_journal_id,'status','requires_review');
        END IF;
        RETURN pg_catalog.jsonb_build_object('event_id',v_source_event_id,'journal_id',v_journal_id,'status','journal_created','idempotent_replay',TRUE);
    END IF;

    v_journal_result := public.accounting_event_ticket_create_journal(
        v_tx.church_id,
        v_source_event_id,
        v_transaction_date,
        v_snapshot.functional_currency,
        v_snapshot.functional_amount,
        'event_ticket_payment',
        v_snapshot.clearing_account_id,
        v_snapshot.deferred_revenue_account_id,
        v_snapshot.fund_id,
        v_snapshot.department_id,
        'Deferred event ticket receipt (' || v_tx.merchant_reference || ')',
        'Pesapal clearing for event ticket ' || v_tx.merchant_reference,
        'Deferred ticket revenue for ' || v_tx.merchant_reference
    );

    RETURN v_journal_result || pg_catalog.jsonb_build_object(
        'event_id',v_source_event_id,
        'transaction_id',p_transaction_id,
        'accounting_treatment','deferred_ticket_revenue'
    );
END;
$function$
;

-- 7. Do not weaken or change the following existing functional-currency checks:
--    * accounting_source_events_functional_currency_chk
--    * accounting_source_events_functional_amount_chk
--    * accounting_event_ticket_snapshots_functional_currency_chk
--    * accounting_event_ticket_snapshots_functional_amount_chk
--    * accounting_event_ticket_create_journal() UGX/USD validation

COMMIT
;
