
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '45s';

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Run this migration as the postgres database owner.';
    END IF;
    IF to_regclass('public.event_ticket_orders') IS NULL
       OR to_regclass('public.transactions') IS NULL
       OR to_regclass('public.events') IS NULL
       OR to_regclass('public.profiles') IS NULL
       OR to_regclass('public.event_registrations') IS NULL
       OR to_regclass('public.event_attendees') IS NULL
       OR to_regclass('public.church_financial_role_permissions') IS NULL
       OR to_regclass('public.accounting_source_events') IS NULL
       OR to_regclass('private.event_checkins') IS NULL
       OR to_regprocedure('public.accounting_event_ticket_checkout_is_ready(uuid,text,numeric)') IS NULL
       OR to_regprocedure('public.assert_church_accounting_permission(uuid,text)') IS NULL
       OR to_regprocedure('public.event_ticket_check_in(uuid,text)') IS NULL THEN
        RAISE EXCEPTION 'Required event-ticket, Finance, or Accounting objects are missing.';
    END IF;
    IF to_regclass('private.event_guest_attendees') IS NOT NULL
       OR to_regclass('private.event_manual_payments') IS NOT NULL
       OR to_regclass('private.event_manual_payment_audit') IS NOT NULL
       OR to_regclass('private.event_guest_checkins') IS NOT NULL THEN
        RAISE EXCEPTION 'A manual event-payment object already exists; reconcile before applying.';
    END IF;
END;
$preflight$;

CREATE TABLE private.event_guest_attendees (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    event_id uuid NOT NULL REFERENCES public.events(id) ON DELETE RESTRICT,
    attendee_name text NOT NULL,
    email text,
    phone text,
    ticket_reference text NOT NULL UNIQUE,
    created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT event_guest_attendees_name_chk
        CHECK (length(btrim(attendee_name)) BETWEEN 2 AND 100),
    CONSTRAINT event_guest_attendees_email_chk
        CHECK (email IS NULL OR (
            length(email) <= 254
            AND email ~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'
        )),
    CONSTRAINT event_guest_attendees_phone_chk
        CHECK (phone IS NULL OR (
            length(phone) <= 20
            AND phone ~ '^[+0-9[:space:]().-]+$'
            AND length(regexp_replace(phone,'[^0-9]','','g')) BETWEEN 7 AND 15
        )),
    CONSTRAINT event_guest_attendees_contact_chk
        CHECK (email IS NOT NULL OR phone IS NOT NULL)
);
CREATE INDEX event_guest_attendees_event_name_idx
    ON private.event_guest_attendees(event_id,lower(attendee_name));
ALTER TABLE private.event_guest_attendees ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.event_guest_attendees FROM PUBLIC,anon,authenticated,service_role;
ALTER TABLE private.event_guest_attendees OWNER TO postgres;

ALTER TABLE public.event_ticket_orders ALTER COLUMN buyer_user_id DROP NOT NULL;
ALTER TABLE public.event_ticket_orders ADD COLUMN guest_attendee_id uuid;
ALTER TABLE public.event_ticket_orders
    ADD CONSTRAINT event_ticket_orders_guest_attendee_fk
    FOREIGN KEY (guest_attendee_id) REFERENCES private.event_guest_attendees(id) ON DELETE RESTRICT;
ALTER TABLE public.event_ticket_orders
    ADD CONSTRAINT event_ticket_orders_one_buyer_identity_chk CHECK (
        (buyer_user_id IS NOT NULL AND guest_attendee_id IS NULL)
        OR (buyer_user_id IS NULL AND guest_attendee_id IS NOT NULL)
    );
CREATE UNIQUE INDEX event_ticket_orders_guest_attendee_uidx
    ON public.event_ticket_orders(guest_attendee_id) WHERE guest_attendee_id IS NOT NULL;

CREATE TABLE private.event_manual_payments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL,
    event_id uuid NOT NULL REFERENCES public.events(id) ON DELETE RESTRICT,
    order_id uuid NOT NULL,
    amount numeric(20,4) NOT NULL,
    currency_code text NOT NULL,
    currency_minor_unit_exponent smallint NOT NULL,
    payment_method text NOT NULL,
    payment_reference text,
    received_at timestamptz NOT NULL,
    note text,
    status text NOT NULL DEFAULT 'pending_approval',
    recorded_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    approved_by uuid REFERENCES auth.users(id) ON DELETE RESTRICT,
    approved_at timestamptz,
    rejected_by uuid REFERENCES auth.users(id) ON DELETE RESTRICT,
    rejected_at timestamptz,
    decision_reason text,
    transaction_id uuid UNIQUE REFERENCES public.transactions(id) ON DELETE RESTRICT,
    CONSTRAINT event_manual_payments_order_fk
        FOREIGN KEY (church_id,order_id) REFERENCES public.event_ticket_orders(church_id,id) ON DELETE RESTRICT,
    CONSTRAINT event_manual_payments_amount_chk
        CHECK (amount > 0 AND amount::text NOT IN ('NaN','Infinity','-Infinity')
               AND amount = round(amount,currency_minor_unit_exponent)),
    CONSTRAINT event_manual_payments_currency_chk
        CHECK (currency_code ~ '^[A-Z]{3}$' AND currency_minor_unit_exponent BETWEEN 0 AND 4),
    CONSTRAINT event_manual_payments_method_chk
        CHECK (payment_method IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other')),
    CONSTRAINT event_manual_payments_reference_chk
        CHECK (payment_reference IS NULL OR length(btrim(payment_reference)) BETWEEN 1 AND 120),
    CONSTRAINT event_manual_payments_note_chk
        CHECK (note IS NULL OR length(note) <= 500),
    CONSTRAINT event_manual_payments_status_chk
        CHECK (status IN ('pending_approval','approved','rejected')),
    CONSTRAINT event_manual_payments_maker_checker_chk
        CHECK (status <> 'approved' OR (
            approved_by IS NOT NULL AND approved_at IS NOT NULL
            AND approved_by <> recorded_by AND transaction_id IS NOT NULL
        )),
    CONSTRAINT event_manual_payments_rejection_chk
        CHECK (status <> 'rejected' OR (
            rejected_by IS NOT NULL AND rejected_at IS NOT NULL
            AND rejected_by <> recorded_by AND transaction_id IS NULL
            AND length(btrim(coalesce(decision_reason,''))) BETWEEN 10 AND 500
        )),
    CONSTRAINT event_manual_payments_pending_chk
        CHECK (status <> 'pending_approval' OR (
            approved_by IS NULL AND approved_at IS NULL
            AND rejected_by IS NULL AND rejected_at IS NULL AND transaction_id IS NULL
        ))
);
CREATE UNIQUE INDEX event_manual_payments_one_live_order_uidx
    ON private.event_manual_payments(order_id) WHERE status IN ('pending_approval','approved');
CREATE UNIQUE INDEX event_manual_payments_receipt_reference_uidx
    ON private.event_manual_payments(church_id,payment_method,lower(payment_reference))
    WHERE payment_reference IS NOT NULL;
CREATE INDEX event_manual_payments_event_status_idx
    ON private.event_manual_payments(church_id,event_id,status,recorded_at DESC);
ALTER TABLE private.event_manual_payments ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.event_manual_payments FROM PUBLIC,anon,authenticated,service_role;
ALTER TABLE private.event_manual_payments OWNER TO postgres;

CREATE TABLE private.event_manual_payment_audit (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    payment_id uuid NOT NULL REFERENCES private.event_manual_payments(id) ON DELETE RESTRICT,
    actor_user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
    action text NOT NULL CHECK (action IN (
        'payment_recorded','payment_approved','payment_rejected','accounting_requires_review'
    )),
    reason text,
    metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX event_manual_payment_audit_payment_idx
    ON private.event_manual_payment_audit(payment_id,created_at DESC);
ALTER TABLE private.event_manual_payment_audit ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.event_manual_payment_audit FROM PUBLIC,anon,authenticated,service_role;
ALTER TABLE private.event_manual_payment_audit OWNER TO postgres;

CREATE FUNCTION private.prevent_event_manual_payment_audit_mutation()
RETURNS trigger LANGUAGE plpgsql SET search_path = ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Manual event-payment audit records are append-only.' USING ERRCODE = '55000';
END;
$function$;
ALTER FUNCTION private.prevent_event_manual_payment_audit_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.prevent_event_manual_payment_audit_mutation() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER event_manual_payment_audit_immutable_trg
    BEFORE UPDATE OR DELETE ON private.event_manual_payment_audit
    FOR EACH ROW EXECUTE FUNCTION private.prevent_event_manual_payment_audit_mutation();

CREATE TABLE private.event_guest_checkins (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    event_id uuid NOT NULL REFERENCES public.events(id) ON DELETE RESTRICT,
    event_ticket_order_id uuid NOT NULL UNIQUE
        REFERENCES public.event_ticket_orders(id) ON DELETE RESTRICT,
    ticket_reference text NOT NULL,
    checked_in_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    checked_in_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT event_guest_checkins_reference_chk
        CHECK (ticket_reference ~* '^BM-GUEST-TKT-[0-9a-f-]{36}$')
);
CREATE INDEX event_guest_checkins_event_idx
    ON private.event_guest_checkins(event_id,checked_in_at DESC);
ALTER TABLE private.event_guest_checkins ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.event_guest_checkins FROM PUBLIC,anon,authenticated,service_role;
ALTER TABLE private.event_guest_checkins OWNER TO postgres;

ALTER TABLE public.church_financial_role_permissions
    DROP CONSTRAINT church_financial_role_permissions_key_chk;
ALTER TABLE public.church_financial_role_permissions
    ADD CONSTRAINT church_financial_role_permissions_key_chk
    CHECK (permission_key ~ '^(accounting|events)\.[a-z0-9_.]+$');

INSERT INTO public.church_financial_role_permissions(role_id,permission_key,permission_description)
SELECT id,'events.payments.record',
       'Record a manual payment against a church event-ticket order.'
  FROM public.church_financial_roles
 WHERE role_code IN ('accountant','finance_administrator')
ON CONFLICT(role_id,permission_key) DO NOTHING;

INSERT INTO public.church_financial_role_permissions(role_id,permission_key,permission_description)
SELECT id,'events.payments.approve',
       'Independently approve or reject a manual church event-ticket payment recorded by another user.'
  FROM public.church_financial_roles
 WHERE role_code IN ('finance_administrator','financial_approver','treasurer')
ON CONFLICT(role_id,permission_key) DO NOTHING;

ALTER TABLE public.accounting_source_events
    DROP CONSTRAINT accounting_source_events_type_chk;
ALTER TABLE public.accounting_source_events
    ADD CONSTRAINT accounting_source_events_type_chk
    CHECK (source_type IN ('pesapal_transaction','manual_event_ticket_payment'));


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
           OR NEW.guest_attendee_id IS DISTINCT FROM OLD.guest_attendee_id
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
        IF (NEW.buyer_user_id IS NOT NULL) = (NEW.guest_attendee_id IS NOT NULL) THEN
            RAISE EXCEPTION 'A ticket order must belong to exactly one member or guest attendee.'
                USING ERRCODE = '23514';
        END IF;

        IF NEW.guest_attendee_id IS NOT NULL
           AND NOT EXISTS (
               SELECT 1 FROM private.event_guest_attendees g
                WHERE g.id = NEW.guest_attendee_id
                  AND g.event_id = NEW.event_id
                  AND g.church_id = NEW.church_id
           ) THEN
            RAISE EXCEPTION 'The guest attendee does not belong to this event and church.'
                USING ERRCODE = '23514';
        END IF;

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

CREATE OR REPLACE FUNCTION private.accounting_process_manual_event_ticket_transaction(p_transaction_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_tx RECORD;
    v_order RECORD;
    v_manual RECORD;
    v_source_type TEXT := 'manual_event_ticket_payment';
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
        RAISE EXCEPTION 'The Manual event-ticket transaction was not found.' USING ERRCODE = 'P0002';
    END IF;

    IF v_tx.payment_type IS DISTINCT FROM 'event_ticket'
       OR pg_catalog.lower(COALESCE(v_tx.payment_method,'')) NOT IN (
           'cash','mobile_money','bank_transfer','cheque','pos_card','other'
       )
       OR v_tx.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}$' THEN
        RAISE EXCEPTION 'This is not a valid BelieversMeet Manual event-ticket transaction.' USING ERRCODE = '23514';
    END IF;

    IF v_tx.status IS DISTINCT FROM 'COMPLETED' THEN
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
        RAISE EXCEPTION 'The manual transaction does not match its event-ticket order.' USING ERRCODE = '23514';
    END IF;

    SELECT mp.id,mp.approved_at,mp.amount,mp.currency_code,mp.payment_method,
           mp.recorded_by,mp.approved_by
      INTO v_manual
      FROM private.event_manual_payments mp
     WHERE mp.order_id = v_order.id
       AND mp.transaction_id = p_transaction_id
       AND mp.status = 'approved'
     FOR UPDATE;
    IF NOT FOUND
       OR v_manual.approved_at IS NULL
       OR v_manual.amount IS DISTINCT FROM v_tx.amount
       OR v_manual.currency_code IS DISTINCT FROM v_tx.currency
       OR v_manual.payment_method IS DISTINCT FROM pg_catalog.lower(v_tx.payment_method)
       OR v_manual.recorded_by IS NOT DISTINCT FROM v_manual.approved_by THEN
        RAISE EXCEPTION 'An independently approved manual payment is required for accounting capture.'
            USING ERRCODE = '23514';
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
        WHEN 'ticket_payment_completed' THEN v_manual.approved_at
        ELSE v_tx.pesapal_reversed_at
    END;

    INSERT INTO public.accounting_source_events (
        church_id, source_type, source_transaction_id, event_type,
        source_event_at, status, source_reference, source_amount, source_currency,
        source_currency_minor_unit_exponent
    ) VALUES (
        v_tx.church_id, v_source_type, p_transaction_id, v_event_type,
        v_event_at, 'requires_review', v_tx.merchant_reference,
        v_tx.amount, v_tx.currency, v_source_scale
    )
    ON CONFLICT (church_id, source_type, source_transaction_id, event_type) DO NOTHING;

    SELECT e.id, e.status, e.source_event_at
      INTO v_source_event_id, v_source_event_status, v_event_at
      FROM public.accounting_source_events e
     WHERE e.church_id = v_tx.church_id
       AND e.source_type = v_source_type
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
           AND e.source_type = v_source_type
           AND e.source_transaction_id = p_transaction_id
           AND e.event_type = 'ticket_payment_completed'
           AND j.source_type = 'event_ticket_payment'
         FOR UPDATE OF e, j;

        IF v_journal_id IS NULL THEN
            IF v_manual.approved_at IS NOT NULL THEN
                INSERT INTO public.accounting_source_events (
                    church_id, source_type, source_transaction_id, event_type,
                    source_event_at, status, source_reference, source_amount,
                    source_currency, source_currency_minor_unit_exponent,
                    error_message, processed_at
                ) VALUES (
                    v_tx.church_id, v_source_type, p_transaction_id,
                    'ticket_payment_completed', v_manual.approved_at,
                    'requires_review', v_tx.merchant_reference, v_tx.amount,
                    v_tx.currency, v_source_scale,
                    'Payment completion preceded reversal, but no deferred-revenue receipt journal was captured.',
                    pg_catalog.clock_timestamp()
                )
                ON CONFLICT (church_id, source_type, source_transaction_id, event_type) DO NOTHING;

                SELECT e.id INTO v_receipt_source_event_id
                  FROM public.accounting_source_events e
                 WHERE e.church_id = v_tx.church_id
                   AND e.source_type = v_source_type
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
           AND source_type = v_source_type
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
               AND e.source_type = v_source_type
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
        'Manual payment clearing for event ticket ' || v_tx.merchant_reference,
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


ALTER FUNCTION public.event_manual_create_ticket_order(uuid,uuid,text,text,text) OWNER TO postgres;
ALTER FUNCTION public.event_manual_payment_record(uuid,text,text,timestamptz,text) OWNER TO postgres;
ALTER FUNCTION public.event_manual_payment_decide(uuid,text,text) OWNER TO postgres;
ALTER FUNCTION private.accounting_process_manual_event_ticket_transaction(uuid) OWNER TO postgres;
ALTER FUNCTION public.guard_event_ticket_order() OWNER TO postgres;
ALTER FUNCTION public.event_ticket_check_in(uuid,text) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.event_manual_create_ticket_order(uuid,uuid,text,text,text) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.event_manual_payment_record(uuid,text,text,timestamptz,text) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.event_manual_payment_decide(uuid,text,text) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION private.accounting_process_manual_event_ticket_transaction(uuid) FROM PUBLIC,anon,authenticated,service_role;

GRANT EXECUTE ON FUNCTION public.event_manual_create_ticket_order(uuid,uuid,text,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.event_manual_payment_record(uuid,text,text,timestamptz,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.event_manual_payment_decide(uuid,text,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.accounting_event_ticket_try_recognize_order(p_transaction_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_tx RECORD;
    v_source_type TEXT;
    v_order RECORD;
    v_confirmation RECORD;
    v_snapshot RECORD;
    v_payment_event RECORD;
    v_payment_journal RECORD;
    v_revenue_event_id UUID;
    v_revenue_event_status TEXT;
    v_existing_journal_id UUID;
    v_functional_date DATE;
    v_period_count INTEGER;
    v_settings RECORD;
    v_journal_result JSONB;
BEGIN
    IF p_transaction_id IS NULL THEN
        RAISE EXCEPTION 'A ticket payment transaction ID is required.' USING ERRCODE = '22023';
    END IF;

    SELECT t.id, t.church_id, t.user_id, t.merchant_reference, t.amount,
           pg_catalog.upper(COALESCE(t.currency,'UGX')) AS currency,
           t.payment_type, t.payment_method, t.status
      INTO v_tx
      FROM public.transactions t
     WHERE t.id = p_transaction_id
     FOR UPDATE;
    IF NOT FOUND OR v_tx.payment_type IS DISTINCT FROM 'event_ticket'
       OR pg_catalog.lower(COALESCE(v_tx.payment_method,'')) NOT IN (
           'pesapal','cash','mobile_money','bank_transfer','cheque','pos_card','other'
       )
       OR v_tx.status IS DISTINCT FROM 'COMPLETED' THEN
        RETURN pg_catalog.jsonb_build_object('status','not_eligible');
    END IF;

    v_source_type := CASE
        WHEN pg_catalog.lower(v_tx.payment_method) = 'pesapal' THEN 'pesapal_transaction'
        ELSE 'manual_event_ticket_payment'
    END;

    SELECT o.id, o.church_id, o.event_id, o.buyer_user_id,
           o.payment_status, o.ticket_status
      INTO v_order
      FROM public.event_ticket_orders o
     WHERE o.transaction_id = p_transaction_id
     FOR UPDATE;
    IF NOT FOUND OR v_order.payment_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.ticket_status IS DISTINCT FROM 'ISSUED' THEN
        RETURN pg_catalog.jsonb_build_object('status','ticket_not_fulfilled');
    END IF;

    SELECT d.id, d.confirmed_at, d.reason
      INTO v_confirmation
      FROM public.event_ticket_delivery_confirmations d
     WHERE d.church_id = v_order.church_id AND d.event_id = v_order.event_id
     FOR SHARE;
    IF NOT FOUND THEN
        RETURN pg_catalog.jsonb_build_object('status','waiting_for_event_delivery_confirmation');
    END IF;

    SELECT e.id, e.status, e.source_amount, e.source_currency,
           e.functional_currency, e.exchange_rate, e.functional_amount
      INTO v_payment_event
      FROM public.accounting_source_events e
     WHERE e.church_id = v_order.church_id
       AND e.source_type = v_source_type
       AND e.source_transaction_id = p_transaction_id
       AND e.event_type = 'ticket_payment_completed'
     FOR SHARE;
    IF NOT FOUND THEN
        RETURN pg_catalog.jsonb_build_object('status','waiting_for_payment_accounting_capture');
    END IF;

    SELECT j.id, j.status
      INTO v_payment_journal
      FROM public.accounting_journals j
     WHERE j.church_id = v_order.church_id
       AND j.source_event_id = v_payment_event.id
       AND j.source_type = 'event_ticket_payment'
     FOR SHARE;
    IF NOT FOUND OR v_payment_journal.status IS DISTINCT FROM 'posted' THEN
        RETURN pg_catalog.jsonb_build_object(
            'status','waiting_for_payment_journal_posting',
            'payment_journal_id',v_payment_journal.id
        );
    END IF;

    SELECT s.* INTO v_snapshot
      FROM public.accounting_event_ticket_accounting_snapshots s
     WHERE s.church_id = v_order.church_id AND s.transaction_id = p_transaction_id
     FOR SHARE;
    IF NOT FOUND THEN
        PERFORM public.accounting_mark_source_event_review(
            v_order.church_id, v_payment_event.id,
            'The immutable ticket accounting snapshot is missing; revenue recognition is blocked.',
            'Event-ticket revenue recognition has no payment-time accounting snapshot.',
            pg_catalog.jsonb_build_object('transaction_id',p_transaction_id,'event_id',v_order.event_id)
        );
        RETURN pg_catalog.jsonb_build_object('status','requires_review');
    END IF;

    INSERT INTO public.accounting_source_events (
        church_id, source_type, source_transaction_id, event_type,
        source_event_at, status, source_reference, source_amount, source_currency,
        functional_currency, exchange_rate, functional_amount
    ) VALUES (
        v_order.church_id, v_source_type, p_transaction_id,
        'ticket_revenue_recognized', v_confirmation.confirmed_at,
        'requires_review', v_tx.merchant_reference, v_snapshot.source_amount,
        v_snapshot.source_currency, v_snapshot.functional_currency,
        v_snapshot.exchange_rate, v_snapshot.functional_amount
    )
    ON CONFLICT (church_id, source_type, source_transaction_id, event_type) DO NOTHING;

    SELECT e.id, e.status INTO v_revenue_event_id, v_revenue_event_status
      FROM public.accounting_source_events e
     WHERE e.church_id = v_order.church_id
       AND e.source_type = v_source_type
       AND e.source_transaction_id = p_transaction_id
       AND e.event_type = 'ticket_revenue_recognized'
     FOR UPDATE;

    IF v_revenue_event_status IN ('journal_created','journal_posted') THEN
        SELECT j.id INTO v_existing_journal_id
          FROM public.accounting_journals j
         WHERE j.church_id = v_order.church_id AND j.source_event_id = v_revenue_event_id;
        RETURN pg_catalog.jsonb_build_object(
            'status',v_revenue_event_status,
            'event_id',v_revenue_event_id,
            'journal_id',v_existing_journal_id,
            'idempotent_replay',TRUE
        );
    END IF;

    -- A source event may have been moved to requires_review after a journal was
    -- created (for example, a later provider reversal). Never create a second
    -- journal for the same recognition event, regardless of its current status.
    SELECT j.id INTO v_existing_journal_id
      FROM public.accounting_journals j
     WHERE j.church_id = v_order.church_id
       AND j.source_event_id = v_revenue_event_id;
    IF FOUND THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', v_revenue_event_status,
            'event_id', v_revenue_event_id,
            'journal_id', v_existing_journal_id,
            'idempotent_replay', TRUE,
            'requires_review', v_revenue_event_status = 'requires_review'
        );
    END IF;

    SELECT s.functional_currency, s.timezone_name, s.setup_completed_at
      INTO v_settings
      FROM public.accounting_settings s
     WHERE s.church_id = v_order.church_id
     FOR SHARE;
    IF NOT FOUND OR v_settings.setup_completed_at IS NULL
       OR v_settings.functional_currency IS DISTINCT FROM v_snapshot.functional_currency THEN
        PERFORM public.accounting_mark_source_event_review(
            v_order.church_id, v_revenue_event_id,
            'Accounting setup or functional currency no longer matches the immutable payment snapshot.',
            'Event-ticket revenue recognition is blocked by a functional-currency configuration change.',
            pg_catalog.jsonb_build_object('transaction_id',p_transaction_id,'snapshot_currency',v_snapshot.functional_currency)
        );
        RETURN pg_catalog.jsonb_build_object('status','requires_review','event_id',v_revenue_event_id);
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.accounting_accounts a
         WHERE a.church_id = v_order.church_id AND a.id = v_snapshot.deferred_revenue_account_id
           AND a.account_type = 'liability' AND a.normal_balance = 'credit'
           AND a.currency_code = v_snapshot.functional_currency
           AND a.is_active IS TRUE AND a.allow_direct_posting IS TRUE
    ) OR NOT EXISTS (
        SELECT 1 FROM public.accounting_accounts a
         WHERE a.church_id = v_order.church_id AND a.id = v_snapshot.ticket_income_account_id
           AND a.account_type = 'income' AND a.normal_balance = 'credit'
           AND a.currency_code = v_snapshot.functional_currency
           AND a.is_active IS TRUE AND a.allow_direct_posting IS TRUE
    ) OR NOT EXISTS (
        SELECT 1 FROM public.accounting_funds f
         WHERE f.church_id = v_order.church_id AND f.id = v_snapshot.fund_id AND f.is_active IS TRUE
    ) OR (v_snapshot.department_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.accounting_departments d
         WHERE d.church_id = v_order.church_id AND d.id = v_snapshot.department_id AND d.is_active IS TRUE
    )) THEN
        PERFORM public.accounting_mark_source_event_review(
            v_order.church_id, v_revenue_event_id,
            'One or more snapshotted ticket revenue accounts or dimensions are no longer active and postable.',
            'Event-ticket revenue recognition mapping failed live account/fund/department validation.',
            pg_catalog.jsonb_build_object('transaction_id',p_transaction_id,'event_id',v_order.event_id)
        );
        RETURN pg_catalog.jsonb_build_object('status','requires_review','event_id',v_revenue_event_id);
    END IF;

    v_functional_date := (v_confirmation.confirmed_at AT TIME ZONE v_settings.timezone_name)::DATE;
    SELECT pg_catalog.count(*)::INTEGER INTO v_period_count
      FROM public.accounting_periods p
     WHERE p.church_id = v_order.church_id AND p.status = 'open'
       AND p.start_date <= v_functional_date AND p.end_date >= v_functional_date;
    IF v_period_count <> 1 THEN
        PERFORM public.accounting_mark_source_event_review(
            v_order.church_id, v_revenue_event_id,
            'The event-delivery confirmation date does not belong to exactly one open accounting period.',
            'Event-ticket revenue recognition requires an open accounting period for the confirmed delivery date.',
            pg_catalog.jsonb_build_object('confirmed_date',v_functional_date,'matching_open_periods',v_period_count)
        );
        RETURN pg_catalog.jsonb_build_object('status','requires_review','event_id',v_revenue_event_id);
    END IF;

    UPDATE public.accounting_source_events
       SET error_message = NULL, processed_at = NULL
     WHERE church_id = v_order.church_id AND id = v_revenue_event_id;

    v_journal_result := public.accounting_event_ticket_create_journal(
        v_order.church_id,
        v_revenue_event_id,
        v_functional_date,
        v_snapshot.functional_currency,
        v_snapshot.functional_amount,
        'event_ticket_revenue',
        v_snapshot.deferred_revenue_account_id,
        v_snapshot.ticket_income_account_id,
        v_snapshot.fund_id,
        v_snapshot.department_id,
        'Recognize event ticket revenue after confirmed delivery (' || v_tx.merchant_reference || ')',
        'Release deferred ticket revenue for ' || v_tx.merchant_reference,
        'Event ticket income recognized for ' || v_tx.merchant_reference
    );

    RETURN v_journal_result || pg_catalog.jsonb_build_object(
        'event_id',v_revenue_event_id,
        'transaction_id',p_transaction_id
    );
END;
$function$
;

CREATE OR REPLACE FUNCTION public.event_ticket_check_in(p_event_id uuid, p_ticket_reference text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_reference text := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_ticket_reference, '')));
    v_registration_id uuid;
    v_ticket record;
    v_order record;
    v_existing record;
    v_checkin_id uuid;
    v_checked_in_at timestamptz;
    v_admission_type text;
    v_guest_order_id uuid;
    v_guest record;
    v_guest_existing record;
    v_guest_checkin_id uuid;
    v_guest_checked_in_at timestamptz;
BEGIN
    IF v_actor IS NULL OR p_event_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and an event are required for check-in.'
            USING ERRCODE = '42501';
    END IF;

    IF pg_catalog.length(v_reference) NOT BETWEEN 1 AND 120 THEN
        RAISE EXCEPTION 'Enter a valid ticket reference or coupon number.'
            USING ERRCODE = '22023';
    END IF;

    IF NOT public.can_manage_event(p_event_id) THEN
        RAISE EXCEPTION 'You are not authorized to check attendees in for this event.'
            USING ERRCODE = '42501';
    END IF;


    -- Guest passes use a private event-only identity and never create a member
    -- profile, event registration, or Auth account.
    IF v_reference ~* '^BM-GUEST-TKT-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}    -- issued coupon number. Bare free registrations are never admission proof.
    IF v_reference ~* '^BM-TKT-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
        v_registration_id := pg_catalog.substr(v_reference, 8)::uuid;

        SELECT r.id, r.event_id, r.profile_id, r.user_id, r.event_ticket_order_id,
               r.coupon_number, r.is_free, r.amount_paid, r.attendee_name,
               e.pricing_type, e.church_id AS event_church_id,
               e.host_church_id AS event_host_church_id
          INTO v_ticket
          FROM public.event_registrations AS r
          JOIN public.events AS e ON e.id = r.event_id
         WHERE r.id = v_registration_id
           AND r.event_id = p_event_id
         FOR UPDATE OF r;
    ELSE
        SELECT r.id, r.event_id, r.event_ticket_order_id, r.coupon_number,
               r.is_free, r.amount_paid, r.attendee_name, e.pricing_type
          INTO v_ticket
          FROM public.event_registrations AS r
          JOIN public.events AS e ON e.id = r.event_id
         WHERE r.event_id = p_event_id
           AND e.pricing_type = 'free'
           AND NULLIF(pg_catalog.btrim(r.coupon_number), '') IS NOT NULL
           AND pg_catalog.upper(pg_catalog.btrim(r.coupon_number)) = v_reference
         FOR UPDATE OF r;
    END IF;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'No valid admission ticket or issued coupon was found for this event.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_ticket.pricing_type = 'paid' THEN
        IF v_registration_id IS NULL OR v_ticket.event_ticket_order_id IS NULL THEN
            RAISE EXCEPTION 'A paid admission requires its verified ticket reference.'
                USING ERRCODE = '23514';
        END IF;

        SELECT o.id, o.event_id, o.church_id, o.buyer_user_id,
               o.merchant_reference, o.transaction_id, o.amount, o.currency_code,
               o.payment_status, o.ticket_status,
               t.user_id AS transaction_user_id,
               t.church_id AS transaction_church_id,
               t.merchant_reference AS transaction_reference,
               t.amount AS transaction_amount,
               pg_catalog.upper(COALESCE(t.currency, 'UGX')) AS transaction_currency,
               t.payment_type, t.payment_method, t.status AS transaction_status
          INTO v_order
          FROM public.event_ticket_orders AS o
          JOIN public.transactions AS t ON t.id = o.transaction_id
         WHERE o.id = v_ticket.event_ticket_order_id
           AND o.event_id = p_event_id
         FOR SHARE OF o, t;

        IF NOT FOUND
           OR v_order.payment_status IS DISTINCT FROM 'COMPLETED'
           OR v_order.ticket_status IS DISTINCT FROM 'ISSUED'
           OR v_order.transaction_status IS DISTINCT FROM 'COMPLETED'
           OR v_order.payment_type IS DISTINCT FROM 'event_ticket'
           OR (
               pg_catalog.lower(COALESCE(v_order.payment_method, '')) IS DISTINCT FROM 'pesapal'
               AND NOT EXISTS (
                   SELECT 1 FROM private.event_manual_payments mp
                    WHERE mp.order_id = v_ticket.event_ticket_order_id
                      AND mp.transaction_id = v_order.transaction_id
                      AND mp.status = 'approved'
                      AND mp.payment_method = pg_catalog.lower(v_order.payment_method)
                      AND mp.amount = v_order.transaction_amount
                      AND mp.currency_code = v_order.transaction_currency
                      AND mp.recorded_by IS DISTINCT FROM mp.approved_by
               )
           )
           OR v_order.transaction_user_id IS DISTINCT FROM v_order.buyer_user_id
           OR v_order.transaction_church_id IS DISTINCT FROM v_order.church_id
           OR v_order.transaction_reference IS DISTINCT FROM v_order.merchant_reference
           OR v_order.transaction_amount IS DISTINCT FROM v_order.amount
           OR v_order.transaction_currency IS DISTINCT FROM v_order.currency_code
           OR v_ticket.profile_id IS DISTINCT FROM v_order.buyer_user_id
           OR v_ticket.user_id IS DISTINCT FROM v_order.buyer_user_id
           OR v_order.church_id IS DISTINCT FROM v_ticket.event_church_id
           OR (v_ticket.event_host_church_id IS NOT NULL
               AND v_ticket.event_host_church_id IS DISTINCT FROM v_order.church_id)
           OR v_order.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}$' THEN
            RAISE EXCEPTION 'This paid ticket is not linked to a matching completed Pesapal payment and issued ticket.'
                USING ERRCODE = '23514';
        END IF;

        v_admission_type := 'paid_ticket';
        v_reference := 'BM-TKT-' || v_ticket.id::text;

    ELSIF v_ticket.pricing_type = 'free' THEN
        IF NULLIF(pg_catalog.btrim(v_ticket.coupon_number), '') IS NULL
           OR v_ticket.is_free IS DISTINCT FROM TRUE
           OR COALESCE(v_ticket.amount_paid, 0) <> 0
           OR v_ticket.event_ticket_order_id IS NOT NULL THEN
            RAISE EXCEPTION 'A free admission requires a valid, separately issued free-event coupon.'
                USING ERRCODE = '23514';
        END IF;

        v_admission_type := 'free_coupon';
        v_reference := pg_catalog.upper(pg_catalog.btrim(v_ticket.coupon_number));

    ELSE
        RAISE EXCEPTION 'This event does not have an active Free or Paid admission type.'
            USING ERRCODE = '55000';
    END IF;

    SELECT c.id, c.checked_in_at, c.checked_in_by, c.admission_type, c.ticket_reference
      INTO v_existing
      FROM private.event_checkins AS c
     WHERE c.event_registration_id = v_ticket.id;

    IF FOUND THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_checked_in',
            'event_id', p_event_id,
            'registration_id', v_ticket.id,
            'attendee_name', v_ticket.attendee_name,
            'ticket_reference', v_existing.ticket_reference,
            'admission_type', v_existing.admission_type,
            'checked_in_at', v_existing.checked_in_at,
            'checked_in_by', v_existing.checked_in_by
        );
    END IF;

    INSERT INTO private.event_checkins (
        event_id, event_registration_id, event_ticket_order_id,
        ticket_reference, admission_type, checked_in_by
    ) VALUES (
        p_event_id, v_ticket.id, v_ticket.event_ticket_order_id,
        v_reference, v_admission_type, v_actor
    )
    ON CONFLICT (event_registration_id) DO NOTHING
    RETURNING id, checked_in_at
         INTO v_checkin_id, v_checked_in_at;

    IF v_checkin_id IS NULL THEN
        SELECT c.id, c.checked_in_at, c.checked_in_by, c.admission_type, c.ticket_reference
          INTO v_existing
          FROM private.event_checkins AS c
         WHERE c.event_registration_id = v_ticket.id;

        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_checked_in',
            'event_id', p_event_id,
            'registration_id', v_ticket.id,
            'attendee_name', v_ticket.attendee_name,
            'ticket_reference', v_existing.ticket_reference,
            'admission_type', v_existing.admission_type,
            'checked_in_at', v_existing.checked_in_at,
            'checked_in_by', v_existing.checked_in_by
        );
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'status', 'checked_in',
        'event_id', p_event_id,
        'registration_id', v_ticket.id,
        'attendee_name', v_ticket.attendee_name,
        'ticket_reference', v_reference,
        'admission_type', v_admission_type,
        'checked_in_at', v_checked_in_at,
        'checked_in_by', v_actor
    );
END;
$function$
 THEN
        v_guest_order_id := pg_catalog.substr(v_reference, 14)::uuid;

        SELECT o.id, o.event_id, o.church_id, o.guest_attendee_id,
               o.transaction_id, o.merchant_reference, o.amount, o.currency_code,
               o.payment_status, o.ticket_status,
               t.user_id AS transaction_user_id,
               t.church_id AS transaction_church_id,
               t.merchant_reference AS transaction_reference,
               t.amount AS transaction_amount,
               pg_catalog.upper(COALESCE(t.currency, 'UGX')) AS transaction_currency,
               t.payment_type, t.payment_method, t.status AS transaction_status,
               g.attendee_name, g.ticket_reference AS guest_ticket_reference,
               e.church_id AS event_church_id, e.host_church_id AS event_host_church_id
          INTO v_guest
          FROM public.event_ticket_orders o
          JOIN private.event_guest_attendees g ON g.id = o.guest_attendee_id
          JOIN public.events e ON e.id = o.event_id
          JOIN public.transactions t ON t.id = o.transaction_id
         WHERE o.id = v_guest_order_id
           AND o.event_id = p_event_id
           AND o.buyer_user_id IS NULL
         FOR UPDATE OF o, t;

        IF NOT FOUND
           OR v_guest.guest_ticket_reference IS DISTINCT FROM v_reference
           OR v_guest.payment_status IS DISTINCT FROM 'COMPLETED'
           OR v_guest.ticket_status IS DISTINCT FROM 'ISSUED'
           OR v_guest.transaction_status IS DISTINCT FROM 'COMPLETED'
           OR v_guest.payment_type IS DISTINCT FROM 'event_ticket'
           OR pg_catalog.lower(COALESCE(v_guest.payment_method, '')) NOT IN (
               'cash','mobile_money','bank_transfer','cheque','pos_card','other'
           )
           OR v_guest.transaction_user_id IS NOT NULL
           OR v_guest.transaction_church_id IS DISTINCT FROM v_guest.church_id
           OR v_guest.transaction_reference IS DISTINCT FROM v_guest.merchant_reference
           OR v_guest.transaction_amount IS DISTINCT FROM v_guest.amount
           OR v_guest.transaction_currency IS DISTINCT FROM v_guest.currency_code
           OR v_guest.church_id IS DISTINCT FROM v_guest.event_church_id
           OR (v_guest.event_host_church_id IS NOT NULL
               AND v_guest.event_host_church_id IS DISTINCT FROM v_guest.church_id)
           OR NOT EXISTS (
               SELECT 1
                 FROM private.event_manual_payments mp
                WHERE mp.order_id = v_guest.id
                  AND mp.transaction_id = v_guest.transaction_id
                  AND mp.status = 'approved'
                  AND mp.payment_method = pg_catalog.lower(v_guest.payment_method)
                  AND mp.amount = v_guest.transaction_amount
                  AND mp.currency_code = v_guest.transaction_currency
                  AND mp.recorded_by IS DISTINCT FROM mp.approved_by
           ) THEN
            RAISE EXCEPTION 'This guest ticket is not linked to an independently approved completed manual payment.'
                USING ERRCODE = '23514';
        END IF;

        SELECT c.id, c.checked_in_at, c.checked_in_by, c.ticket_reference
          INTO v_guest_existing
          FROM private.event_guest_checkins c
         WHERE c.event_ticket_order_id = v_guest.id;

        IF FOUND THEN
            RETURN pg_catalog.jsonb_build_object(
                'status','already_checked_in',
                'event_id',p_event_id,
                'order_id',v_guest.id,
                'attendee_name',v_guest.attendee_name,
                'ticket_reference',v_guest_existing.ticket_reference,
                'admission_type','guest_paid_ticket',
                'checked_in_at',v_guest_existing.checked_in_at,
                'checked_in_by',v_guest_existing.checked_in_by
            );
        END IF;

        INSERT INTO private.event_guest_checkins (
            event_id,event_ticket_order_id,ticket_reference,checked_in_by
        ) VALUES (
            p_event_id,v_guest.id,v_reference,v_actor
        )
        ON CONFLICT (event_ticket_order_id) DO NOTHING
        RETURNING id,checked_in_at
             INTO v_guest_checkin_id,v_guest_checked_in_at;

        IF v_guest_checkin_id IS NULL THEN
            SELECT c.id,c.checked_in_at,c.checked_in_by,c.ticket_reference
              INTO v_guest_existing
              FROM private.event_guest_checkins c
             WHERE c.event_ticket_order_id = v_guest.id;
            RETURN pg_catalog.jsonb_build_object(
                'status','already_checked_in',
                'event_id',p_event_id,
                'order_id',v_guest.id,
                'attendee_name',v_guest.attendee_name,
                'ticket_reference',v_guest_existing.ticket_reference,
                'admission_type','guest_paid_ticket',
                'checked_in_at',v_guest_existing.checked_in_at,
                'checked_in_by',v_guest_existing.checked_in_by
            );
        END IF;

        RETURN pg_catalog.jsonb_build_object(
            'status','checked_in',
            'event_id',p_event_id,
            'order_id',v_guest.id,
            'attendee_name',v_guest.attendee_name,
            'ticket_reference',v_reference,
            'admission_type','guest_paid_ticket',
            'checked_in_at',v_guest_checked_in_at,
            'checked_in_by',v_actor
        );
    END IF;

    -- Paid passes use BM-TKT-<registration UUID>. Free passes use their
    -- issued coupon number. Bare free registrations are never admission proof.
    IF v_reference ~* '^BM-TKT-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
        v_registration_id := pg_catalog.substr(v_reference, 8)::uuid;

        SELECT r.id, r.event_id, r.profile_id, r.user_id, r.event_ticket_order_id,
               r.coupon_number, r.is_free, r.amount_paid, r.attendee_name,
               e.pricing_type, e.church_id AS event_church_id,
               e.host_church_id AS event_host_church_id
          INTO v_ticket
          FROM public.event_registrations AS r
          JOIN public.events AS e ON e.id = r.event_id
         WHERE r.id = v_registration_id
           AND r.event_id = p_event_id
         FOR UPDATE OF r;
    ELSE
        SELECT r.id, r.event_id, r.event_ticket_order_id, r.coupon_number,
               r.is_free, r.amount_paid, r.attendee_name, e.pricing_type
          INTO v_ticket
          FROM public.event_registrations AS r
          JOIN public.events AS e ON e.id = r.event_id
         WHERE r.event_id = p_event_id
           AND e.pricing_type = 'free'
           AND NULLIF(pg_catalog.btrim(r.coupon_number), '') IS NOT NULL
           AND pg_catalog.upper(pg_catalog.btrim(r.coupon_number)) = v_reference
         FOR UPDATE OF r;
    END IF;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'No valid admission ticket or issued coupon was found for this event.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_ticket.pricing_type = 'paid' THEN
        IF v_registration_id IS NULL OR v_ticket.event_ticket_order_id IS NULL THEN
            RAISE EXCEPTION 'A paid admission requires its verified ticket reference.'
                USING ERRCODE = '23514';
        END IF;

        SELECT o.id, o.event_id, o.church_id, o.buyer_user_id,
               o.merchant_reference, o.amount, o.currency_code,
               o.payment_status, o.ticket_status,
               t.user_id AS transaction_user_id,
               t.church_id AS transaction_church_id,
               t.merchant_reference AS transaction_reference,
               t.amount AS transaction_amount,
               pg_catalog.upper(COALESCE(t.currency, 'UGX')) AS transaction_currency,
               t.payment_type, t.payment_method, t.status AS transaction_status
          INTO v_order
          FROM public.event_ticket_orders AS o
          JOIN public.transactions AS t ON t.id = o.transaction_id
         WHERE o.id = v_ticket.event_ticket_order_id
           AND o.event_id = p_event_id
         FOR SHARE OF o, t;

        IF NOT FOUND
           OR v_order.payment_status IS DISTINCT FROM 'COMPLETED'
           OR v_order.ticket_status IS DISTINCT FROM 'ISSUED'
           OR v_order.transaction_status IS DISTINCT FROM 'COMPLETED'
           OR v_order.payment_type IS DISTINCT FROM 'event_ticket'
           OR pg_catalog.lower(COALESCE(v_order.payment_method, '')) IS DISTINCT FROM 'pesapal'
           OR v_order.transaction_user_id IS DISTINCT FROM v_order.buyer_user_id
           OR v_order.transaction_church_id IS DISTINCT FROM v_order.church_id
           OR v_order.transaction_reference IS DISTINCT FROM v_order.merchant_reference
           OR v_order.transaction_amount IS DISTINCT FROM v_order.amount
           OR v_order.transaction_currency IS DISTINCT FROM v_order.currency_code
           OR v_ticket.profile_id IS DISTINCT FROM v_order.buyer_user_id
           OR v_ticket.user_id IS DISTINCT FROM v_order.buyer_user_id
           OR v_order.church_id IS DISTINCT FROM v_ticket.event_church_id
           OR (v_ticket.event_host_church_id IS NOT NULL
               AND v_ticket.event_host_church_id IS DISTINCT FROM v_order.church_id)
           OR v_order.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}$' THEN
            RAISE EXCEPTION 'This paid ticket is not linked to a matching completed Pesapal payment and issued ticket.'
                USING ERRCODE = '23514';
        END IF;

        v_admission_type := 'paid_ticket';
        v_reference := 'BM-TKT-' || v_ticket.id::text;

    ELSIF v_ticket.pricing_type = 'free' THEN
        IF NULLIF(pg_catalog.btrim(v_ticket.coupon_number), '') IS NULL
           OR v_ticket.is_free IS DISTINCT FROM TRUE
           OR COALESCE(v_ticket.amount_paid, 0) <> 0
           OR v_ticket.event_ticket_order_id IS NOT NULL THEN
            RAISE EXCEPTION 'A free admission requires a valid, separately issued free-event coupon.'
                USING ERRCODE = '23514';
        END IF;

        v_admission_type := 'free_coupon';
        v_reference := pg_catalog.upper(pg_catalog.btrim(v_ticket.coupon_number));

    ELSE
        RAISE EXCEPTION 'This event does not have an active Free or Paid admission type.'
            USING ERRCODE = '55000';
    END IF;

    SELECT c.id, c.checked_in_at, c.checked_in_by, c.admission_type, c.ticket_reference
      INTO v_existing
      FROM private.event_checkins AS c
     WHERE c.event_registration_id = v_ticket.id;

    IF FOUND THEN
        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_checked_in',
            'event_id', p_event_id,
            'registration_id', v_ticket.id,
            'attendee_name', v_ticket.attendee_name,
            'ticket_reference', v_existing.ticket_reference,
            'admission_type', v_existing.admission_type,
            'checked_in_at', v_existing.checked_in_at,
            'checked_in_by', v_existing.checked_in_by
        );
    END IF;

    INSERT INTO private.event_checkins (
        event_id, event_registration_id, event_ticket_order_id,
        ticket_reference, admission_type, checked_in_by
    ) VALUES (
        p_event_id, v_ticket.id, v_ticket.event_ticket_order_id,
        v_reference, v_admission_type, v_actor
    )
    ON CONFLICT (event_registration_id) DO NOTHING
    RETURNING id, checked_in_at
         INTO v_checkin_id, v_checked_in_at;

    IF v_checkin_id IS NULL THEN
        SELECT c.id, c.checked_in_at, c.checked_in_by, c.admission_type, c.ticket_reference
          INTO v_existing
          FROM private.event_checkins AS c
         WHERE c.event_registration_id = v_ticket.id;

        RETURN pg_catalog.jsonb_build_object(
            'status', 'already_checked_in',
            'event_id', p_event_id,
            'registration_id', v_ticket.id,
            'attendee_name', v_ticket.attendee_name,
            'ticket_reference', v_existing.ticket_reference,
            'admission_type', v_existing.admission_type,
            'checked_in_at', v_existing.checked_in_at,
            'checked_in_by', v_existing.checked_in_by
        );
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'status', 'checked_in',
        'event_id', p_event_id,
        'registration_id', v_ticket.id,
        'attendee_name', v_ticket.attendee_name,
        'ticket_reference', v_reference,
        'admission_type', v_admission_type,
        'checked_in_at', v_checked_in_at,
        'checked_in_by', v_actor
    );
END;
$function$
;



-- The receipt evidence is immutable. Only a single pending -> approved/rejected
-- decision is permitted; after that, the payment record cannot be edited again.
CREATE FUNCTION private.guard_event_manual_payment_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'Manual event-payment records cannot be deleted.'
            USING ERRCODE = '55000';
    END IF;

    IF OLD.status <> 'pending_approval'
       OR NEW.id IS DISTINCT FROM OLD.id
       OR NEW.church_id IS DISTINCT FROM OLD.church_id
       OR NEW.event_id IS DISTINCT FROM OLD.event_id
       OR NEW.order_id IS DISTINCT FROM OLD.order_id
       OR NEW.amount IS DISTINCT FROM OLD.amount
       OR NEW.currency_code IS DISTINCT FROM OLD.currency_code
       OR NEW.currency_minor_unit_exponent IS DISTINCT FROM OLD.currency_minor_unit_exponent
       OR NEW.payment_method IS DISTINCT FROM OLD.payment_method
       OR NEW.payment_reference IS DISTINCT FROM OLD.payment_reference
       OR NEW.received_at IS DISTINCT FROM OLD.received_at
       OR NEW.note IS DISTINCT FROM OLD.note
       OR NEW.recorded_by IS DISTINCT FROM OLD.recorded_by
       OR NEW.recorded_at IS DISTINCT FROM OLD.recorded_at
       OR NEW.status NOT IN ('approved','rejected') THEN
        RAISE EXCEPTION 'Manual payment receipt evidence is immutable; only one recorded decision is allowed.'
            USING ERRCODE = '55000';
    END IF;

    RETURN NEW;
END;
$function$;
ALTER FUNCTION private.guard_event_manual_payment_update() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_event_manual_payment_update() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER event_manual_payment_immutable_evidence_trg
    BEFORE UPDATE OR DELETE ON private.event_manual_payments
    FOR EACH ROW EXECUTE FUNCTION private.guard_event_manual_payment_update();

CREATE OR REPLACE FUNCTION public.event_manual_payment_inbox(
    p_church_id uuid,
    p_event_id uuid DEFAULT NULL
)
RETURNS TABLE(
    payment_id uuid,
    order_id uuid,
    event_id uuid,
    event_title text,
    attendee_type text,
    attendee_name text,
    amount numeric,
    currency_code text,
    payment_method text,
    payment_reference text,
    received_at timestamptz,
    recorded_by uuid,
    recorded_at timestamptz,
    status text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
    PERFORM public.assert_church_accounting_permission(p_church_id,'events.payments.approve');

    RETURN QUERY
    SELECT mp.id,
           mp.order_id,
           mp.event_id,
           e.title,
           CASE WHEN o.buyer_user_id IS NULL THEN 'guest' ELSE 'member' END,
           COALESCE(g.attendee_name,p.full_name,'Member'),
           mp.amount,
           mp.currency_code,
           mp.payment_method,
           mp.payment_reference,
           mp.received_at,
           mp.recorded_by,
           mp.recorded_at,
           mp.status
      FROM private.event_manual_payments mp
      JOIN public.events e ON e.id=mp.event_id
      JOIN public.event_ticket_orders o ON o.id=mp.order_id
      LEFT JOIN private.event_guest_attendees g ON g.id=o.guest_attendee_id
      LEFT JOIN public.profiles p ON p.id=o.buyer_user_id
     WHERE mp.church_id=p_church_id
       AND (p_event_id IS NULL OR mp.event_id=p_event_id)
       AND mp.status='pending_approval'
     ORDER BY mp.recorded_at,mp.id;
END;
$function$;
ALTER FUNCTION public.event_manual_payment_inbox(uuid,uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_manual_payment_inbox(uuid,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.event_manual_payment_inbox(uuid,uuid) TO authenticated;




CREATE OR REPLACE FUNCTION public.event_manual_member_lookup(
    p_event_id uuid,
    p_search text DEFAULT NULL
)
RETURNS TABLE(user_id uuid,full_name text,email text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_church_id uuid;
    v_query text := NULLIF(pg_catalog.btrim(COALESCE(p_search,'')),'');
BEGIN
    IF auth.uid() IS NULL OR NOT public.can_manage_event(p_event_id) THEN
        RAISE EXCEPTION 'An authorised event manager is required to search member attendees.'
            USING ERRCODE = '42501';
    END IF;

    SELECT e.church_id INTO v_church_id
      FROM public.events e
     WHERE e.id=p_event_id;
    IF NOT FOUND OR v_church_id IS NULL THEN
        RAISE EXCEPTION 'The event revenue-recipient church was not found.'
            USING ERRCODE = 'P0002';
    END IF;

    RETURN QUERY
    SELECT p.id,
           COALESCE(NULLIF(pg_catalog.btrim(p.full_name),''),'Member'),
           COALESCE(NULLIF(pg_catalog.btrim(p.email),''),u.email)
      FROM public.profiles p
      JOIN auth.users u ON u.id=p.id
     WHERE p.church_id=v_church_id
       AND p.status='active'
       AND COALESCE(p.is_blocked,FALSE) IS FALSE
       AND (
           v_query IS NULL
           OR p.full_name ILIKE '%'||v_query||'%'
           OR COALESCE(p.email,u.email) ILIKE '%'||v_query||'%'
       )
     ORDER BY p.full_name,p.id
     LIMIT 25;
END;
$function$;
ALTER FUNCTION public.event_manual_member_lookup(uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_manual_member_lookup(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.event_manual_member_lookup(uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.event_ticket_reconciliation_summary(
    p_church_id uuid,
    p_event_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_permission text;
    v_result jsonb;
BEGIN
    IF v_actor IS NULL OR p_church_id IS NULL OR p_event_id IS NULL THEN
        RAISE EXCEPTION 'Authentication, church and event are required.'
            USING ERRCODE = '42501';
    END IF;

    IF public.has_church_financial_permission(p_church_id,'accounting.reports.read') THEN
        v_permission := 'accounting.reports.read';
    ELSIF public.has_church_financial_permission(p_church_id,'events.payments.record') THEN
        v_permission := 'events.payments.record';
    ELSIF public.has_church_financial_permission(p_church_id,'events.payments.approve') THEN
        v_permission := 'events.payments.approve';
    ELSE
        RAISE EXCEPTION 'An assigned church Finance role is required to read ticket reconciliation.'
            USING ERRCODE = '42501';
    END IF;
    PERFORM public.assert_church_accounting_permission(p_church_id,v_permission);

    IF NOT EXISTS (
        SELECT 1 FROM public.events e
         WHERE e.id=p_event_id AND e.church_id=p_church_id
    ) THEN
        RAISE EXCEPTION 'The event does not belong to this receiving church.'
            USING ERRCODE = '42501';
    END IF;

    SELECT pg_catalog.jsonb_build_object(
        'event_id',p_event_id,
        'church_id',p_church_id,
        'free_coupons_issued',(
            SELECT pg_catalog.count(*)::integer
              FROM public.event_registrations r
             WHERE r.event_id=p_event_id
               AND r.is_free IS TRUE
               AND r.amount_paid=0
               AND NULLIF(pg_catalog.btrim(r.coupon_number),'') IS NOT NULL
        ),
        'free_coupons_redeemed',(
            SELECT pg_catalog.count(*)::integer
              FROM private.event_checkins c
             WHERE c.event_id=p_event_id
               AND c.admission_type='free_coupon'
        ),
        'paid_member_tickets_issued',(
            SELECT pg_catalog.count(*)::integer
              FROM public.event_ticket_orders o
             WHERE o.event_id=p_event_id
               AND o.buyer_user_id IS NOT NULL
               AND o.payment_status='COMPLETED'
               AND o.ticket_status='ISSUED'
        ),
        'paid_guest_tickets_issued',(
            SELECT pg_catalog.count(*)::integer
              FROM public.event_ticket_orders o
             WHERE o.event_id=p_event_id
               AND o.guest_attendee_id IS NOT NULL
               AND o.payment_status='COMPLETED'
               AND o.ticket_status='ISSUED'
        ),
        'paid_member_checkins',(
            SELECT pg_catalog.count(*)::integer
              FROM private.event_checkins c
              JOIN public.event_ticket_orders o ON o.id=c.event_ticket_order_id
             WHERE c.event_id=p_event_id
               AND c.admission_type='paid_ticket'
               AND o.buyer_user_id IS NOT NULL
        ),
        'paid_guest_checkins',(
            SELECT pg_catalog.count(*)::integer
              FROM private.event_guest_checkins c
             WHERE c.event_id=p_event_id
        ),
        'manual_payments_awaiting_approval',(
            SELECT pg_catalog.count(*)::integer
              FROM private.event_manual_payments mp
             WHERE mp.event_id=p_event_id AND mp.status='pending_approval'
        ),
        'manual_payments_approved',(
            SELECT pg_catalog.count(*)::integer
              FROM private.event_manual_payments mp
             WHERE mp.event_id=p_event_id AND mp.status='approved'
        ),
        'completed_transactions_by_method_currency',COALESCE((
            SELECT pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'payment_method',summary.payment_method,
                    'currency',summary.currency,
                    'transaction_count',summary.transaction_count,
                    'amount',summary.amount
                ) ORDER BY summary.payment_method,summary.currency
            )
            FROM (
                SELECT COALESCE(t.payment_method,'unknown') AS payment_method,
                       pg_catalog.upper(COALESCE(t.currency,'UGX')) AS currency,
                       pg_catalog.count(*)::integer AS transaction_count,
                       pg_catalog.sum(t.amount) AS amount
                  FROM public.transactions t
                  JOIN public.event_ticket_orders o ON o.transaction_id=t.id
                 WHERE o.event_id=p_event_id
                   AND t.church_id=p_church_id
                   AND t.payment_type='event_ticket'
                   AND t.status='COMPLETED'
                 GROUP BY COALESCE(t.payment_method,'unknown'),
                          pg_catalog.upper(COALESCE(t.currency,'UGX'))
            ) summary
        ),'[]'::jsonb),
        'completed_payments_without_issued_ticket',(
            SELECT pg_catalog.count(*)::integer
              FROM public.event_ticket_orders o
              JOIN public.transactions t ON t.id=o.transaction_id
             WHERE o.event_id=p_event_id
               AND t.status='COMPLETED'
               AND t.payment_type='event_ticket'
               AND (
                   o.payment_status IS DISTINCT FROM 'COMPLETED'
                   OR o.ticket_status IS DISTINCT FROM 'ISSUED'
               )
        ),
        'completed_orders_without_completed_transaction',(
            SELECT pg_catalog.count(*)::integer
              FROM public.event_ticket_orders o
              LEFT JOIN public.transactions t ON t.id=o.transaction_id
             WHERE o.event_id=p_event_id
               AND o.payment_status='COMPLETED'
               AND (
                   t.id IS NULL
                   OR t.status IS DISTINCT FROM 'COMPLETED'
                   OR t.payment_type IS DISTINCT FROM 'event_ticket'
               )
        ),
        'order_transaction_mismatches',(
            SELECT pg_catalog.count(*)::integer
              FROM public.event_ticket_orders o
              JOIN public.transactions t ON t.id=o.transaction_id
             WHERE o.event_id=p_event_id
               AND (
                   t.church_id IS DISTINCT FROM o.church_id
                   OR t.user_id IS DISTINCT FROM o.buyer_user_id
                   OR t.merchant_reference IS DISTINCT FROM o.merchant_reference
                   OR t.amount IS DISTINCT FROM o.amount
                   OR pg_catalog.upper(COALESCE(t.currency,'UGX')) IS DISTINCT FROM o.currency_code
                   OR t.payment_type IS DISTINCT FROM 'event_ticket'
               )
        )
    ) INTO v_result;

    RETURN v_result;
END;
$function$;
ALTER FUNCTION public.event_ticket_reconciliation_summary(uuid,uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_reconciliation_summary(uuid,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.event_ticket_reconciliation_summary(uuid,uuid) TO authenticated;


COMMIT;
