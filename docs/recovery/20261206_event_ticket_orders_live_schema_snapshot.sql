-- FORENSIC LIVE-STAGING TABLE SNAPSHOT — NOT A MIGRATION.
-- Source: pg_catalog / information_schema queried from the live
-- BelieversMeet-Staging project on 2026-12-06.
--
-- Do not apply this file directly to Staging or Production.
-- It recreates the current table shape only. Referenced tables and functions
-- must already exist; event_ticket_orders data is intentionally not included.
--
-- The function used by the guard trigger is preserved in:
-- docs/recovery/20261206_event_pricing_live_function_snapshot.sql

CREATE TABLE public.event_ticket_orders (
    id uuid NOT NULL DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL,
    event_id uuid NOT NULL,
    buyer_user_id uuid NOT NULL,
    merchant_reference text NOT NULL,
    transaction_id uuid,
    amount numeric(20,4) NOT NULL,
    currency_code text NOT NULL,
    payment_status text NOT NULL DEFAULT 'PENDING'::text,
    ticket_status text NOT NULL DEFAULT 'NOT_ISSUED'::text,
    expires_at timestamp with time zone NOT NULL DEFAULT (clock_timestamp() + '00:30:00'::interval),
    payment_completed_at timestamp with time zone,
    ticket_issued_at timestamp with time zone,
    ticket_revoked_at timestamp with time zone,
    payment_failure_reason text,
    fulfillment_error text,
    created_at timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
    updated_at timestamp with time zone NOT NULL DEFAULT clock_timestamp(),
    pesapal_redirect_url text,
    pesapal_submission_started_at timestamp with time zone,
    pesapal_submitted_at timestamp with time zone,
    currency_minor_unit_exponent smallint NOT NULL,

    CONSTRAINT event_ticket_orders_pkey PRIMARY KEY (id),
    CONSTRAINT event_ticket_orders_church_id_id_uk UNIQUE (church_id, id),
    CONSTRAINT event_ticket_orders_merchant_reference_key UNIQUE (merchant_reference),
    CONSTRAINT event_ticket_orders_transaction_id_key UNIQUE (transaction_id),

    CONSTRAINT event_ticket_orders_buyer_user_id_fkey
        FOREIGN KEY (buyer_user_id) REFERENCES auth.users(id) ON DELETE RESTRICT,
    CONSTRAINT event_ticket_orders_church_id_fkey
        FOREIGN KEY (church_id) REFERENCES public.churches(id) ON DELETE RESTRICT,
    CONSTRAINT event_ticket_orders_event_id_fkey
        FOREIGN KEY (event_id) REFERENCES public.events(id) ON DELETE RESTRICT,
    CONSTRAINT event_ticket_orders_transaction_id_fkey
        FOREIGN KEY (transaction_id) REFERENCES public.transactions(id) ON DELETE RESTRICT,
    CONSTRAINT event_ticket_orders_currency_catalog_fk
        FOREIGN KEY (currency_code) REFERENCES public.accounting_currency_catalog(currency_code) ON DELETE RESTRICT,

    CONSTRAINT event_ticket_orders_amount_positive_finite_chk
        CHECK (
            amount > 0
            AND amount::text <> ALL (ARRAY['NaN'::text, 'Infinity'::text, '-Infinity'::text])
        ),
    CONSTRAINT event_ticket_orders_completion_timestamp_chk
        CHECK (payment_status <> 'COMPLETED' OR payment_completed_at IS NOT NULL),
    CONSTRAINT event_ticket_orders_currency_chk
        CHECK (currency_code ~ '^[A-Z]{3}$'),
    CONSTRAINT event_ticket_orders_currency_precision_chk
        CHECK (
            currency_minor_unit_exponent >= 0
            AND currency_minor_unit_exponent <= 4
            AND amount = round(amount, currency_minor_unit_exponent::integer)
        ),
    CONSTRAINT event_ticket_orders_issued_paid_chk
        CHECK (ticket_status <> 'ISSUED' OR payment_status = 'COMPLETED'),
    CONSTRAINT event_ticket_orders_issued_timestamp_chk
        CHECK (ticket_status <> 'ISSUED' OR ticket_issued_at IS NOT NULL),
    CONSTRAINT event_ticket_orders_merchant_reference_nonblank_chk
        CHECK (length(btrim(merchant_reference)) >= 1 AND length(btrim(merchant_reference)) <= 120),
    CONSTRAINT event_ticket_orders_payment_status_chk
        CHECK (payment_status = ANY (ARRAY[
            'PENDING'::text, 'COMPLETED'::text, 'FAILED'::text,
            'CANCELLED'::text, 'EXPIRED'::text, 'REVERSED'::text, 'REFUNDED'::text
        ])),
    CONSTRAINT event_ticket_orders_pesapal_redirect_url_chk
        CHECK (
            pesapal_redirect_url IS NULL
            OR (
                length(pesapal_redirect_url) <= 2048
                AND left(lower(btrim(pesapal_redirect_url)), 8) = 'https://'
            )
        ),
    CONSTRAINT event_ticket_orders_revoked_timestamp_chk
        CHECK (ticket_status <> 'REVOKED' OR ticket_revoked_at IS NOT NULL),
    CONSTRAINT event_ticket_orders_ticket_status_chk
        CHECK (ticket_status = ANY (ARRAY[
            'NOT_ISSUED'::text, 'ISSUED'::text,
            'FULFILLMENT_FAILED'::text, 'REVOKED'::text
        ]))
);

CREATE INDEX event_ticket_orders_buyer_created_idx
    ON public.event_ticket_orders USING btree (buyer_user_id, created_at DESC);

CREATE INDEX event_ticket_orders_church_event_created_idx
    ON public.event_ticket_orders USING btree (church_id, event_id, created_at DESC);

CREATE INDEX event_ticket_orders_expirable_pending_idx
    ON public.event_ticket_orders USING btree (expires_at)
    WHERE payment_status = 'PENDING';

CREATE UNIQUE INDEX event_ticket_orders_one_live_order_per_member_event_uidx
    ON public.event_ticket_orders USING btree (event_id, buyer_user_id)
    WHERE payment_status = ANY (ARRAY['PENDING'::text, 'COMPLETED'::text]);

ALTER TABLE public.event_ticket_orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.event_ticket_orders FORCE ROW LEVEL SECURITY;

CREATE POLICY event_ticket_orders_select_own_or_event_manager
    ON public.event_ticket_orders
    AS PERMISSIVE
    FOR SELECT
    TO authenticated
    USING (
        buyer_user_id = (SELECT auth.uid())
        OR public.can_manage_event(event_id)
    );

ALTER TABLE public.event_ticket_orders OWNER TO postgres;

REVOKE ALL ON TABLE public.event_ticket_orders FROM anon, authenticated, service_role;
GRANT SELECT ON TABLE public.event_ticket_orders TO authenticated;
GRANT INSERT, UPDATE ON TABLE public.event_ticket_orders TO service_role;

-- Requires public.guard_event_ticket_order() to be created first.
CREATE TRIGGER event_ticket_orders_guard_trg
    BEFORE INSERT OR UPDATE ON public.event_ticket_orders
    FOR EACH ROW
    EXECUTE FUNCTION public.guard_event_ticket_order();

-- Current live ACL observed on Staging:
-- postgres: arwdDxtm (owner)
-- authenticated: r (SELECT only)
-- service_role: arw (INSERT, UPDATE)
-- anon: no table privileges
--
-- Current live RLS is enabled and forced.
-- No DELETE policy was observed.
