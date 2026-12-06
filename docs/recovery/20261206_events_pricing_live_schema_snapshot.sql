-- FORENSIC LIVE-STAGING EVENT PRICING SCHEMA SNAPSHOT — NOT A MIGRATION.
-- Captured from BelieversMeet-Staging on 2026-12-06.
-- Do not apply directly to Staging or Production.
--
-- This file records only the pricing-specific state on the existing
-- public.events table. It does not recreate the base events table or its
-- existing columns/foreign keys. It records the CURRENT schema, not the exact
-- historical sequence used to reach it.

-- Current pricing columns observed:
-- pricing_type text NOT NULL, no default
-- ticket_price numeric NULL
-- currency_code text NULL
--
-- Equivalent pricing-specific ALTER statements for comparison only:
-- ALTER TABLE public.events ADD COLUMN pricing_type text NOT NULL;
-- ALTER TABLE public.events ADD COLUMN ticket_price numeric;
-- ALTER TABLE public.events ADD COLUMN currency_code text;

ALTER TABLE public.events
    ADD CONSTRAINT events_pricing_type_chk
    CHECK (
        pricing_type = ANY (
            ARRAY['legacy_unpriced'::text, 'free'::text, 'paid'::text]
        )
    );

ALTER TABLE public.events
    ADD CONSTRAINT events_pricing_state_chk
    CHECK (
        (
            pricing_type = 'legacy_unpriced'::text
            AND ticket_price IS NULL
            AND currency_code IS NULL
        )
        OR
        (
            pricing_type = 'free'::text
            AND ticket_price IS NOT NULL
            AND ticket_price = 0
            AND currency_code IS NOT NULL
            AND currency_code ~ '^[A-Z]{3}$'::text
        )
        OR
        (
            pricing_type = 'paid'::text
            AND ticket_price IS NOT NULL
            AND ticket_price > 0
            AND currency_code IS NOT NULL
            AND currency_code ~ '^[A-Z]{3}$'::text
        )
    );

-- Live state data checked during recovery:
-- pricing_type = 'free'            : 1 event
-- pricing_type = 'paid'            : 2 events
-- pricing_type = 'legacy_unpriced' : 1 event
-- invalid pricing-state rows       : 0
--
-- New-event creation RPC only accepts explicit 'free' or 'paid'.
-- 'legacy_unpriced' remains an allowed state solely for historical compatibility.
-- No default is set for pricing_type, and the column is NOT NULL.
--
-- Current CHECK constraint does not impose a max price ceiling and does not
-- independently rule out PostgreSQL numeric special values. The proposed
-- forward-only ceiling hardening is separately stored at:
-- docs/recovery/20261206_event_pricing_checkout_limit_alignment_candidate.sql
