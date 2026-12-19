-- BelieversMeet — Event Ticketing Tranche 1
-- Additive foundation only. Does not modify free registration, Pesapal handlers,
-- accounting source-event processing, journal workflows, or Production.

BEGIN
;

-- Fail closed if this migration is accidentally applied over an existing object.
DO $preflight$
BEGIN
    IF to_regclass('public.events') IS NULL
       OR to_regclass('public.churches') IS NULL
       OR to_regclass('public.transactions') IS NULL THEN
        RAISE EXCEPTION 'Event-ticket foundation preflight failed: expected core tables are missing.';
    END IF;

    IF to_regprocedure('public.can_manage_event(uuid)') IS NULL THEN
        RAISE EXCEPTION 'Event-ticket foundation preflight failed: public.can_manage_event(uuid) is missing.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'events'
          AND column_name IN ('id', 'church_id', 'host_church_id', 'pricing_type', 'ticket_price', 'currency_code')
        GROUP BY table_name
        HAVING count(*) <> 6
    ) OR (
        SELECT count(*)
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'events'
          AND column_name IN ('id', 'church_id', 'host_church_id', 'pricing_type', 'ticket_price', 'currency_code')
    ) <> 6 THEN
        RAISE EXCEPTION 'Event-ticket foundation preflight failed: events columns do not match the audited schema.';
    END IF;

    IF (
        SELECT count(*)
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'transactions'
          AND column_name IN ('id', 'church_id', 'user_id', 'merchant_reference', 'amount', 'currency', 'payment_type', 'status')
    ) <> 8 THEN
        RAISE EXCEPTION 'Event-ticket foundation preflight failed: transactions columns do not match the audited schema.';
    END IF;

    IF to_regclass('public.event_ticket_orders') IS NOT NULL THEN
        RAISE EXCEPTION 'public.event_ticket_orders already exists; refusing to overwrite it.';
    END IF;
END;
$preflight$
;

CREATE TABLE public.event_ticket_orders (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id UUID NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    event_id UUID NOT NULL REFERENCES public.events(id) ON DELETE RESTRICT,
    buyer_user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,

    -- One row represents one checkout attempt. Failed/expired attempts remain auditable.
    merchant_reference TEXT NOT NULL UNIQUE,
    transaction_id UUID UNIQUE REFERENCES public.transactions(id) ON DELETE RESTRICT,

    amount NUMERIC(20,4) NOT NULL,
    currency_code TEXT NOT NULL,

    payment_status TEXT NOT NULL DEFAULT 'PENDING',
    ticket_status TEXT NOT NULL DEFAULT 'NOT_ISSUED',

    expires_at TIMESTAMPTZ NOT NULL DEFAULT (pg_catalog.clock_timestamp() + INTERVAL '30 minutes'),
    payment_completed_at TIMESTAMPTZ,
    ticket_issued_at TIMESTAMPTZ,
    ticket_revoked_at TIMESTAMPTZ,
    payment_failure_reason TEXT,
    fulfillment_error TEXT,

    created_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT event_ticket_orders_church_id_id_uk UNIQUE (church_id, id),
    CONSTRAINT event_ticket_orders_merchant_reference_nonblank_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(merchant_reference)) BETWEEN 1 AND 120),
    CONSTRAINT event_ticket_orders_amount_positive_finite_chk
        CHECK (
            amount > 0
            AND amount::TEXT NOT IN ('NaN', 'Infinity', '-Infinity')
        ),
    CONSTRAINT event_ticket_orders_currency_chk
        CHECK (currency_code IN ('UGX', 'USD')),
    CONSTRAINT event_ticket_orders_currency_precision_chk
        CHECK (
            (currency_code = 'UGX' AND amount = pg_catalog.trunc(amount))
            OR (currency_code = 'USD' AND amount = pg_catalog.round(amount, 2))
        ),
    CONSTRAINT event_ticket_orders_payment_status_chk
        CHECK (payment_status IN ('PENDING', 'COMPLETED', 'FAILED', 'CANCELLED', 'EXPIRED', 'REVERSED', 'REFUNDED')),
    CONSTRAINT event_ticket_orders_ticket_status_chk
        CHECK (ticket_status IN ('NOT_ISSUED', 'ISSUED', 'FULFILLMENT_FAILED', 'REVOKED')),
    CONSTRAINT event_ticket_orders_completion_timestamp_chk
        CHECK (payment_status <> 'COMPLETED' OR payment_completed_at IS NOT NULL),
    CONSTRAINT event_ticket_orders_issued_timestamp_chk
        CHECK (ticket_status <> 'ISSUED' OR ticket_issued_at IS NOT NULL),
    CONSTRAINT event_ticket_orders_revoked_timestamp_chk
        CHECK (ticket_status <> 'REVOKED' OR ticket_revoked_at IS NOT NULL),
    CONSTRAINT event_ticket_orders_issued_paid_chk
        CHECK (ticket_status <> 'ISSUED' OR payment_status = 'COMPLETED')
)
;

COMMENT ON TABLE public.event_ticket_orders IS
    'Auditable event-ticket checkout attempts. Payment confirmation and ticket fulfillment are tracked separately.'
;

COMMENT ON COLUMN public.event_ticket_orders.payment_status IS
    'Payment lifecycle; COMPLETED remains completed even if subsequent ticket fulfillment fails.'
;

COMMENT ON COLUMN public.event_ticket_orders.ticket_status IS
    'Ticket lifecycle, deliberately separate from payment_status.'
;

COMMENT ON COLUMN public.event_ticket_orders.transaction_id IS
    'Links to the corresponding transactions row once the Pesapal transaction has been created.'
;

-- A member may have only one live/purchased order for an event. Failed, cancelled,
-- expired, reversed or refunded attempts remain in history and do not block a retry.
CREATE UNIQUE INDEX event_ticket_orders_one_live_order_per_member_event_uidx
    ON public.event_ticket_orders (event_id, buyer_user_id)
    WHERE payment_status IN ('PENDING', 'COMPLETED')
;

CREATE INDEX event_ticket_orders_church_event_created_idx
    ON public.event_ticket_orders (church_id, event_id, created_at DESC)
;

CREATE INDEX event_ticket_orders_buyer_created_idx
    ON public.event_ticket_orders (buyer_user_id, created_at DESC)
;

CREATE INDEX event_ticket_orders_expirable_pending_idx
    ON public.event_ticket_orders (expires_at)
    WHERE payment_status = 'PENDING'
;

CREATE FUNCTION public.guard_event_ticket_order()
RETURNS TRIGGER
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

        IF v_event_currency NOT IN ('UGX', 'USD') THEN
            RAISE EXCEPTION 'Event ticket checkout currently supports UGX and USD only.' USING ERRCODE = '22023';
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

REVOKE ALL ON FUNCTION public.guard_event_ticket_order() FROM PUBLIC, anon, authenticated, service_role
;

CREATE TRIGGER event_ticket_orders_guard_trg
BEFORE INSERT OR UPDATE ON public.event_ticket_orders
FOR EACH ROW
EXECUTE FUNCTION public.guard_event_ticket_order()
;

ALTER TABLE public.event_ticket_orders ENABLE ROW LEVEL SECURITY
;

ALTER TABLE public.event_ticket_orders FORCE ROW LEVEL SECURITY
;

CREATE POLICY event_ticket_orders_select_own_or_event_manager
ON public.event_ticket_orders
FOR SELECT
TO authenticated
USING (
    buyer_user_id = (SELECT auth.uid())
    OR public.can_manage_event(event_id)
)
;

REVOKE ALL ON TABLE public.event_ticket_orders FROM PUBLIC, anon, authenticated
;

GRANT SELECT ON TABLE public.event_ticket_orders TO authenticated
;

GRANT SELECT, INSERT, UPDATE ON TABLE public.event_ticket_orders TO service_role
;

COMMIT
;
