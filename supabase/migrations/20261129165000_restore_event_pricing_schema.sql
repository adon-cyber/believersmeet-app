-- Restore the event-pricing columns that exist in Staging but were added
-- outside the recorded migration chain. This must precede the event-ticket
-- order foundation migration, which validates these columns.
--
-- Historical events are retained as legacy_unpriced. This deliberately does
-- not assign an invented amount or currency to events created before pricing
-- was introduced.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
BEGIN
    IF to_regclass('public.events') IS NULL THEN
        RAISE EXCEPTION 'Event-pricing recovery requires public.events.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'events'
          AND column_name IN ('pricing_type', 'ticket_price', 'currency_code')
    ) THEN
        RAISE EXCEPTION
            'Event-pricing columns already exist. Reconcile the schema and migration history; do not replay this recovery over an existing pricing schema.';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM pg_catalog.pg_constraint
        WHERE conrelid = 'public.events'::regclass
          AND conname IN ('events_pricing_type_chk', 'events_pricing_state_chk')
    ) THEN
        RAISE EXCEPTION
            'Event-pricing constraints already exist without the expected columns; inspect the schema before continuing.';
    END IF;
END;
$preflight$;

ALTER TABLE public.events
    ADD COLUMN pricing_type text,
    ADD COLUMN ticket_price numeric,
    ADD COLUMN currency_code text;

-- Events that predate ticket pricing remain visible but cannot be registered
-- for as free or sold as paid tickets until an organiser assigns a price.
UPDATE public.events
   SET pricing_type = 'legacy_unpriced'
 WHERE pricing_type IS NULL;

ALTER TABLE public.events
    ALTER COLUMN pricing_type SET NOT NULL;

ALTER TABLE public.events
    ADD CONSTRAINT events_pricing_type_chk
        CHECK (pricing_type IN ('legacy_unpriced', 'free', 'paid')),
    ADD CONSTRAINT events_pricing_state_chk
        CHECK (
            (
                pricing_type = 'legacy_unpriced'
                AND ticket_price IS NULL
                AND currency_code IS NULL
            )
            OR (
                pricing_type = 'free'
                AND ticket_price IS NOT NULL
                AND ticket_price = 0
                AND currency_code IS NOT NULL
                AND currency_code ~ '^[A-Z]{3}$'
            )
            OR (
                pricing_type = 'paid'
                AND ticket_price IS NOT NULL
                AND ticket_price > 0
                AND currency_code IS NOT NULL
                AND currency_code ~ '^[A-Z]{3}$'
            )
        );

COMMENT ON COLUMN public.events.pricing_type IS
    'Event price state: legacy_unpriced for historical events, free for zero-price events, or paid for positively priced ticketed events.';
COMMENT ON COLUMN public.events.ticket_price IS
    'Ticket price snapshot in the event currency; zero for free events and positive for paid events.';
COMMENT ON COLUMN public.events.currency_code IS
    'Three-letter ISO currency code used for the event ticket price.';

COMMIT;
