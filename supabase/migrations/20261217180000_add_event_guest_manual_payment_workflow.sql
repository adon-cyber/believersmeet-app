-- Event guest attendees and audited manual ticket payment approval.
-- Development-only migration. Validate on an isolated DB before Staging application.
-- Pesapal provider verification and reversal stay unchanged.

BEGIN;

ALTER TABLE public.event_ticket_orders
    ALTER COLUMN buyer_user_id DROP NOT NULL;

CREATE TABLE IF NOT EXISTS private.event_ticket_guest_attendees (
    order_id uuid PRIMARY KEY REFERENCES public.event_ticket_orders(id) ON DELETE RESTRICT,
    event_id uuid NOT NULL REFERENCES public.events(id) ON DELETE RESTRICT,
    attendee_name text NOT NULL CHECK (pg_catalog.length(pg_catalog.btrim(attendee_name)) BETWEEN 2 AND 120),
    attendee_email text,
    attendee_phone text,
    created_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT event_ticket_guest_email_chk CHECK (
        attendee_email IS NULL OR (
            pg_catalog.length(pg_catalog.btrim(attendee_email)) <= 254
            AND pg_catalog.btrim(attendee_email) ~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$'
        )
    ),
    CONSTRAINT event_ticket_guest_phone_chk CHECK (
        attendee_phone IS NULL OR (
            pg_catalog.length(pg_catalog.btrim(attendee_phone)) <= 24
            AND pg_catalog.length(pg_catalog.regexp_replace(attendee_phone,'[^0-9]','','g')) BETWEEN 7 AND 15
            AND attendee_phone ~ '^[+0-9[:space:]().-]+$'
        )
    )
);

CREATE TABLE IF NOT EXISTS private.event_ticket_manual_payments (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    event_id uuid NOT NULL REFERENCES public.events(id) ON DELETE RESTRICT,
    order_id uuid NOT NULL UNIQUE REFERENCES public.event_ticket_orders(id) ON DELETE RESTRICT,
    transaction_id uuid NOT NULL UNIQUE REFERENCES public.transactions(id) ON DELETE RESTRICT,
    payment_method text NOT NULL CHECK (payment_method IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other')),
    payment_reference text,
    method_description text,
    payment_date date NOT NULL,
    amount numeric(20,4) NOT NULL CHECK (amount > 0 AND amount::text NOT IN ('NaN','Infinity','-Infinity')),
    currency_code text NOT NULL CHECK (currency_code ~ '^[A-Z]{3}$'),
    currency_minor_unit_exponent smallint NOT NULL CHECK (currency_minor_unit_exponent BETWEEN 0 AND 4),
    payer_name text,
    payer_email text,
    payer_phone text,
    notes text,
    status text NOT NULL DEFAULT 'awaiting_approval'
        CHECK (status IN ('awaiting_approval','approved','rejected')),
    recorded_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    recorded_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    approved_by uuid REFERENCES auth.users(id) ON DELETE RESTRICT,
    approved_at timestamptz,
    approval_reason text,
    rejected_by uuid REFERENCES auth.users(id) ON DELETE RESTRICT,
    rejected_at timestamptz,
    rejection_reason text,
    CONSTRAINT event_ticket_manual_payment_amount_precision_chk CHECK (
        amount = pg_catalog.round(amount,currency_minor_unit_exponent)
    ),
    CONSTRAINT event_ticket_manual_payment_reference_chk CHECK (
        (payment_method='cash' AND (payment_reference IS NULL OR pg_catalog.length(pg_catalog.btrim(payment_reference)) BETWEEN 1 AND 120))
        OR (payment_method<>'cash' AND payment_reference IS NOT NULL
            AND pg_catalog.length(pg_catalog.btrim(payment_reference)) BETWEEN 3 AND 120)
    ),
    CONSTRAINT event_ticket_manual_payment_other_chk CHECK (
        (payment_method='other' AND pg_catalog.length(pg_catalog.btrim(COALESCE(method_description,''))) BETWEEN 3 AND 120)
        OR (payment_method<>'other' AND (method_description IS NULL OR pg_catalog.length(method_description)<=120))
    ),
    CONSTRAINT event_ticket_manual_payment_state_chk CHECK (
        (status='awaiting_approval' AND approved_by IS NULL AND approved_at IS NULL AND approval_reason IS NULL
            AND rejected_by IS NULL AND rejected_at IS NULL AND rejection_reason IS NULL)
        OR (status='approved' AND approved_by IS NOT NULL AND approved_at IS NOT NULL
            AND rejected_by IS NULL AND rejected_at IS NULL AND rejection_reason IS NULL)
        OR (status='rejected' AND rejected_by IS NOT NULL AND rejected_at IS NOT NULL
            AND approved_by IS NULL AND approved_at IS NULL AND approval_reason IS NULL
            AND pg_catalog.length(pg_catalog.btrim(COALESCE(rejection_reason,''))) BETWEEN 5 AND 500)
    )
);

CREATE UNIQUE INDEX IF NOT EXISTS event_ticket_manual_payment_reference_uidx
    ON private.event_ticket_manual_payments(church_id,payment_method,pg_catalog.lower(payment_reference))
    WHERE payment_reference IS NOT NULL;
CREATE INDEX IF NOT EXISTS event_ticket_manual_payments_church_status_idx
    ON private.event_ticket_manual_payments(church_id,status,recorded_at DESC);
CREATE INDEX IF NOT EXISTS event_ticket_manual_payments_event_status_idx
    ON private.event_ticket_manual_payments(event_id,status,recorded_at DESC);

CREATE TABLE IF NOT EXISTS private.event_ticket_manual_payment_audit (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    payment_id uuid NOT NULL REFERENCES private.event_ticket_manual_payments(id) ON DELETE RESTRICT,
    action text NOT NULL CHECK (action IN ('recorded','approved','rejected')),
    actor_user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    occurred_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    reason text,
    metadata jsonb NOT NULL DEFAULT '{}'::jsonb
);
CREATE INDEX IF NOT EXISTS event_ticket_manual_payment_audit_payment_idx
    ON private.event_ticket_manual_payment_audit(payment_id,occurred_at);

CREATE TABLE IF NOT EXISTS private.event_ticket_guest_checkins (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    event_id uuid NOT NULL REFERENCES public.events(id) ON DELETE RESTRICT,
    order_id uuid NOT NULL UNIQUE REFERENCES public.event_ticket_orders(id) ON DELETE RESTRICT,
    ticket_reference text NOT NULL UNIQUE CHECK (pg_catalog.btrim(ticket_reference)<>''),
    attendee_name text NOT NULL CHECK (pg_catalog.length(pg_catalog.btrim(attendee_name)) BETWEEN 2 AND 120),
    checked_in_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    checked_in_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);
CREATE INDEX IF NOT EXISTS event_ticket_guest_checkins_event_idx
    ON private.event_ticket_guest_checkins(event_id,checked_in_at DESC);

ALTER TABLE private.event_ticket_guest_attendees ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_manual_payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_manual_payment_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_guest_checkins ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.event_ticket_guest_attendees FROM PUBLIC,anon,authenticated;
REVOKE ALL ON TABLE private.event_ticket_manual_payments FROM PUBLIC,anon,authenticated;
REVOKE ALL ON TABLE private.event_ticket_manual_payment_audit FROM PUBLIC,anon,authenticated;
REVOKE ALL ON TABLE private.event_ticket_guest_checkins FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION private.assert_event_ticket_order_identity()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE
    v_buyer_user_id uuid;
    v_event_id uuid;
    v_guest_event_id uuid;
    v_has_guest boolean;
BEGIN
    SELECT o.buyer_user_id,o.event_id INTO v_buyer_user_id,v_event_id
      FROM public.event_ticket_orders o WHERE o.id=NEW.id;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT g.event_id INTO v_guest_event_id
      FROM private.event_ticket_guest_attendees g WHERE g.order_id=NEW.id;
    v_has_guest := FOUND;
    IF (v_buyer_user_id IS NULL) IS DISTINCT FROM v_has_guest
       OR (v_has_guest AND v_guest_event_id IS DISTINCT FROM v_event_id) THEN
        RAISE EXCEPTION 'A ticket order must have exactly one matching member or guest attendee identity.' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$function$;

CREATE OR REPLACE FUNCTION private.assert_event_ticket_guest_identity()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE
    v_order_id uuid;
    v_buyer_user_id uuid;
    v_event_id uuid;
    v_guest_event_id uuid;
    v_has_guest boolean;
BEGIN
    IF TG_OP='DELETE' THEN v_order_id:=OLD.order_id; ELSE v_order_id:=NEW.order_id; END IF;
    SELECT o.buyer_user_id,o.event_id INTO v_buyer_user_id,v_event_id
      FROM public.event_ticket_orders o WHERE o.id=v_order_id;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT g.event_id INTO v_guest_event_id
      FROM private.event_ticket_guest_attendees g WHERE g.order_id=v_order_id;
    v_has_guest := FOUND;
    IF (v_buyer_user_id IS NULL) IS DISTINCT FROM v_has_guest
       OR (v_has_guest AND v_guest_event_id IS DISTINCT FROM v_event_id) THEN
        RAISE EXCEPTION 'A guest identity may exist only for the matching memberless ticket order.' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$function$;

REVOKE ALL ON FUNCTION private.assert_event_ticket_order_identity() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION private.assert_event_ticket_guest_identity() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS event_ticket_order_identity_deferred_trg ON public.event_ticket_orders;
CREATE CONSTRAINT TRIGGER event_ticket_order_identity_deferred_trg
AFTER INSERT OR UPDATE ON public.event_ticket_orders
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
EXECUTE FUNCTION private.assert_event_ticket_order_identity();
DROP TRIGGER IF EXISTS event_ticket_guest_identity_deferred_trg ON private.event_ticket_guest_attendees;
CREATE CONSTRAINT TRIGGER event_ticket_guest_identity_deferred_trg
AFTER INSERT OR UPDATE OR DELETE ON private.event_ticket_guest_attendees
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
EXECUTE FUNCTION private.assert_event_ticket_guest_identity();

CREATE OR REPLACE FUNCTION private.prevent_guest_attendee_mutation()
RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $function$
BEGIN
    RAISE EXCEPTION 'Guest attendee identity records are immutable; create a new ticket order to correct identity details.' USING ERRCODE='55000';
END;
$function$;
REVOKE ALL ON FUNCTION private.prevent_guest_attendee_mutation() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS event_ticket_guest_attendee_immutable_trg ON private.event_ticket_guest_attendees;
CREATE TRIGGER event_ticket_guest_attendee_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_guest_attendees
FOR EACH ROW EXECUTE FUNCTION private.prevent_guest_attendee_mutation();

CREATE OR REPLACE FUNCTION private.guard_manual_event_ticket_payment()
RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $function$
BEGIN
    IF TG_OP='DELETE' THEN
        RAISE EXCEPTION 'Manual event-ticket payment evidence cannot be deleted.' USING ERRCODE='55000';
    END IF;
    IF NEW.id IS DISTINCT FROM OLD.id OR NEW.church_id IS DISTINCT FROM OLD.church_id
       OR NEW.event_id IS DISTINCT FROM OLD.event_id OR NEW.order_id IS DISTINCT FROM OLD.order_id
       OR NEW.transaction_id IS DISTINCT FROM OLD.transaction_id OR NEW.payment_method IS DISTINCT FROM OLD.payment_method
       OR NEW.payment_reference IS DISTINCT FROM OLD.payment_reference OR NEW.method_description IS DISTINCT FROM OLD.method_description
       OR NEW.payment_date IS DISTINCT FROM OLD.payment_date OR NEW.amount IS DISTINCT FROM OLD.amount
       OR NEW.currency_code IS DISTINCT FROM OLD.currency_code
       OR NEW.currency_minor_unit_exponent IS DISTINCT FROM OLD.currency_minor_unit_exponent
       OR NEW.payer_name IS DISTINCT FROM OLD.payer_name OR NEW.payer_email IS DISTINCT FROM OLD.payer_email
       OR NEW.payer_phone IS DISTINCT FROM OLD.payer_phone OR NEW.notes IS DISTINCT FROM OLD.notes
       OR NEW.recorded_by IS DISTINCT FROM OLD.recorded_by OR NEW.recorded_at IS DISTINCT FROM OLD.recorded_at THEN
        RAISE EXCEPTION 'Recorded payment evidence and identity fields are immutable.' USING ERRCODE='55000';
    END IF;
    IF OLD.status IS DISTINCT FROM 'awaiting_approval' OR NEW.status NOT IN ('approved','rejected') THEN
        RAISE EXCEPTION 'A manual payment can transition only once from awaiting approval.' USING ERRCODE='55000';
    END IF;
    IF NEW.status='approved' AND (NEW.approved_by IS NULL OR NEW.approved_at IS NULL
       OR NEW.approved_by=NEW.recorded_by OR NEW.rejected_by IS NOT NULL OR NEW.rejected_at IS NOT NULL) THEN
        RAISE EXCEPTION 'Manual payment approval metadata is incomplete or violates maker-checker separation.' USING ERRCODE='23514';
    END IF;
    IF NEW.status='rejected' AND (NEW.rejected_by IS NULL OR NEW.rejected_at IS NULL
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(NEW.rejection_reason,''))) NOT BETWEEN 5 AND 500
       OR NEW.approved_by IS NOT NULL OR NEW.approved_at IS NOT NULL) THEN
        RAISE EXCEPTION 'Manual payment rejection metadata is incomplete.' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION private.guard_manual_event_ticket_payment() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS event_ticket_manual_payment_immutable_trg ON private.event_ticket_manual_payments;
CREATE TRIGGER event_ticket_manual_payment_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_manual_payments
FOR EACH ROW EXECUTE FUNCTION private.guard_manual_event_ticket_payment();

CREATE OR REPLACE FUNCTION private.audit_manual_event_ticket_payment()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE v_action text; v_actor uuid; v_reason text;
BEGIN
    IF TG_OP='INSERT' THEN v_action:='recorded'; v_actor:=NEW.recorded_by; v_reason:=NULL;
    ELSE v_action:=NEW.status; v_actor:=COALESCE(NEW.approved_by,NEW.rejected_by);
         v_reason:=COALESCE(NEW.approval_reason,NEW.rejection_reason); END IF;
    INSERT INTO private.event_ticket_manual_payment_audit(church_id,payment_id,action,actor_user_id,reason,metadata)
    VALUES(NEW.church_id,NEW.id,v_action,v_actor,v_reason,
      pg_catalog.jsonb_build_object('order_id',NEW.order_id,'transaction_id',NEW.transaction_id,
        'payment_method',NEW.payment_method,'payment_reference',NEW.payment_reference,
        'payment_date',NEW.payment_date,'amount',NEW.amount,'currency',NEW.currency_code,
        'recorded_by',NEW.recorded_by,'approved_by',NEW.approved_by,'rejected_by',NEW.rejected_by));
    RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION private.audit_manual_event_ticket_payment() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS event_ticket_manual_payment_audit_trg ON private.event_ticket_manual_payments;
CREATE TRIGGER event_ticket_manual_payment_audit_trg
AFTER INSERT OR UPDATE ON private.event_ticket_manual_payments
FOR EACH ROW EXECUTE FUNCTION private.audit_manual_event_ticket_payment();

CREATE OR REPLACE FUNCTION private.prevent_manual_event_ticket_audit_mutation()
RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $function$
BEGIN
    RAISE EXCEPTION 'Manual event-ticket payment audit history is append-only.' USING ERRCODE='55000';
END;
$function$;
REVOKE ALL ON FUNCTION private.prevent_manual_event_ticket_audit_mutation() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS event_ticket_manual_payment_audit_immutable_trg ON private.event_ticket_manual_payment_audit;
CREATE TRIGGER event_ticket_manual_payment_audit_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_manual_payment_audit
FOR EACH ROW EXECUTE FUNCTION private.prevent_manual_event_ticket_audit_mutation();

-- The deployed finance-role catalogue originally constrained permission keys to
-- accounting.* only. Event ticket payment permissions use the explicit events.*
-- namespace. Widen the existing key contract before seeding those permissions.
ALTER TABLE public.church_financial_role_permissions
    DROP CONSTRAINT IF EXISTS church_financial_role_permissions_key_chk;

ALTER TABLE public.church_financial_role_permissions
    ADD CONSTRAINT church_financial_role_permissions_key_chk
    CHECK (permission_key ~ '^(accounting|events)[.][a-z0-9_.]+$');

INSERT INTO public.church_financial_role_permissions(role_id,permission_key,permission_description)
SELECT r.id,p.permission_key,p.permission_description
  FROM public.church_financial_roles r
 CROSS JOIN (VALUES
   ('events.payments.record','Record a pending manual event-ticket payment against an order.'),
   ('events.payments.approve','Approve or reject another operator''s manual event-ticket payment.'),
   ('events.payments.read','Read authorised event-ticket payment and admission reconciliation.')
 ) p(permission_key,permission_description)
 WHERE r.is_active IS TRUE AND (
    (p.permission_key='events.payments.record' AND r.role_code IN ('accountant','finance_administrator'))
    OR (p.permission_key='events.payments.approve' AND r.role_code IN ('finance_administrator','financial_approver','treasurer'))
    OR (p.permission_key='events.payments.read' AND r.role_code IN ('accountant','finance_administrator','financial_approver','financial_viewer','treasurer'))
 )
ON CONFLICT(role_id,permission_key) DO NOTHING;

ALTER TABLE public.accounting_source_events DROP CONSTRAINT IF EXISTS accounting_source_events_type_chk;
ALTER TABLE public.accounting_source_events ADD CONSTRAINT accounting_source_events_type_chk
    CHECK (source_type IN ('pesapal_transaction','manual_event_ticket_payment'));

CREATE OR REPLACE FUNCTION public.accounting_process_event_ticket_transaction(p_transaction_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_role TEXT := COALESCE(auth.role(), pg_catalog.current_setting('request.jwt.claim.role', TRUE), '');
    v_source_type TEXT;
    v_manual_approved_at TIMESTAMPTZ;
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
    IF v_role IS DISTINCT FROM 'service_role'
       AND NOT (
           v_role = 'authenticated'
           AND EXISTS (
               SELECT 1 FROM private.event_ticket_manual_payments mp
                WHERE mp.transaction_id = p_transaction_id AND mp.status='approved'
                  AND mp.approved_by=auth.uid()
                  AND public.has_church_financial_permission(mp.church_id,'events.payments.approve')
           )
       ) THEN
        RAISE EXCEPTION 'Only the trusted Pesapal integration or verified manual-payment approval may capture event-ticket accounting.' USING ERRCODE='42501';
    END IF;
    IF p_transaction_id IS NULL THEN
        RAISE EXCEPTION 'A payment transaction ID is required.' USING ERRCODE = '22023';
    END IF;

    SELECT t.id, t.church_id, t.user_id, t.merchant_reference, t.amount,
           pg_catalog.upper(COALESCE(t.currency,'UGX')) AS currency,
           t.payment_type, t.payment_method, t.status,
           t.pesapal_completed_at, t.pesapal_reversed_at,
           (SELECT mp.approved_at FROM private.event_ticket_manual_payments mp WHERE mp.transaction_id=t.id AND mp.status='approved') AS manual_approved_at
      INTO v_tx
      FROM public.transactions t
     WHERE t.id = p_transaction_id
     FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'The event-ticket payment transaction was not found.' USING ERRCODE = 'P0002';
    END IF;

    v_source_type := CASE WHEN pg_catalog.lower(COALESCE(v_tx.payment_method,''))='pesapal'
        THEN 'pesapal_transaction' ELSE 'manual_event_ticket_payment' END;
    IF v_tx.payment_type IS DISTINCT FROM 'event_ticket'
       OR v_tx.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}$'
       OR (v_source_type='pesapal_transaction' AND pg_catalog.lower(COALESCE(v_tx.payment_method,'')) IS DISTINCT FROM 'pesapal')
       OR (v_source_type='manual_event_ticket_payment' AND (pg_catalog.lower(COALESCE(v_tx.payment_method,'')) NOT IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other') OR v_tx.manual_approved_at IS NULL)) THEN
        RAISE EXCEPTION 'This is not a valid verified BelieversMeet event-ticket transaction.' USING ERRCODE='23514';
    END IF;
    IF v_source_type='manual_event_ticket_payment' AND v_tx.status='REVERSED' THEN
        RAISE EXCEPTION 'Manual event-ticket reversals require the separate approved refund/reversal workflow.' USING ERRCODE='55000';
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
        WHEN 'ticket_payment_completed' THEN COALESCE(v_tx.manual_approved_at,v_tx.pesapal_completed_at)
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
            IF v_tx.pesapal_completed_at IS NOT NULL THEN
                INSERT INTO public.accounting_source_events (
                    church_id, source_type, source_transaction_id, event_type,
                    source_event_at, status, source_reference, source_amount,
                    source_currency, source_currency_minor_unit_exponent,
                    error_message, processed_at
                ) VALUES (
                    v_tx.church_id, v_source_type, p_transaction_id,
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

CREATE OR REPLACE FUNCTION public.accounting_event_ticket_try_recognize_order(p_transaction_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_tx RECORD;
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
    v_source_type TEXT;
BEGIN
    IF p_transaction_id IS NULL THEN
        RAISE EXCEPTION 'A ticket payment transaction ID is required.' USING ERRCODE = '22023';
    END IF;

    SELECT t.id, t.church_id, t.user_id, t.merchant_reference, t.amount,
           pg_catalog.upper(COALESCE(t.currency,'UGX')) AS currency,
           t.payment_type, t.payment_method, t.status,
           EXISTS(SELECT 1 FROM private.event_ticket_manual_payments mp WHERE mp.transaction_id=t.id AND mp.status='approved') AS manual_payment_approved
      INTO v_tx
      FROM public.transactions t
     WHERE t.id = p_transaction_id
     FOR UPDATE;
    v_source_type := CASE WHEN pg_catalog.lower(COALESCE(v_tx.payment_method,''))='pesapal'
        THEN 'pesapal_transaction' ELSE 'manual_event_ticket_payment' END;
    IF NOT FOUND OR v_tx.payment_type IS DISTINCT FROM 'event_ticket'
       OR v_tx.status IS DISTINCT FROM 'COMPLETED'
       OR (v_source_type='pesapal_transaction' AND pg_catalog.lower(COALESCE(v_tx.payment_method,'')) IS DISTINCT FROM 'pesapal')
       OR (v_source_type='manual_event_ticket_payment' AND (pg_catalog.lower(COALESCE(v_tx.payment_method,'')) NOT IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other') OR v_tx.manual_payment_approved IS DISTINCT FROM TRUE)) THEN
        RETURN pg_catalog.jsonb_build_object('status','not_eligible');
    END IF;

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

CREATE OR REPLACE FUNCTION public.event_ticket_sync_registration(p_order_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_order RECORD;
    v_deadline TIMESTAMPTZ;
    v_email TEXT;
    v_name TEXT;
    v_registration_id UUID;
    v_attendee_id UUID;
BEGIN
    IF p_order_id IS NULL THEN
        RAISE EXCEPTION 'A ticket order ID is required.' USING ERRCODE = '22023';
    END IF;

    SELECT
        o.id, o.church_id, o.event_id, o.buyer_user_id, o.merchant_reference,
        o.transaction_id, o.amount, o.currency_code, o.payment_status,
        o.ticket_status, o.created_at, o.ticket_issued_at,
        e.church_id AS event_church_id, e.host_church_id, e.event_date,
        p.full_name, p.email AS profile_email, p.avatar_url,
        t.status AS transaction_status, t.payment_type, t.payment_method,
        t.user_id AS transaction_user_id, t.church_id AS transaction_church_id,
        t.merchant_reference AS transaction_reference,
        t.amount AS transaction_amount, t.currency AS transaction_currency,
        t.payer_name, t.payer_email,
        EXISTS(SELECT 1 FROM private.event_ticket_manual_payments mp WHERE mp.order_id=o.id AND mp.transaction_id=t.id AND mp.status='approved') AS manual_payment_approved
      INTO v_order
      FROM public.event_ticket_orders AS o
      JOIN public.events AS e ON e.id = o.event_id
      JOIN public.profiles AS p ON p.id = o.buyer_user_id
      JOIN public.transactions AS t ON t.id = o.transaction_id
     WHERE o.id = p_order_id
     FOR UPDATE OF o;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The ticket order, event, buyer profile, or linked payment transaction was not found.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_order.payment_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.ticket_status IS DISTINCT FROM 'ISSUED'
       OR v_order.transaction_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.payment_type IS DISTINCT FROM 'event_ticket'
       OR (pg_catalog.lower(COALESCE(v_order.payment_method, '')) IS DISTINCT FROM 'pesapal'
           AND NOT (pg_catalog.lower(COALESCE(v_order.payment_method, '')) IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other') AND v_order.manual_payment_approved IS TRUE))
       OR v_order.transaction_user_id IS DISTINCT FROM v_order.buyer_user_id
       OR v_order.transaction_church_id IS DISTINCT FROM v_order.church_id
       OR v_order.transaction_reference IS DISTINCT FROM v_order.merchant_reference
       OR v_order.transaction_amount IS DISTINCT FROM v_order.amount
       OR pg_catalog.upper(COALESCE(v_order.transaction_currency, 'UGX')) IS DISTINCT FROM v_order.currency_code
       OR v_order.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}$' THEN
        RAISE EXCEPTION 'The ticket order is not linked to a matching verified completed Pesapal payment.'
            USING ERRCODE = '23514';
    END IF;

    IF v_order.event_church_id IS DISTINCT FROM v_order.church_id
       OR (v_order.host_church_id IS NOT NULL
           AND v_order.host_church_id IS DISTINCT FROM v_order.church_id) THEN
        RAISE EXCEPTION 'The event revenue-recipient or host church no longer matches the ticket order.'
            USING ERRCODE = '23514';
    END IF;

    v_deadline :=
        (((v_order.event_date AT TIME ZONE 'UTC')::date + 1)::timestamp
          AT TIME ZONE 'UTC');
    IF v_order.created_at >= v_deadline THEN
        RAISE EXCEPTION 'The ticket order was not created before the event registration deadline.'
            USING ERRCODE = '55000';
    END IF;

    v_email := COALESCE(
        NULLIF(pg_catalog.btrim(v_order.profile_email), ''),
        NULLIF(pg_catalog.btrim(v_order.payer_email), '')
    );
    IF v_email IS NULL THEN
        RAISE EXCEPTION 'No usable email address is available for the ticket buyer.'
            USING ERRCODE = '23502';
    END IF;

    v_name := COALESCE(
        NULLIF(pg_catalog.btrim(v_order.full_name), ''),
        NULLIF(pg_catalog.btrim(v_order.payer_name), ''),
        'Member'
    );

    INSERT INTO public.event_registrations AS current_registration (
        event_id, profile_id, registered_at, amount_paid, coupon_number,
        is_free, attendee_name, attendee_email, photo_url, user_id,
        event_ticket_order_id
    ) VALUES (
        v_order.event_id, v_order.buyer_user_id,
        COALESCE(v_order.ticket_issued_at, pg_catalog.clock_timestamp()),
        v_order.amount, NULL, FALSE, v_name, v_email,
        v_order.avatar_url, v_order.buyer_user_id, v_order.id
    )
    ON CONFLICT (event_id, profile_id) DO UPDATE
       SET registered_at = LEAST(current_registration.registered_at, EXCLUDED.registered_at),
           amount_paid = EXCLUDED.amount_paid,
           is_free = FALSE,
           attendee_name = EXCLUDED.attendee_name,
           attendee_email = EXCLUDED.attendee_email,
           photo_url = EXCLUDED.photo_url,
           user_id = EXCLUDED.user_id
     WHERE current_registration.event_ticket_order_id = EXCLUDED.event_ticket_order_id
    RETURNING current_registration.id INTO v_registration_id;

    IF v_registration_id IS NULL THEN
        RAISE EXCEPTION 'An unrelated event registration already exists for this member. Manual review is required; it was not overwritten.'
            USING ERRCODE = '23505';
    END IF;

    INSERT INTO public.event_attendees AS current_attendee (
        event_id, user_id, user_email, status, event_ticket_order_id
    ) VALUES (
        v_order.event_id, v_order.buyer_user_id, v_email, 'registered', v_order.id
    )
    ON CONFLICT (event_id, user_id) DO UPDATE
       SET user_email = EXCLUDED.user_email,
           status = CASE
               WHEN pg_catalog.lower(COALESCE(current_attendee.status, '')) IN ('revoked', 'cancelled')
                   THEN 'registered'
               ELSE current_attendee.status
           END,
           updated_at = pg_catalog.clock_timestamp()
     WHERE current_attendee.event_ticket_order_id = EXCLUDED.event_ticket_order_id
    RETURNING current_attendee.id INTO v_attendee_id;

    IF v_attendee_id IS NULL THEN
        RAISE EXCEPTION 'An unrelated event attendee record already exists for this member. Manual review is required; it was not overwritten.'
            USING ERRCODE = '23505';
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'order_id', v_order.id,
        'event_id', v_order.event_id,
        'buyer_user_id', v_order.buyer_user_id,
        'event_registration_id', v_registration_id,
        'event_attendee_id', v_attendee_id,
        'registration_synced', TRUE,
        'attendee_synced', TRUE
    );
END;
$function$
;

CREATE OR REPLACE FUNCTION public.enforce_admin_only_event_coupons()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF NEW.event_ticket_order_id IS NOT NULL THEN
        IF EXISTS (
            SELECT 1
              FROM public.event_ticket_orders AS o
              JOIN public.transactions AS t ON t.id = o.transaction_id
             WHERE o.id = NEW.event_ticket_order_id
               AND o.event_id = NEW.event_id
               AND o.buyer_user_id = NEW.profile_id
               AND NEW.user_id = o.buyer_user_id
               AND NEW.coupon_number IS NULL
               AND NEW.amount_paid IS NOT DISTINCT FROM o.amount
               AND NEW.is_free IS FALSE
               AND o.payment_status = 'COMPLETED'
               AND o.ticket_status = 'ISSUED'
               AND t.status = 'COMPLETED'
               AND t.payment_type = 'event_ticket'
               AND (pg_catalog.lower(COALESCE(t.payment_method, '')) = 'pesapal'
                    OR (pg_catalog.lower(COALESCE(t.payment_method, '')) IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other')
                        AND EXISTS(SELECT 1 FROM private.event_ticket_manual_payments mp WHERE mp.order_id=o.id AND mp.transaction_id=t.id AND mp.status='approved')))
               AND t.user_id = o.buyer_user_id
               AND t.merchant_reference = o.merchant_reference
               AND t.amount = o.amount
               AND pg_catalog.upper(COALESCE(t.currency, 'UGX')) = o.currency_code
        ) THEN
            RETURN NEW;
        END IF;

        RAISE EXCEPTION 'A ticket-linked registration may only be changed by the verified ticket fulfillment lifecycle.'
            USING ERRCODE = '55000';
    END IF;

    IF public.can_manage_event(NEW.event_id) THEN
        RETURN NEW;
    END IF;

    IF TG_OP = 'INSERT' THEN
        IF NEW.profile_id IS DISTINCT FROM auth.uid()
           OR (NEW.user_id IS NOT NULL AND NEW.user_id <> auth.uid())
           OR NEW.coupon_number IS NOT NULL
           OR COALESCE(NEW.amount_paid, 0) <> 0
           OR COALESCE(NEW.is_free, false) IS NOT TRUE
        THEN
            RAISE EXCEPTION
                'Members may only register themselves without coupon or payment details.'
                USING ERRCODE = '42501';
        END IF;

    ELSIF TG_OP = 'UPDATE' THEN
        IF NEW.coupon_number IS DISTINCT FROM OLD.coupon_number
           OR NEW.amount_paid IS DISTINCT FROM OLD.amount_paid
           OR NEW.is_free IS DISTINCT FROM OLD.is_free
        THEN
            RAISE EXCEPTION
                'Only an authorised event manager may modify coupon or payment details.'
                USING ERRCODE = '42501';
        END IF;
    END IF;

    RETURN NEW;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.check_event_active_before_registration()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    target_event_date timestamptz;
    event_deadline timestamptz;
    v_valid_ticket_order_id uuid;
BEGIN
    IF TG_OP = 'UPDATE'
       AND OLD.event_id IS NOT DISTINCT FROM NEW.event_id THEN
        RETURN NEW;
    END IF;

    SELECT e.event_date
      INTO target_event_date
      FROM public.events AS e
     WHERE e.id = NEW.event_id;

    IF NOT FOUND THEN
        RETURN NEW;
    END IF;

    event_deadline :=
        (((target_event_date AT TIME ZONE 'UTC')::date + 1)::timestamp
          AT TIME ZONE 'UTC');

    IF pg_catalog.clock_timestamp() >= event_deadline THEN
        SELECT o.id
          INTO v_valid_ticket_order_id
          FROM public.event_ticket_orders AS o
          JOIN public.transactions AS t ON t.id = o.transaction_id
         WHERE o.id = NEW.event_ticket_order_id
           AND o.event_id = NEW.event_id
           AND o.buyer_user_id = NEW.profile_id
           AND NEW.user_id = o.buyer_user_id
           AND NEW.is_free IS FALSE
           AND NEW.coupon_number IS NULL
           AND NEW.amount_paid IS NOT DISTINCT FROM o.amount
           AND o.created_at < event_deadline
           AND o.payment_status = 'COMPLETED'
           AND o.ticket_status = 'ISSUED'
           AND t.status = 'COMPLETED'
           AND t.payment_type = 'event_ticket'
           AND (pg_catalog.lower(COALESCE(t.payment_method, '')) = 'pesapal'
                OR (pg_catalog.lower(COALESCE(t.payment_method, '')) IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other')
                    AND EXISTS(SELECT 1 FROM private.event_ticket_manual_payments mp WHERE mp.order_id=o.id AND mp.transaction_id=t.id AND mp.status='approved')))
           AND t.user_id = o.buyer_user_id
           AND t.merchant_reference = o.merchant_reference
           AND t.amount = o.amount
           AND pg_catalog.upper(COALESCE(t.currency, 'UGX')) = o.currency_code
         LIMIT 1;

        IF v_valid_ticket_order_id IS NULL THEN
            RAISE EXCEPTION 'Registration closed: This event has ended.';
        END IF;
    END IF;

    RETURN NEW;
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


    IF v_reference ~* '^BM-GUEST-TKT-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
        v_guest_order_id := pg_catalog.substr(v_reference,14)::uuid;
        SELECT o.id,o.event_id,o.church_id,o.buyer_user_id,o.merchant_reference,o.amount,o.currency_code,
               o.payment_status,o.ticket_status,e.church_id AS event_church_id,e.host_church_id AS event_host_church_id,
               g.attendee_name,t.user_id AS transaction_user_id,t.church_id AS transaction_church_id,
               t.merchant_reference AS transaction_reference,t.amount AS transaction_amount,
               pg_catalog.upper(COALESCE(t.currency,'UGX')) AS transaction_currency,
               t.payment_type,t.payment_method,t.status AS transaction_status,
               mp.payment_method AS approved_payment_method,mp.church_id AS approved_church_id,
               mp.event_id AS approved_event_id,mp.amount AS approved_amount,mp.currency_code AS approved_currency
          INTO v_guest
          FROM private.event_ticket_guest_attendees g
          JOIN public.event_ticket_orders o ON o.id=g.order_id
          JOIN public.events e ON e.id=o.event_id
          JOIN public.transactions t ON t.id=o.transaction_id
          JOIN private.event_ticket_manual_payments mp ON mp.order_id=o.id AND mp.transaction_id=t.id
         WHERE o.id=v_guest_order_id AND o.event_id=p_event_id AND g.event_id=p_event_id
           AND o.buyer_user_id IS NULL AND mp.status='approved'
         FOR UPDATE OF o,t,mp;
        IF NOT FOUND
           OR v_guest.payment_status IS DISTINCT FROM 'COMPLETED'
           OR v_guest.ticket_status IS DISTINCT FROM 'ISSUED'
           OR v_guest.transaction_status IS DISTINCT FROM 'COMPLETED'
           OR v_guest.payment_type IS DISTINCT FROM 'event_ticket'
           OR pg_catalog.lower(COALESCE(v_guest.payment_method,'')) NOT IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other')
           OR v_guest.approved_payment_method IS DISTINCT FROM v_guest.payment_method
           OR v_guest.approved_church_id IS DISTINCT FROM v_guest.church_id
           OR v_guest.approved_event_id IS DISTINCT FROM v_guest.event_id
           OR v_guest.approved_amount IS DISTINCT FROM v_guest.amount
           OR v_guest.approved_currency IS DISTINCT FROM v_guest.currency_code
           OR v_guest.transaction_user_id IS NOT NULL
           OR v_guest.transaction_church_id IS DISTINCT FROM v_guest.church_id
           OR v_guest.transaction_reference IS DISTINCT FROM v_guest.merchant_reference
           OR v_guest.transaction_amount IS DISTINCT FROM v_guest.amount
           OR v_guest.transaction_currency IS DISTINCT FROM v_guest.currency_code
           OR v_guest.church_id IS DISTINCT FROM v_guest.event_church_id
           OR (v_guest.event_host_church_id IS NOT NULL AND v_guest.event_host_church_id IS DISTINCT FROM v_guest.church_id)
           OR v_guest.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}$' THEN
            RAISE EXCEPTION 'Guest ticket is not linked to an approved completed manual payment and issued admission.' USING ERRCODE='23514';
        END IF;

        SELECT c.id,c.checked_in_at,c.checked_in_by,c.ticket_reference INTO v_guest_existing
          FROM private.event_ticket_guest_checkins c WHERE c.order_id=v_guest_order_id;
        IF FOUND THEN
            RETURN pg_catalog.jsonb_build_object('status','already_checked_in','event_id',p_event_id,
                'order_id',v_guest_order_id,'attendee_name',v_guest.attendee_name,
                'ticket_reference',v_reference,'admission_type','guest_paid_ticket',
                'checked_in_at',v_guest_existing.checked_in_at,'checked_in_by',v_guest_existing.checked_in_by);
        END IF;

        INSERT INTO private.event_ticket_guest_checkins(event_id,order_id,ticket_reference,attendee_name,checked_in_by)
        VALUES(p_event_id,v_guest_order_id,v_reference,v_guest.attendee_name,v_actor)
        ON CONFLICT(order_id) DO NOTHING
        RETURNING id,checked_in_at INTO v_guest_checkin_id,v_guest_checked_in_at;
        IF v_guest_checkin_id IS NULL THEN
            SELECT c.id,c.checked_in_at,c.checked_in_by INTO v_guest_existing
              FROM private.event_ticket_guest_checkins c WHERE c.order_id=v_guest_order_id;
            RETURN pg_catalog.jsonb_build_object('status','already_checked_in','event_id',p_event_id,
                'order_id',v_guest_order_id,'attendee_name',v_guest.attendee_name,
                'ticket_reference',v_reference,'admission_type','guest_paid_ticket',
                'checked_in_at',v_guest_existing.checked_in_at,'checked_in_by',v_guest_existing.checked_in_by);
        END IF;
        RETURN pg_catalog.jsonb_build_object('status','checked_in','event_id',p_event_id,
            'order_id',v_guest_order_id,'attendee_name',v_guest.attendee_name,
            'ticket_reference',v_reference,'admission_type','guest_paid_ticket',
            'checked_in_at',v_guest_checked_in_at,'checked_in_by',v_actor);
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
               t.payment_type, t.payment_method, t.status AS transaction_status,
               EXISTS(SELECT 1 FROM private.event_ticket_manual_payments mp WHERE mp.order_id=o.id AND mp.transaction_id=t.id AND mp.status='approved') AS manual_payment_approved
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
           OR (pg_catalog.lower(COALESCE(v_order.payment_method, '')) IS DISTINCT FROM 'pesapal'
               AND NOT (pg_catalog.lower(COALESCE(v_order.payment_method, '')) IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other') AND v_order.manual_payment_approved IS TRUE))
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
            RAISE EXCEPTION 'This paid ticket is not linked to a matching verified completed payment and issued ticket.'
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

CREATE OR REPLACE FUNCTION public.get_event_ticket_payment_events()
RETURNS TABLE(
    event_id uuid,
    event_title text,
    event_date timestamptz,
    pricing_type text,
    ticket_price numeric,
    currency_code text,
    church_id uuid,
    can_manage boolean,
    can_record_payment boolean,
    can_approve_payment boolean,
    can_read_payments boolean
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $function$
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Authentication is required to view event payment operations.' USING ERRCODE='42501';
    END IF;
    RETURN QUERY
    SELECT e.id,e.title,e.event_date,e.pricing_type,e.ticket_price,
           pg_catalog.upper(COALESCE(e.currency_code,'UGX')),e.church_id,
           public.can_manage_event(e.id),
           public.has_church_financial_permission(e.church_id,'events.payments.record'),
           public.has_church_financial_permission(e.church_id,'events.payments.approve'),
           public.has_church_financial_permission(e.church_id,'events.payments.read')
      FROM public.events e
     WHERE public.can_manage_event(e.id)
        OR public.has_church_financial_permission(e.church_id,'events.payments.record')
        OR public.has_church_financial_permission(e.church_id,'events.payments.approve')
        OR public.has_church_financial_permission(e.church_id,'events.payments.read')
     ORDER BY e.event_date DESC
     LIMIT 100;
END;
$function$;
REVOKE ALL ON FUNCTION public.get_event_ticket_payment_events() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_event_ticket_payment_events() TO authenticated;

CREATE OR REPLACE FUNCTION public.search_event_ticket_members(p_event_id uuid,p_search text)
RETURNS TABLE(member_id uuid,full_name text,email text,username text,church_name text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $function$
DECLARE
    v_query text:=pg_catalog.btrim(COALESCE(p_search,''));
    v_church_id uuid;
BEGIN
    IF auth.uid() IS NULL OR p_event_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and an event are required.' USING ERRCODE='42501';
    END IF;
    IF NOT public.can_manage_event(p_event_id) THEN
        RAISE EXCEPTION 'Only an authorised event manager may search attendees for a venue ticket.' USING ERRCODE='42501';
    END IF;
    SELECT e.church_id INTO v_church_id
      FROM public.events e
     WHERE e.id=p_event_id;
    IF NOT FOUND OR v_church_id IS NULL THEN
        RAISE EXCEPTION 'The event revenue-recipient church was not found.' USING ERRCODE='P0002';
    END IF;
    IF pg_catalog.length(v_query) NOT BETWEEN 3 AND 80 THEN
        RAISE EXCEPTION 'Enter at least three characters to search for a member.' USING ERRCODE='22023';
    END IF;

    RETURN QUERY
    SELECT p.id,
           COALESCE(NULLIF(pg_catalog.btrim(p.full_name),''),NULLIF(pg_catalog.btrim(p.display_name),''),p.username,'Member'),
           p.email,
           p.username,
           COALESCE(p.church,NULLIF(p.church_id::text,''))
      FROM public.profiles p
     WHERE p.church_id=v_church_id
       AND p.status='active'
       AND COALESCE(p.is_blocked,FALSE) IS FALSE
       AND (p.full_name ILIKE '%'||v_query||'%'
            OR p.display_name ILIKE '%'||v_query||'%'
            OR p.username ILIKE '%'||v_query||'%'
            OR p.email ILIKE '%'||v_query||'%')
     ORDER BY CASE WHEN p.full_name ILIKE v_query||'%' THEN 0 ELSE 1 END,
              COALESCE(p.full_name,p.username,p.email)
     LIMIT 12;
END;
$function$;
REVOKE ALL ON FUNCTION public.search_event_ticket_members(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.search_event_ticket_members(uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.create_event_ticket_venue_order(
    p_event_id uuid,
    p_buyer_user_id uuid DEFAULT NULL,
    p_guest_name text DEFAULT NULL,
    p_guest_email text DEFAULT NULL,
    p_guest_phone text DEFAULT NULL
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_event record;
    v_member record;
    v_order_id uuid;
    v_reference text;
    v_minor_unit smallint;
    v_now timestamptz:=pg_catalog.clock_timestamp();
    v_deadline timestamptz;
    v_guest_name text:=pg_catalog.regexp_replace(pg_catalog.btrim(COALESCE(p_guest_name,'')),'[[:space:]]+',' ','g');
    v_guest_email text:=pg_catalog.lower(pg_catalog.btrim(COALESCE(p_guest_email,'')));
    v_guest_phone text:=pg_catalog.btrim(COALESCE(p_guest_phone,''));
BEGIN
    IF v_actor IS NULL OR p_event_id IS NULL THEN RAISE EXCEPTION 'Authentication and event are required.' USING ERRCODE='42501'; END IF;
    IF NOT public.can_manage_event(p_event_id) THEN RAISE EXCEPTION 'Only an authorised event manager may create a venue order.' USING ERRCODE='42501'; END IF;
    IF p_buyer_user_id IS NOT NULL AND (
        v_guest_name<>'' OR v_guest_email<>'' OR v_guest_phone<>''
    ) THEN RAISE EXCEPTION 'Choose either a member or a guest identity, not both.' USING ERRCODE='22023'; END IF;
    IF p_buyer_user_id IS NULL AND pg_catalog.length(v_guest_name) NOT BETWEEN 2 AND 120 THEN
        RAISE EXCEPTION 'Enter the guest attendee name.' USING ERRCODE='22023';
    END IF;
    IF p_buyer_user_id IS NOT NULL THEN
        SELECT p.id,p.church_id,p.full_name,p.email INTO v_member
          FROM public.profiles p WHERE p.id=p_buyer_user_id
           AND p.status='active' AND COALESCE(p.is_blocked,FALSE) IS FALSE
         FOR SHARE;
        IF NOT FOUND THEN RAISE EXCEPTION 'The selected member is not active or is blocked.' USING ERRCODE='42501'; END IF;
    END IF;
    IF v_guest_email<>'' AND (pg_catalog.length(v_guest_email)>254 OR v_guest_email !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$') THEN
        RAISE EXCEPTION 'Guest email address is invalid.' USING ERRCODE='22023';
    END IF;
    IF v_guest_phone<>'' AND (pg_catalog.length(v_guest_phone)>24 OR
       pg_catalog.length(pg_catalog.regexp_replace(v_guest_phone,'[^0-9]','','g')) NOT BETWEEN 7 AND 15 OR
       v_guest_phone !~ '^[+0-9[:space:]().-]+$') THEN
        RAISE EXCEPTION 'Guest phone number is invalid.' USING ERRCODE='22023';
    END IF;
    IF p_buyer_user_id IS NULL AND v_guest_email='' AND v_guest_phone='' THEN
        RAISE EXCEPTION 'A walk-in guest must provide an email address or phone number.' USING ERRCODE='22023';
    END IF;

    SELECT e.id,e.church_id,e.host_church_id,e.pricing_type,e.ticket_price,
           pg_catalog.upper(e.currency_code) currency_code,e.event_date,e.title
      INTO v_event FROM public.events e
     WHERE e.id=p_event_id AND public.can_manage_event(e.id) FOR SHARE OF e;
    IF NOT FOUND THEN RAISE EXCEPTION 'You are not authorised to manage this event.' USING ERRCODE='42501'; END IF;
    IF p_buyer_user_id IS NOT NULL AND v_member.church_id IS DISTINCT FROM v_event.church_id THEN
        RAISE EXCEPTION 'The selected member must belong to the event receiving church.' USING ERRCODE='42501';
    END IF;

    IF v_event.pricing_type IS DISTINCT FROM 'paid' OR v_event.ticket_price IS NULL
       OR v_event.ticket_price<=0 OR v_event.ticket_price>1000000000 THEN
        RAISE EXCEPTION 'Venue ticket orders require a positively priced paid event.' USING ERRCODE='55000';
    END IF;
    IF v_event.church_id IS NULL OR (v_event.host_church_id IS NOT NULL AND v_event.host_church_id IS DISTINCT FROM v_event.church_id) THEN
        RAISE EXCEPTION 'Event revenue-recipient church configuration is inconsistent.' USING ERRCODE='23514';
    END IF;
    IF v_event.currency_code IS NULL OR v_event.currency_code !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Event currency is invalid.' USING ERRCODE='22023'; END IF;
    v_minor_unit:=public.accounting_currency_minor_unit(v_event.currency_code);
    IF v_minor_unit IS NULL OR v_minor_unit NOT BETWEEN 0 AND 4
       OR v_event.ticket_price<>pg_catalog.round(v_event.ticket_price,v_minor_unit)
       OR NOT EXISTS(SELECT 1 FROM public.accounting_church_currencies cc WHERE cc.church_id=v_event.church_id AND cc.currency_code=v_event.currency_code AND cc.is_enabled IS TRUE) THEN
        RAISE EXCEPTION 'Event ticket currency precision or church currency enablement is invalid.' USING ERRCODE='23514';
    END IF;
    v_deadline:=(((v_event.event_date AT TIME ZONE 'UTC')::date+1)::timestamp AT TIME ZONE 'UTC');
    IF v_now>=v_deadline THEN RAISE EXCEPTION 'Venue registration is closed because the event has ended.' USING ERRCODE='55000'; END IF;
    IF NOT public.accounting_event_ticket_checkout_is_ready(v_event.church_id,v_event.currency_code,v_event.ticket_price) THEN
        RAISE EXCEPTION 'EVENT_TICKET_ACCOUNTING_NOT_READY: Accounting is not ready; no manual payment has been recorded.' USING ERRCODE='55000';
    END IF;

    v_order_id:=pg_catalog.gen_random_uuid();
    v_reference:='BM-TICKET-'||pg_catalog.gen_random_uuid()::text;
    INSERT INTO public.event_ticket_orders(id,church_id,event_id,buyer_user_id,merchant_reference,amount,currency_code,currency_minor_unit_exponent,expires_at)
    VALUES(v_order_id,v_event.church_id,v_event.id,p_buyer_user_id,v_reference,v_event.ticket_price,v_event.currency_code,v_minor_unit,v_now+interval '30 minutes');
    IF p_buyer_user_id IS NULL THEN
        INSERT INTO private.event_ticket_guest_attendees(order_id,event_id,attendee_name,attendee_email,attendee_phone,created_by)
        VALUES(v_order_id,v_event.id,v_guest_name,NULLIF(v_guest_email,''),NULLIF(v_guest_phone,''),v_actor);
    END IF;
    RETURN pg_catalog.jsonb_build_object('order_id',v_order_id,'merchant_reference',v_reference,
       'ticket_reference',CASE WHEN p_buyer_user_id IS NULL THEN 'BM-GUEST-TKT-'||v_order_id::text ELSE NULL END,
       'identity_type',CASE WHEN p_buyer_user_id IS NULL THEN 'guest' ELSE 'member' END,
       'event_id',v_event.id,'event_title',v_event.title,'amount',v_event.ticket_price,
       'currency_code',v_event.currency_code,'currency_minor_unit_exponent',v_minor_unit,
       'payment_status','PENDING','ticket_status','NOT_ISSUED','expires_at',v_now+interval '30 minutes');
END;
$function$;
REVOKE ALL ON FUNCTION public.create_event_ticket_venue_order(uuid,uuid,text,text,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.create_event_ticket_venue_order(uuid,uuid,text,text,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.record_event_ticket_manual_payment(
    p_order_id uuid,p_payment_method text,p_payment_reference text DEFAULT NULL,
    p_payment_date date DEFAULT CURRENT_DATE,p_payer_name text DEFAULT NULL,
    p_payer_email text DEFAULT NULL,p_payer_phone text DEFAULT NULL,
    p_method_description text DEFAULT NULL,p_notes text DEFAULT NULL
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_order record;
    v_method text:=pg_catalog.lower(pg_catalog.btrim(COALESCE(p_payment_method,'')));
    v_reference text:=NULLIF(pg_catalog.btrim(COALESCE(p_payment_reference,'')),'');
    v_payer_name text;
    v_payer_email text;
    v_payer_phone text;
    v_description text:=NULLIF(pg_catalog.btrim(COALESCE(p_method_description,'')),'');
    v_tx uuid;
    v_payment uuid;
BEGIN
    IF v_actor IS NULL OR p_order_id IS NULL THEN RAISE EXCEPTION 'Authentication and a ticket order are required.' USING ERRCODE='42501'; END IF;
    SELECT o.id,o.church_id,o.event_id,o.buyer_user_id,o.merchant_reference,o.transaction_id,
           o.amount,o.currency_code,o.currency_minor_unit_exponent,o.payment_status,o.ticket_status,o.expires_at,
           e.title,g.attendee_name guest_name,g.attendee_email guest_email,g.attendee_phone guest_phone,
           p.full_name member_name,p.email member_email
      INTO v_order FROM public.event_ticket_orders o
      JOIN public.events e ON e.id=o.event_id
      LEFT JOIN private.event_ticket_guest_attendees g ON g.order_id=o.id
      LEFT JOIN public.profiles p ON p.id=o.buyer_user_id
     WHERE o.id=p_order_id FOR UPDATE OF o;
    IF NOT FOUND THEN RAISE EXCEPTION 'Ticket order was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_order.church_id,'events.payments.record');
    IF v_order.payment_status IS DISTINCT FROM 'PENDING' OR v_order.ticket_status IS DISTINCT FROM 'NOT_ISSUED'
       OR v_order.transaction_id IS NOT NULL OR v_order.expires_at<=pg_catalog.clock_timestamp() THEN
        RAISE EXCEPTION 'Only an unexpired, unissued order without a transaction may receive a manual payment.' USING ERRCODE='55000';
    END IF;
    IF (v_order.buyer_user_id IS NULL) IS DISTINCT FROM (v_order.guest_name IS NOT NULL) THEN
        RAISE EXCEPTION 'Ticket order attendee identity is not valid.' USING ERRCODE='23514';
    END IF;
    IF v_method NOT IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other') THEN RAISE EXCEPTION 'Unsupported manual payment method.' USING ERRCODE='22023'; END IF;
    IF v_method='cash' THEN
        IF v_reference IS NOT NULL AND pg_catalog.length(v_reference)>120 THEN RAISE EXCEPTION 'Cash receipt reference is too long.' USING ERRCODE='22023'; END IF;
    ELSIF v_reference IS NULL OR pg_catalog.length(v_reference) NOT BETWEEN 3 AND 120 THEN
        RAISE EXCEPTION 'Enter the payment reference for this method.' USING ERRCODE='22023';
    END IF;
    IF v_method='other' AND pg_catalog.length(COALESCE(v_description,'')) NOT BETWEEN 3 AND 120 THEN
        RAISE EXCEPTION 'Describe the other payment method.' USING ERRCODE='22023';
    END IF;
    IF p_payment_date IS NULL OR p_payment_date>CURRENT_DATE THEN RAISE EXCEPTION 'Payment date cannot be in the future.' USING ERRCODE='22023'; END IF;
    IF p_notes IS NOT NULL AND pg_catalog.length(p_notes)>500 THEN RAISE EXCEPTION 'Payment notes cannot exceed 500 characters.' USING ERRCODE='22023'; END IF;
    v_payer_name:=COALESCE(NULLIF(pg_catalog.regexp_replace(pg_catalog.btrim(COALESCE(p_payer_name,'')),'[[:space:]]+',' ','g'),''),v_order.guest_name,v_order.member_name);
    v_payer_email:=COALESCE(NULLIF(pg_catalog.lower(pg_catalog.btrim(COALESCE(p_payer_email,''))),''),v_order.guest_email,v_order.member_email);
    v_payer_phone:=COALESCE(NULLIF(pg_catalog.btrim(COALESCE(p_payer_phone,'')),''),v_order.guest_phone);
    IF v_payer_name IS NOT NULL AND pg_catalog.length(v_payer_name) NOT BETWEEN 2 AND 120 THEN RAISE EXCEPTION 'Payer name is invalid.' USING ERRCODE='22023'; END IF;
    IF v_payer_email IS NOT NULL AND (pg_catalog.length(v_payer_email)>254 OR v_payer_email !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$') THEN RAISE EXCEPTION 'Payer email is invalid.' USING ERRCODE='22023'; END IF;
    IF v_payer_phone IS NOT NULL AND (pg_catalog.length(v_payer_phone)>24 OR pg_catalog.length(pg_catalog.regexp_replace(v_payer_phone,'[^0-9]','','g')) NOT BETWEEN 7 AND 15 OR v_payer_phone !~ '^[+0-9[:space:]().-]+$') THEN RAISE EXCEPTION 'Payer phone is invalid.' USING ERRCODE='22023'; END IF;

    INSERT INTO public.transactions(user_id,church_id,merchant_reference,amount,currency,payment_type,payment_method,status,payer_name,payer_email,payer_phone,description)
    VALUES(v_order.buyer_user_id,v_order.church_id,v_order.merchant_reference,v_order.amount,v_order.currency_code,
        'event_ticket',v_method,'PENDING',v_payer_name,v_payer_email,v_payer_phone,
        pg_catalog.left('Manual event ticket payment - '||COALESCE(v_order.title,'Event'),200))
    RETURNING id INTO v_tx;

    INSERT INTO private.event_ticket_manual_payments(church_id,event_id,order_id,transaction_id,payment_method,payment_reference,
        method_description,payment_date,amount,currency_code,currency_minor_unit_exponent,payer_name,payer_email,payer_phone,notes,recorded_by)
    VALUES(v_order.church_id,v_order.event_id,v_order.id,v_tx,v_method,v_reference,v_description,p_payment_date,
        v_order.amount,v_order.currency_code,v_order.currency_minor_unit_exponent,v_payer_name,v_payer_email,v_payer_phone,
        NULLIF(pg_catalog.btrim(COALESCE(p_notes,'')),''),v_actor)
    RETURNING id INTO v_payment;

    UPDATE public.event_ticket_orders SET transaction_id=v_tx WHERE id=v_order.id;
    RETURN pg_catalog.jsonb_build_object('payment_id',v_payment,'order_id',v_order.id,'transaction_id',v_tx,
        'payment_status','awaiting_approval','ticket_status','NOT_ISSUED','amount',v_order.amount,
        'currency_code',v_order.currency_code,'payment_method',v_method);
END;
$function$;
REVOKE ALL ON FUNCTION public.record_event_ticket_manual_payment(uuid,text,text,date,text,text,text,text,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.record_event_ticket_manual_payment(uuid,text,text,date,text,text,text,text,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.approve_event_ticket_manual_payment(p_payment_id uuid,p_reason text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_payment record;
    v_registration jsonb;
    v_approved_at timestamptz:=pg_catalog.clock_timestamp();
    v_reason text:=NULLIF(pg_catalog.btrim(COALESCE(p_reason,'')),'');
    v_ticket_reference text;
    v_accounting_status text;
BEGIN
    IF v_actor IS NULL OR p_payment_id IS NULL THEN RAISE EXCEPTION 'Authentication and payment approval are required.' USING ERRCODE='42501'; END IF;
    SELECT mp.*,o.buyer_user_id,o.church_id AS order_church_id,o.event_id AS order_event_id,
           o.merchant_reference,o.payment_status order_payment_status,
           o.ticket_status order_ticket_status,o.transaction_id order_transaction_id,o.amount order_amount,
           o.currency_code order_currency,o.currency_minor_unit_exponent order_exponent,
           t.status transaction_status,t.payment_type,t.payment_method transaction_method,t.user_id transaction_user_id,
           t.church_id transaction_church_id,t.merchant_reference transaction_reference,t.amount transaction_amount,
           pg_catalog.upper(COALESCE(t.currency,'UGX')) transaction_currency
      INTO v_payment FROM private.event_ticket_manual_payments mp
      JOIN public.event_ticket_orders o ON o.id=mp.order_id
      JOIN public.transactions t ON t.id=mp.transaction_id
     WHERE mp.id=p_payment_id FOR UPDATE OF mp,o,t;
    IF NOT FOUND THEN RAISE EXCEPTION 'Manual payment record not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_payment.church_id,'events.payments.approve');
    IF v_payment.status='approved' THEN
        IF v_payment.buyer_user_id IS NULL THEN v_ticket_reference:='BM-GUEST-TKT-'||v_payment.order_id::text;
        ELSE SELECT 'BM-TKT-'||r.id::text INTO v_ticket_reference FROM public.event_registrations r WHERE r.event_ticket_order_id=v_payment.order_id; END IF;
        RETURN pg_catalog.jsonb_build_object('payment_id',p_payment_id,'order_id',v_payment.order_id,
            'payment_status','approved','ticket_status',v_payment.order_ticket_status,
            'ticket_reference',v_ticket_reference,'idempotent_replay',TRUE);
    END IF;
    IF v_payment.status IS DISTINCT FROM 'awaiting_approval' THEN RAISE EXCEPTION 'Only an awaiting-approval payment can be approved.' USING ERRCODE='55000'; END IF;
    IF v_payment.recorded_by=v_actor THEN RAISE EXCEPTION 'Maker-checker control: the recorder cannot approve their own payment.' USING ERRCODE='42501'; END IF;
    IF v_payment.church_id IS DISTINCT FROM v_payment.order_church_id
       OR v_payment.event_id IS DISTINCT FROM v_payment.order_event_id
       OR v_payment.order_payment_status IS DISTINCT FROM 'PENDING' OR v_payment.order_ticket_status IS DISTINCT FROM 'NOT_ISSUED'
       OR v_payment.order_transaction_id IS DISTINCT FROM v_payment.transaction_id OR v_payment.transaction_status IS DISTINCT FROM 'PENDING'
       OR v_payment.payment_type IS DISTINCT FROM 'event_ticket' OR v_payment.transaction_method IS DISTINCT FROM v_payment.payment_method
       OR v_payment.transaction_user_id IS DISTINCT FROM v_payment.buyer_user_id OR v_payment.transaction_church_id IS DISTINCT FROM v_payment.church_id
       OR v_payment.transaction_reference IS DISTINCT FROM v_payment.merchant_reference
       OR v_payment.transaction_amount IS DISTINCT FROM v_payment.amount OR v_payment.transaction_currency IS DISTINCT FROM v_payment.currency_code
       OR v_payment.order_amount IS DISTINCT FROM v_payment.amount OR v_payment.order_currency IS DISTINCT FROM v_payment.currency_code
       OR v_payment.order_exponent IS DISTINCT FROM v_payment.currency_minor_unit_exponent
       OR v_payment.amount<>pg_catalog.round(v_payment.amount,v_payment.currency_minor_unit_exponent) THEN
        RAISE EXCEPTION 'Manual payment no longer matches the immutable ticket order and pending transaction.' USING ERRCODE='23514';
    END IF;
    IF v_reason IS NOT NULL AND pg_catalog.length(v_reason)>500 THEN RAISE EXCEPTION 'Approval reason is too long.' USING ERRCODE='22023'; END IF;

    UPDATE private.event_ticket_manual_payments
       SET status='approved',approved_by=v_actor,approved_at=v_approved_at,approval_reason=v_reason
     WHERE id=p_payment_id;
    UPDATE public.event_ticket_orders
       SET payment_status='COMPLETED',payment_completed_at=v_approved_at,
           ticket_status='ISSUED',ticket_issued_at=v_approved_at,ticket_revoked_at=NULL,fulfillment_error=NULL
     WHERE id=v_payment.order_id;
    UPDATE public.transactions SET status='COMPLETED' WHERE id=v_payment.transaction_id;

    IF v_payment.buyer_user_id IS NOT NULL THEN
        v_registration:=public.event_ticket_sync_registration(v_payment.order_id);
        v_ticket_reference:='BM-TKT-'||(v_registration->>'event_registration_id');
    ELSE v_ticket_reference:='BM-GUEST-TKT-'||v_payment.order_id::text; END IF;

    SELECT e.status INTO v_accounting_status FROM public.accounting_source_events e
     WHERE e.church_id=v_payment.church_id AND e.source_type='manual_event_ticket_payment'
       AND e.source_transaction_id=v_payment.transaction_id AND e.event_type='ticket_payment_completed';
    RETURN pg_catalog.jsonb_build_object('payment_id',p_payment_id,'order_id',v_payment.order_id,
        'transaction_id',v_payment.transaction_id,'payment_status','approved','ticket_status','ISSUED',
        'ticket_reference',v_ticket_reference,'accounting_status',COALESCE(v_accounting_status,'requires_review'),
        'idempotent_replay',FALSE,'registration',v_registration);
END;
$function$;
REVOKE ALL ON FUNCTION public.approve_event_ticket_manual_payment(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.approve_event_ticket_manual_payment(uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.reject_event_ticket_manual_payment(p_payment_id uuid,p_reason text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE v_actor uuid:=auth.uid(); v_payment record; v_reason text:=pg_catalog.btrim(COALESCE(p_reason,''));
BEGIN
    IF v_actor IS NULL OR p_payment_id IS NULL THEN RAISE EXCEPTION 'Authentication and payment record are required.' USING ERRCODE='42501'; END IF;
    IF pg_catalog.length(v_reason) NOT BETWEEN 5 AND 500 THEN RAISE EXCEPTION 'Provide a rejection reason between 5 and 500 characters.' USING ERRCODE='22023'; END IF;
    SELECT mp.*,o.payment_status order_payment_status,o.ticket_status order_ticket_status,t.status transaction_status
      INTO v_payment FROM private.event_ticket_manual_payments mp
      JOIN public.event_ticket_orders o ON o.id=mp.order_id
      JOIN public.transactions t ON t.id=mp.transaction_id
     WHERE mp.id=p_payment_id FOR UPDATE OF mp,o,t;
    IF NOT FOUND THEN RAISE EXCEPTION 'Payment record not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_payment.church_id,'events.payments.approve');
    IF v_payment.recorded_by=v_actor THEN RAISE EXCEPTION 'Maker-checker control: the recorder cannot reject their own payment.' USING ERRCODE='42501'; END IF;
    IF v_payment.status IS DISTINCT FROM 'awaiting_approval' OR v_payment.order_payment_status IS DISTINCT FROM 'PENDING'
       OR v_payment.order_ticket_status IS DISTINCT FROM 'NOT_ISSUED' OR v_payment.transaction_status IS DISTINCT FROM 'PENDING' THEN
        RAISE EXCEPTION 'Only a pending manual payment can be rejected.' USING ERRCODE='55000';
    END IF;
    UPDATE private.event_ticket_manual_payments
       SET status='rejected',rejected_by=v_actor,rejected_at=pg_catalog.clock_timestamp(),rejection_reason=v_reason
     WHERE id=p_payment_id;
    UPDATE public.transactions SET status='FAILED' WHERE id=v_payment.transaction_id;
    UPDATE public.event_ticket_orders SET payment_status='FAILED',payment_failure_reason='Manual payment rejected by an authorised Finance Approver.'
     WHERE id=v_payment.order_id;
    RETURN pg_catalog.jsonb_build_object('payment_id',p_payment_id,'order_id',v_payment.order_id,
        'payment_status','rejected','ticket_status','NOT_ISSUED');
END;
$function$;
REVOKE ALL ON FUNCTION public.reject_event_ticket_manual_payment(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.reject_event_ticket_manual_payment(uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION private.process_manual_event_ticket_accounting()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
BEGIN
    IF NEW.status='COMPLETED' AND OLD.status IS DISTINCT FROM NEW.status
       AND NEW.payment_type='event_ticket' AND pg_catalog.lower(COALESCE(NEW.payment_method,'')) IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other') THEN
        PERFORM public.accounting_process_event_ticket_transaction(NEW.id);
    END IF;
    RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION private.process_manual_event_ticket_accounting() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS transactions_capture_manual_event_ticket_accounting ON public.transactions;
CREATE TRIGGER transactions_capture_manual_event_ticket_accounting
AFTER UPDATE OF status ON public.transactions
FOR EACH ROW EXECUTE FUNCTION private.process_manual_event_ticket_accounting();

CREATE OR REPLACE FUNCTION public.search_event_guest_tickets(p_event_id uuid,p_search text DEFAULT NULL)
RETURNS TABLE(
    order_id uuid,attendee_name text,attendee_email text,attendee_phone text,
    ticket_reference text,payment_status text,payment_method text,checked_in_at timestamptz
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $function$
DECLARE v_church_id uuid; v_query text:=NULLIF(pg_catalog.btrim(COALESCE(p_search,'')),'');
BEGIN
    IF auth.uid() IS NULL OR p_event_id IS NULL THEN RAISE EXCEPTION 'Authentication and event are required.' USING ERRCODE='42501'; END IF;
    SELECT e.church_id INTO v_church_id FROM public.events e WHERE e.id=p_event_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Event not found.' USING ERRCODE='P0002'; END IF;
    IF NOT public.can_manage_event(p_event_id)
       AND NOT (public.has_church_financial_permission(v_church_id,'events.payments.read')
             OR public.has_church_financial_permission(v_church_id,'events.payments.approve')) THEN
        RAISE EXCEPTION 'You are not authorised to view guest tickets.' USING ERRCODE='42501';
    END IF;
    RETURN QUERY
    SELECT g.order_id,g.attendee_name,g.attendee_email,g.attendee_phone,
           'BM-GUEST-TKT-'||g.order_id::text,o.payment_status,t.payment_method,c.checked_in_at
      FROM private.event_ticket_guest_attendees g
      JOIN public.event_ticket_orders o ON o.id=g.order_id
      LEFT JOIN public.transactions t ON t.id=o.transaction_id
      LEFT JOIN private.event_ticket_guest_checkins c ON c.order_id=o.id
     WHERE g.event_id=p_event_id
       AND (v_query IS NULL OR g.attendee_name ILIKE '%'||v_query||'%'
         OR COALESCE(g.attendee_email,'') ILIKE '%'||v_query||'%'
         OR COALESCE(g.attendee_phone,'') ILIKE '%'||v_query||'%'
         OR o.merchant_reference ILIKE '%'||v_query||'%'
         OR ('BM-GUEST-TKT-'||g.order_id::text) ILIKE '%'||v_query||'%')
     ORDER BY o.created_at DESC;
END;
$function$;
REVOKE ALL ON FUNCTION public.search_event_guest_tickets(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.search_event_guest_tickets(uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_event_ticket_manual_payment_inbox(
    p_event_id uuid DEFAULT NULL,
    p_status text DEFAULT 'awaiting_approval'
)
RETURNS TABLE(
    payment_id uuid,
    order_id uuid,
    event_id uuid,
    event_title text,
    attendee_type text,
    attendee_name text,
    attendee_email text,
    attendee_phone text,
    amount numeric,
    currency_code text,
    payment_method text,
    payment_reference text,
    method_description text,
    payment_date date,
    payment_status text,
    recorded_by uuid,
    recorder_name text,
    recorded_at timestamptz,
    approved_by uuid,
    approved_at timestamptz,
    rejection_reason text,
    ticket_status text
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $function$
DECLARE
    v_event_church uuid;
    v_status text:=pg_catalog.lower(pg_catalog.btrim(COALESCE(p_status,'awaiting_approval')));
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Authentication is required to view the event payment inbox.' USING ERRCODE='42501';
    END IF;
    IF v_status NOT IN ('awaiting_approval','approved','rejected','all') THEN
        RAISE EXCEPTION 'Choose a valid payment inbox status.' USING ERRCODE='22023';
    END IF;
    IF p_event_id IS NOT NULL THEN
        SELECT e.church_id INTO v_event_church FROM public.events e WHERE e.id=p_event_id;
        IF NOT FOUND THEN RAISE EXCEPTION 'Event not found.' USING ERRCODE='P0002'; END IF;
        IF NOT public.can_manage_event(p_event_id)
           AND NOT (public.has_church_financial_permission(v_event_church,'events.payments.read')
                 OR public.has_church_financial_permission(v_event_church,'events.payments.approve')) THEN
            RAISE EXCEPTION 'You are not authorised to view this event payment inbox.' USING ERRCODE='42501';
        END IF;
    END IF;

    RETURN QUERY
    SELECT mp.id,mp.order_id,mp.event_id,e.title,
           CASE WHEN o.buyer_user_id IS NULL THEN 'guest' ELSE 'member' END,
           COALESCE(g.attendee_name,p.full_name,t.payer_name),
           COALESCE(g.attendee_email,p.email,t.payer_email),
           COALESCE(g.attendee_phone,t.payer_phone),
           mp.amount,mp.currency_code,mp.payment_method,mp.payment_reference,mp.method_description,
           mp.payment_date,mp.status,mp.recorded_by,recorder.full_name,mp.recorded_at,
           mp.approved_by,mp.approved_at,mp.rejection_reason,o.ticket_status
      FROM private.event_ticket_manual_payments mp
      JOIN public.events e ON e.id=mp.event_id
      JOIN public.event_ticket_orders o ON o.id=mp.order_id
      JOIN public.transactions t ON t.id=mp.transaction_id
      LEFT JOIN private.event_ticket_guest_attendees g ON g.order_id=o.id
      LEFT JOIN public.profiles p ON p.id=o.buyer_user_id
      LEFT JOIN public.profiles recorder ON recorder.id=mp.recorded_by
     WHERE (p_event_id IS NULL OR mp.event_id=p_event_id)
       AND (v_status='all' OR mp.status=v_status)
       AND (
           public.has_church_financial_permission(mp.church_id,'events.payments.read')
           OR public.has_church_financial_permission(mp.church_id,'events.payments.approve')
           OR (p_event_id IS NOT NULL AND public.can_manage_event(p_event_id))
       )
     ORDER BY CASE WHEN mp.status='awaiting_approval' THEN 0 ELSE 1 END,
              mp.recorded_at DESC;
END;
$function$;
REVOKE ALL ON FUNCTION public.get_event_ticket_manual_payment_inbox(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_event_ticket_manual_payment_inbox(uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_event_ticket_admission_summary(p_event_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $function$
DECLARE v_church_id uuid;
BEGIN
    IF auth.uid() IS NULL OR p_event_id IS NULL THEN RAISE EXCEPTION 'Authentication and event are required.' USING ERRCODE='42501'; END IF;
    SELECT e.church_id INTO v_church_id FROM public.events e WHERE e.id=p_event_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Event not found.' USING ERRCODE='P0002'; END IF;
    IF NOT public.can_manage_event(p_event_id)
       AND NOT public.has_church_financial_permission(v_church_id,'events.payments.read') THEN
        RAISE EXCEPTION 'You are not authorised to view event reconciliation.' USING ERRCODE='42501';
    END IF;
    RETURN pg_catalog.jsonb_build_object(
      'event_id',p_event_id,
      'free_coupons',(SELECT pg_catalog.jsonb_build_object(
          'issued',pg_catalog.count(*),
          'redeemed',pg_catalog.count(*) FILTER(WHERE EXISTS(
              SELECT 1 FROM private.event_checkins c
               WHERE c.event_registration_id=r.id AND c.event_id=p_event_id AND c.admission_type='free_coupon')),
          'unused',pg_catalog.count(*) FILTER(WHERE NOT EXISTS(
              SELECT 1 FROM private.event_checkins c
               WHERE c.event_registration_id=r.id AND c.event_id=p_event_id AND c.admission_type='free_coupon')),
          'financial_value',0)
        FROM public.event_registrations r
        WHERE r.event_id=p_event_id AND r.is_free IS TRUE AND NULLIF(pg_catalog.btrim(r.coupon_number),'') IS NOT NULL),
      'paid_orders',(SELECT pg_catalog.jsonb_build_object(
          'total',pg_catalog.count(*),
          'member',pg_catalog.count(*) FILTER(WHERE o.buyer_user_id IS NOT NULL),
          'guest',pg_catalog.count(*) FILTER(WHERE o.buyer_user_id IS NULL),
          'pending',pg_catalog.count(*) FILTER(WHERE o.payment_status='PENDING'),
          'completed',pg_catalog.count(*) FILTER(WHERE o.payment_status='COMPLETED' AND o.ticket_status='ISSUED'),
          'completed_member',pg_catalog.count(*) FILTER(WHERE o.buyer_user_id IS NOT NULL AND o.payment_status='COMPLETED' AND o.ticket_status='ISSUED'),
          'completed_guest',pg_catalog.count(*) FILTER(WHERE o.buyer_user_id IS NULL AND o.payment_status='COMPLETED' AND o.ticket_status='ISSUED'),
          'failed',pg_catalog.count(*) FILTER(WHERE o.payment_status='FAILED'),
          'not_issued',pg_catalog.count(*) FILTER(WHERE o.ticket_status<>'ISSUED'))
        FROM public.event_ticket_orders o WHERE o.event_id=p_event_id),
      'completed_transactions_by_method_currency',(SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
          'payment_method',x.payment_method,'currency',x.currency,'transactions',x.tx_count,'amount',x.amount)
          ORDER BY x.payment_method,x.currency),'[]'::jsonb)
        FROM (SELECT t.payment_method,pg_catalog.upper(COALESCE(t.currency,'UGX')) currency,
                     pg_catalog.count(*) tx_count,pg_catalog.sum(t.amount) amount
                FROM public.transactions t JOIN public.event_ticket_orders o ON o.transaction_id=t.id
               WHERE o.event_id=p_event_id AND t.payment_type='event_ticket' AND t.status='COMPLETED'
               GROUP BY t.payment_method,pg_catalog.upper(COALESCE(t.currency,'UGX'))) x),
      'check_ins',pg_catalog.jsonb_build_object(
          'member_paid',(SELECT pg_catalog.count(*) FROM private.event_checkins c WHERE c.event_id=p_event_id AND c.admission_type='paid_ticket'),
          'free_coupon',(SELECT pg_catalog.count(*) FROM private.event_checkins c WHERE c.event_id=p_event_id AND c.admission_type='free_coupon'),
          'guest_paid',(SELECT pg_catalog.count(*) FROM private.event_ticket_guest_checkins c WHERE c.event_id=p_event_id)),
      'awaiting_manual_approval',(SELECT pg_catalog.count(*) FROM private.event_ticket_manual_payments mp WHERE mp.event_id=p_event_id AND mp.status='awaiting_approval'),
      'accounting_review',(SELECT pg_catalog.count(*) FROM public.accounting_source_events e
          JOIN public.transactions t ON t.id=e.source_transaction_id AND t.church_id=e.church_id
          JOIN public.event_ticket_orders o ON o.transaction_id=t.id
         WHERE o.event_id=p_event_id AND e.source_type IN ('pesapal_transaction','manual_event_ticket_payment') AND e.status='requires_review')
    );
END;
$function$;
REVOKE ALL ON FUNCTION public.get_event_ticket_admission_summary(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_event_ticket_admission_summary(uuid) TO authenticated;

COMMIT;
);

INSERT INTO public.church_financial_role_permissions(role_id,permission_key,permission_description)
SELECT r.id,p.permission_key,p.permission_description
  FROM public.church_financial_roles r
 CROSS JOIN (VALUES
   ('events.payments.record','Record a pending manual event-ticket payment against an order.'),
   ('events.payments.approve','Approve or reject another operator''s manual event-ticket payment.'),
   ('events.payments.read','Read authorised event-ticket payment and admission reconciliation.')
 ) p(permission_key,permission_description)
 WHERE r.is_active IS TRUE AND (
    (p.permission_key='events.payments.record' AND r.role_code IN ('accountant','finance_administrator'))
    OR (p.permission_key='events.payments.approve' AND r.role_code IN ('finance_administrator','financial_approver','treasurer'))
    OR (p.permission_key='events.payments.read' AND r.role_code IN ('accountant','finance_administrator','financial_approver','financial_viewer','treasurer'))
 )
ON CONFLICT(role_id,permission_key) DO NOTHING;

ALTER TABLE public.accounting_source_events DROP CONSTRAINT IF EXISTS accounting_source_events_type_chk;
ALTER TABLE public.accounting_source_events ADD CONSTRAINT accounting_source_events_type_chk
    CHECK (source_type IN ('pesapal_transaction','manual_event_ticket_payment'));

CREATE OR REPLACE FUNCTION public.accounting_process_event_ticket_transaction(p_transaction_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_role TEXT := COALESCE(auth.role(), pg_catalog.current_setting('request.jwt.claim.role', TRUE), '');
    v_source_type TEXT;
    v_manual_approved_at TIMESTAMPTZ;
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
    IF v_role IS DISTINCT FROM 'service_role'
       AND NOT (
           v_role = 'authenticated'
           AND EXISTS (
               SELECT 1 FROM private.event_ticket_manual_payments mp
                WHERE mp.transaction_id = p_transaction_id AND mp.status='approved'
                  AND mp.approved_by=auth.uid()
                  AND public.has_church_financial_permission(mp.church_id,'events.payments.approve')
           )
       ) THEN
        RAISE EXCEPTION 'Only the trusted Pesapal integration or verified manual-payment approval may capture event-ticket accounting.' USING ERRCODE='42501';
    END IF;
    IF p_transaction_id IS NULL THEN
        RAISE EXCEPTION 'A payment transaction ID is required.' USING ERRCODE = '22023';
    END IF;

    SELECT t.id, t.church_id, t.user_id, t.merchant_reference, t.amount,
           pg_catalog.upper(COALESCE(t.currency,'UGX')) AS currency,
           t.payment_type, t.payment_method, t.status,
           t.pesapal_completed_at, t.pesapal_reversed_at,
           (SELECT mp.approved_at FROM private.event_ticket_manual_payments mp WHERE mp.transaction_id=t.id AND mp.status='approved') AS manual_approved_at
      INTO v_tx
      FROM public.transactions t
     WHERE t.id = p_transaction_id
     FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'The event-ticket payment transaction was not found.' USING ERRCODE = 'P0002';
    END IF;

    v_source_type := CASE WHEN pg_catalog.lower(COALESCE(v_tx.payment_method,''))='pesapal'
        THEN 'pesapal_transaction' ELSE 'manual_event_ticket_payment' END;
    IF v_tx.payment_type IS DISTINCT FROM 'event_ticket'
       OR v_tx.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}$'
       OR (v_source_type='pesapal_transaction' AND pg_catalog.lower(COALESCE(v_tx.payment_method,'')) IS DISTINCT FROM 'pesapal')
       OR (v_source_type='manual_event_ticket_payment' AND (pg_catalog.lower(COALESCE(v_tx.payment_method,'')) NOT IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other') OR v_tx.manual_approved_at IS NULL)) THEN
        RAISE EXCEPTION 'This is not a valid verified BelieversMeet event-ticket transaction.' USING ERRCODE='23514';
    END IF;
    IF v_source_type='manual_event_ticket_payment' AND v_tx.status='REVERSED' THEN
        RAISE EXCEPTION 'Manual event-ticket reversals require the separate approved refund/reversal workflow.' USING ERRCODE='55000';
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
        WHEN 'ticket_payment_completed' THEN COALESCE(v_tx.manual_approved_at,v_tx.pesapal_completed_at)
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
            IF v_tx.pesapal_completed_at IS NOT NULL THEN
                INSERT INTO public.accounting_source_events (
                    church_id, source_type, source_transaction_id, event_type,
                    source_event_at, status, source_reference, source_amount,
                    source_currency, source_currency_minor_unit_exponent,
                    error_message, processed_at
                ) VALUES (
                    v_tx.church_id, v_source_type, p_transaction_id,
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

CREATE OR REPLACE FUNCTION public.accounting_event_ticket_try_recognize_order(p_transaction_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_tx RECORD;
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
    v_source_type TEXT;
BEGIN
    IF p_transaction_id IS NULL THEN
        RAISE EXCEPTION 'A ticket payment transaction ID is required.' USING ERRCODE = '22023';
    END IF;

    SELECT t.id, t.church_id, t.user_id, t.merchant_reference, t.amount,
           pg_catalog.upper(COALESCE(t.currency,'UGX')) AS currency,
           t.payment_type, t.payment_method, t.status,
           EXISTS(SELECT 1 FROM private.event_ticket_manual_payments mp WHERE mp.transaction_id=t.id AND mp.status='approved') AS manual_payment_approved
      INTO v_tx
      FROM public.transactions t
     WHERE t.id = p_transaction_id
     FOR UPDATE;
    v_source_type := CASE WHEN pg_catalog.lower(COALESCE(v_tx.payment_method,''))='pesapal'
        THEN 'pesapal_transaction' ELSE 'manual_event_ticket_payment' END;
    IF NOT FOUND OR v_tx.payment_type IS DISTINCT FROM 'event_ticket'
       OR v_tx.status IS DISTINCT FROM 'COMPLETED'
       OR (v_source_type='pesapal_transaction' AND pg_catalog.lower(COALESCE(v_tx.payment_method,'')) IS DISTINCT FROM 'pesapal')
       OR (v_source_type='manual_event_ticket_payment' AND (pg_catalog.lower(COALESCE(v_tx.payment_method,'')) NOT IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other') OR v_tx.manual_payment_approved IS DISTINCT FROM TRUE)) THEN
        RETURN pg_catalog.jsonb_build_object('status','not_eligible');
    END IF;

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

CREATE OR REPLACE FUNCTION public.event_ticket_sync_registration(p_order_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_order RECORD;
    v_deadline TIMESTAMPTZ;
    v_email TEXT;
    v_name TEXT;
    v_registration_id UUID;
    v_attendee_id UUID;
BEGIN
    IF p_order_id IS NULL THEN
        RAISE EXCEPTION 'A ticket order ID is required.' USING ERRCODE = '22023';
    END IF;

    SELECT
        o.id, o.church_id, o.event_id, o.buyer_user_id, o.merchant_reference,
        o.transaction_id, o.amount, o.currency_code, o.payment_status,
        o.ticket_status, o.created_at, o.ticket_issued_at,
        e.church_id AS event_church_id, e.host_church_id, e.event_date,
        p.full_name, p.email AS profile_email, p.avatar_url,
        t.status AS transaction_status, t.payment_type, t.payment_method,
        t.user_id AS transaction_user_id, t.church_id AS transaction_church_id,
        t.merchant_reference AS transaction_reference,
        t.amount AS transaction_amount, t.currency AS transaction_currency,
        t.payer_name, t.payer_email,
        EXISTS(SELECT 1 FROM private.event_ticket_manual_payments mp WHERE mp.order_id=o.id AND mp.transaction_id=t.id AND mp.status='approved') AS manual_payment_approved
      INTO v_order
      FROM public.event_ticket_orders AS o
      JOIN public.events AS e ON e.id = o.event_id
      JOIN public.profiles AS p ON p.id = o.buyer_user_id
      JOIN public.transactions AS t ON t.id = o.transaction_id
     WHERE o.id = p_order_id
     FOR UPDATE OF o;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The ticket order, event, buyer profile, or linked payment transaction was not found.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_order.payment_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.ticket_status IS DISTINCT FROM 'ISSUED'
       OR v_order.transaction_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.payment_type IS DISTINCT FROM 'event_ticket'
       OR (pg_catalog.lower(COALESCE(v_order.payment_method, '')) IS DISTINCT FROM 'pesapal'
           AND NOT (pg_catalog.lower(COALESCE(v_order.payment_method, '')) IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other') AND v_order.manual_payment_approved IS TRUE))
       OR v_order.transaction_user_id IS DISTINCT FROM v_order.buyer_user_id
       OR v_order.transaction_church_id IS DISTINCT FROM v_order.church_id
       OR v_order.transaction_reference IS DISTINCT FROM v_order.merchant_reference
       OR v_order.transaction_amount IS DISTINCT FROM v_order.amount
       OR pg_catalog.upper(COALESCE(v_order.transaction_currency, 'UGX')) IS DISTINCT FROM v_order.currency_code
       OR v_order.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}$' THEN
        RAISE EXCEPTION 'The ticket order is not linked to a matching verified completed Pesapal payment.'
            USING ERRCODE = '23514';
    END IF;

    IF v_order.event_church_id IS DISTINCT FROM v_order.church_id
       OR (v_order.host_church_id IS NOT NULL
           AND v_order.host_church_id IS DISTINCT FROM v_order.church_id) THEN
        RAISE EXCEPTION 'The event revenue-recipient or host church no longer matches the ticket order.'
            USING ERRCODE = '23514';
    END IF;

    v_deadline :=
        (((v_order.event_date AT TIME ZONE 'UTC')::date + 1)::timestamp
          AT TIME ZONE 'UTC');
    IF v_order.created_at >= v_deadline THEN
        RAISE EXCEPTION 'The ticket order was not created before the event registration deadline.'
            USING ERRCODE = '55000';
    END IF;

    v_email := COALESCE(
        NULLIF(pg_catalog.btrim(v_order.profile_email), ''),
        NULLIF(pg_catalog.btrim(v_order.payer_email), '')
    );
    IF v_email IS NULL THEN
        RAISE EXCEPTION 'No usable email address is available for the ticket buyer.'
            USING ERRCODE = '23502';
    END IF;

    v_name := COALESCE(
        NULLIF(pg_catalog.btrim(v_order.full_name), ''),
        NULLIF(pg_catalog.btrim(v_order.payer_name), ''),
        'Member'
    );

    INSERT INTO public.event_registrations AS current_registration (
        event_id, profile_id, registered_at, amount_paid, coupon_number,
        is_free, attendee_name, attendee_email, photo_url, user_id,
        event_ticket_order_id
    ) VALUES (
        v_order.event_id, v_order.buyer_user_id,
        COALESCE(v_order.ticket_issued_at, pg_catalog.clock_timestamp()),
        v_order.amount, NULL, FALSE, v_name, v_email,
        v_order.avatar_url, v_order.buyer_user_id, v_order.id
    )
    ON CONFLICT (event_id, profile_id) DO UPDATE
       SET registered_at = LEAST(current_registration.registered_at, EXCLUDED.registered_at),
           amount_paid = EXCLUDED.amount_paid,
           is_free = FALSE,
           attendee_name = EXCLUDED.attendee_name,
           attendee_email = EXCLUDED.attendee_email,
           photo_url = EXCLUDED.photo_url,
           user_id = EXCLUDED.user_id
     WHERE current_registration.event_ticket_order_id = EXCLUDED.event_ticket_order_id
    RETURNING current_registration.id INTO v_registration_id;

    IF v_registration_id IS NULL THEN
        RAISE EXCEPTION 'An unrelated event registration already exists for this member. Manual review is required; it was not overwritten.'
            USING ERRCODE = '23505';
    END IF;

    INSERT INTO public.event_attendees AS current_attendee (
        event_id, user_id, user_email, status, event_ticket_order_id
    ) VALUES (
        v_order.event_id, v_order.buyer_user_id, v_email, 'registered', v_order.id
    )
    ON CONFLICT (event_id, user_id) DO UPDATE
       SET user_email = EXCLUDED.user_email,
           status = CASE
               WHEN pg_catalog.lower(COALESCE(current_attendee.status, '')) IN ('revoked', 'cancelled')
                   THEN 'registered'
               ELSE current_attendee.status
           END,
           updated_at = pg_catalog.clock_timestamp()
     WHERE current_attendee.event_ticket_order_id = EXCLUDED.event_ticket_order_id
    RETURNING current_attendee.id INTO v_attendee_id;

    IF v_attendee_id IS NULL THEN
        RAISE EXCEPTION 'An unrelated event attendee record already exists for this member. Manual review is required; it was not overwritten.'
            USING ERRCODE = '23505';
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'order_id', v_order.id,
        'event_id', v_order.event_id,
        'buyer_user_id', v_order.buyer_user_id,
        'event_registration_id', v_registration_id,
        'event_attendee_id', v_attendee_id,
        'registration_synced', TRUE,
        'attendee_synced', TRUE
    );
END;
$function$
;

CREATE OR REPLACE FUNCTION public.enforce_admin_only_event_coupons()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
    IF NEW.event_ticket_order_id IS NOT NULL THEN
        IF EXISTS (
            SELECT 1
              FROM public.event_ticket_orders AS o
              JOIN public.transactions AS t ON t.id = o.transaction_id
             WHERE o.id = NEW.event_ticket_order_id
               AND o.event_id = NEW.event_id
               AND o.buyer_user_id = NEW.profile_id
               AND NEW.user_id = o.buyer_user_id
               AND NEW.coupon_number IS NULL
               AND NEW.amount_paid IS NOT DISTINCT FROM o.amount
               AND NEW.is_free IS FALSE
               AND o.payment_status = 'COMPLETED'
               AND o.ticket_status = 'ISSUED'
               AND t.status = 'COMPLETED'
               AND t.payment_type = 'event_ticket'
               AND (pg_catalog.lower(COALESCE(t.payment_method, '')) = 'pesapal'
                    OR (pg_catalog.lower(COALESCE(t.payment_method, '')) IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other')
                        AND EXISTS(SELECT 1 FROM private.event_ticket_manual_payments mp WHERE mp.order_id=o.id AND mp.transaction_id=t.id AND mp.status='approved')))
               AND t.user_id = o.buyer_user_id
               AND t.merchant_reference = o.merchant_reference
               AND t.amount = o.amount
               AND pg_catalog.upper(COALESCE(t.currency, 'UGX')) = o.currency_code
        ) THEN
            RETURN NEW;
        END IF;

        RAISE EXCEPTION 'A ticket-linked registration may only be changed by the verified ticket fulfillment lifecycle.'
            USING ERRCODE = '55000';
    END IF;

    IF public.can_manage_event(NEW.event_id) THEN
        RETURN NEW;
    END IF;

    IF TG_OP = 'INSERT' THEN
        IF NEW.profile_id IS DISTINCT FROM auth.uid()
           OR (NEW.user_id IS NOT NULL AND NEW.user_id <> auth.uid())
           OR NEW.coupon_number IS NOT NULL
           OR COALESCE(NEW.amount_paid, 0) <> 0
           OR COALESCE(NEW.is_free, false) IS NOT TRUE
        THEN
            RAISE EXCEPTION
                'Members may only register themselves without coupon or payment details.'
                USING ERRCODE = '42501';
        END IF;

    ELSIF TG_OP = 'UPDATE' THEN
        IF NEW.coupon_number IS DISTINCT FROM OLD.coupon_number
           OR NEW.amount_paid IS DISTINCT FROM OLD.amount_paid
           OR NEW.is_free IS DISTINCT FROM OLD.is_free
        THEN
            RAISE EXCEPTION
                'Only an authorised event manager may modify coupon or payment details.'
                USING ERRCODE = '42501';
        END IF;
    END IF;

    RETURN NEW;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.check_event_active_before_registration()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    target_event_date timestamptz;
    event_deadline timestamptz;
    v_valid_ticket_order_id uuid;
BEGIN
    IF TG_OP = 'UPDATE'
       AND OLD.event_id IS NOT DISTINCT FROM NEW.event_id THEN
        RETURN NEW;
    END IF;

    SELECT e.event_date
      INTO target_event_date
      FROM public.events AS e
     WHERE e.id = NEW.event_id;

    IF NOT FOUND THEN
        RETURN NEW;
    END IF;

    event_deadline :=
        (((target_event_date AT TIME ZONE 'UTC')::date + 1)::timestamp
          AT TIME ZONE 'UTC');

    IF pg_catalog.clock_timestamp() >= event_deadline THEN
        SELECT o.id
          INTO v_valid_ticket_order_id
          FROM public.event_ticket_orders AS o
          JOIN public.transactions AS t ON t.id = o.transaction_id
         WHERE o.id = NEW.event_ticket_order_id
           AND o.event_id = NEW.event_id
           AND o.buyer_user_id = NEW.profile_id
           AND NEW.user_id = o.buyer_user_id
           AND NEW.is_free IS FALSE
           AND NEW.coupon_number IS NULL
           AND NEW.amount_paid IS NOT DISTINCT FROM o.amount
           AND o.created_at < event_deadline
           AND o.payment_status = 'COMPLETED'
           AND o.ticket_status = 'ISSUED'
           AND t.status = 'COMPLETED'
           AND t.payment_type = 'event_ticket'
           AND (pg_catalog.lower(COALESCE(t.payment_method, '')) = 'pesapal'
                OR (pg_catalog.lower(COALESCE(t.payment_method, '')) IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other')
                    AND EXISTS(SELECT 1 FROM private.event_ticket_manual_payments mp WHERE mp.order_id=o.id AND mp.transaction_id=t.id AND mp.status='approved')))
           AND t.user_id = o.buyer_user_id
           AND t.merchant_reference = o.merchant_reference
           AND t.amount = o.amount
           AND pg_catalog.upper(COALESCE(t.currency, 'UGX')) = o.currency_code
         LIMIT 1;

        IF v_valid_ticket_order_id IS NULL THEN
            RAISE EXCEPTION 'Registration closed: This event has ended.';
        END IF;
    END IF;

    RETURN NEW;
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


    IF v_reference ~* '^BM-GUEST-TKT-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
        v_guest_order_id := pg_catalog.substr(v_reference,14)::uuid;
        SELECT o.id,o.event_id,o.church_id,o.buyer_user_id,o.merchant_reference,o.amount,o.currency_code,
               o.payment_status,o.ticket_status,e.church_id AS event_church_id,e.host_church_id AS event_host_church_id,
               g.attendee_name,t.user_id AS transaction_user_id,t.church_id AS transaction_church_id,
               t.merchant_reference AS transaction_reference,t.amount AS transaction_amount,
               pg_catalog.upper(COALESCE(t.currency,'UGX')) AS transaction_currency,
               t.payment_type,t.payment_method,t.status AS transaction_status,
               mp.payment_method AS approved_payment_method,mp.church_id AS approved_church_id,
               mp.event_id AS approved_event_id,mp.amount AS approved_amount,mp.currency_code AS approved_currency
          INTO v_guest
          FROM private.event_ticket_guest_attendees g
          JOIN public.event_ticket_orders o ON o.id=g.order_id
          JOIN public.events e ON e.id=o.event_id
          JOIN public.transactions t ON t.id=o.transaction_id
          JOIN private.event_ticket_manual_payments mp ON mp.order_id=o.id AND mp.transaction_id=t.id
         WHERE o.id=v_guest_order_id AND o.event_id=p_event_id AND g.event_id=p_event_id
           AND o.buyer_user_id IS NULL AND mp.status='approved'
         FOR UPDATE OF o,t,mp;
        IF NOT FOUND
           OR v_guest.payment_status IS DISTINCT FROM 'COMPLETED'
           OR v_guest.ticket_status IS DISTINCT FROM 'ISSUED'
           OR v_guest.transaction_status IS DISTINCT FROM 'COMPLETED'
           OR v_guest.payment_type IS DISTINCT FROM 'event_ticket'
           OR pg_catalog.lower(COALESCE(v_guest.payment_method,'')) NOT IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other')
           OR v_guest.approved_payment_method IS DISTINCT FROM v_guest.payment_method
           OR v_guest.approved_church_id IS DISTINCT FROM v_guest.church_id
           OR v_guest.approved_event_id IS DISTINCT FROM v_guest.event_id
           OR v_guest.approved_amount IS DISTINCT FROM v_guest.amount
           OR v_guest.approved_currency IS DISTINCT FROM v_guest.currency_code
           OR v_guest.transaction_user_id IS NOT NULL
           OR v_guest.transaction_church_id IS DISTINCT FROM v_guest.church_id
           OR v_guest.transaction_reference IS DISTINCT FROM v_guest.merchant_reference
           OR v_guest.transaction_amount IS DISTINCT FROM v_guest.amount
           OR v_guest.transaction_currency IS DISTINCT FROM v_guest.currency_code
           OR v_guest.church_id IS DISTINCT FROM v_guest.event_church_id
           OR (v_guest.event_host_church_id IS NOT NULL AND v_guest.event_host_church_id IS DISTINCT FROM v_guest.church_id)
           OR v_guest.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}$' THEN
            RAISE EXCEPTION 'Guest ticket is not linked to an approved completed manual payment and issued admission.' USING ERRCODE='23514';
        END IF;

        SELECT c.id,c.checked_in_at,c.checked_in_by,c.ticket_reference INTO v_guest_existing
          FROM private.event_ticket_guest_checkins c WHERE c.order_id=v_guest_order_id;
        IF FOUND THEN
            RETURN pg_catalog.jsonb_build_object('status','already_checked_in','event_id',p_event_id,
                'order_id',v_guest_order_id,'attendee_name',v_guest.attendee_name,
                'ticket_reference',v_reference,'admission_type','guest_paid_ticket',
                'checked_in_at',v_guest_existing.checked_in_at,'checked_in_by',v_guest_existing.checked_in_by);
        END IF;

        INSERT INTO private.event_ticket_guest_checkins(event_id,order_id,ticket_reference,attendee_name,checked_in_by)
        VALUES(p_event_id,v_guest_order_id,v_reference,v_guest.attendee_name,v_actor)
        ON CONFLICT(order_id) DO NOTHING
        RETURNING id,checked_in_at INTO v_guest_checkin_id,v_guest_checked_in_at;
        IF v_guest_checkin_id IS NULL THEN
            SELECT c.id,c.checked_in_at,c.checked_in_by INTO v_guest_existing
              FROM private.event_ticket_guest_checkins c WHERE c.order_id=v_guest_order_id;
            RETURN pg_catalog.jsonb_build_object('status','already_checked_in','event_id',p_event_id,
                'order_id',v_guest_order_id,'attendee_name',v_guest.attendee_name,
                'ticket_reference',v_reference,'admission_type','guest_paid_ticket',
                'checked_in_at',v_guest_existing.checked_in_at,'checked_in_by',v_guest_existing.checked_in_by);
        END IF;
        RETURN pg_catalog.jsonb_build_object('status','checked_in','event_id',p_event_id,
            'order_id',v_guest_order_id,'attendee_name',v_guest.attendee_name,
            'ticket_reference',v_reference,'admission_type','guest_paid_ticket',
            'checked_in_at',v_guest_checked_in_at,'checked_in_by',v_actor);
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
               t.payment_type, t.payment_method, t.status AS transaction_status,
               EXISTS(SELECT 1 FROM private.event_ticket_manual_payments mp WHERE mp.order_id=o.id AND mp.transaction_id=t.id AND mp.status='approved') AS manual_payment_approved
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
           OR (pg_catalog.lower(COALESCE(v_order.payment_method, '')) IS DISTINCT FROM 'pesapal'
               AND NOT (pg_catalog.lower(COALESCE(v_order.payment_method, '')) IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other') AND v_order.manual_payment_approved IS TRUE))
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
            RAISE EXCEPTION 'This paid ticket is not linked to a matching verified completed payment and issued ticket.'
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

CREATE OR REPLACE FUNCTION public.get_event_ticket_payment_events()
RETURNS TABLE(
    event_id uuid,
    event_title text,
    event_date timestamptz,
    pricing_type text,
    ticket_price numeric,
    currency_code text,
    church_id uuid,
    can_manage boolean,
    can_record_payment boolean,
    can_approve_payment boolean,
    can_read_payments boolean
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $function$
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Authentication is required to view event payment operations.' USING ERRCODE='42501';
    END IF;
    RETURN QUERY
    SELECT e.id,e.title,e.event_date,e.pricing_type,e.ticket_price,
           pg_catalog.upper(COALESCE(e.currency_code,'UGX')),e.church_id,
           public.can_manage_event(e.id),
           public.has_church_financial_permission(e.church_id,'events.payments.record'),
           public.has_church_financial_permission(e.church_id,'events.payments.approve'),
           public.has_church_financial_permission(e.church_id,'events.payments.read')
      FROM public.events e
     WHERE public.can_manage_event(e.id)
        OR public.has_church_financial_permission(e.church_id,'events.payments.record')
        OR public.has_church_financial_permission(e.church_id,'events.payments.approve')
        OR public.has_church_financial_permission(e.church_id,'events.payments.read')
     ORDER BY e.event_date DESC
     LIMIT 100;
END;
$function$;
REVOKE ALL ON FUNCTION public.get_event_ticket_payment_events() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_event_ticket_payment_events() TO authenticated;

CREATE OR REPLACE FUNCTION public.search_event_ticket_members(p_event_id uuid,p_search text)
RETURNS TABLE(member_id uuid,full_name text,email text,username text,church_name text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $function$
DECLARE
    v_query text:=pg_catalog.btrim(COALESCE(p_search,''));
    v_church_id uuid;
BEGIN
    IF auth.uid() IS NULL OR p_event_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and an event are required.' USING ERRCODE='42501';
    END IF;
    IF NOT public.can_manage_event(p_event_id) THEN
        RAISE EXCEPTION 'Only an authorised event manager may search attendees for a venue ticket.' USING ERRCODE='42501';
    END IF;
    SELECT e.church_id INTO v_church_id
      FROM public.events e
     WHERE e.id=p_event_id;
    IF NOT FOUND OR v_church_id IS NULL THEN
        RAISE EXCEPTION 'The event revenue-recipient church was not found.' USING ERRCODE='P0002';
    END IF;
    IF pg_catalog.length(v_query) NOT BETWEEN 3 AND 80 THEN
        RAISE EXCEPTION 'Enter at least three characters to search for a member.' USING ERRCODE='22023';
    END IF;

    RETURN QUERY
    SELECT p.id,
           COALESCE(NULLIF(pg_catalog.btrim(p.full_name),''),NULLIF(pg_catalog.btrim(p.display_name),''),p.username,'Member'),
           p.email,
           p.username,
           COALESCE(p.church,NULLIF(p.church_id::text,''))
      FROM public.profiles p
     WHERE p.church_id=v_church_id
       AND p.status='active'
       AND COALESCE(p.is_blocked,FALSE) IS FALSE
       AND (p.full_name ILIKE '%'||v_query||'%'
            OR p.display_name ILIKE '%'||v_query||'%'
            OR p.username ILIKE '%'||v_query||'%'
            OR p.email ILIKE '%'||v_query||'%')
     ORDER BY CASE WHEN p.full_name ILIKE v_query||'%' THEN 0 ELSE 1 END,
              COALESCE(p.full_name,p.username,p.email)
     LIMIT 12;
END;
$function$;
REVOKE ALL ON FUNCTION public.search_event_ticket_members(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.search_event_ticket_members(uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.create_event_ticket_venue_order(
    p_event_id uuid,
    p_buyer_user_id uuid DEFAULT NULL,
    p_guest_name text DEFAULT NULL,
    p_guest_email text DEFAULT NULL,
    p_guest_phone text DEFAULT NULL
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_event record;
    v_member record;
    v_order_id uuid;
    v_reference text;
    v_minor_unit smallint;
    v_now timestamptz:=pg_catalog.clock_timestamp();
    v_deadline timestamptz;
    v_guest_name text:=pg_catalog.regexp_replace(pg_catalog.btrim(COALESCE(p_guest_name,'')),'[[:space:]]+',' ','g');
    v_guest_email text:=pg_catalog.lower(pg_catalog.btrim(COALESCE(p_guest_email,'')));
    v_guest_phone text:=pg_catalog.btrim(COALESCE(p_guest_phone,''));
BEGIN
    IF v_actor IS NULL OR p_event_id IS NULL THEN RAISE EXCEPTION 'Authentication and event are required.' USING ERRCODE='42501'; END IF;
    IF NOT public.can_manage_event(p_event_id) THEN RAISE EXCEPTION 'Only an authorised event manager may create a venue order.' USING ERRCODE='42501'; END IF;
    IF p_buyer_user_id IS NOT NULL AND (
        v_guest_name<>'' OR v_guest_email<>'' OR v_guest_phone<>''
    ) THEN RAISE EXCEPTION 'Choose either a member or a guest identity, not both.' USING ERRCODE='22023'; END IF;
    IF p_buyer_user_id IS NULL AND pg_catalog.length(v_guest_name) NOT BETWEEN 2 AND 120 THEN
        RAISE EXCEPTION 'Enter the guest attendee name.' USING ERRCODE='22023';
    END IF;
    IF p_buyer_user_id IS NOT NULL THEN
        SELECT p.id,p.church_id,p.full_name,p.email INTO v_member
          FROM public.profiles p WHERE p.id=p_buyer_user_id
           AND p.status='active' AND COALESCE(p.is_blocked,FALSE) IS FALSE
         FOR SHARE;
        IF NOT FOUND THEN RAISE EXCEPTION 'The selected member is not active or is blocked.' USING ERRCODE='42501'; END IF;
    END IF;
    IF v_guest_email<>'' AND (pg_catalog.length(v_guest_email)>254 OR v_guest_email !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$') THEN
        RAISE EXCEPTION 'Guest email address is invalid.' USING ERRCODE='22023';
    END IF;
    IF v_guest_phone<>'' AND (pg_catalog.length(v_guest_phone)>24 OR
       pg_catalog.length(pg_catalog.regexp_replace(v_guest_phone,'[^0-9]','','g')) NOT BETWEEN 7 AND 15 OR
       v_guest_phone !~ '^[+0-9[:space:]().-]+$') THEN
        RAISE EXCEPTION 'Guest phone number is invalid.' USING ERRCODE='22023';
    END IF;
    IF p_buyer_user_id IS NULL AND v_guest_email='' AND v_guest_phone='' THEN
        RAISE EXCEPTION 'A walk-in guest must provide an email address or phone number.' USING ERRCODE='22023';
    END IF;

    SELECT e.id,e.church_id,e.host_church_id,e.pricing_type,e.ticket_price,
           pg_catalog.upper(e.currency_code) currency_code,e.event_date,e.title
      INTO v_event FROM public.events e
     WHERE e.id=p_event_id AND public.can_manage_event(e.id) FOR SHARE OF e;
    IF NOT FOUND THEN RAISE EXCEPTION 'You are not authorised to manage this event.' USING ERRCODE='42501'; END IF;
    IF p_buyer_user_id IS NOT NULL AND v_member.church_id IS DISTINCT FROM v_event.church_id THEN
        RAISE EXCEPTION 'The selected member must belong to the event receiving church.' USING ERRCODE='42501';
    END IF;

    IF v_event.pricing_type IS DISTINCT FROM 'paid' OR v_event.ticket_price IS NULL
       OR v_event.ticket_price<=0 OR v_event.ticket_price>1000000000 THEN
        RAISE EXCEPTION 'Venue ticket orders require a positively priced paid event.' USING ERRCODE='55000';
    END IF;
    IF v_event.church_id IS NULL OR (v_event.host_church_id IS NOT NULL AND v_event.host_church_id IS DISTINCT FROM v_event.church_id) THEN
        RAISE EXCEPTION 'Event revenue-recipient church configuration is inconsistent.' USING ERRCODE='23514';
    END IF;
    IF v_event.currency_code IS NULL OR v_event.currency_code !~ '^[A-Z]{3}$' THEN RAISE EXCEPTION 'Event currency is invalid.' USING ERRCODE='22023'; END IF;
    v_minor_unit:=public.accounting_currency_minor_unit(v_event.currency_code);
    IF v_minor_unit IS NULL OR v_minor_unit NOT BETWEEN 0 AND 4
       OR v_event.ticket_price<>pg_catalog.round(v_event.ticket_price,v_minor_unit)
       OR NOT EXISTS(SELECT 1 FROM public.accounting_church_currencies cc WHERE cc.church_id=v_event.church_id AND cc.currency_code=v_event.currency_code AND cc.is_enabled IS TRUE) THEN
        RAISE EXCEPTION 'Event ticket currency precision or church currency enablement is invalid.' USING ERRCODE='23514';
    END IF;
    v_deadline:=(((v_event.event_date AT TIME ZONE 'UTC')::date+1)::timestamp AT TIME ZONE 'UTC');
    IF v_now>=v_deadline THEN RAISE EXCEPTION 'Venue registration is closed because the event has ended.' USING ERRCODE='55000'; END IF;
    IF NOT public.accounting_event_ticket_checkout_is_ready(v_event.church_id,v_event.currency_code,v_event.ticket_price) THEN
        RAISE EXCEPTION 'EVENT_TICKET_ACCOUNTING_NOT_READY: Accounting is not ready; no manual payment has been recorded.' USING ERRCODE='55000';
    END IF;

    v_order_id:=pg_catalog.gen_random_uuid();
    v_reference:='BM-TICKET-'||pg_catalog.gen_random_uuid()::text;
    INSERT INTO public.event_ticket_orders(id,church_id,event_id,buyer_user_id,merchant_reference,amount,currency_code,currency_minor_unit_exponent,expires_at)
    VALUES(v_order_id,v_event.church_id,v_event.id,p_buyer_user_id,v_reference,v_event.ticket_price,v_event.currency_code,v_minor_unit,v_now+interval '30 minutes');
    IF p_buyer_user_id IS NULL THEN
        INSERT INTO private.event_ticket_guest_attendees(order_id,event_id,attendee_name,attendee_email,attendee_phone,created_by)
        VALUES(v_order_id,v_event.id,v_guest_name,NULLIF(v_guest_email,''),NULLIF(v_guest_phone,''),v_actor);
    END IF;
    RETURN pg_catalog.jsonb_build_object('order_id',v_order_id,'merchant_reference',v_reference,
       'ticket_reference',CASE WHEN p_buyer_user_id IS NULL THEN 'BM-GUEST-TKT-'||v_order_id::text ELSE NULL END,
       'identity_type',CASE WHEN p_buyer_user_id IS NULL THEN 'guest' ELSE 'member' END,
       'event_id',v_event.id,'event_title',v_event.title,'amount',v_event.ticket_price,
       'currency_code',v_event.currency_code,'currency_minor_unit_exponent',v_minor_unit,
       'payment_status','PENDING','ticket_status','NOT_ISSUED','expires_at',v_now+interval '30 minutes');
END;
$function$;
REVOKE ALL ON FUNCTION public.create_event_ticket_venue_order(uuid,uuid,text,text,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.create_event_ticket_venue_order(uuid,uuid,text,text,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.record_event_ticket_manual_payment(
    p_order_id uuid,p_payment_method text,p_payment_reference text DEFAULT NULL,
    p_payment_date date DEFAULT CURRENT_DATE,p_payer_name text DEFAULT NULL,
    p_payer_email text DEFAULT NULL,p_payer_phone text DEFAULT NULL,
    p_method_description text DEFAULT NULL,p_notes text DEFAULT NULL
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_order record;
    v_method text:=pg_catalog.lower(pg_catalog.btrim(COALESCE(p_payment_method,'')));
    v_reference text:=NULLIF(pg_catalog.btrim(COALESCE(p_payment_reference,'')),'');
    v_payer_name text;
    v_payer_email text;
    v_payer_phone text;
    v_description text:=NULLIF(pg_catalog.btrim(COALESCE(p_method_description,'')),'');
    v_tx uuid;
    v_payment uuid;
BEGIN
    IF v_actor IS NULL OR p_order_id IS NULL THEN RAISE EXCEPTION 'Authentication and a ticket order are required.' USING ERRCODE='42501'; END IF;
    SELECT o.id,o.church_id,o.event_id,o.buyer_user_id,o.merchant_reference,o.transaction_id,
           o.amount,o.currency_code,o.currency_minor_unit_exponent,o.payment_status,o.ticket_status,o.expires_at,
           e.title,g.attendee_name guest_name,g.attendee_email guest_email,g.attendee_phone guest_phone,
           p.full_name member_name,p.email member_email
      INTO v_order FROM public.event_ticket_orders o
      JOIN public.events e ON e.id=o.event_id
      LEFT JOIN private.event_ticket_guest_attendees g ON g.order_id=o.id
      LEFT JOIN public.profiles p ON p.id=o.buyer_user_id
     WHERE o.id=p_order_id FOR UPDATE OF o;
    IF NOT FOUND THEN RAISE EXCEPTION 'Ticket order was not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_order.church_id,'events.payments.record');
    IF v_order.payment_status IS DISTINCT FROM 'PENDING' OR v_order.ticket_status IS DISTINCT FROM 'NOT_ISSUED'
       OR v_order.transaction_id IS NOT NULL OR v_order.expires_at<=pg_catalog.clock_timestamp() THEN
        RAISE EXCEPTION 'Only an unexpired, unissued order without a transaction may receive a manual payment.' USING ERRCODE='55000';
    END IF;
    IF (v_order.buyer_user_id IS NULL) IS DISTINCT FROM (v_order.guest_name IS NOT NULL) THEN
        RAISE EXCEPTION 'Ticket order attendee identity is not valid.' USING ERRCODE='23514';
    END IF;
    IF v_method NOT IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other') THEN RAISE EXCEPTION 'Unsupported manual payment method.' USING ERRCODE='22023'; END IF;
    IF v_method='cash' THEN
        IF v_reference IS NOT NULL AND pg_catalog.length(v_reference)>120 THEN RAISE EXCEPTION 'Cash receipt reference is too long.' USING ERRCODE='22023'; END IF;
    ELSIF v_reference IS NULL OR pg_catalog.length(v_reference) NOT BETWEEN 3 AND 120 THEN
        RAISE EXCEPTION 'Enter the payment reference for this method.' USING ERRCODE='22023';
    END IF;
    IF v_method='other' AND pg_catalog.length(COALESCE(v_description,'')) NOT BETWEEN 3 AND 120 THEN
        RAISE EXCEPTION 'Describe the other payment method.' USING ERRCODE='22023';
    END IF;
    IF p_payment_date IS NULL OR p_payment_date>CURRENT_DATE THEN RAISE EXCEPTION 'Payment date cannot be in the future.' USING ERRCODE='22023'; END IF;
    IF p_notes IS NOT NULL AND pg_catalog.length(p_notes)>500 THEN RAISE EXCEPTION 'Payment notes cannot exceed 500 characters.' USING ERRCODE='22023'; END IF;
    v_payer_name:=COALESCE(NULLIF(pg_catalog.regexp_replace(pg_catalog.btrim(COALESCE(p_payer_name,'')),'[[:space:]]+',' ','g'),''),v_order.guest_name,v_order.member_name);
    v_payer_email:=COALESCE(NULLIF(pg_catalog.lower(pg_catalog.btrim(COALESCE(p_payer_email,''))),''),v_order.guest_email,v_order.member_email);
    v_payer_phone:=COALESCE(NULLIF(pg_catalog.btrim(COALESCE(p_payer_phone,'')),''),v_order.guest_phone);
    IF v_payer_name IS NOT NULL AND pg_catalog.length(v_payer_name) NOT BETWEEN 2 AND 120 THEN RAISE EXCEPTION 'Payer name is invalid.' USING ERRCODE='22023'; END IF;
    IF v_payer_email IS NOT NULL AND (pg_catalog.length(v_payer_email)>254 OR v_payer_email !~ '^[^[:space:]@]+@[^[:space:]@]+[.][^[:space:]@]+$') THEN RAISE EXCEPTION 'Payer email is invalid.' USING ERRCODE='22023'; END IF;
    IF v_payer_phone IS NOT NULL AND (pg_catalog.length(v_payer_phone)>24 OR pg_catalog.length(pg_catalog.regexp_replace(v_payer_phone,'[^0-9]','','g')) NOT BETWEEN 7 AND 15 OR v_payer_phone !~ '^[+0-9[:space:]().-]+$') THEN RAISE EXCEPTION 'Payer phone is invalid.' USING ERRCODE='22023'; END IF;

    INSERT INTO public.transactions(user_id,church_id,merchant_reference,amount,currency,payment_type,payment_method,status,payer_name,payer_email,payer_phone,description)
    VALUES(v_order.buyer_user_id,v_order.church_id,v_order.merchant_reference,v_order.amount,v_order.currency_code,
        'event_ticket',v_method,'PENDING',v_payer_name,v_payer_email,v_payer_phone,
        pg_catalog.left('Manual event ticket payment - '||COALESCE(v_order.title,'Event'),200))
    RETURNING id INTO v_tx;

    INSERT INTO private.event_ticket_manual_payments(church_id,event_id,order_id,transaction_id,payment_method,payment_reference,
        method_description,payment_date,amount,currency_code,currency_minor_unit_exponent,payer_name,payer_email,payer_phone,notes,recorded_by)
    VALUES(v_order.church_id,v_order.event_id,v_order.id,v_tx,v_method,v_reference,v_description,p_payment_date,
        v_order.amount,v_order.currency_code,v_order.currency_minor_unit_exponent,v_payer_name,v_payer_email,v_payer_phone,
        NULLIF(pg_catalog.btrim(COALESCE(p_notes,'')),''),v_actor)
    RETURNING id INTO v_payment;

    UPDATE public.event_ticket_orders SET transaction_id=v_tx WHERE id=v_order.id;
    RETURN pg_catalog.jsonb_build_object('payment_id',v_payment,'order_id',v_order.id,'transaction_id',v_tx,
        'payment_status','awaiting_approval','ticket_status','NOT_ISSUED','amount',v_order.amount,
        'currency_code',v_order.currency_code,'payment_method',v_method);
END;
$function$;
REVOKE ALL ON FUNCTION public.record_event_ticket_manual_payment(uuid,text,text,date,text,text,text,text,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.record_event_ticket_manual_payment(uuid,text,text,date,text,text,text,text,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.approve_event_ticket_manual_payment(p_payment_id uuid,p_reason text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE
    v_actor uuid:=auth.uid();
    v_payment record;
    v_registration jsonb;
    v_approved_at timestamptz:=pg_catalog.clock_timestamp();
    v_reason text:=NULLIF(pg_catalog.btrim(COALESCE(p_reason,'')),'');
    v_ticket_reference text;
    v_accounting_status text;
BEGIN
    IF v_actor IS NULL OR p_payment_id IS NULL THEN RAISE EXCEPTION 'Authentication and payment approval are required.' USING ERRCODE='42501'; END IF;
    SELECT mp.*,o.buyer_user_id,o.church_id AS order_church_id,o.event_id AS order_event_id,
           o.merchant_reference,o.payment_status order_payment_status,
           o.ticket_status order_ticket_status,o.transaction_id order_transaction_id,o.amount order_amount,
           o.currency_code order_currency,o.currency_minor_unit_exponent order_exponent,
           t.status transaction_status,t.payment_type,t.payment_method transaction_method,t.user_id transaction_user_id,
           t.church_id transaction_church_id,t.merchant_reference transaction_reference,t.amount transaction_amount,
           pg_catalog.upper(COALESCE(t.currency,'UGX')) transaction_currency
      INTO v_payment FROM private.event_ticket_manual_payments mp
      JOIN public.event_ticket_orders o ON o.id=mp.order_id
      JOIN public.transactions t ON t.id=mp.transaction_id
     WHERE mp.id=p_payment_id FOR UPDATE OF mp,o,t;
    IF NOT FOUND THEN RAISE EXCEPTION 'Manual payment record not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_payment.church_id,'events.payments.approve');
    IF v_payment.status='approved' THEN
        IF v_payment.buyer_user_id IS NULL THEN v_ticket_reference:='BM-GUEST-TKT-'||v_payment.order_id::text;
        ELSE SELECT 'BM-TKT-'||r.id::text INTO v_ticket_reference FROM public.event_registrations r WHERE r.event_ticket_order_id=v_payment.order_id; END IF;
        RETURN pg_catalog.jsonb_build_object('payment_id',p_payment_id,'order_id',v_payment.order_id,
            'payment_status','approved','ticket_status',v_payment.order_ticket_status,
            'ticket_reference',v_ticket_reference,'idempotent_replay',TRUE);
    END IF;
    IF v_payment.status IS DISTINCT FROM 'awaiting_approval' THEN RAISE EXCEPTION 'Only an awaiting-approval payment can be approved.' USING ERRCODE='55000'; END IF;
    IF v_payment.recorded_by=v_actor THEN RAISE EXCEPTION 'Maker-checker control: the recorder cannot approve their own payment.' USING ERRCODE='42501'; END IF;
    IF v_payment.church_id IS DISTINCT FROM v_payment.order_church_id
       OR v_payment.event_id IS DISTINCT FROM v_payment.order_event_id
       OR v_payment.order_payment_status IS DISTINCT FROM 'PENDING' OR v_payment.order_ticket_status IS DISTINCT FROM 'NOT_ISSUED'
       OR v_payment.order_transaction_id IS DISTINCT FROM v_payment.transaction_id OR v_payment.transaction_status IS DISTINCT FROM 'PENDING'
       OR v_payment.payment_type IS DISTINCT FROM 'event_ticket' OR v_payment.transaction_method IS DISTINCT FROM v_payment.payment_method
       OR v_payment.transaction_user_id IS DISTINCT FROM v_payment.buyer_user_id OR v_payment.transaction_church_id IS DISTINCT FROM v_payment.church_id
       OR v_payment.transaction_reference IS DISTINCT FROM v_payment.merchant_reference
       OR v_payment.transaction_amount IS DISTINCT FROM v_payment.amount OR v_payment.transaction_currency IS DISTINCT FROM v_payment.currency_code
       OR v_payment.order_amount IS DISTINCT FROM v_payment.amount OR v_payment.order_currency IS DISTINCT FROM v_payment.currency_code
       OR v_payment.order_exponent IS DISTINCT FROM v_payment.currency_minor_unit_exponent
       OR v_payment.amount<>pg_catalog.round(v_payment.amount,v_payment.currency_minor_unit_exponent) THEN
        RAISE EXCEPTION 'Manual payment no longer matches the immutable ticket order and pending transaction.' USING ERRCODE='23514';
    END IF;
    IF v_reason IS NOT NULL AND pg_catalog.length(v_reason)>500 THEN RAISE EXCEPTION 'Approval reason is too long.' USING ERRCODE='22023'; END IF;

    UPDATE private.event_ticket_manual_payments
       SET status='approved',approved_by=v_actor,approved_at=v_approved_at,approval_reason=v_reason
     WHERE id=p_payment_id;
    UPDATE public.event_ticket_orders
       SET payment_status='COMPLETED',payment_completed_at=v_approved_at,
           ticket_status='ISSUED',ticket_issued_at=v_approved_at,ticket_revoked_at=NULL,fulfillment_error=NULL
     WHERE id=v_payment.order_id;
    UPDATE public.transactions SET status='COMPLETED' WHERE id=v_payment.transaction_id;

    IF v_payment.buyer_user_id IS NOT NULL THEN
        v_registration:=public.event_ticket_sync_registration(v_payment.order_id);
        v_ticket_reference:='BM-TKT-'||(v_registration->>'event_registration_id');
    ELSE v_ticket_reference:='BM-GUEST-TKT-'||v_payment.order_id::text; END IF;

    SELECT e.status INTO v_accounting_status FROM public.accounting_source_events e
     WHERE e.church_id=v_payment.church_id AND e.source_type='manual_event_ticket_payment'
       AND e.source_transaction_id=v_payment.transaction_id AND e.event_type='ticket_payment_completed';
    RETURN pg_catalog.jsonb_build_object('payment_id',p_payment_id,'order_id',v_payment.order_id,
        'transaction_id',v_payment.transaction_id,'payment_status','approved','ticket_status','ISSUED',
        'ticket_reference',v_ticket_reference,'accounting_status',COALESCE(v_accounting_status,'requires_review'),
        'idempotent_replay',FALSE,'registration',v_registration);
END;
$function$;
REVOKE ALL ON FUNCTION public.approve_event_ticket_manual_payment(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.approve_event_ticket_manual_payment(uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.reject_event_ticket_manual_payment(p_payment_id uuid,p_reason text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
DECLARE v_actor uuid:=auth.uid(); v_payment record; v_reason text:=pg_catalog.btrim(COALESCE(p_reason,''));
BEGIN
    IF v_actor IS NULL OR p_payment_id IS NULL THEN RAISE EXCEPTION 'Authentication and payment record are required.' USING ERRCODE='42501'; END IF;
    IF pg_catalog.length(v_reason) NOT BETWEEN 5 AND 500 THEN RAISE EXCEPTION 'Provide a rejection reason between 5 and 500 characters.' USING ERRCODE='22023'; END IF;
    SELECT mp.*,o.payment_status order_payment_status,o.ticket_status order_ticket_status,t.status transaction_status
      INTO v_payment FROM private.event_ticket_manual_payments mp
      JOIN public.event_ticket_orders o ON o.id=mp.order_id
      JOIN public.transactions t ON t.id=mp.transaction_id
     WHERE mp.id=p_payment_id FOR UPDATE OF mp,o,t;
    IF NOT FOUND THEN RAISE EXCEPTION 'Payment record not found.' USING ERRCODE='P0002'; END IF;
    PERFORM public.assert_church_accounting_permission(v_payment.church_id,'events.payments.approve');
    IF v_payment.recorded_by=v_actor THEN RAISE EXCEPTION 'Maker-checker control: the recorder cannot reject their own payment.' USING ERRCODE='42501'; END IF;
    IF v_payment.status IS DISTINCT FROM 'awaiting_approval' OR v_payment.order_payment_status IS DISTINCT FROM 'PENDING'
       OR v_payment.order_ticket_status IS DISTINCT FROM 'NOT_ISSUED' OR v_payment.transaction_status IS DISTINCT FROM 'PENDING' THEN
        RAISE EXCEPTION 'Only a pending manual payment can be rejected.' USING ERRCODE='55000';
    END IF;
    UPDATE private.event_ticket_manual_payments
       SET status='rejected',rejected_by=v_actor,rejected_at=pg_catalog.clock_timestamp(),rejection_reason=v_reason
     WHERE id=p_payment_id;
    UPDATE public.transactions SET status='FAILED' WHERE id=v_payment.transaction_id;
    UPDATE public.event_ticket_orders SET payment_status='FAILED',payment_failure_reason='Manual payment rejected by an authorised Finance Approver.'
     WHERE id=v_payment.order_id;
    RETURN pg_catalog.jsonb_build_object('payment_id',p_payment_id,'order_id',v_payment.order_id,
        'payment_status','rejected','ticket_status','NOT_ISSUED');
END;
$function$;
REVOKE ALL ON FUNCTION public.reject_event_ticket_manual_payment(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.reject_event_ticket_manual_payment(uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION private.process_manual_event_ticket_accounting()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
BEGIN
    IF NEW.status='COMPLETED' AND OLD.status IS DISTINCT FROM NEW.status
       AND NEW.payment_type='event_ticket' AND pg_catalog.lower(COALESCE(NEW.payment_method,'')) IN ('cash','mobile_money','bank_transfer','cheque','pos_card','other') THEN
        PERFORM public.accounting_process_event_ticket_transaction(NEW.id);
    END IF;
    RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION private.process_manual_event_ticket_accounting() FROM PUBLIC,anon,authenticated;
DROP TRIGGER IF EXISTS transactions_capture_manual_event_ticket_accounting ON public.transactions;
CREATE TRIGGER transactions_capture_manual_event_ticket_accounting
AFTER UPDATE OF status ON public.transactions
FOR EACH ROW EXECUTE FUNCTION private.process_manual_event_ticket_accounting();

CREATE OR REPLACE FUNCTION public.search_event_guest_tickets(p_event_id uuid,p_search text DEFAULT NULL)
RETURNS TABLE(
    order_id uuid,attendee_name text,attendee_email text,attendee_phone text,
    ticket_reference text,payment_status text,payment_method text,checked_in_at timestamptz
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $function$
DECLARE v_church_id uuid; v_query text:=NULLIF(pg_catalog.btrim(COALESCE(p_search,'')),'');
BEGIN
    IF auth.uid() IS NULL OR p_event_id IS NULL THEN RAISE EXCEPTION 'Authentication and event are required.' USING ERRCODE='42501'; END IF;
    SELECT e.church_id INTO v_church_id FROM public.events e WHERE e.id=p_event_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Event not found.' USING ERRCODE='P0002'; END IF;
    IF NOT public.can_manage_event(p_event_id)
       AND NOT (public.has_church_financial_permission(v_church_id,'events.payments.read')
             OR public.has_church_financial_permission(v_church_id,'events.payments.approve')) THEN
        RAISE EXCEPTION 'You are not authorised to view guest tickets.' USING ERRCODE='42501';
    END IF;
    RETURN QUERY
    SELECT g.order_id,g.attendee_name,g.attendee_email,g.attendee_phone,
           'BM-GUEST-TKT-'||g.order_id::text,o.payment_status,t.payment_method,c.checked_in_at
      FROM private.event_ticket_guest_attendees g
      JOIN public.event_ticket_orders o ON o.id=g.order_id
      LEFT JOIN public.transactions t ON t.id=o.transaction_id
      LEFT JOIN private.event_ticket_guest_checkins c ON c.order_id=o.id
     WHERE g.event_id=p_event_id
       AND (v_query IS NULL OR g.attendee_name ILIKE '%'||v_query||'%'
         OR COALESCE(g.attendee_email,'') ILIKE '%'||v_query||'%'
         OR COALESCE(g.attendee_phone,'') ILIKE '%'||v_query||'%'
         OR o.merchant_reference ILIKE '%'||v_query||'%'
         OR ('BM-GUEST-TKT-'||g.order_id::text) ILIKE '%'||v_query||'%')
     ORDER BY o.created_at DESC;
END;
$function$;
REVOKE ALL ON FUNCTION public.search_event_guest_tickets(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.search_event_guest_tickets(uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_event_ticket_manual_payment_inbox(
    p_event_id uuid DEFAULT NULL,
    p_status text DEFAULT 'awaiting_approval'
)
RETURNS TABLE(
    payment_id uuid,
    order_id uuid,
    event_id uuid,
    event_title text,
    attendee_type text,
    attendee_name text,
    attendee_email text,
    attendee_phone text,
    amount numeric,
    currency_code text,
    payment_method text,
    payment_reference text,
    method_description text,
    payment_date date,
    payment_status text,
    recorded_by uuid,
    recorder_name text,
    recorded_at timestamptz,
    approved_by uuid,
    approved_at timestamptz,
    rejection_reason text,
    ticket_status text
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $function$
DECLARE
    v_event_church uuid;
    v_status text:=pg_catalog.lower(pg_catalog.btrim(COALESCE(p_status,'awaiting_approval')));
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Authentication is required to view the event payment inbox.' USING ERRCODE='42501';
    END IF;
    IF v_status NOT IN ('awaiting_approval','approved','rejected','all') THEN
        RAISE EXCEPTION 'Choose a valid payment inbox status.' USING ERRCODE='22023';
    END IF;
    IF p_event_id IS NOT NULL THEN
        SELECT e.church_id INTO v_event_church FROM public.events e WHERE e.id=p_event_id;
        IF NOT FOUND THEN RAISE EXCEPTION 'Event not found.' USING ERRCODE='P0002'; END IF;
        IF NOT public.can_manage_event(p_event_id)
           AND NOT (public.has_church_financial_permission(v_event_church,'events.payments.read')
                 OR public.has_church_financial_permission(v_event_church,'events.payments.approve')) THEN
            RAISE EXCEPTION 'You are not authorised to view this event payment inbox.' USING ERRCODE='42501';
        END IF;
    END IF;

    RETURN QUERY
    SELECT mp.id,mp.order_id,mp.event_id,e.title,
           CASE WHEN o.buyer_user_id IS NULL THEN 'guest' ELSE 'member' END,
           COALESCE(g.attendee_name,p.full_name,t.payer_name),
           COALESCE(g.attendee_email,p.email,t.payer_email),
           COALESCE(g.attendee_phone,t.payer_phone),
           mp.amount,mp.currency_code,mp.payment_method,mp.payment_reference,mp.method_description,
           mp.payment_date,mp.status,mp.recorded_by,recorder.full_name,mp.recorded_at,
           mp.approved_by,mp.approved_at,mp.rejection_reason,o.ticket_status
      FROM private.event_ticket_manual_payments mp
      JOIN public.events e ON e.id=mp.event_id
      JOIN public.event_ticket_orders o ON o.id=mp.order_id
      JOIN public.transactions t ON t.id=mp.transaction_id
      LEFT JOIN private.event_ticket_guest_attendees g ON g.order_id=o.id
      LEFT JOIN public.profiles p ON p.id=o.buyer_user_id
      LEFT JOIN public.profiles recorder ON recorder.id=mp.recorded_by
     WHERE (p_event_id IS NULL OR mp.event_id=p_event_id)
       AND (v_status='all' OR mp.status=v_status)
       AND (
           public.has_church_financial_permission(mp.church_id,'events.payments.read')
           OR public.has_church_financial_permission(mp.church_id,'events.payments.approve')
           OR (p_event_id IS NOT NULL AND public.can_manage_event(p_event_id))
       )
     ORDER BY CASE WHEN mp.status='awaiting_approval' THEN 0 ELSE 1 END,
              mp.recorded_at DESC;
END;
$function$;
REVOKE ALL ON FUNCTION public.get_event_ticket_manual_payment_inbox(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_event_ticket_manual_payment_inbox(uuid,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_event_ticket_admission_summary(p_event_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $function$
DECLARE v_church_id uuid;
BEGIN
    IF auth.uid() IS NULL OR p_event_id IS NULL THEN RAISE EXCEPTION 'Authentication and event are required.' USING ERRCODE='42501'; END IF;
    SELECT e.church_id INTO v_church_id FROM public.events e WHERE e.id=p_event_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Event not found.' USING ERRCODE='P0002'; END IF;
    IF NOT public.can_manage_event(p_event_id)
       AND NOT public.has_church_financial_permission(v_church_id,'events.payments.read') THEN
        RAISE EXCEPTION 'You are not authorised to view event reconciliation.' USING ERRCODE='42501';
    END IF;
    RETURN pg_catalog.jsonb_build_object(
      'event_id',p_event_id,
      'free_coupons',(SELECT pg_catalog.jsonb_build_object(
          'issued',pg_catalog.count(*),
          'redeemed',pg_catalog.count(*) FILTER(WHERE EXISTS(
              SELECT 1 FROM private.event_checkins c
               WHERE c.event_registration_id=r.id AND c.event_id=p_event_id AND c.admission_type='free_coupon')),
          'unused',pg_catalog.count(*) FILTER(WHERE NOT EXISTS(
              SELECT 1 FROM private.event_checkins c
               WHERE c.event_registration_id=r.id AND c.event_id=p_event_id AND c.admission_type='free_coupon')),
          'financial_value',0)
        FROM public.event_registrations r
        WHERE r.event_id=p_event_id AND r.is_free IS TRUE AND NULLIF(pg_catalog.btrim(r.coupon_number),'') IS NOT NULL),
      'paid_orders',(SELECT pg_catalog.jsonb_build_object(
          'total',pg_catalog.count(*),
          'member',pg_catalog.count(*) FILTER(WHERE o.buyer_user_id IS NOT NULL),
          'guest',pg_catalog.count(*) FILTER(WHERE o.buyer_user_id IS NULL),
          'pending',pg_catalog.count(*) FILTER(WHERE o.payment_status='PENDING'),
          'completed',pg_catalog.count(*) FILTER(WHERE o.payment_status='COMPLETED' AND o.ticket_status='ISSUED'),
          'completed_member',pg_catalog.count(*) FILTER(WHERE o.buyer_user_id IS NOT NULL AND o.payment_status='COMPLETED' AND o.ticket_status='ISSUED'),
          'completed_guest',pg_catalog.count(*) FILTER(WHERE o.buyer_user_id IS NULL AND o.payment_status='COMPLETED' AND o.ticket_status='ISSUED'),
          'failed',pg_catalog.count(*) FILTER(WHERE o.payment_status='FAILED'),
          'not_issued',pg_catalog.count(*) FILTER(WHERE o.ticket_status<>'ISSUED'))
        FROM public.event_ticket_orders o WHERE o.event_id=p_event_id),
      'completed_transactions_by_method_currency',(SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
          'payment_method',x.payment_method,'currency',x.currency,'transactions',x.tx_count,'amount',x.amount)
          ORDER BY x.payment_method,x.currency),'[]'::jsonb)
        FROM (SELECT t.payment_method,pg_catalog.upper(COALESCE(t.currency,'UGX')) currency,
                     pg_catalog.count(*) tx_count,pg_catalog.sum(t.amount) amount
                FROM public.transactions t JOIN public.event_ticket_orders o ON o.transaction_id=t.id
               WHERE o.event_id=p_event_id AND t.payment_type='event_ticket' AND t.status='COMPLETED'
               GROUP BY t.payment_method,pg_catalog.upper(COALESCE(t.currency,'UGX'))) x),
      'check_ins',pg_catalog.jsonb_build_object(
          'member_paid',(SELECT pg_catalog.count(*) FROM private.event_checkins c WHERE c.event_id=p_event_id AND c.admission_type='paid_ticket'),
          'free_coupon',(SELECT pg_catalog.count(*) FROM private.event_checkins c WHERE c.event_id=p_event_id AND c.admission_type='free_coupon'),
          'guest_paid',(SELECT pg_catalog.count(*) FROM private.event_ticket_guest_checkins c WHERE c.event_id=p_event_id)),
      'awaiting_manual_approval',(SELECT pg_catalog.count(*) FROM private.event_ticket_manual_payments mp WHERE mp.event_id=p_event_id AND mp.status='awaiting_approval'),
      'accounting_review',(SELECT pg_catalog.count(*) FROM public.accounting_source_events e
          JOIN public.transactions t ON t.id=e.source_transaction_id AND t.church_id=e.church_id
          JOIN public.event_ticket_orders o ON o.transaction_id=t.id
         WHERE o.event_id=p_event_id AND e.source_type IN ('pesapal_transaction','manual_event_ticket_payment') AND e.status='requires_review')
    );
END;
$function$;
REVOKE ALL ON FUNCTION public.get_event_ticket_admission_summary(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_event_ticket_admission_summary(uuid) TO authenticated;

COMMIT;
