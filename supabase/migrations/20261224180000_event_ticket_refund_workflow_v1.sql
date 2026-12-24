-- BelieversMeet Event Ticket Refund Workflow V1.
-- Scope: full refunds for completed Pesapal-paid member tickets only.
-- Guest/manual refunds and partial card refunds are intentionally excluded.
-- Depends on 20261224170000_event_ticket_provider_confirmation_persistence.sql.

BEGIN;

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Event ticket refund workflow must be installed by postgres.';
    END IF;

    IF to_regclass('public.event_ticket_orders') IS NULL
       OR to_regclass('public.transactions') IS NULL
       OR to_regclass('public.events') IS NULL
       OR to_regclass('public.event_registrations') IS NULL
       OR to_regclass('public.event_attendees') IS NULL
       OR to_regclass('private.event_checkins') IS NULL
       OR to_regclass('public.church_financial_roles') IS NULL
       OR to_regclass('public.church_financial_role_permissions') IS NULL
       OR to_regclass('public.accounting_source_events') IS NULL
       OR to_regclass('private.event_ticket_provider_confirmations') IS NULL THEN
        RAISE EXCEPTION 'Refund V1 prerequisites are missing. Apply the reviewed Event Ticket and private Pesapal confirmation foundations first.';
    END IF;

    IF to_regprocedure('public.has_church_financial_permission(uuid,text)') IS NULL
       OR to_regprocedure('public.assert_church_accounting_permission(uuid,text)') IS NULL
       OR to_regprocedure('public.event_ticket_get_provider_confirmation_code(uuid)') IS NULL THEN
        RAISE EXCEPTION 'Refund V1 authorization or private confirmation RPC prerequisites are missing.';
    END IF;

    IF to_regclass('private.event_ticket_refund_requests') IS NOT NULL
       OR to_regclass('private.event_ticket_refund_audit') IS NOT NULL
       OR to_regclass('private.event_ticket_refund_provider_events') IS NOT NULL
       OR to_regclass('private.event_ticket_refund_settlements') IS NOT NULL
       OR to_regprocedure('public.request_event_ticket_refund(uuid,text)') IS NOT NULL
       OR to_regprocedure('public.review_event_ticket_refund(uuid,text,text)') IS NOT NULL
       OR to_regprocedure('public.claim_event_ticket_refund_provider_submission(uuid)') IS NOT NULL
       OR to_regprocedure('public.record_event_ticket_refund_provider_result(uuid,text,text)') IS NOT NULL
       OR to_regprocedure('public.confirm_event_ticket_refund_settlement(uuid,numeric,text,text,timestamp with time zone,text)') IS NOT NULL
       OR to_regprocedure('public.resolve_event_ticket_refund_not_settled(uuid,text,text)') IS NOT NULL THEN
        RAISE EXCEPTION 'Refund V1 objects already exist; refusing to replace an existing refund workflow.';
    END IF;

    IF to_regprocedure('public.event_ticket_check_in(uuid,text)') IS NULL THEN
        RAISE EXCEPTION 'Refund V1 requires the secure event ticket check-in RPC.';
    END IF;

    IF (
        SELECT count(*)
          FROM information_schema.columns
         WHERE table_schema='public'
           AND table_name='event_ticket_orders'
           AND column_name IN ('id','church_id','event_id','buyer_user_id','transaction_id','amount','currency_code','currency_minor_unit_exponent','payment_status','ticket_status','ticket_revoked_at')
    ) <> 11 THEN
        RAISE EXCEPTION 'Refund V1 event-ticket order schema does not match the reviewed foundation.';
    END IF;
END;
$preflight$;

-- The current finance-role catalogue originally admitted accounting.* only.
-- Refund permissions use the already-established events.* namespace.
ALTER TABLE public.church_financial_role_permissions
    DROP CONSTRAINT IF EXISTS church_financial_role_permissions_key_chk;

ALTER TABLE public.church_financial_role_permissions
    ADD CONSTRAINT church_financial_role_permissions_key_chk
    CHECK (permission_key ~ '^(accounting|events)[.][a-z0-9_.]+$');

INSERT INTO public.church_financial_role_permissions(role_id,permission_key,permission_description)
SELECT role_row.id, permission.permission_key, permission.permission_description
  FROM public.church_financial_roles AS role_row
 CROSS JOIN (VALUES
    ('events.refunds.read','Read event ticket refund requests and settlement status.'),
    ('events.refunds.approve','Independently approve or reject event ticket refund requests.'),
    ('events.refunds.submit','Submit an internally approved Pesapal event ticket refund request.'),
    ('events.refunds.confirm','Record independently verified Pesapal refund settlement evidence.')
 ) AS permission(permission_key,permission_description)
 WHERE role_row.is_active IS TRUE
   AND (
        (permission.permission_key='events.refunds.read'
         AND role_row.role_code IN ('accountant','finance_administrator','financial_approver','financial_viewer','treasurer'))
        OR
        (permission.permission_key='events.refunds.approve'
         AND role_row.role_code IN ('finance_administrator','financial_approver','treasurer'))
        OR
        (permission.permission_key='events.refunds.submit'
         AND role_row.role_code IN ('finance_administrator','treasurer'))
        OR
        (permission.permission_key='events.refunds.confirm'
         AND role_row.role_code IN ('finance_administrator','treasurer'))
   )
ON CONFLICT(role_id,permission_key) DO NOTHING;

CREATE TABLE private.event_ticket_refund_requests (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    event_id uuid NOT NULL REFERENCES public.events(id) ON DELETE RESTRICT,
    order_id uuid NOT NULL UNIQUE REFERENCES public.event_ticket_orders(id) ON DELETE RESTRICT,
    transaction_id uuid NOT NULL UNIQUE REFERENCES public.transactions(id) ON DELETE RESTRICT,
    buyer_user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    requested_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    request_reason text NOT NULL,
    refund_amount numeric(20,4) NOT NULL,
    currency_code text NOT NULL,
    currency_minor_unit_exponent smallint NOT NULL,
    status text NOT NULL DEFAULT 'requested',
    reviewed_by uuid REFERENCES auth.users(id) ON DELETE RESTRICT,
    reviewed_at timestamptz,
    review_reason text,
    submitted_by uuid REFERENCES auth.users(id) ON DELETE RESTRICT,
    submission_started_at timestamptz,
    provider_status text,
    provider_message text,
    provider_response_at timestamptz,
    confirmed_by uuid REFERENCES auth.users(id) ON DELETE RESTRICT,
    confirmed_at timestamptz,
    ticket_used_before_refund boolean NOT NULL DEFAULT false,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT event_ticket_refund_request_reason_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(request_reason)) BETWEEN 10 AND 1000),
    CONSTRAINT event_ticket_refund_amount_chk
        CHECK (
            refund_amount > 0
            AND (refund_amount::text <> ALL (ARRAY['NaN','Infinity','-Infinity']))
            AND currency_code ~ '^[A-Z]{3}$'
            AND currency_minor_unit_exponent BETWEEN 0 AND 4
            AND refund_amount = pg_catalog.round(refund_amount,currency_minor_unit_exponent::integer)
        ),
    CONSTRAINT event_ticket_refund_status_chk
        CHECK (status IN (
            'requested',
            'approved',
            'rejected',
            'provider_submitting',
            'provider_accepted',
            'provider_rejected',
            'provider_outcome_unknown',
            'confirmed'
        )),
    CONSTRAINT event_ticket_refund_review_state_chk
        CHECK (
            (status NOT IN ('approved','rejected','provider_submitting','provider_accepted','provider_rejected','provider_outcome_unknown','confirmed')
             OR (reviewed_by IS NOT NULL AND reviewed_at IS NOT NULL AND review_reason IS NOT NULL))
        ),
    CONSTRAINT event_ticket_refund_submission_state_chk
        CHECK (
            (status NOT IN ('provider_submitting','provider_accepted','provider_rejected','provider_outcome_unknown','confirmed')
             OR (submitted_by IS NOT NULL AND submission_started_at IS NOT NULL))
        ),
    CONSTRAINT event_ticket_refund_confirmation_state_chk
        CHECK (
            (status <> 'confirmed')
            OR (confirmed_by IS NOT NULL AND confirmed_at IS NOT NULL)
        ),
    CONSTRAINT event_ticket_refund_provider_message_chk
        CHECK (provider_message IS NULL OR pg_catalog.length(provider_message) <= 500)
);

CREATE INDEX event_ticket_refund_requests_church_status_idx
    ON private.event_ticket_refund_requests(church_id,status,created_at DESC);
CREATE INDEX event_ticket_refund_requests_buyer_idx
    ON private.event_ticket_refund_requests(buyer_user_id,created_at DESC);

CREATE TABLE private.event_ticket_refund_audit (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    refund_request_id uuid NOT NULL REFERENCES private.event_ticket_refund_requests(id) ON DELETE RESTRICT,
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    actor_user_id uuid REFERENCES auth.users(id) ON DELETE RESTRICT,
    action text NOT NULL,
    reason text,
    metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT event_ticket_refund_audit_action_chk
        CHECK (action IN (
            'request_created',
            'approved',
            'rejected',
            'provider_submission_started',
            'provider_request_accepted',
            'provider_request_rejected',
            'provider_outcome_unknown',
            'settlement_confirmed'
        )),
    CONSTRAINT event_ticket_refund_audit_reason_chk
        CHECK (reason IS NULL OR pg_catalog.length(reason) <= 1000),
    CONSTRAINT event_ticket_refund_audit_metadata_chk
        CHECK (pg_catalog.jsonb_typeof(metadata)='object')
);

CREATE INDEX event_ticket_refund_audit_request_idx
    ON private.event_ticket_refund_audit(refund_request_id,created_at);

CREATE TABLE private.event_ticket_refund_settlements (
    refund_request_id uuid PRIMARY KEY
        REFERENCES private.event_ticket_refund_requests(id) ON DELETE RESTRICT,
    church_id uuid NOT NULL REFERENCES public.churches(id) ON DELETE RESTRICT,
    transaction_id uuid NOT NULL UNIQUE REFERENCES public.transactions(id) ON DELETE RESTRICT,
    settled_by uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    amount numeric(20,4) NOT NULL,
    currency_code text NOT NULL,
    settled_at timestamptz NOT NULL,
    settlement_reference text NOT NULL,
    evidence_note text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT event_ticket_refund_settlement_amount_chk
        CHECK (amount > 0 AND (amount::text <> ALL (ARRAY['NaN','Infinity','-Infinity']))),
    CONSTRAINT event_ticket_refund_settlement_currency_chk
        CHECK (currency_code ~ '^[A-Z]{3}    CONSTRAINT event_ticket_refund_settlement_reference_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(settlement_reference)) BETWEEN 4 AND 200),
    CONSTRAINT event_ticket_refund_settlement_evidence_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(evidence_note)) BETWEEN 10 AND 1000)
);

CREATE TABLE private.event_ticket_refund_provider_events (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    refund_request_id uuid NOT NULL REFERENCES private.event_ticket_refund_requests(id) ON DELETE RESTRICT,
    transaction_id uuid NOT NULL REFERENCES public.transactions(id) ON DELETE RESTRICT,
    actor_user_id uuid REFERENCES auth.users(id) ON DELETE RESTRICT,
    event_type text NOT NULL,
    provider_status text,
    provider_message text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT event_ticket_refund_provider_event_type_chk
        CHECK (event_type IN (
            'submission_started',
            'provider_accepted',
            'provider_rejected',
            'provider_outcome_unknown'
        )),
    CONSTRAINT event_ticket_refund_provider_event_message_chk
        CHECK (provider_message IS NULL OR pg_catalog.length(provider_message) <= 500)
);

CREATE UNIQUE INDEX event_ticket_refund_provider_one_attempt_uidx
    ON private.event_ticket_refund_provider_events(transaction_id)
    WHERE event_type='submission_started';
CREATE INDEX event_ticket_refund_provider_events_request_idx
    ON private.event_ticket_refund_provider_events(refund_request_id,created_at);

ALTER TABLE private.event_ticket_refund_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_requests FORCE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_audit FORCE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_settlements ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_settlements FORCE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_provider_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_provider_events FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE private.event_ticket_refund_requests FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON TABLE private.event_ticket_refund_audit FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON TABLE private.event_ticket_refund_settlements FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON TABLE private.event_ticket_refund_provider_events FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION private.prevent_event_ticket_refund_audit_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Event ticket refund audit evidence is append-only.'
        USING ERRCODE='55000';
END;
$function$;

ALTER FUNCTION private.prevent_event_ticket_refund_audit_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.prevent_event_ticket_refund_audit_mutation()
    FROM PUBLIC,anon,authenticated,service_role;

CREATE TRIGGER event_ticket_refund_audit_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_refund_audit
FOR EACH ROW EXECUTE FUNCTION private.prevent_event_ticket_refund_audit_mutation();

CREATE TRIGGER event_ticket_refund_settlements_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_refund_settlements
FOR EACH ROW EXECUTE FUNCTION private.prevent_event_ticket_refund_audit_mutation();

CREATE TRIGGER event_ticket_refund_provider_events_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_refund_provider_events
FOR EACH ROW EXECUTE FUNCTION private.prevent_event_ticket_refund_audit_mutation();

-- Prevent admission once a refund has been requested and until it is rejected
-- or the confirmed refund revokes the ticket. The order lock serializes this
-- guard against a concurrent buyer request.
-- Serialize admission against refund requests by locking the paid order before checking refund state.
CREATE OR REPLACE FUNCTION public.event_ticket_check_in(
    p_event_id uuid,
    p_ticket_reference text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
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
         FOR UPDATE OF o, t;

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

        IF EXISTS (
            SELECT 1
              FROM private.event_ticket_refund_requests AS refund
             WHERE refund.order_id=v_order.id
               AND refund.status IN (
                    'requested','approved','provider_submitting',
                    'provider_accepted','provider_outcome_unknown'
               )
        ) THEN
            RAISE EXCEPTION 'This ticket has an active refund request and cannot be checked in while the request is being resolved.'
                USING ERRCODE='55000';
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
$function$;
ALTER FUNCTION public.event_ticket_check_in(uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_check_in(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.event_ticket_check_in(uuid,text) TO authenticated;

-- A buyer can request a full refund only for their own completed Pesapal member ticket.
-- Guest/manual tickets are deliberately excluded from this V1.
CREATE FUNCTION public.request_event_ticket_refund(p_order_id uuid,p_reason text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_order record;
    v_request_id uuid;
    v_reason text := pg_catalog.btrim(COALESCE(p_reason,''));
BEGIN
    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'Sign in to request a ticket refund.' USING ERRCODE='42501';
    END IF;

    IF p_order_id IS NULL OR pg_catalog.length(v_reason) NOT BETWEEN 10 AND 1000 THEN
        RAISE EXCEPTION 'A valid ticket and a refund reason of at least 10 characters are required.' USING ERRCODE='22023';
    END IF;

    SELECT
        ticket_order.id AS order_id,
        ticket_order.church_id,
        ticket_order.event_id,
        ticket_order.buyer_user_id,
        ticket_order.transaction_id,
        ticket_order.merchant_reference,
        ticket_order.amount,
        ticket_order.currency_code,
        ticket_order.currency_minor_unit_exponent,
        ticket_order.payment_status,
        ticket_order.ticket_status,
        transaction.id AS tx_id,
        transaction.user_id,
        transaction.payment_type,
        pg_catalog.lower(COALESCE(transaction.payment_method,'')) AS payment_method,
        transaction.status AS transaction_status,
        transaction.merchant_reference AS transaction_reference,
        transaction.amount AS transaction_amount,
        pg_catalog.upper(COALESCE(transaction.currency,'')) AS transaction_currency,
        event_row.church_id AS event_church_id,
        event_row.event_date
    INTO v_order
    FROM public.event_ticket_orders AS ticket_order
    JOIN public.transactions AS transaction
      ON transaction.id=ticket_order.transaction_id
    JOIN public.events AS event_row
      ON event_row.id=ticket_order.event_id
    WHERE ticket_order.id=p_order_id
    FOR UPDATE OF ticket_order,transaction;

    IF NOT FOUND
       OR v_order.buyer_user_id IS DISTINCT FROM v_actor
       OR v_order.user_id IS DISTINCT FROM v_actor
       OR v_order.church_id IS DISTINCT FROM v_order.event_church_id
       OR v_order.payment_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.ticket_status IS DISTINCT FROM 'ISSUED'
       OR v_order.transaction_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.payment_type IS DISTINCT FROM 'event_ticket'
       OR v_order.payment_method IS DISTINCT FROM 'pesapal'
       OR v_order.merchant_reference IS DISTINCT FROM v_order.transaction_reference
       OR v_order.amount IS DISTINCT FROM v_order.transaction_amount
       OR v_order.currency_code IS DISTINCT FROM v_order.transaction_currency
       OR v_order.event_date <= pg_catalog.clock_timestamp()
       OR NOT EXISTS (
            SELECT 1
              FROM public.profiles AS buyer_profile
             WHERE buyer_profile.id=v_actor
               AND buyer_profile.church_id=v_order.church_id
               AND buyer_profile.status='active'
               AND buyer_profile.is_blocked IS FALSE
       )
       OR v_order.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}
        RAISE EXCEPTION 'Only your own unused completed Pesapal member ticket at an upcoming event can be submitted for refund.'
            USING ERRCODE='42501';
    END IF;

    IF EXISTS (
        SELECT 1 FROM private.event_checkins AS checkin
         WHERE checkin.event_ticket_order_id=v_order.order_id
    ) THEN
        RAISE EXCEPTION 'A ticket that has already been checked in is not eligible for a refund request.'
            USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM private.event_ticket_provider_confirmations AS confirmation
         WHERE confirmation.transaction_id=v_order.tx_id
           AND confirmation.order_id=v_order.order_id
           AND confirmation.merchant_reference=v_order.merchant_reference
    ) THEN
        RAISE EXCEPTION 'The Pesapal confirmation reference is not available for this payment. Contact Finance for provider verification.'
            USING ERRCODE='55000';
    END IF;

    INSERT INTO private.event_ticket_refund_requests(
        church_id,event_id,order_id,transaction_id,buyer_user_id,requested_by,
        request_reason,refund_amount,currency_code,currency_minor_unit_exponent,status
    )
    VALUES(
        v_order.church_id,v_order.event_id,v_order.order_id,v_order.tx_id,
        v_actor,v_actor,v_reason,v_order.amount,v_order.currency_code,
        v_order.currency_minor_unit_exponent,'requested'
    )
    RETURNING id INTO v_request_id;

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,actor_user_id,action,reason,metadata
    )
    VALUES(
        v_request_id,v_order.church_id,v_actor,'request_created',v_reason,
        pg_catalog.jsonb_build_object(
            'order_id',v_order.order_id,
            'transaction_id',v_order.tx_id,
            'refund_amount',v_order.amount,
            'currency_code',v_order.currency_code,
            'refund_policy','full_refund_only_v1'
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request_id,
        'status','requested',
        'amount',v_order.amount,
        'currency_code',v_order.currency_code
    );
END;
$function$;

ALTER FUNCTION public.request_event_ticket_refund(uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.request_event_ticket_refund(uuid,text) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.request_event_ticket_refund(uuid,text) TO authenticated;

CREATE FUNCTION public.review_event_ticket_refund(
    p_refund_request_id uuid,
    p_decision text,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request record;
    v_decision text := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_decision,'')));
    v_reason text := pg_catalog.btrim(COALESCE(p_reason,''));
    v_next_status text;
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE='42501';
    END IF;

    IF v_decision NOT IN ('approve','reject')
       OR pg_catalog.length(v_reason) NOT BETWEEN 5 AND 1000 THEN
        RAISE EXCEPTION 'Choose approve or reject and provide a reason of at least 5 characters.' USING ERRCODE='22023';
    END IF;

    SELECT *
      INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_request.church_id,'events.refunds.approve');

    IF v_actor=v_request.requested_by THEN
        RAISE EXCEPTION 'The refund requester cannot approve or reject their own request.' USING ERRCODE='42501';
    END IF;

    IF v_request.status IS DISTINCT FROM 'requested' THEN
        RAISE EXCEPTION 'Only a newly requested refund can be approved or rejected.' USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.events AS event_row
         WHERE event_row.id=v_request.event_id
           AND event_row.event_date > pg_catalog.clock_timestamp()
    ) THEN
        RAISE EXCEPTION 'Refund approval is available only before the event starts.' USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.event_ticket_orders AS ticket_order
          JOIN public.transactions AS transaction
            ON transaction.id=ticket_order.transaction_id
         WHERE ticket_order.id=v_request.order_id
           AND ticket_order.payment_status='COMPLETED'
           AND ticket_order.ticket_status='ISSUED'
           AND transaction.status='COMPLETED'
           AND transaction.payment_type='event_ticket'
           AND pg_catalog.lower(COALESCE(transaction.payment_method,''))='pesapal'
    ) THEN
        RAISE EXCEPTION 'The original paid ticket is no longer eligible for a refund submission.' USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM private.event_checkins AS checkin
         WHERE checkin.event_ticket_order_id=v_request.order_id
    ) THEN
        RAISE EXCEPTION 'The ticket was checked in after the request; Finance must review it before approval.' USING ERRCODE='55000';
    END IF;

    v_next_status := CASE WHEN v_decision='approve' THEN 'approved' ELSE 'rejected' END;

    UPDATE private.event_ticket_refund_requests
       SET status=v_next_status,
           reviewed_by=v_actor,
           reviewed_at=pg_catalog.clock_timestamp(),
           review_reason=v_reason,
           updated_at=pg_catalog.clock_timestamp()
     WHERE id=p_refund_request_id;

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,actor_user_id,action,reason
    )
    VALUES(
        p_refund_request_id,v_request.church_id,v_actor,
        CASE WHEN v_decision='approve' THEN 'approved' ELSE 'rejected' END,
        v_reason
    );

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',p_refund_request_id,
        'status',v_next_status
    );
END;
$function$;

ALTER FUNCTION public.review_event_ticket_refund(uuid,text,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.review_event_ticket_refund(uuid,text,text) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.review_event_ticket_refund(uuid,text,text) TO authenticated;

CREATE FUNCTION public.get_event_ticket_refund_submission_context(p_refund_request_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request record;
    v_actor_name text;
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE='42501';
    END IF;

    SELECT *
      INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_request.church_id,'events.refunds.submit');

    IF v_request.status IS DISTINCT FROM 'approved'
       OR v_actor IN (v_request.requested_by,v_request.reviewed_by) THEN
        RAISE EXCEPTION 'A different authorized Finance operator must submit an approved refund.' USING ERRCODE='42501';
    END IF;

    SELECT pg_catalog.left(pg_catalog.btrim(COALESCE(profile.full_name,'')),80)
      INTO v_actor_name
      FROM public.profiles AS profile
     WHERE profile.id=v_actor
       AND profile.church_id=v_request.church_id
       AND profile.status='active'
       AND profile.is_blocked IS FALSE;

    IF v_actor_name IS NULL OR v_actor_name='' THEN
        RAISE EXCEPTION 'The authorized Finance operator profile is unavailable.' USING ERRCODE='42501';
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request.id,
        'church_id',v_request.church_id,
        'transaction_id',v_request.transaction_id,
        'amount',v_request.refund_amount,
        'currency_code',v_request.currency_code,
        'currency_minor_unit_exponent',v_request.currency_minor_unit_exponent,
        'request_reason',v_request.request_reason,
        'username',v_actor_name
    );
END;
$function$;

ALTER FUNCTION public.get_event_ticket_refund_submission_context(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_event_ticket_refund_submission_context(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_event_ticket_refund_submission_context(uuid) TO authenticated;

CREATE FUNCTION public.claim_event_ticket_refund_provider_submission(p_refund_request_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request record;
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE='42501';
    END IF;

    SELECT *
      INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_request.church_id,'events.refunds.submit');

    IF v_actor IN (v_request.requested_by,v_request.reviewed_by) THEN
        RAISE EXCEPTION 'The refund requester and reviewer cannot submit the provider refund.' USING ERRCODE='42501';
    END IF;

    IF v_request.status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'Only an internally approved refund can be submitted to Pesapal.' USING ERRCODE='55000';
    END IF;

    -- Lock the original ticket and payment while the one-time claim is made.
    -- This serializes the claim with a concurrent provider reversal or ticket change.
    PERFORM 1
      FROM public.event_ticket_orders AS ticket_order
      JOIN public.transactions AS transaction
        ON transaction.id=ticket_order.transaction_id
     WHERE ticket_order.id=v_request.order_id
       AND ticket_order.transaction_id=v_request.transaction_id
     FOR UPDATE OF ticket_order,transaction;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The original ticket or payment record no longer exists.' USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.event_ticket_orders AS ticket_order
          JOIN public.transactions AS transaction
            ON transaction.id=ticket_order.transaction_id
         WHERE ticket_order.id=v_request.order_id
           AND ticket_order.transaction_id=v_request.transaction_id
           AND ticket_order.church_id=v_request.church_id
           AND ticket_order.buyer_user_id=v_request.buyer_user_id
           AND ticket_order.amount=v_request.refund_amount
           AND ticket_order.currency_code=v_request.currency_code
           AND ticket_order.payment_status='COMPLETED'
           AND ticket_order.ticket_status='ISSUED'
           AND transaction.id=v_request.transaction_id
           AND transaction.church_id=v_request.church_id
           AND transaction.user_id=v_request.buyer_user_id
           AND transaction.amount=v_request.refund_amount
           AND pg_catalog.upper(COALESCE(transaction.currency,''))=v_request.currency_code
           AND transaction.status='COMPLETED'
           AND transaction.payment_type='event_ticket'
           AND pg_catalog.lower(COALESCE(transaction.payment_method,''))='pesapal'
           AND transaction.merchant_reference=ticket_order.merchant_reference
           AND EXISTS (
                SELECT 1 FROM public.events AS event_row
                 WHERE event_row.id=ticket_order.event_id
                   AND event_row.event_date > pg_catalog.clock_timestamp()
           )
    ) THEN
        RAISE EXCEPTION 'The original completed Pesapal payment or issued ticket changed; refund submission is blocked.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM private.event_checkins AS checkin
         WHERE checkin.event_ticket_order_id=v_request.order_id
    ) THEN
        RAISE EXCEPTION 'A checked-in ticket cannot be submitted for refund.' USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM private.event_ticket_provider_confirmations AS confirmation
         WHERE confirmation.transaction_id=v_request.transaction_id
           AND confirmation.order_id=v_request.order_id
    ) THEN
        RAISE EXCEPTION 'The private Pesapal confirmation reference is unavailable; do not submit a refund.' USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM private.event_ticket_refund_provider_events AS provider_event
         WHERE provider_event.transaction_id=v_request.transaction_id
           AND provider_event.event_type='submission_started'
    ) THEN
        RAISE EXCEPTION 'A provider refund request has already been attempted for this payment. Reconcile it manually; do not resubmit.' USING ERRCODE='55000';
    END IF;

    UPDATE private.event_ticket_refund_requests
       SET status='provider_submitting',
           submitted_by=v_actor,
           submission_started_at=pg_catalog.clock_timestamp(),
           updated_at=pg_catalog.clock_timestamp()
     WHERE id=p_refund_request_id;

    INSERT INTO private.event_ticket_refund_provider_events(
        refund_request_id,transaction_id,actor_user_id,event_type
    )
    VALUES(p_refund_request_id,v_request.transaction_id,v_actor,'submission_started');

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,actor_user_id,action
    )
    VALUES(p_refund_request_id,v_request.church_id,v_actor,'provider_submission_started');

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request.id,
        'church_id',v_request.church_id,
        'transaction_id',v_request.transaction_id,
        'amount',v_request.refund_amount,
        'currency_code',v_request.currency_code,
        'currency_minor_unit_exponent',v_request.currency_minor_unit_exponent,
        'request_reason',v_request.request_reason
    );
END;
$function$;

ALTER FUNCTION public.claim_event_ticket_refund_provider_submission(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.claim_event_ticket_refund_provider_submission(uuid) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.claim_event_ticket_refund_provider_submission(uuid) TO authenticated;

CREATE FUNCTION public.record_event_ticket_refund_provider_result(
    p_refund_request_id uuid,
    p_provider_status text,
    p_provider_message text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_role text := COALESCE(auth.role(),pg_catalog.current_setting('request.jwt.claim.role',TRUE),'');
    v_request record;
    v_status text := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_provider_status,'')));
    v_message text := pg_catalog.left(pg_catalog.btrim(COALESCE(p_provider_message,'')),500);
    v_action text;
    v_provider_event_type text;
BEGIN
    IF v_role IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Only the trusted server refund integration may record Pesapal responses.' USING ERRCODE='42501';
    END IF;

    IF p_refund_request_id IS NULL OR v_status NOT IN ('accepted','rejected','unknown') THEN
        RAISE EXCEPTION 'A valid refund request and provider result are required.' USING ERRCODE='22023';
    END IF;

    SELECT * INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id
     FOR UPDATE;

    IF NOT FOUND OR v_request.status IS DISTINCT FROM 'provider_submitting' THEN
        RAISE EXCEPTION 'The refund request is not awaiting its first provider response.' USING ERRCODE='55000';
    END IF;

    UPDATE private.event_ticket_refund_requests
       SET status=CASE v_status
            WHEN 'accepted' THEN 'provider_accepted'
            WHEN 'rejected' THEN 'provider_rejected'
            ELSE 'provider_outcome_unknown'
       END,
       provider_status=v_status,
       provider_message=NULLIF(v_message,''),
       provider_response_at=pg_catalog.clock_timestamp(),
       updated_at=pg_catalog.clock_timestamp()
     WHERE id=p_refund_request_id;

    v_action := CASE v_status
        WHEN 'accepted' THEN 'provider_request_accepted'
        WHEN 'rejected' THEN 'provider_request_rejected'
        ELSE 'provider_outcome_unknown'
    END;
    v_provider_event_type := CASE v_status
        WHEN 'accepted' THEN 'provider_accepted'
        WHEN 'rejected' THEN 'provider_rejected'
        ELSE 'provider_outcome_unknown'
    END;

    INSERT INTO private.event_ticket_refund_provider_events(
        refund_request_id,transaction_id,event_type,provider_status,provider_message
    )
    VALUES(
        v_request.id,v_request.transaction_id,v_provider_event_type,v_status,NULLIF(v_message,'')
    );

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,action,reason
    )
    VALUES(
        v_request.id,v_request.church_id,v_action,NULLIF(v_message,'')
    );

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request.id,
        'status',CASE v_status
            WHEN 'accepted' THEN 'provider_accepted'
            WHEN 'rejected' THEN 'provider_rejected'
            ELSE 'provider_outcome_unknown'
        END
    );
END;
$function$;

ALTER FUNCTION public.record_event_ticket_refund_provider_result(uuid,text,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.record_event_ticket_refund_provider_result(uuid,text,text)
    FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.record_event_ticket_refund_provider_result(uuid,text,text)
    TO service_role;

CREATE FUNCTION public.confirm_event_ticket_refund_settlement(
    p_refund_request_id uuid,
    p_confirmed_amount numeric,
    p_confirmed_currency text,
    p_settlement_reference text,
    p_settled_at timestamptz,
    p_evidence_note text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request record;
    v_order record;
    v_ticket_used boolean;
    v_reference text := pg_catalog.btrim(COALESCE(p_settlement_reference,''));
    v_currency text := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_confirmed_currency,'')));
    v_note text := pg_catalog.btrim(COALESCE(p_evidence_note,''));
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE='42501';
    END IF;

    IF p_confirmed_amount IS NULL
       OR (p_confirmed_amount::text = ANY (ARRAY['NaN','Infinity','-Infinity']))
       OR pg_catalog.length(v_currency)<>3
       OR v_currency !~ '^[A-Z]{3}$'
       OR pg_catalog.length(v_reference) NOT BETWEEN 4 AND 200
       OR p_settled_at IS NULL
       OR p_settled_at > pg_catalog.clock_timestamp()
       OR pg_catalog.length(v_note) NOT BETWEEN 10 AND 1000 THEN
        RAISE EXCEPTION 'The actual settled amount, original currency, settlement reference, date and evidence note are required.'
            USING ERRCODE='22023';
    END IF;

    SELECT *
      INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_request.church_id,'events.refunds.confirm');

    IF v_request.status NOT IN ('provider_accepted','provider_outcome_unknown')
       OR v_actor IN (v_request.requested_by,v_request.reviewed_by,v_request.submitted_by) THEN
        RAISE EXCEPTION 'Only a different Finance operator may confirm a provider refund that has settlement evidence.' USING ERRCODE='42501';
    END IF;

    SELECT
        ticket_order.id,
        ticket_order.church_id,
        ticket_order.event_id,
        ticket_order.buyer_user_id,
        ticket_order.amount,
        ticket_order.currency_code,
        ticket_order.currency_minor_unit_exponent,
        ticket_order.payment_status,
        ticket_order.ticket_status,
        transaction.id AS transaction_id,
        transaction.user_id AS transaction_user_id,
        transaction.church_id AS transaction_church_id,
        transaction.amount AS transaction_amount,
        pg_catalog.upper(COALESCE(transaction.currency,'')) AS transaction_currency,
        transaction.status AS transaction_status,
        transaction.payment_type,
        pg_catalog.lower(COALESCE(transaction.payment_method,'')) AS transaction_method,
        transaction.merchant_reference
      INTO v_order
      FROM public.event_ticket_orders AS ticket_order
      JOIN public.transactions AS transaction
        ON transaction.id=ticket_order.transaction_id
     WHERE ticket_order.id=v_request.order_id
       AND ticket_order.transaction_id=v_request.transaction_id
     FOR UPDATE OF ticket_order,transaction;

    IF NOT FOUND
       OR v_order.church_id IS DISTINCT FROM v_request.church_id
       OR v_order.buyer_user_id IS DISTINCT FROM v_request.buyer_user_id
       OR v_order.amount IS DISTINCT FROM v_request.refund_amount
       OR v_order.currency_code IS DISTINCT FROM v_request.currency_code
       OR v_order.payment_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.ticket_status IS DISTINCT FROM 'ISSUED'
       OR v_order.transaction_id IS DISTINCT FROM v_request.transaction_id
       OR v_order.transaction_church_id IS DISTINCT FROM v_request.church_id
       OR v_order.transaction_user_id IS DISTINCT FROM v_request.buyer_user_id
       OR v_order.transaction_amount IS DISTINCT FROM v_request.refund_amount
       OR v_order.transaction_currency IS DISTINCT FROM v_request.currency_code
       OR v_order.transaction_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.payment_type IS DISTINCT FROM 'event_ticket'
       OR v_order.transaction_method IS DISTINCT FROM 'pesapal'
       OR v_order.merchant_reference IS DISTINCT FROM v_request.transaction_id::text
          AND v_order.merchant_reference IS DISTINCT FROM (
              SELECT transaction.merchant_reference
                FROM public.transactions AS transaction
               WHERE transaction.id=v_request.transaction_id
          ) THEN
        RAISE EXCEPTION 'The original paid ticket or payment changed state; settlement must be reconciled manually.'
            USING ERRCODE='55000';
    END IF;

    IF p_confirmed_amount IS DISTINCT FROM v_request.refund_amount
       OR v_currency IS DISTINCT FROM v_request.currency_code
       OR p_confirmed_amount <> pg_catalog.round(p_confirmed_amount,v_request.currency_minor_unit_exponent::integer) THEN
        RAISE EXCEPTION 'The merchant-confirmed refund amount and currency must exactly match the original full ticket payment.'
            USING ERRCODE='23514';
    END IF;

    SELECT EXISTS (
        SELECT 1 FROM private.event_checkins AS checkin
         WHERE checkin.event_ticket_order_id=v_request.order_id
    ) INTO v_ticket_used;

    INSERT INTO private.event_ticket_refund_settlements(
        refund_request_id,church_id,transaction_id,settled_by,
        amount,currency_code,settled_at,settlement_reference,evidence_note
    )
    VALUES(
        v_request.id,v_request.church_id,v_request.transaction_id,v_actor,
        p_confirmed_amount,v_currency,p_settled_at,v_reference,v_note
    );

    UPDATE private.event_ticket_refund_requests
       SET status='confirmed',
           confirmed_by=v_actor,
           confirmed_at=pg_catalog.clock_timestamp(),
           ticket_used_before_refund=v_ticket_used,
           updated_at=pg_catalog.clock_timestamp()
     WHERE id=v_request.id;

    -- Preserve the original transaction as the immutable record of the amount paid.
    -- Only the ticket-order projection changes after independent settlement evidence.
    UPDATE public.event_ticket_orders
       SET payment_status='REFUNDED',
           ticket_status='REVOKED',
           ticket_revoked_at=COALESCE(ticket_revoked_at,pg_catalog.clock_timestamp()),
           fulfillment_error=CASE WHEN v_ticket_used
               THEN 'Refund confirmed after ticket check-in; attendance and accounting require Finance review.'
               ELSE NULL END
     WHERE id=v_request.order_id;

    -- Keep the registration row as admission history. The refunded order state
    -- prevents future check-in, and the attendee projection is marked revoked.
    UPDATE public.event_attendees
       SET status='revoked',
           updated_at=pg_catalog.clock_timestamp()
     WHERE event_ticket_order_id=v_request.order_id;

    INSERT INTO public.accounting_source_events(
        church_id,source_type,source_transaction_id,event_type,source_event_at,
        status,source_reference,source_amount,source_currency,functional_currency,
        exchange_rate,functional_amount,source_currency_minor_unit_exponent,error_message
    )
    SELECT
        v_request.church_id,'pesapal_transaction',v_request.transaction_id,
        'ticket_refund_confirmed',p_settled_at,'requires_review',
        pg_catalog.left(v_order.merchant_reference || ':REFUND',200),
        v_request.refund_amount,v_request.currency_code,NULL,NULL,NULL,
        v_request.currency_minor_unit_exponent,
        CASE WHEN v_ticket_used
             THEN 'Refund settlement confirmed after ticket check-in; verify admission and prepare the appropriate reversing journal.'
             ELSE 'Pesapal refund settlement confirmed; create/review the related accounting reversal separately.' END
    ON CONFLICT(church_id,source_type,source_transaction_id,event_type) DO NOTHING;

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,actor_user_id,action,reason,metadata
    )
    VALUES(
        v_request.id,v_request.church_id,v_actor,'settlement_confirmed',v_note,
        pg_catalog.jsonb_build_object(
            'settlement_reference',v_reference,
            'settled_at',p_settled_at,
            'confirmed_amount',p_confirmed_amount,
            'confirmed_currency',v_currency,
            'ticket_used_before_refund',v_ticket_used,
            'accounting_status','requires_review'
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request.id,
        'status','confirmed',
        'ticket_status','REVOKED',
        'ticket_used_before_refund',v_ticket_used,
        'accounting_status','requires_review'
    );
END;
$function$;

ALTER FUNCTION public.confirm_event_ticket_refund_settlement(uuid,numeric,text,text,text with time zone,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.confirm_event_ticket_refund_settlement(uuid,numeric,text,text,timestamp with time zone,text)
    FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.confirm_event_ticket_refund_settlement(uuid,numeric,text,text,timestamp with time zone,text)
    TO authenticated;

CREATE FUNCTION public.resolve_event_ticket_refund_not_settled(
    p_refund_request_id uuid,
    p_reconciliation_reference text,
    p_evidence_note text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request record;
    v_reference text := pg_catalog.btrim(COALESCE(p_reconciliation_reference,''));
    v_note text := pg_catalog.btrim(COALESCE(p_evidence_note,''));
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE='42501';
    END IF;

    IF pg_catalog.length(v_reference) NOT BETWEEN 4 AND 200
       OR pg_catalog.length(v_note) NOT BETWEEN 10 AND 1000 THEN
        RAISE EXCEPTION 'A merchant reconciliation reference and evidence note are required.' USING ERRCODE='22023';
    END IF;

    SELECT *
      INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_request.church_id,'events.refunds.confirm');

    IF v_request.status NOT IN ('provider_accepted','provider_outcome_unknown')
       OR v_actor IN (v_request.requested_by,v_request.reviewed_by,v_request.submitted_by) THEN
        RAISE EXCEPTION 'A different Finance confirmer must reconcile an accepted/unknown provider attempt.' USING ERRCODE='42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.event_ticket_orders AS ticket_order
          JOIN public.transactions AS transaction
            ON transaction.id=ticket_order.transaction_id
         WHERE ticket_order.id=v_request.order_id
           AND ticket_order.transaction_id=v_request.transaction_id
           AND ticket_order.payment_status='COMPLETED'
           AND ticket_order.ticket_status='ISSUED'
           AND transaction.status='COMPLETED'
           AND transaction.payment_type='event_ticket'
           AND pg_catalog.lower(COALESCE(transaction.payment_method,''))='pesapal'
    ) THEN
        RAISE EXCEPTION 'The original ticket/payment changed state. Finance must investigate rather than release the admission hold.' USING ERRCODE='55000';
    END IF;

    UPDATE private.event_ticket_refund_requests
       SET status='provider_rejected',
           provider_status='merchant_confirmed_not_refunded',
           provider_message=pg_catalog.left(v_reference || ': ' || v_note,500),
           provider_response_at=pg_catalog.clock_timestamp(),
           updated_at=pg_catalog.clock_timestamp()
     WHERE id=v_request.id;

    INSERT INTO private.event_ticket_refund_provider_events(
        refund_request_id,transaction_id,actor_user_id,event_type,provider_status,provider_message
    )
    VALUES(
        v_request.id,v_request.transaction_id,v_actor,
        'provider_rejected','merchant_confirmed_not_refunded',
        pg_catalog.left(v_reference || ': ' || v_note,500)
    );

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,actor_user_id,action,reason,metadata
    )
    VALUES(
        v_request.id,v_request.church_id,v_actor,'provider_request_rejected',v_note,
        pg_catalog.jsonb_build_object(
            'reconciliation_reference',v_reference,
            'resolution','merchant_confirmed_not_refunded',
            'provider_attempt_preserved',true,
            'resubmission_allowed',false
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request.id,
        'status','provider_rejected',
        'ticket_status','ISSUED',
        'resubmission_allowed',false
    );
END;
$function$;

ALTER FUNCTION public.resolve_event_ticket_refund_not_settled(uuid,text,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.resolve_event_ticket_refund_not_settled(uuid,text,text)
    FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.resolve_event_ticket_refund_not_settled(uuid,text,text)
    TO authenticated;

CREATE FUNCTION public.list_my_event_ticket_refunds()
RETURNS TABLE(
    refund_request_id uuid,
    order_id uuid,
    event_id uuid,
    request_reason text,
    refund_amount numeric,
    currency_code text,
    status text,
    requested_at timestamptz,
    confirmed_at timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT refund.id,refund.order_id,refund.event_id,refund.request_reason,
           refund.refund_amount,refund.currency_code,refund.status,
           refund.created_at,refund.confirmed_at
      FROM private.event_ticket_refund_requests AS refund
     WHERE refund.requested_by=auth.uid()
     ORDER BY refund.created_at DESC,refund.id DESC
     LIMIT 100;
$function$;

ALTER FUNCTION public.list_my_event_ticket_refunds() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.list_my_event_ticket_refunds() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.list_my_event_ticket_refunds() TO authenticated;

CREATE FUNCTION public.list_event_ticket_refunds(p_event_id uuid,p_status text DEFAULT NULL)
RETURNS TABLE(
    refund_request_id uuid,
    order_id uuid,
    event_id uuid,
    buyer_user_id uuid,
    buyer_name text,
    request_reason text,
    refund_amount numeric,
    currency_code text,
    status text,
    requested_at timestamptz,
    reviewed_at timestamptz,
    provider_response_at timestamptz,
    confirmed_at timestamptz,
    ticket_used_before_refund boolean
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
BEGIN
    IF auth.uid() IS NULL OR p_event_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and an event are required.' USING ERRCODE='42501';
    END IF;

    SELECT event_row.church_id INTO v_church_id
      FROM public.events AS event_row
     WHERE event_row.id=p_event_id;

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'Event not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_church_id,'events.refunds.read');

    RETURN QUERY
    SELECT refund.id,refund.order_id,refund.event_id,refund.buyer_user_id,
           COALESCE(NULLIF(profile.full_name,''),'Member'),
           refund.request_reason,refund.refund_amount,refund.currency_code,
           refund.status,refund.created_at,refund.reviewed_at,
           refund.provider_response_at,refund.confirmed_at,refund.ticket_used_before_refund
      FROM private.event_ticket_refund_requests AS refund
      JOIN public.profiles AS profile ON profile.id=refund.buyer_user_id
     WHERE refund.event_id=p_event_id
       AND (p_status IS NULL OR refund.status=p_status)
     ORDER BY refund.created_at DESC,refund.id DESC
     LIMIT 200;
END;
$function$;

ALTER FUNCTION public.list_event_ticket_refunds(uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.list_event_ticket_refunds(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.list_event_ticket_refunds(uuid,text) TO authenticated;

-- Extend the event-ticket Accounting vocabulary so a confirmed refund produces
-- a reviewable source event without changing the original payment transaction.
ALTER TABLE public.accounting_source_events
    DROP CONSTRAINT IF EXISTS accounting_source_events_event_ticket_chk;
ALTER TABLE public.accounting_source_events
    ADD CONSTRAINT accounting_source_events_event_ticket_chk
    CHECK (event_type IN (
        'payment_completed',
        'payment_reversed',
        'ticket_payment_completed',
        'ticket_payment_reversed',
        'ticket_revenue_recognized',
        'ticket_refund_confirmed'
    ));

ALTER TABLE public.accounting_source_events
    DROP CONSTRAINT IF EXISTS accounting_source_events_source_currency_chk;
ALTER TABLE public.accounting_source_events
    ADD CONSTRAINT accounting_source_events_source_currency_chk
    CHECK (
        (
            event_type IN (
                'ticket_payment_completed',
                'ticket_payment_reversed',
                'ticket_revenue_recognized',
                'ticket_refund_confirmed'
            )
            AND source_currency ~ '^[A-Z]{3}$'
        )
        OR
        (
            event_type IN ('payment_completed','payment_reversed')
            AND source_currency IN ('UGX','USD')
        )
    );

DO $postflight$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='private'
           AND table_name='event_ticket_refund_requests'
           AND column_name='status'
    ) THEN
        RAISE EXCEPTION 'Refund V1 private request table postflight failed.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_trigger
         WHERE tgrelid='private.event_checkins'::regclass
           AND tgname='event_ticket_checkins_refund_guard_trg'
           AND NOT tgisinternal
    ) THEN
        RAISE EXCEPTION 'Refund V1 check-in guard is missing.';
    END IF;

    IF pg_catalog.has_table_privilege('anon','private.event_ticket_refund_requests','SELECT')
       OR pg_catalog.has_table_privilege('authenticated','private.event_ticket_refund_requests','SELECT')
       OR pg_catalog.has_table_privilege('service_role','private.event_ticket_refund_requests','SELECT')
       OR pg_catalog.has_table_privilege('anon','private.event_ticket_refund_audit','SELECT')
       OR pg_catalog.has_table_privilege('authenticated','private.event_ticket_refund_audit','SELECT')
       OR pg_catalog.has_table_privilege('service_role','private.event_ticket_refund_audit','SELECT') THEN
        RAISE EXCEPTION 'Direct API-role table reads are not allowed for private refund records.';
    END IF;
END;
$postflight$;

COMMIT;
),
    CONSTRAINT event_ticket_refund_settlement_reference_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(settlement_reference)) BETWEEN 4 AND 200),
    CONSTRAINT event_ticket_refund_settlement_evidence_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(evidence_note)) BETWEEN 10 AND 1000)
);

CREATE TABLE private.event_ticket_refund_provider_events (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    refund_request_id uuid NOT NULL REFERENCES private.event_ticket_refund_requests(id) ON DELETE RESTRICT,
    transaction_id uuid NOT NULL REFERENCES public.transactions(id) ON DELETE RESTRICT,
    actor_user_id uuid REFERENCES auth.users(id) ON DELETE RESTRICT,
    event_type text NOT NULL,
    provider_status text,
    provider_message text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT event_ticket_refund_provider_event_type_chk
        CHECK (event_type IN (
            'submission_started',
            'provider_accepted',
            'provider_rejected',
            'provider_outcome_unknown'
        )),
    CONSTRAINT event_ticket_refund_provider_event_message_chk
        CHECK (provider_message IS NULL OR pg_catalog.length(provider_message) <= 500)
);

CREATE UNIQUE INDEX event_ticket_refund_provider_one_attempt_uidx
    ON private.event_ticket_refund_provider_events(transaction_id)
    WHERE event_type='submission_started';
CREATE INDEX event_ticket_refund_provider_events_request_idx
    ON private.event_ticket_refund_provider_events(refund_request_id,created_at);

ALTER TABLE private.event_ticket_refund_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_requests FORCE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_audit FORCE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_settlements ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_settlements FORCE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_provider_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_provider_events FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE private.event_ticket_refund_requests FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON TABLE private.event_ticket_refund_audit FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON TABLE private.event_ticket_refund_settlements FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON TABLE private.event_ticket_refund_provider_events FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION private.prevent_event_ticket_refund_audit_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Event ticket refund audit evidence is append-only.'
        USING ERRCODE='55000';
END;
$function$;

ALTER FUNCTION private.prevent_event_ticket_refund_audit_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.prevent_event_ticket_refund_audit_mutation()
    FROM PUBLIC,anon,authenticated,service_role;

CREATE TRIGGER event_ticket_refund_audit_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_refund_audit
FOR EACH ROW EXECUTE FUNCTION private.prevent_event_ticket_refund_audit_mutation();

CREATE TRIGGER event_ticket_refund_settlements_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_refund_settlements
FOR EACH ROW EXECUTE FUNCTION private.prevent_event_ticket_refund_audit_mutation();

CREATE TRIGGER event_ticket_refund_provider_events_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_refund_provider_events
FOR EACH ROW EXECUTE FUNCTION private.prevent_event_ticket_refund_audit_mutation();

-- Prevent admission once a refund has been requested and until it is rejected
-- or the confirmed refund revokes the ticket. The order lock serializes this
-- guard against a concurrent buyer request.
-- Serialize admission against refund requests by locking the paid order before checking refund state.
CREATE OR REPLACE FUNCTION public.event_ticket_check_in(
    p_event_id uuid,
    p_ticket_reference text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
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
         FOR UPDATE OF o, t;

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

        IF EXISTS (
            SELECT 1
              FROM private.event_ticket_refund_requests AS refund
             WHERE refund.order_id=v_order.id
               AND refund.status IN (
                    'requested','approved','provider_submitting',
                    'provider_accepted','provider_outcome_unknown'
               )
        ) THEN
            RAISE EXCEPTION 'This ticket has an active refund request and cannot be checked in while the request is being resolved.'
                USING ERRCODE='55000';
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
$function$;
ALTER FUNCTION public.event_ticket_check_in(uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_check_in(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.event_ticket_check_in(uuid,text) TO authenticated;

-- A buyer can request a full refund only for their own completed Pesapal member ticket.
-- Guest/manual tickets are deliberately excluded from this V1.
CREATE FUNCTION public.request_event_ticket_refund(p_order_id uuid,p_reason text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_order record;
    v_request_id uuid;
    v_reason text := pg_catalog.btrim(COALESCE(p_reason,''));
BEGIN
    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'Sign in to request a ticket refund.' USING ERRCODE='42501';
    END IF;

    IF p_order_id IS NULL OR pg_catalog.length(v_reason) NOT BETWEEN 10 AND 1000 THEN
        RAISE EXCEPTION 'A valid ticket and a refund reason of at least 10 characters are required.' USING ERRCODE='22023';
    END IF;

    SELECT
        ticket_order.id AS order_id,
        ticket_order.church_id,
        ticket_order.event_id,
        ticket_order.buyer_user_id,
        ticket_order.transaction_id,
        ticket_order.merchant_reference,
        ticket_order.amount,
        ticket_order.currency_code,
        ticket_order.currency_minor_unit_exponent,
        ticket_order.payment_status,
        ticket_order.ticket_status,
        transaction.id AS tx_id,
        transaction.user_id,
        transaction.payment_type,
        pg_catalog.lower(COALESCE(transaction.payment_method,'')) AS payment_method,
        transaction.status AS transaction_status,
        transaction.merchant_reference AS transaction_reference,
        transaction.amount AS transaction_amount,
        pg_catalog.upper(COALESCE(transaction.currency,'')) AS transaction_currency,
        event_row.church_id AS event_church_id,
        event_row.event_date
    INTO v_order
    FROM public.event_ticket_orders AS ticket_order
    JOIN public.transactions AS transaction
      ON transaction.id=ticket_order.transaction_id
    JOIN public.events AS event_row
      ON event_row.id=ticket_order.event_id
    WHERE ticket_order.id=p_order_id
    FOR UPDATE OF ticket_order,transaction;

    IF NOT FOUND
       OR v_order.buyer_user_id IS DISTINCT FROM v_actor
       OR v_order.user_id IS DISTINCT FROM v_actor
       OR v_order.church_id IS DISTINCT FROM v_order.event_church_id
       OR v_order.payment_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.ticket_status IS DISTINCT FROM 'ISSUED'
       OR v_order.transaction_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.payment_type IS DISTINCT FROM 'event_ticket'
       OR v_order.payment_method IS DISTINCT FROM 'pesapal'
       OR v_order.merchant_reference IS DISTINCT FROM v_order.transaction_reference
       OR v_order.amount IS DISTINCT FROM v_order.transaction_amount
       OR v_order.currency_code IS DISTINCT FROM v_order.transaction_currency
       OR v_order.event_date <= pg_catalog.clock_timestamp()
       OR NOT EXISTS (
            SELECT 1
              FROM public.profiles AS buyer_profile
             WHERE buyer_profile.id=v_actor
               AND buyer_profile.church_id=v_order.church_id
               AND buyer_profile.status='active'
               AND buyer_profile.is_blocked IS FALSE
       )
       OR v_order.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}
        RAISE EXCEPTION 'Only your own unused completed Pesapal member ticket at an upcoming event can be submitted for refund.'
            USING ERRCODE='42501';
    END IF;

    IF EXISTS (
        SELECT 1 FROM private.event_checkins AS checkin
         WHERE checkin.event_ticket_order_id=v_order.order_id
    ) THEN
        RAISE EXCEPTION 'A ticket that has already been checked in is not eligible for a refund request.'
            USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM private.event_ticket_provider_confirmations AS confirmation
         WHERE confirmation.transaction_id=v_order.tx_id
           AND confirmation.order_id=v_order.order_id
           AND confirmation.merchant_reference=v_order.merchant_reference
    ) THEN
        RAISE EXCEPTION 'The Pesapal confirmation reference is not available for this payment. Contact Finance for provider verification.'
            USING ERRCODE='55000';
    END IF;

    INSERT INTO private.event_ticket_refund_requests(
        church_id,event_id,order_id,transaction_id,buyer_user_id,requested_by,
        request_reason,refund_amount,currency_code,currency_minor_unit_exponent,status
    )
    VALUES(
        v_order.church_id,v_order.event_id,v_order.order_id,v_order.tx_id,
        v_actor,v_actor,v_reason,v_order.amount,v_order.currency_code,
        v_order.currency_minor_unit_exponent,'requested'
    )
    RETURNING id INTO v_request_id;

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,actor_user_id,action,reason,metadata
    )
    VALUES(
        v_request_id,v_order.church_id,v_actor,'request_created',v_reason,
        pg_catalog.jsonb_build_object(
            'order_id',v_order.order_id,
            'transaction_id',v_order.tx_id,
            'refund_amount',v_order.amount,
            'currency_code',v_order.currency_code,
            'refund_policy','full_refund_only_v1'
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request_id,
        'status','requested',
        'amount',v_order.amount,
        'currency_code',v_order.currency_code
    );
END;
$function$;

ALTER FUNCTION public.request_event_ticket_refund(uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.request_event_ticket_refund(uuid,text) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.request_event_ticket_refund(uuid,text) TO authenticated;

CREATE FUNCTION public.review_event_ticket_refund(
    p_refund_request_id uuid,
    p_decision text,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request record;
    v_decision text := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_decision,'')));
    v_reason text := pg_catalog.btrim(COALESCE(p_reason,''));
    v_next_status text;
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE='42501';
    END IF;

    IF v_decision NOT IN ('approve','reject')
       OR pg_catalog.length(v_reason) NOT BETWEEN 5 AND 1000 THEN
        RAISE EXCEPTION 'Choose approve or reject and provide a reason of at least 5 characters.' USING ERRCODE='22023';
    END IF;

    SELECT *
      INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_request.church_id,'events.refunds.approve');

    IF v_actor=v_request.requested_by THEN
        RAISE EXCEPTION 'The refund requester cannot approve or reject their own request.' USING ERRCODE='42501';
    END IF;

    IF v_request.status IS DISTINCT FROM 'requested' THEN
        RAISE EXCEPTION 'Only a newly requested refund can be approved or rejected.' USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.events AS event_row
         WHERE event_row.id=v_request.event_id
           AND event_row.event_date > pg_catalog.clock_timestamp()
    ) THEN
        RAISE EXCEPTION 'Refund approval is available only before the event starts.' USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.event_ticket_orders AS ticket_order
          JOIN public.transactions AS transaction
            ON transaction.id=ticket_order.transaction_id
         WHERE ticket_order.id=v_request.order_id
           AND ticket_order.payment_status='COMPLETED'
           AND ticket_order.ticket_status='ISSUED'
           AND transaction.status='COMPLETED'
           AND transaction.payment_type='event_ticket'
           AND pg_catalog.lower(COALESCE(transaction.payment_method,''))='pesapal'
    ) THEN
        RAISE EXCEPTION 'The original paid ticket is no longer eligible for a refund submission.' USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM private.event_checkins AS checkin
         WHERE checkin.event_ticket_order_id=v_request.order_id
    ) THEN
        RAISE EXCEPTION 'The ticket was checked in after the request; Finance must review it before approval.' USING ERRCODE='55000';
    END IF;

    v_next_status := CASE WHEN v_decision='approve' THEN 'approved' ELSE 'rejected' END;

    UPDATE private.event_ticket_refund_requests
       SET status=v_next_status,
           reviewed_by=v_actor,
           reviewed_at=pg_catalog.clock_timestamp(),
           review_reason=v_reason,
           updated_at=pg_catalog.clock_timestamp()
     WHERE id=p_refund_request_id;

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,actor_user_id,action,reason
    )
    VALUES(
        p_refund_request_id,v_request.church_id,v_actor,
        CASE WHEN v_decision='approve' THEN 'approved' ELSE 'rejected' END,
        v_reason
    );

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',p_refund_request_id,
        'status',v_next_status
    );
END;
$function$;

ALTER FUNCTION public.review_event_ticket_refund(uuid,text,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.review_event_ticket_refund(uuid,text,text) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.review_event_ticket_refund(uuid,text,text) TO authenticated;

CREATE FUNCTION public.get_event_ticket_refund_submission_context(p_refund_request_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request record;
    v_actor_name text;
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE='42501';
    END IF;

    SELECT *
      INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_request.church_id,'events.refunds.submit');

    IF v_request.status IS DISTINCT FROM 'approved'
       OR v_actor IN (v_request.requested_by,v_request.reviewed_by) THEN
        RAISE EXCEPTION 'A different authorized Finance operator must submit an approved refund.' USING ERRCODE='42501';
    END IF;

    SELECT pg_catalog.left(pg_catalog.btrim(COALESCE(profile.full_name,'')),80)
      INTO v_actor_name
      FROM public.profiles AS profile
     WHERE profile.id=v_actor
       AND profile.church_id=v_request.church_id
       AND profile.status='active'
       AND profile.is_blocked IS FALSE;

    IF v_actor_name IS NULL OR v_actor_name='' THEN
        RAISE EXCEPTION 'The authorized Finance operator profile is unavailable.' USING ERRCODE='42501';
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request.id,
        'church_id',v_request.church_id,
        'transaction_id',v_request.transaction_id,
        'amount',v_request.refund_amount,
        'currency_code',v_request.currency_code,
        'currency_minor_unit_exponent',v_request.currency_minor_unit_exponent,
        'request_reason',v_request.request_reason,
        'username',v_actor_name
    );
END;
$function$;

ALTER FUNCTION public.get_event_ticket_refund_submission_context(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_event_ticket_refund_submission_context(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_event_ticket_refund_submission_context(uuid) TO authenticated;

CREATE FUNCTION public.claim_event_ticket_refund_provider_submission(p_refund_request_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request record;
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE='42501';
    END IF;

    SELECT *
      INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_request.church_id,'events.refunds.submit');

    IF v_actor IN (v_request.requested_by,v_request.reviewed_by) THEN
        RAISE EXCEPTION 'The refund requester and reviewer cannot submit the provider refund.' USING ERRCODE='42501';
    END IF;

    IF v_request.status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'Only an internally approved refund can be submitted to Pesapal.' USING ERRCODE='55000';
    END IF;

    -- Lock the original ticket and payment while the one-time claim is made.
    -- This serializes the claim with a concurrent provider reversal or ticket change.
    PERFORM 1
      FROM public.event_ticket_orders AS ticket_order
      JOIN public.transactions AS transaction
        ON transaction.id=ticket_order.transaction_id
     WHERE ticket_order.id=v_request.order_id
       AND ticket_order.transaction_id=v_request.transaction_id
     FOR UPDATE OF ticket_order,transaction;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The original ticket or payment record no longer exists.' USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.event_ticket_orders AS ticket_order
          JOIN public.transactions AS transaction
            ON transaction.id=ticket_order.transaction_id
         WHERE ticket_order.id=v_request.order_id
           AND ticket_order.transaction_id=v_request.transaction_id
           AND ticket_order.church_id=v_request.church_id
           AND ticket_order.buyer_user_id=v_request.buyer_user_id
           AND ticket_order.amount=v_request.refund_amount
           AND ticket_order.currency_code=v_request.currency_code
           AND ticket_order.payment_status='COMPLETED'
           AND ticket_order.ticket_status='ISSUED'
           AND transaction.id=v_request.transaction_id
           AND transaction.church_id=v_request.church_id
           AND transaction.user_id=v_request.buyer_user_id
           AND transaction.amount=v_request.refund_amount
           AND pg_catalog.upper(COALESCE(transaction.currency,''))=v_request.currency_code
           AND transaction.status='COMPLETED'
           AND transaction.payment_type='event_ticket'
           AND pg_catalog.lower(COALESCE(transaction.payment_method,''))='pesapal'
           AND transaction.merchant_reference=ticket_order.merchant_reference
           AND EXISTS (
                SELECT 1 FROM public.events AS event_row
                 WHERE event_row.id=ticket_order.event_id
                   AND event_row.event_date > pg_catalog.clock_timestamp()
           )
    ) THEN
        RAISE EXCEPTION 'The original completed Pesapal payment or issued ticket changed; refund submission is blocked.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM private.event_checkins AS checkin
         WHERE checkin.event_ticket_order_id=v_request.order_id
    ) THEN
        RAISE EXCEPTION 'A checked-in ticket cannot be submitted for refund.' USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM private.event_ticket_provider_confirmations AS confirmation
         WHERE confirmation.transaction_id=v_request.transaction_id
           AND confirmation.order_id=v_request.order_id
    ) THEN
        RAISE EXCEPTION 'The private Pesapal confirmation reference is unavailable; do not submit a refund.' USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM private.event_ticket_refund_provider_events AS provider_event
         WHERE provider_event.transaction_id=v_request.transaction_id
           AND provider_event.event_type='submission_started'
    ) THEN
        RAISE EXCEPTION 'A provider refund request has already been attempted for this payment. Reconcile it manually; do not resubmit.' USING ERRCODE='55000';
    END IF;

    UPDATE private.event_ticket_refund_requests
       SET status='provider_submitting',
           submitted_by=v_actor,
           submission_started_at=pg_catalog.clock_timestamp(),
           updated_at=pg_catalog.clock_timestamp()
     WHERE id=p_refund_request_id;

    INSERT INTO private.event_ticket_refund_provider_events(
        refund_request_id,transaction_id,actor_user_id,event_type
    )
    VALUES(p_refund_request_id,v_request.transaction_id,v_actor,'submission_started');

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,actor_user_id,action
    )
    VALUES(p_refund_request_id,v_request.church_id,v_actor,'provider_submission_started');

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request.id,
        'church_id',v_request.church_id,
        'transaction_id',v_request.transaction_id,
        'amount',v_request.refund_amount,
        'currency_code',v_request.currency_code,
        'currency_minor_unit_exponent',v_request.currency_minor_unit_exponent,
        'request_reason',v_request.request_reason
    );
END;
$function$;

ALTER FUNCTION public.claim_event_ticket_refund_provider_submission(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.claim_event_ticket_refund_provider_submission(uuid) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.claim_event_ticket_refund_provider_submission(uuid) TO authenticated;

CREATE FUNCTION public.record_event_ticket_refund_provider_result(
    p_refund_request_id uuid,
    p_provider_status text,
    p_provider_message text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_role text := COALESCE(auth.role(),pg_catalog.current_setting('request.jwt.claim.role',TRUE),'');
    v_request record;
    v_status text := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_provider_status,'')));
    v_message text := pg_catalog.left(pg_catalog.btrim(COALESCE(p_provider_message,'')),500);
    v_action text;
    v_provider_event_type text;
BEGIN
    IF v_role IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Only the trusted server refund integration may record Pesapal responses.' USING ERRCODE='42501';
    END IF;

    IF p_refund_request_id IS NULL OR v_status NOT IN ('accepted','rejected','unknown') THEN
        RAISE EXCEPTION 'A valid refund request and provider result are required.' USING ERRCODE='22023';
    END IF;

    SELECT * INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id
     FOR UPDATE;

    IF NOT FOUND OR v_request.status IS DISTINCT FROM 'provider_submitting' THEN
        RAISE EXCEPTION 'The refund request is not awaiting its first provider response.' USING ERRCODE='55000';
    END IF;

    UPDATE private.event_ticket_refund_requests
       SET status=CASE v_status
            WHEN 'accepted' THEN 'provider_accepted'
            WHEN 'rejected' THEN 'provider_rejected'
            ELSE 'provider_outcome_unknown'
       END,
       provider_status=v_status,
       provider_message=NULLIF(v_message,''),
       provider_response_at=pg_catalog.clock_timestamp(),
       updated_at=pg_catalog.clock_timestamp()
     WHERE id=p_refund_request_id;

    v_action := CASE v_status
        WHEN 'accepted' THEN 'provider_request_accepted'
        WHEN 'rejected' THEN 'provider_request_rejected'
        ELSE 'provider_outcome_unknown'
    END;
    v_provider_event_type := CASE v_status
        WHEN 'accepted' THEN 'provider_accepted'
        WHEN 'rejected' THEN 'provider_rejected'
        ELSE 'provider_outcome_unknown'
    END;

    INSERT INTO private.event_ticket_refund_provider_events(
        refund_request_id,transaction_id,event_type,provider_status,provider_message
    )
    VALUES(
        v_request.id,v_request.transaction_id,v_provider_event_type,v_status,NULLIF(v_message,'')
    );

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,action,reason
    )
    VALUES(
        v_request.id,v_request.church_id,v_action,NULLIF(v_message,'')
    );

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request.id,
        'status',CASE v_status
            WHEN 'accepted' THEN 'provider_accepted'
            WHEN 'rejected' THEN 'provider_rejected'
            ELSE 'provider_outcome_unknown'
        END
    );
END;
$function$;

ALTER FUNCTION public.record_event_ticket_refund_provider_result(uuid,text,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.record_event_ticket_refund_provider_result(uuid,text,text)
    FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.record_event_ticket_refund_provider_result(uuid,text,text)
    TO service_role;

CREATE FUNCTION public.confirm_event_ticket_refund_settlement(
    p_refund_request_id uuid,
    p_confirmed_amount numeric,
    p_confirmed_currency text,
    p_settlement_reference text,
    p_settled_at timestamptz,
    p_evidence_note text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request record;
    v_order record;
    v_ticket_used boolean;
    v_reference text := pg_catalog.btrim(COALESCE(p_settlement_reference,''));
    v_currency text := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_confirmed_currency,'')));
    v_note text := pg_catalog.btrim(COALESCE(p_evidence_note,''));
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE='42501';
    END IF;

    IF p_confirmed_amount IS NULL
       OR (p_confirmed_amount::text = ANY (ARRAY['NaN','Infinity','-Infinity']))
       OR pg_catalog.length(v_currency)<>3
       OR v_currency !~ '^[A-Z]{3}

    SELECT * INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_request.church_id,'events.refunds.confirm');

    IF v_request.status NOT IN ('provider_accepted','provider_outcome_unknown')
       OR v_actor IN (v_request.requested_by,v_request.reviewed_by,v_request.submitted_by) THEN
        RAISE EXCEPTION 'Only a different Finance operator may confirm a provider refund that has settlement evidence.' USING ERRCODE='42501';
    END IF;

    SELECT ticket_order.id,ticket_order.church_id,ticket_order.event_id,
           ticket_order.payment_status,ticket_order.ticket_status,
           transaction.id AS transaction_id,transaction.status AS transaction_status,
           transaction.merchant_reference
      INTO v_order
      FROM public.event_ticket_orders AS ticket_order
      JOIN public.transactions AS transaction
        ON transaction.id=ticket_order.transaction_id
     WHERE ticket_order.id=v_request.order_id
       AND ticket_order.transaction_id=v_request.transaction_id
     FOR UPDATE OF ticket_order,transaction;

    IF NOT FOUND
       OR v_order.church_id IS DISTINCT FROM v_request.church_id
       OR v_order.payment_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.ticket_status IS DISTINCT FROM 'ISSUED'
       OR v_order.transaction_status IS DISTINCT FROM 'COMPLETED' THEN
        RAISE EXCEPTION 'The original paid ticket has changed state; settlement must be reconciled manually.' USING ERRCODE='55000';
    END IF;

    IF p_confirmed_amount IS DISTINCT FROM v_request.refund_amount
       OR v_currency IS DISTINCT FROM v_request.currency_code
       OR p_confirmed_amount <> pg_catalog.round(p_confirmed_amount,v_request.currency_minor_unit_exponent::integer) THEN
        RAISE EXCEPTION 'The merchant-confirmed refund amount and currency must exactly match the original full ticket payment.'
            USING ERRCODE='23514';
    END IF;

    SELECT EXISTS (
        SELECT 1 FROM private.event_checkins AS checkin
         WHERE checkin.event_ticket_order_id=v_request.order_id
    ) INTO v_ticket_used;

    INSERT INTO private.event_ticket_refund_settlements(
        refund_request_id,church_id,transaction_id,settled_by,
        amount,currency_code,settled_at,settlement_reference,evidence_note
    )
    VALUES(
        v_request.id,v_request.church_id,v_request.transaction_id,v_actor,
        p_confirmed_amount,v_currency,p_settled_at,v_reference,v_note
    );

    UPDATE private.event_ticket_refund_requests
       SET status='confirmed',
           confirmed_by=v_actor,
           confirmed_at=pg_catalog.clock_timestamp(),
           ticket_used_before_refund=v_ticket_used,
           updated_at=pg_catalog.clock_timestamp()
     WHERE id=v_request.id;

    -- Preserve the original transaction as the immutable record of the amount paid.
    -- Only the ticket-order projection changes after independent settlement evidence.
    UPDATE public.event_ticket_orders
       SET payment_status='REFUNDED',
           ticket_status='REVOKED',
           ticket_revoked_at=COALESCE(ticket_revoked_at,pg_catalog.clock_timestamp()),
           fulfillment_error=CASE WHEN v_ticket_used
               THEN 'Refund confirmed after ticket check-in; attendance and accounting require Finance review.'
               ELSE NULL END
     WHERE id=v_request.order_id;

    -- Keep the registration row as admission history. The refunded order state
    -- prevents future check-in, and the attendee projection is marked revoked.
    UPDATE public.event_attendees
       SET status='revoked',
           updated_at=pg_catalog.clock_timestamp()
     WHERE event_ticket_order_id=v_request.order_id;

    -- Record a separate Accounting review source event; do not rewrite or reverse
    -- the original completed payment transaction automatically.
    INSERT INTO public.accounting_source_events(
        church_id,source_type,source_transaction_id,event_type,source_event_at,
        status,source_reference,source_amount,source_currency,functional_currency,
        exchange_rate,functional_amount,source_currency_minor_unit_exponent,error_message
    )
    SELECT
        v_request.church_id,'pesapal_transaction',v_request.transaction_id,
        'ticket_refund_confirmed',p_settled_at,'requires_review',
        pg_catalog.left(v_order.merchant_reference || ':REFUND',200),
        v_request.refund_amount,v_request.currency_code,NULL,NULL,NULL,
        v_request.currency_minor_unit_exponent,
        CASE WHEN v_ticket_used
             THEN 'Refund settlement confirmed after ticket check-in; verify admission and prepare the appropriate reversing journal.'
             ELSE 'Pesapal refund settlement confirmed; create/review the related accounting reversal separately.' END
    ON CONFLICT(church_id,source_type,source_transaction_id,event_type) DO NOTHING;

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,actor_user_id,action,reason,metadata
    )
    VALUES(
        v_request.id,v_request.church_id,v_actor,'settlement_confirmed',v_note,
        pg_catalog.jsonb_build_object(
            'settlement_reference',v_reference,
            'settled_at',p_settled_at,
            'ticket_used_before_refund',v_ticket_used,
            'accounting_status','requires_review'
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request.id,
        'status','confirmed',
        'ticket_status','REVOKED',
        'ticket_used_before_refund',v_ticket_used,
        'accounting_status','requires_review'
    );
END;
$function$;

ALTER FUNCTION public.confirm_event_ticket_refund_settlement(uuid,numeric,text,text,timestamp with time zone,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.confirm_event_ticket_refund_settlement(uuid,numeric,text,text,timestamp with time zone,text)
    FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.confirm_event_ticket_refund_settlement(uuid,numeric,text,text,timestamp with time zone,text)
    TO authenticated;

-- A provider timeout/ambiguous result must not permanently strand the buyer.
-- A separate Finance confirmer may clear the active hold only after independent
-- evidence that the merchant did not refund the payment. The original one-attempt
-- ledger remains, so no second provider submission is possible.
CREATE FUNCTION public.resolve_event_ticket_refund_not_settled(
    p_refund_request_id uuid,
    p_reconciliation_reference text,
    p_evidence_note text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request record;
    v_reference text := pg_catalog.btrim(COALESCE(p_reconciliation_reference,''));
    v_note text := pg_catalog.btrim(COALESCE(p_evidence_note,''));
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE='42501';
    END IF;

    IF pg_catalog.length(v_reference) NOT BETWEEN 4 AND 200
       OR pg_catalog.length(v_note) NOT BETWEEN 10 AND 1000 THEN
        RAISE EXCEPTION 'A merchant reconciliation reference and evidence note are required.' USING ERRCODE='22023';
    END IF;

    SELECT *
      INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_request.church_id,'events.refunds.confirm');

    IF v_request.status NOT IN ('provider_accepted','provider_outcome_unknown')
       OR v_actor IN (v_request.requested_by,v_request.reviewed_by,v_request.submitted_by) THEN
        RAISE EXCEPTION 'A different Finance confirmer must reconcile an accepted/unknown provider attempt.' USING ERRCODE='42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.event_ticket_orders AS ticket_order
          JOIN public.transactions AS transaction
            ON transaction.id=ticket_order.transaction_id
         WHERE ticket_order.id=v_request.order_id
           AND ticket_order.transaction_id=v_request.transaction_id
           AND ticket_order.payment_status='COMPLETED'
           AND ticket_order.ticket_status='ISSUED'
           AND transaction.status='COMPLETED'
           AND transaction.payment_type='event_ticket'
           AND pg_catalog.lower(COALESCE(transaction.payment_method,''))='pesapal'
    ) THEN
        RAISE EXCEPTION 'The original ticket/payment changed state. Finance must investigate rather than release the admission hold.' USING ERRCODE='55000';
    END IF;

    UPDATE private.event_ticket_refund_requests
       SET status='provider_rejected',
           provider_status='merchant_confirmed_not_refunded',
           provider_message=pg_catalog.left(v_reference || ': ' || v_note,500),
           provider_response_at=pg_catalog.clock_timestamp(),
           updated_at=pg_catalog.clock_timestamp()
     WHERE id=v_request.id;

    INSERT INTO private.event_ticket_refund_provider_events(
        refund_request_id,transaction_id,actor_user_id,event_type,provider_status,provider_message
    )
    VALUES(
        v_request.id,v_request.transaction_id,v_actor,
        'provider_rejected','merchant_confirmed_not_refunded',
        pg_catalog.left(v_reference || ': ' || v_note,500)
    );

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,actor_user_id,action,reason,metadata
    )
    VALUES(
        v_request.id,v_request.church_id,v_actor,'provider_request_rejected',v_note,
        pg_catalog.jsonb_build_object(
            'reconciliation_reference',v_reference,
            'resolution','merchant_confirmed_not_refunded',
            'provider_attempt_preserved',true,
            'resubmission_allowed',false
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request.id,
        'status','provider_rejected',
        'ticket_status','ISSUED',
        'resubmission_allowed',false
    );
END;
$function$;

ALTER FUNCTION public.resolve_event_ticket_refund_not_settled(uuid,text,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.resolve_event_ticket_refund_not_settled(uuid,text,text)
    FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.resolve_event_ticket_refund_not_settled(uuid,text,text)
    TO authenticated;

CREATE FUNCTION public.list_my_event_ticket_refunds()
RETURNS TABLE(
    refund_request_id uuid,
    order_id uuid,
    event_id uuid,
    request_reason text,
    refund_amount numeric,
    currency_code text,
    status text,
    requested_at timestamptz,
    confirmed_at timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT refund.id,refund.order_id,refund.event_id,refund.request_reason,
           refund.refund_amount,refund.currency_code,refund.status,
           refund.created_at,refund.confirmed_at
      FROM private.event_ticket_refund_requests AS refund
     WHERE refund.requested_by=auth.uid()
     ORDER BY refund.created_at DESC,refund.id DESC
     LIMIT 100;
$function$;

ALTER FUNCTION public.list_my_event_ticket_refunds() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.list_my_event_ticket_refunds() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.list_my_event_ticket_refunds() TO authenticated;

CREATE FUNCTION public.list_event_ticket_refunds(p_event_id uuid,p_status text DEFAULT NULL)
RETURNS TABLE(
    refund_request_id uuid,
    order_id uuid,
    event_id uuid,
    buyer_user_id uuid,
    buyer_name text,
    request_reason text,
    refund_amount numeric,
    currency_code text,
    status text,
    requested_at timestamptz,
    reviewed_at timestamptz,
    provider_response_at timestamptz,
    confirmed_at timestamptz,
    ticket_used_before_refund boolean
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
BEGIN
    IF auth.uid() IS NULL OR p_event_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and an event are required.' USING ERRCODE='42501';
    END IF;

    SELECT event_row.church_id INTO v_church_id
      FROM public.events AS event_row
     WHERE event_row.id=p_event_id;

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'Event not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_church_id,'events.refunds.read');

    RETURN QUERY
    SELECT refund.id,refund.order_id,refund.event_id,refund.buyer_user_id,
           COALESCE(NULLIF(profile.full_name,''),'Member'),
           refund.request_reason,refund.refund_amount,refund.currency_code,
           refund.status,refund.created_at,refund.reviewed_at,
           refund.provider_response_at,refund.confirmed_at,refund.ticket_used_before_refund
      FROM private.event_ticket_refund_requests AS refund
      JOIN public.profiles AS profile ON profile.id=refund.buyer_user_id
     WHERE refund.event_id=p_event_id
       AND (p_status IS NULL OR refund.status=p_status)
     ORDER BY refund.created_at DESC,refund.id DESC
     LIMIT 200;
END;
$function$;

ALTER FUNCTION public.list_event_ticket_refunds(uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.list_event_ticket_refunds(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.list_event_ticket_refunds(uuid,text) TO authenticated;

-- Extend the event-ticket Accounting vocabulary so a confirmed refund produces
-- a reviewable source event without changing the original payment transaction.
ALTER TABLE public.accounting_source_events
    DROP CONSTRAINT IF EXISTS accounting_source_events_event_ticket_chk;
ALTER TABLE public.accounting_source_events
    ADD CONSTRAINT accounting_source_events_event_ticket_chk
    CHECK (event_type IN (
        'payment_completed',
        'payment_reversed',
        'ticket_payment_completed',
        'ticket_payment_reversed',
        'ticket_revenue_recognized',
        'ticket_refund_confirmed'
    ));

ALTER TABLE public.accounting_source_events
    DROP CONSTRAINT IF EXISTS accounting_source_events_source_currency_chk;
ALTER TABLE public.accounting_source_events
    ADD CONSTRAINT accounting_source_events_source_currency_chk
    CHECK (
        (
            event_type IN (
                'ticket_payment_completed',
                'ticket_payment_reversed',
                'ticket_revenue_recognized',
                'ticket_refund_confirmed'
            )
            AND source_currency ~ '^[A-Z]{3}$'
        )
        OR
        (
            event_type IN ('payment_completed','payment_reversed')
            AND source_currency IN ('UGX','USD')
        )
    );

DO $postflight$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='private'
           AND table_name='event_ticket_refund_requests'
           AND column_name='status'
    ) THEN
        RAISE EXCEPTION 'Refund V1 private request table postflight failed.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_trigger
         WHERE tgrelid='private.event_checkins'::regclass
           AND tgname='event_ticket_checkins_refund_guard_trg'
           AND NOT tgisinternal
    ) THEN
        RAISE EXCEPTION 'Refund V1 check-in guard is missing.';
    END IF;

    IF pg_catalog.has_table_privilege('anon','private.event_ticket_refund_requests','SELECT')
       OR pg_catalog.has_table_privilege('authenticated','private.event_ticket_refund_requests','SELECT')
       OR pg_catalog.has_table_privilege('service_role','private.event_ticket_refund_requests','SELECT')
       OR pg_catalog.has_table_privilege('anon','private.event_ticket_refund_audit','SELECT')
       OR pg_catalog.has_table_privilege('authenticated','private.event_ticket_refund_audit','SELECT')
       OR pg_catalog.has_table_privilege('service_role','private.event_ticket_refund_audit','SELECT') THEN
        RAISE EXCEPTION 'Direct API-role table reads are not allowed for private refund records.';
    END IF;
END;
$postflight$;

COMMIT;
),
    CONSTRAINT event_ticket_refund_settlement_reference_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(settlement_reference)) BETWEEN 4 AND 200),
    CONSTRAINT event_ticket_refund_settlement_evidence_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(evidence_note)) BETWEEN 10 AND 1000)
);

CREATE TABLE private.event_ticket_refund_provider_events (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    refund_request_id uuid NOT NULL REFERENCES private.event_ticket_refund_requests(id) ON DELETE RESTRICT,
    transaction_id uuid NOT NULL REFERENCES public.transactions(id) ON DELETE RESTRICT,
    actor_user_id uuid REFERENCES auth.users(id) ON DELETE RESTRICT,
    event_type text NOT NULL,
    provider_status text,
    provider_message text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT event_ticket_refund_provider_event_type_chk
        CHECK (event_type IN (
            'submission_started',
            'provider_accepted',
            'provider_rejected',
            'provider_outcome_unknown'
        )),
    CONSTRAINT event_ticket_refund_provider_event_message_chk
        CHECK (provider_message IS NULL OR pg_catalog.length(provider_message) <= 500)
);

CREATE UNIQUE INDEX event_ticket_refund_provider_one_attempt_uidx
    ON private.event_ticket_refund_provider_events(transaction_id)
    WHERE event_type='submission_started';
CREATE INDEX event_ticket_refund_provider_events_request_idx
    ON private.event_ticket_refund_provider_events(refund_request_id,created_at);

ALTER TABLE private.event_ticket_refund_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_requests FORCE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_audit FORCE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_settlements ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_settlements FORCE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_provider_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_provider_events FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE private.event_ticket_refund_requests FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON TABLE private.event_ticket_refund_audit FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON TABLE private.event_ticket_refund_settlements FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON TABLE private.event_ticket_refund_provider_events FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION private.prevent_event_ticket_refund_audit_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Event ticket refund audit evidence is append-only.'
        USING ERRCODE='55000';
END;
$function$;

ALTER FUNCTION private.prevent_event_ticket_refund_audit_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.prevent_event_ticket_refund_audit_mutation()
    FROM PUBLIC,anon,authenticated,service_role;

CREATE TRIGGER event_ticket_refund_audit_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_refund_audit
FOR EACH ROW EXECUTE FUNCTION private.prevent_event_ticket_refund_audit_mutation();

CREATE TRIGGER event_ticket_refund_settlements_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_refund_settlements
FOR EACH ROW EXECUTE FUNCTION private.prevent_event_ticket_refund_audit_mutation();

CREATE TRIGGER event_ticket_refund_provider_events_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_refund_provider_events
FOR EACH ROW EXECUTE FUNCTION private.prevent_event_ticket_refund_audit_mutation();

-- Prevent admission once a refund has been requested and until it is rejected
-- or the confirmed refund revokes the ticket. The order lock serializes this
-- guard against a concurrent buyer request.
-- Serialize admission against refund requests by locking the paid order before checking refund state.
CREATE OR REPLACE FUNCTION public.event_ticket_check_in(
    p_event_id uuid,
    p_ticket_reference text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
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
         FOR UPDATE OF o, t;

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

        IF EXISTS (
            SELECT 1
              FROM private.event_ticket_refund_requests AS refund
             WHERE refund.order_id=v_order.id
               AND refund.status IN (
                    'requested','approved','provider_submitting',
                    'provider_accepted','provider_outcome_unknown'
               )
        ) THEN
            RAISE EXCEPTION 'This ticket has an active refund request and cannot be checked in while the request is being resolved.'
                USING ERRCODE='55000';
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
$function$;
ALTER FUNCTION public.event_ticket_check_in(uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_check_in(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.event_ticket_check_in(uuid,text) TO authenticated;

-- A buyer can request a full refund only for their own completed Pesapal member ticket.
-- Guest/manual tickets are deliberately excluded from this V1.
CREATE FUNCTION public.request_event_ticket_refund(p_order_id uuid,p_reason text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_order record;
    v_request_id uuid;
    v_reason text := pg_catalog.btrim(COALESCE(p_reason,''));
BEGIN
    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'Sign in to request a ticket refund.' USING ERRCODE='42501';
    END IF;

    IF p_order_id IS NULL OR pg_catalog.length(v_reason) NOT BETWEEN 10 AND 1000 THEN
        RAISE EXCEPTION 'A valid ticket and a refund reason of at least 10 characters are required.' USING ERRCODE='22023';
    END IF;

    SELECT
        ticket_order.id AS order_id,
        ticket_order.church_id,
        ticket_order.event_id,
        ticket_order.buyer_user_id,
        ticket_order.transaction_id,
        ticket_order.merchant_reference,
        ticket_order.amount,
        ticket_order.currency_code,
        ticket_order.currency_minor_unit_exponent,
        ticket_order.payment_status,
        ticket_order.ticket_status,
        transaction.id AS tx_id,
        transaction.user_id,
        transaction.payment_type,
        pg_catalog.lower(COALESCE(transaction.payment_method,'')) AS payment_method,
        transaction.status AS transaction_status,
        transaction.merchant_reference AS transaction_reference,
        transaction.amount AS transaction_amount,
        pg_catalog.upper(COALESCE(transaction.currency,'')) AS transaction_currency,
        event_row.church_id AS event_church_id,
        event_row.event_date
    INTO v_order
    FROM public.event_ticket_orders AS ticket_order
    JOIN public.transactions AS transaction
      ON transaction.id=ticket_order.transaction_id
    JOIN public.events AS event_row
      ON event_row.id=ticket_order.event_id
    WHERE ticket_order.id=p_order_id
    FOR UPDATE OF ticket_order,transaction;

    IF NOT FOUND
       OR v_order.buyer_user_id IS DISTINCT FROM v_actor
       OR v_order.user_id IS DISTINCT FROM v_actor
       OR v_order.church_id IS DISTINCT FROM v_order.event_church_id
       OR v_order.payment_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.ticket_status IS DISTINCT FROM 'ISSUED'
       OR v_order.transaction_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.payment_type IS DISTINCT FROM 'event_ticket'
       OR v_order.payment_method IS DISTINCT FROM 'pesapal'
       OR v_order.merchant_reference IS DISTINCT FROM v_order.transaction_reference
       OR v_order.amount IS DISTINCT FROM v_order.transaction_amount
       OR v_order.currency_code IS DISTINCT FROM v_order.transaction_currency
       OR v_order.event_date <= pg_catalog.clock_timestamp()
       OR NOT EXISTS (
            SELECT 1
              FROM public.profiles AS buyer_profile
             WHERE buyer_profile.id=v_actor
               AND buyer_profile.church_id=v_order.church_id
               AND buyer_profile.status='active'
               AND buyer_profile.is_blocked IS FALSE
       )
       OR v_order.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}
        RAISE EXCEPTION 'Only your own unused completed Pesapal member ticket at an upcoming event can be submitted for refund.'
            USING ERRCODE='42501';
    END IF;

    IF EXISTS (
        SELECT 1 FROM private.event_checkins AS checkin
         WHERE checkin.event_ticket_order_id=v_order.order_id
    ) THEN
        RAISE EXCEPTION 'A ticket that has already been checked in is not eligible for a refund request.'
            USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM private.event_ticket_provider_confirmations AS confirmation
         WHERE confirmation.transaction_id=v_order.tx_id
           AND confirmation.order_id=v_order.order_id
           AND confirmation.merchant_reference=v_order.merchant_reference
    ) THEN
        RAISE EXCEPTION 'The Pesapal confirmation reference is not available for this payment. Contact Finance for provider verification.'
            USING ERRCODE='55000';
    END IF;

    INSERT INTO private.event_ticket_refund_requests(
        church_id,event_id,order_id,transaction_id,buyer_user_id,requested_by,
        request_reason,refund_amount,currency_code,currency_minor_unit_exponent,status
    )
    VALUES(
        v_order.church_id,v_order.event_id,v_order.order_id,v_order.tx_id,
        v_actor,v_actor,v_reason,v_order.amount,v_order.currency_code,
        v_order.currency_minor_unit_exponent,'requested'
    )
    RETURNING id INTO v_request_id;

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,actor_user_id,action,reason,metadata
    )
    VALUES(
        v_request_id,v_order.church_id,v_actor,'request_created',v_reason,
        pg_catalog.jsonb_build_object(
            'order_id',v_order.order_id,
            'transaction_id',v_order.tx_id,
            'refund_amount',v_order.amount,
            'currency_code',v_order.currency_code,
            'refund_policy','full_refund_only_v1'
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request_id,
        'status','requested',
        'amount',v_order.amount,
        'currency_code',v_order.currency_code
    );
END;
$function$;

ALTER FUNCTION public.request_event_ticket_refund(uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.request_event_ticket_refund(uuid,text) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.request_event_ticket_refund(uuid,text) TO authenticated;

CREATE FUNCTION public.review_event_ticket_refund(
    p_refund_request_id uuid,
    p_decision text,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request record;
    v_decision text := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_decision,'')));
    v_reason text := pg_catalog.btrim(COALESCE(p_reason,''));
    v_next_status text;
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE='42501';
    END IF;

    IF v_decision NOT IN ('approve','reject')
       OR pg_catalog.length(v_reason) NOT BETWEEN 5 AND 1000 THEN
        RAISE EXCEPTION 'Choose approve or reject and provide a reason of at least 5 characters.' USING ERRCODE='22023';
    END IF;

    SELECT *
      INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_request.church_id,'events.refunds.approve');

    IF v_actor=v_request.requested_by THEN
        RAISE EXCEPTION 'The refund requester cannot approve or reject their own request.' USING ERRCODE='42501';
    END IF;

    IF v_request.status IS DISTINCT FROM 'requested' THEN
        RAISE EXCEPTION 'Only a newly requested refund can be approved or rejected.' USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.events AS event_row
         WHERE event_row.id=v_request.event_id
           AND event_row.event_date > pg_catalog.clock_timestamp()
    ) THEN
        RAISE EXCEPTION 'Refund approval is available only before the event starts.' USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.event_ticket_orders AS ticket_order
          JOIN public.transactions AS transaction
            ON transaction.id=ticket_order.transaction_id
         WHERE ticket_order.id=v_request.order_id
           AND ticket_order.payment_status='COMPLETED'
           AND ticket_order.ticket_status='ISSUED'
           AND transaction.status='COMPLETED'
           AND transaction.payment_type='event_ticket'
           AND pg_catalog.lower(COALESCE(transaction.payment_method,''))='pesapal'
    ) THEN
        RAISE EXCEPTION 'The original paid ticket is no longer eligible for a refund submission.' USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM private.event_checkins AS checkin
         WHERE checkin.event_ticket_order_id=v_request.order_id
    ) THEN
        RAISE EXCEPTION 'The ticket was checked in after the request; Finance must review it before approval.' USING ERRCODE='55000';
    END IF;

    v_next_status := CASE WHEN v_decision='approve' THEN 'approved' ELSE 'rejected' END;

    UPDATE private.event_ticket_refund_requests
       SET status=v_next_status,
           reviewed_by=v_actor,
           reviewed_at=pg_catalog.clock_timestamp(),
           review_reason=v_reason,
           updated_at=pg_catalog.clock_timestamp()
     WHERE id=p_refund_request_id;

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,actor_user_id,action,reason
    )
    VALUES(
        p_refund_request_id,v_request.church_id,v_actor,
        CASE WHEN v_decision='approve' THEN 'approved' ELSE 'rejected' END,
        v_reason
    );

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',p_refund_request_id,
        'status',v_next_status
    );
END;
$function$;

ALTER FUNCTION public.review_event_ticket_refund(uuid,text,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.review_event_ticket_refund(uuid,text,text) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.review_event_ticket_refund(uuid,text,text) TO authenticated;

CREATE FUNCTION public.get_event_ticket_refund_submission_context(p_refund_request_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request record;
    v_actor_name text;
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE='42501';
    END IF;

    SELECT *
      INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_request.church_id,'events.refunds.submit');

    IF v_request.status IS DISTINCT FROM 'approved'
       OR v_actor IN (v_request.requested_by,v_request.reviewed_by) THEN
        RAISE EXCEPTION 'A different authorized Finance operator must submit an approved refund.' USING ERRCODE='42501';
    END IF;

    SELECT pg_catalog.left(pg_catalog.btrim(COALESCE(profile.full_name,'')),80)
      INTO v_actor_name
      FROM public.profiles AS profile
     WHERE profile.id=v_actor
       AND profile.church_id=v_request.church_id
       AND profile.status='active'
       AND profile.is_blocked IS FALSE;

    IF v_actor_name IS NULL OR v_actor_name='' THEN
        RAISE EXCEPTION 'The authorized Finance operator profile is unavailable.' USING ERRCODE='42501';
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request.id,
        'church_id',v_request.church_id,
        'transaction_id',v_request.transaction_id,
        'amount',v_request.refund_amount,
        'currency_code',v_request.currency_code,
        'currency_minor_unit_exponent',v_request.currency_minor_unit_exponent,
        'request_reason',v_request.request_reason,
        'username',v_actor_name
    );
END;
$function$;

ALTER FUNCTION public.get_event_ticket_refund_submission_context(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_event_ticket_refund_submission_context(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_event_ticket_refund_submission_context(uuid) TO authenticated;

CREATE FUNCTION public.claim_event_ticket_refund_provider_submission(p_refund_request_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request record;
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE='42501';
    END IF;

    SELECT *
      INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_request.church_id,'events.refunds.submit');

    IF v_actor IN (v_request.requested_by,v_request.reviewed_by) THEN
        RAISE EXCEPTION 'The refund requester and reviewer cannot submit the provider refund.' USING ERRCODE='42501';
    END IF;

    IF v_request.status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'Only an internally approved refund can be submitted to Pesapal.' USING ERRCODE='55000';
    END IF;

    -- Lock the original ticket and payment while the one-time claim is made.
    -- This serializes the claim with a concurrent provider reversal or ticket change.
    PERFORM 1
      FROM public.event_ticket_orders AS ticket_order
      JOIN public.transactions AS transaction
        ON transaction.id=ticket_order.transaction_id
     WHERE ticket_order.id=v_request.order_id
       AND ticket_order.transaction_id=v_request.transaction_id
     FOR UPDATE OF ticket_order,transaction;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The original ticket or payment record no longer exists.' USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.event_ticket_orders AS ticket_order
          JOIN public.transactions AS transaction
            ON transaction.id=ticket_order.transaction_id
         WHERE ticket_order.id=v_request.order_id
           AND ticket_order.transaction_id=v_request.transaction_id
           AND ticket_order.church_id=v_request.church_id
           AND ticket_order.buyer_user_id=v_request.buyer_user_id
           AND ticket_order.amount=v_request.refund_amount
           AND ticket_order.currency_code=v_request.currency_code
           AND ticket_order.payment_status='COMPLETED'
           AND ticket_order.ticket_status='ISSUED'
           AND transaction.id=v_request.transaction_id
           AND transaction.church_id=v_request.church_id
           AND transaction.user_id=v_request.buyer_user_id
           AND transaction.amount=v_request.refund_amount
           AND pg_catalog.upper(COALESCE(transaction.currency,''))=v_request.currency_code
           AND transaction.status='COMPLETED'
           AND transaction.payment_type='event_ticket'
           AND pg_catalog.lower(COALESCE(transaction.payment_method,''))='pesapal'
           AND transaction.merchant_reference=ticket_order.merchant_reference
           AND EXISTS (
                SELECT 1 FROM public.events AS event_row
                 WHERE event_row.id=ticket_order.event_id
                   AND event_row.event_date > pg_catalog.clock_timestamp()
           )
    ) THEN
        RAISE EXCEPTION 'The original completed Pesapal payment or issued ticket changed; refund submission is blocked.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM private.event_checkins AS checkin
         WHERE checkin.event_ticket_order_id=v_request.order_id
    ) THEN
        RAISE EXCEPTION 'A checked-in ticket cannot be submitted for refund.' USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM private.event_ticket_provider_confirmations AS confirmation
         WHERE confirmation.transaction_id=v_request.transaction_id
           AND confirmation.order_id=v_request.order_id
    ) THEN
        RAISE EXCEPTION 'The private Pesapal confirmation reference is unavailable; do not submit a refund.' USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM private.event_ticket_refund_provider_events AS provider_event
         WHERE provider_event.transaction_id=v_request.transaction_id
           AND provider_event.event_type='submission_started'
    ) THEN
        RAISE EXCEPTION 'A provider refund request has already been attempted for this payment. Reconcile it manually; do not resubmit.' USING ERRCODE='55000';
    END IF;

    UPDATE private.event_ticket_refund_requests
       SET status='provider_submitting',
           submitted_by=v_actor,
           submission_started_at=pg_catalog.clock_timestamp(),
           updated_at=pg_catalog.clock_timestamp()
     WHERE id=p_refund_request_id;

    INSERT INTO private.event_ticket_refund_provider_events(
        refund_request_id,transaction_id,actor_user_id,event_type
    )
    VALUES(p_refund_request_id,v_request.transaction_id,v_actor,'submission_started');

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,actor_user_id,action
    )
    VALUES(p_refund_request_id,v_request.church_id,v_actor,'provider_submission_started');

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request.id,
        'church_id',v_request.church_id,
        'transaction_id',v_request.transaction_id,
        'amount',v_request.refund_amount,
        'currency_code',v_request.currency_code,
        'currency_minor_unit_exponent',v_request.currency_minor_unit_exponent,
        'request_reason',v_request.request_reason
    );
END;
$function$;

ALTER FUNCTION public.claim_event_ticket_refund_provider_submission(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.claim_event_ticket_refund_provider_submission(uuid) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.claim_event_ticket_refund_provider_submission(uuid) TO authenticated;

CREATE FUNCTION public.record_event_ticket_refund_provider_result(
    p_refund_request_id uuid,
    p_provider_status text,
    p_provider_message text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_role text := COALESCE(auth.role(),pg_catalog.current_setting('request.jwt.claim.role',TRUE),'');
    v_request record;
    v_status text := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_provider_status,'')));
    v_message text := pg_catalog.left(pg_catalog.btrim(COALESCE(p_provider_message,'')),500);
    v_action text;
    v_provider_event_type text;
BEGIN
    IF v_role IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Only the trusted server refund integration may record Pesapal responses.' USING ERRCODE='42501';
    END IF;

    IF p_refund_request_id IS NULL OR v_status NOT IN ('accepted','rejected','unknown') THEN
        RAISE EXCEPTION 'A valid refund request and provider result are required.' USING ERRCODE='22023';
    END IF;

    SELECT * INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id
     FOR UPDATE;

    IF NOT FOUND OR v_request.status IS DISTINCT FROM 'provider_submitting' THEN
        RAISE EXCEPTION 'The refund request is not awaiting its first provider response.' USING ERRCODE='55000';
    END IF;

    UPDATE private.event_ticket_refund_requests
       SET status=CASE v_status
            WHEN 'accepted' THEN 'provider_accepted'
            WHEN 'rejected' THEN 'provider_rejected'
            ELSE 'provider_outcome_unknown'
       END,
       provider_status=v_status,
       provider_message=NULLIF(v_message,''),
       provider_response_at=pg_catalog.clock_timestamp(),
       updated_at=pg_catalog.clock_timestamp()
     WHERE id=p_refund_request_id;

    v_action := CASE v_status
        WHEN 'accepted' THEN 'provider_request_accepted'
        WHEN 'rejected' THEN 'provider_request_rejected'
        ELSE 'provider_outcome_unknown'
    END;
    v_provider_event_type := CASE v_status
        WHEN 'accepted' THEN 'provider_accepted'
        WHEN 'rejected' THEN 'provider_rejected'
        ELSE 'provider_outcome_unknown'
    END;

    INSERT INTO private.event_ticket_refund_provider_events(
        refund_request_id,transaction_id,event_type,provider_status,provider_message
    )
    VALUES(
        v_request.id,v_request.transaction_id,v_provider_event_type,v_status,NULLIF(v_message,'')
    );

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,action,reason
    )
    VALUES(
        v_request.id,v_request.church_id,v_action,NULLIF(v_message,'')
    );

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request.id,
        'status',CASE v_status
            WHEN 'accepted' THEN 'provider_accepted'
            WHEN 'rejected' THEN 'provider_rejected'
            ELSE 'provider_outcome_unknown'
        END
    );
END;
$function$;

ALTER FUNCTION public.record_event_ticket_refund_provider_result(uuid,text,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.record_event_ticket_refund_provider_result(uuid,text,text)
    FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.record_event_ticket_refund_provider_result(uuid,text,text)
    TO service_role;

CREATE FUNCTION public.confirm_event_ticket_refund_settlement(
    p_refund_request_id uuid,
    p_confirmed_amount numeric,
    p_confirmed_currency text,
    p_settlement_reference text,
    p_settled_at timestamptz,
    p_evidence_note text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request record;
    v_order record;
    v_ticket_used boolean;
    v_reference text := pg_catalog.btrim(COALESCE(p_settlement_reference,''));
    v_currency text := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_confirmed_currency,'')));
    v_note text := pg_catalog.btrim(COALESCE(p_evidence_note,''));
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE='42501';
    END IF;

    IF p_confirmed_amount IS NULL
       OR (p_confirmed_amount::text = ANY (ARRAY['NaN','Infinity','-Infinity']))
       OR pg_catalog.length(v_currency)<>3
       OR v_currency !~ '^[A-Z]{3}

    SELECT * INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_request.church_id,'events.refunds.confirm');

    IF v_request.status NOT IN ('provider_accepted','provider_outcome_unknown')
       OR v_actor IN (v_request.requested_by,v_request.reviewed_by,v_request.submitted_by) THEN
        RAISE EXCEPTION 'Only a different Finance operator may confirm a provider refund that has settlement evidence.' USING ERRCODE='42501';
    END IF;

    SELECT ticket_order.id,ticket_order.church_id,ticket_order.event_id,
           ticket_order.payment_status,ticket_order.ticket_status,
           transaction.id AS transaction_id,transaction.status AS transaction_status,
           transaction.merchant_reference
      INTO v_order
      FROM public.event_ticket_orders AS ticket_order
      JOIN public.transactions AS transaction
        ON transaction.id=ticket_order.transaction_id
     WHERE ticket_order.id=v_request.order_id
       AND ticket_order.transaction_id=v_request.transaction_id
     FOR UPDATE OF ticket_order,transaction;

    IF NOT FOUND
       OR v_order.church_id IS DISTINCT FROM v_request.church_id
       OR v_order.payment_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.ticket_status IS DISTINCT FROM 'ISSUED'
       OR v_order.transaction_status IS DISTINCT FROM 'COMPLETED' THEN
        RAISE EXCEPTION 'The original paid ticket has changed state; settlement must be reconciled manually.' USING ERRCODE='55000';
    END IF;

    IF p_confirmed_amount IS DISTINCT FROM v_request.refund_amount
       OR v_currency IS DISTINCT FROM v_request.currency_code
       OR p_confirmed_amount <> pg_catalog.round(p_confirmed_amount,v_request.currency_minor_unit_exponent::integer) THEN
        RAISE EXCEPTION 'The merchant-confirmed refund amount and currency must exactly match the original full ticket payment.'
            USING ERRCODE='23514';
    END IF;

    SELECT EXISTS (
        SELECT 1 FROM private.event_checkins AS checkin
         WHERE checkin.event_ticket_order_id=v_request.order_id
    ) INTO v_ticket_used;

    INSERT INTO private.event_ticket_refund_settlements(
        refund_request_id,church_id,transaction_id,settled_by,
        amount,currency_code,settled_at,settlement_reference,evidence_note
    )
    VALUES(
        v_request.id,v_request.church_id,v_request.transaction_id,v_actor,
        p_confirmed_amount,v_currency,p_settled_at,v_reference,v_note
    );

    UPDATE private.event_ticket_refund_requests
       SET status='confirmed',
           confirmed_by=v_actor,
           confirmed_at=pg_catalog.clock_timestamp(),
           ticket_used_before_refund=v_ticket_used,
           updated_at=pg_catalog.clock_timestamp()
     WHERE id=v_request.id;

    -- Preserve the original transaction as the immutable record of the amount paid.
    -- Only the ticket-order projection changes after independent settlement evidence.
    UPDATE public.event_ticket_orders
       SET payment_status='REFUNDED',
           ticket_status='REVOKED',
           ticket_revoked_at=COALESCE(ticket_revoked_at,pg_catalog.clock_timestamp()),
           fulfillment_error=CASE WHEN v_ticket_used
               THEN 'Refund confirmed after ticket check-in; attendance and accounting require Finance review.'
               ELSE NULL END
     WHERE id=v_request.order_id;

    -- Keep the registration row as admission history. The refunded order state
    -- prevents future check-in, and the attendee projection is marked revoked.
    UPDATE public.event_attendees
       SET status='revoked',
           updated_at=pg_catalog.clock_timestamp()
     WHERE event_ticket_order_id=v_request.order_id;

    -- Record a separate Accounting review source event; do not rewrite or reverse
    -- the original completed payment transaction automatically.
    INSERT INTO public.accounting_source_events(
        church_id,source_type,source_transaction_id,event_type,source_event_at,
        status,source_reference,source_amount,source_currency,functional_currency,
        exchange_rate,functional_amount,source_currency_minor_unit_exponent,error_message
    )
    SELECT
        v_request.church_id,'pesapal_transaction',v_request.transaction_id,
        'ticket_refund_confirmed',p_settled_at,'requires_review',
        pg_catalog.left(v_order.merchant_reference || ':REFUND',200),
        v_request.refund_amount,v_request.currency_code,NULL,NULL,NULL,
        v_request.currency_minor_unit_exponent,
        CASE WHEN v_ticket_used
             THEN 'Refund settlement confirmed after ticket check-in; verify admission and prepare the appropriate reversing journal.'
             ELSE 'Pesapal refund settlement confirmed; create/review the related accounting reversal separately.' END
    ON CONFLICT(church_id,source_type,source_transaction_id,event_type) DO NOTHING;

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,actor_user_id,action,reason,metadata
    )
    VALUES(
        v_request.id,v_request.church_id,v_actor,'settlement_confirmed',v_note,
        pg_catalog.jsonb_build_object(
            'settlement_reference',v_reference,
            'settled_at',p_settled_at,
            'ticket_used_before_refund',v_ticket_used,
            'accounting_status','requires_review'
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request.id,
        'status','confirmed',
        'ticket_status','REVOKED',
        'ticket_used_before_refund',v_ticket_used,
        'accounting_status','requires_review'
    );
END;
$function$;

ALTER FUNCTION public.confirm_event_ticket_refund_settlement(uuid,numeric,text,text,timestamp with time zone,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.confirm_event_ticket_refund_settlement(uuid,numeric,text,text,timestamp with time zone,text)
    FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.confirm_event_ticket_refund_settlement(uuid,numeric,text,text,timestamp with time zone,text)
    TO authenticated;

-- A provider timeout/ambiguous result must not permanently strand the buyer.
-- A separate Finance confirmer may clear the active hold only after independent
-- evidence that the merchant did not refund the payment. The original one-attempt
-- ledger remains, so no second provider submission is possible.
CREATE FUNCTION public.resolve_event_ticket_refund_not_settled(
    p_refund_request_id uuid,
    p_reconciliation_reference text,
    p_evidence_note text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request record;
    v_reference text := pg_catalog.btrim(COALESCE(p_reconciliation_reference,''));
    v_note text := pg_catalog.btrim(COALESCE(p_evidence_note,''));
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE='42501';
    END IF;

    IF pg_catalog.length(v_reference) NOT BETWEEN 4 AND 200
       OR pg_catalog.length(v_note) NOT BETWEEN 10 AND 1000 THEN
        RAISE EXCEPTION 'A merchant reconciliation reference and evidence note are required.' USING ERRCODE='22023';
    END IF;

    SELECT *
      INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_request.church_id,'events.refunds.confirm');

    IF v_request.status NOT IN ('provider_accepted','provider_outcome_unknown')
       OR v_actor IN (v_request.requested_by,v_request.reviewed_by,v_request.submitted_by) THEN
        RAISE EXCEPTION 'A different Finance confirmer must reconcile an accepted/unknown provider attempt.' USING ERRCODE='42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.event_ticket_orders AS ticket_order
          JOIN public.transactions AS transaction
            ON transaction.id=ticket_order.transaction_id
         WHERE ticket_order.id=v_request.order_id
           AND ticket_order.transaction_id=v_request.transaction_id
           AND ticket_order.payment_status='COMPLETED'
           AND ticket_order.ticket_status='ISSUED'
           AND transaction.status='COMPLETED'
           AND transaction.payment_type='event_ticket'
           AND pg_catalog.lower(COALESCE(transaction.payment_method,''))='pesapal'
    ) THEN
        RAISE EXCEPTION 'The original ticket/payment changed state. Finance must investigate rather than release the admission hold.' USING ERRCODE='55000';
    END IF;

    UPDATE private.event_ticket_refund_requests
       SET status='provider_rejected',
           provider_status='merchant_confirmed_not_refunded',
           provider_message=pg_catalog.left(v_reference || ': ' || v_note,500),
           provider_response_at=pg_catalog.clock_timestamp(),
           updated_at=pg_catalog.clock_timestamp()
     WHERE id=v_request.id;

    INSERT INTO private.event_ticket_refund_provider_events(
        refund_request_id,transaction_id,actor_user_id,event_type,provider_status,provider_message
    )
    VALUES(
        v_request.id,v_request.transaction_id,v_actor,
        'provider_rejected','merchant_confirmed_not_refunded',
        pg_catalog.left(v_reference || ': ' || v_note,500)
    );

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,actor_user_id,action,reason,metadata
    )
    VALUES(
        v_request.id,v_request.church_id,v_actor,'provider_request_rejected',v_note,
        pg_catalog.jsonb_build_object(
            'reconciliation_reference',v_reference,
            'resolution','merchant_confirmed_not_refunded',
            'provider_attempt_preserved',true,
            'resubmission_allowed',false
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request.id,
        'status','provider_rejected',
        'ticket_status','ISSUED',
        'resubmission_allowed',false
    );
END;
$function$;

ALTER FUNCTION public.resolve_event_ticket_refund_not_settled(uuid,text,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.resolve_event_ticket_refund_not_settled(uuid,text,text)
    FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.resolve_event_ticket_refund_not_settled(uuid,text,text)
    TO authenticated;

CREATE FUNCTION public.list_my_event_ticket_refunds()
RETURNS TABLE(
    refund_request_id uuid,
    order_id uuid,
    event_id uuid,
    request_reason text,
    refund_amount numeric,
    currency_code text,
    status text,
    requested_at timestamptz,
    confirmed_at timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT refund.id,refund.order_id,refund.event_id,refund.request_reason,
           refund.refund_amount,refund.currency_code,refund.status,
           refund.created_at,refund.confirmed_at
      FROM private.event_ticket_refund_requests AS refund
     WHERE refund.requested_by=auth.uid()
     ORDER BY refund.created_at DESC,refund.id DESC
     LIMIT 100;
$function$;

ALTER FUNCTION public.list_my_event_ticket_refunds() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.list_my_event_ticket_refunds() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.list_my_event_ticket_refunds() TO authenticated;

CREATE FUNCTION public.list_event_ticket_refunds(p_event_id uuid,p_status text DEFAULT NULL)
RETURNS TABLE(
    refund_request_id uuid,
    order_id uuid,
    event_id uuid,
    buyer_user_id uuid,
    buyer_name text,
    request_reason text,
    refund_amount numeric,
    currency_code text,
    status text,
    requested_at timestamptz,
    reviewed_at timestamptz,
    provider_response_at timestamptz,
    confirmed_at timestamptz,
    ticket_used_before_refund boolean
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
BEGIN
    IF auth.uid() IS NULL OR p_event_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and an event are required.' USING ERRCODE='42501';
    END IF;

    SELECT event_row.church_id INTO v_church_id
      FROM public.events AS event_row
     WHERE event_row.id=p_event_id;

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'Event not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_church_id,'events.refunds.read');

    RETURN QUERY
    SELECT refund.id,refund.order_id,refund.event_id,refund.buyer_user_id,
           COALESCE(NULLIF(profile.full_name,''),'Member'),
           refund.request_reason,refund.refund_amount,refund.currency_code,
           refund.status,refund.created_at,refund.reviewed_at,
           refund.provider_response_at,refund.confirmed_at,refund.ticket_used_before_refund
      FROM private.event_ticket_refund_requests AS refund
      JOIN public.profiles AS profile ON profile.id=refund.buyer_user_id
     WHERE refund.event_id=p_event_id
       AND (p_status IS NULL OR refund.status=p_status)
     ORDER BY refund.created_at DESC,refund.id DESC
     LIMIT 200;
END;
$function$;

ALTER FUNCTION public.list_event_ticket_refunds(uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.list_event_ticket_refunds(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.list_event_ticket_refunds(uuid,text) TO authenticated;

-- Extend the event-ticket Accounting vocabulary so a confirmed refund produces
-- a reviewable source event without changing the original payment transaction.
ALTER TABLE public.accounting_source_events
    DROP CONSTRAINT IF EXISTS accounting_source_events_event_ticket_chk;
ALTER TABLE public.accounting_source_events
    ADD CONSTRAINT accounting_source_events_event_ticket_chk
    CHECK (event_type IN (
        'payment_completed',
        'payment_reversed',
        'ticket_payment_completed',
        'ticket_payment_reversed',
        'ticket_revenue_recognized',
        'ticket_refund_confirmed'
    ));

ALTER TABLE public.accounting_source_events
    DROP CONSTRAINT IF EXISTS accounting_source_events_source_currency_chk;
ALTER TABLE public.accounting_source_events
    ADD CONSTRAINT accounting_source_events_source_currency_chk
    CHECK (
        (
            event_type IN (
                'ticket_payment_completed',
                'ticket_payment_reversed',
                'ticket_revenue_recognized',
                'ticket_refund_confirmed'
            )
            AND source_currency ~ '^[A-Z]{3}$'
        )
        OR
        (
            event_type IN ('payment_completed','payment_reversed')
            AND source_currency IN ('UGX','USD')
        )
    );

DO $postflight$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='private'
           AND table_name='event_ticket_refund_requests'
           AND column_name='status'
    ) THEN
        RAISE EXCEPTION 'Refund V1 private request table postflight failed.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_trigger
         WHERE tgrelid='private.event_checkins'::regclass
           AND tgname='event_ticket_checkins_refund_guard_trg'
           AND NOT tgisinternal
    ) THEN
        RAISE EXCEPTION 'Refund V1 check-in guard is missing.';
    END IF;

    IF pg_catalog.has_table_privilege('anon','private.event_ticket_refund_requests','SELECT')
       OR pg_catalog.has_table_privilege('authenticated','private.event_ticket_refund_requests','SELECT')
       OR pg_catalog.has_table_privilege('service_role','private.event_ticket_refund_requests','SELECT')
       OR pg_catalog.has_table_privilege('anon','private.event_ticket_refund_audit','SELECT')
       OR pg_catalog.has_table_privilege('authenticated','private.event_ticket_refund_audit','SELECT')
       OR pg_catalog.has_table_privilege('service_role','private.event_ticket_refund_audit','SELECT') THEN
        RAISE EXCEPTION 'Direct API-role table reads are not allowed for private refund records.';
    END IF;
END;
$postflight$;

COMMIT;
),
    CONSTRAINT event_ticket_refund_settlement_reference_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(settlement_reference)) BETWEEN 4 AND 200),
    CONSTRAINT event_ticket_refund_settlement_evidence_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(evidence_note)) BETWEEN 10 AND 1000)
);

CREATE TABLE private.event_ticket_refund_provider_events (
    id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    refund_request_id uuid NOT NULL REFERENCES private.event_ticket_refund_requests(id) ON DELETE RESTRICT,
    transaction_id uuid NOT NULL REFERENCES public.transactions(id) ON DELETE RESTRICT,
    actor_user_id uuid REFERENCES auth.users(id) ON DELETE RESTRICT,
    event_type text NOT NULL,
    provider_status text,
    provider_message text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT event_ticket_refund_provider_event_type_chk
        CHECK (event_type IN (
            'submission_started',
            'provider_accepted',
            'provider_rejected',
            'provider_outcome_unknown'
        )),
    CONSTRAINT event_ticket_refund_provider_event_message_chk
        CHECK (provider_message IS NULL OR pg_catalog.length(provider_message) <= 500)
);

CREATE UNIQUE INDEX event_ticket_refund_provider_one_attempt_uidx
    ON private.event_ticket_refund_provider_events(transaction_id)
    WHERE event_type='submission_started';
CREATE INDEX event_ticket_refund_provider_events_request_idx
    ON private.event_ticket_refund_provider_events(refund_request_id,created_at);

ALTER TABLE private.event_ticket_refund_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_requests FORCE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_audit ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_audit FORCE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_settlements ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_settlements FORCE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_provider_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.event_ticket_refund_provider_events FORCE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE private.event_ticket_refund_requests FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON TABLE private.event_ticket_refund_audit FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON TABLE private.event_ticket_refund_settlements FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON TABLE private.event_ticket_refund_provider_events FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION private.prevent_event_ticket_refund_audit_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Event ticket refund audit evidence is append-only.'
        USING ERRCODE='55000';
END;
$function$;

ALTER FUNCTION private.prevent_event_ticket_refund_audit_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.prevent_event_ticket_refund_audit_mutation()
    FROM PUBLIC,anon,authenticated,service_role;

CREATE TRIGGER event_ticket_refund_audit_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_refund_audit
FOR EACH ROW EXECUTE FUNCTION private.prevent_event_ticket_refund_audit_mutation();

CREATE TRIGGER event_ticket_refund_settlements_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_refund_settlements
FOR EACH ROW EXECUTE FUNCTION private.prevent_event_ticket_refund_audit_mutation();

CREATE TRIGGER event_ticket_refund_provider_events_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_refund_provider_events
FOR EACH ROW EXECUTE FUNCTION private.prevent_event_ticket_refund_audit_mutation();

-- Prevent admission once a refund has been requested and until it is rejected
-- or the confirmed refund revokes the ticket. The order lock serializes this
-- guard against a concurrent buyer request.
-- Serialize admission against refund requests by locking the paid order before checking refund state.
CREATE OR REPLACE FUNCTION public.event_ticket_check_in(
    p_event_id uuid,
    p_ticket_reference text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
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
         FOR UPDATE OF o, t;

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

        IF EXISTS (
            SELECT 1
              FROM private.event_ticket_refund_requests AS refund
             WHERE refund.order_id=v_order.id
               AND refund.status IN (
                    'requested','approved','provider_submitting',
                    'provider_accepted','provider_outcome_unknown'
               )
        ) THEN
            RAISE EXCEPTION 'This ticket has an active refund request and cannot be checked in while the request is being resolved.'
                USING ERRCODE='55000';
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
$function$;
ALTER FUNCTION public.event_ticket_check_in(uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_check_in(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.event_ticket_check_in(uuid,text) TO authenticated;

-- A buyer can request a full refund only for their own completed Pesapal member ticket.
-- Guest/manual tickets are deliberately excluded from this V1.
CREATE FUNCTION public.request_event_ticket_refund(p_order_id uuid,p_reason text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_order record;
    v_request_id uuid;
    v_reason text := pg_catalog.btrim(COALESCE(p_reason,''));
BEGIN
    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'Sign in to request a ticket refund.' USING ERRCODE='42501';
    END IF;

    IF p_order_id IS NULL OR pg_catalog.length(v_reason) NOT BETWEEN 10 AND 1000 THEN
        RAISE EXCEPTION 'A valid ticket and a refund reason of at least 10 characters are required.' USING ERRCODE='22023';
    END IF;

    SELECT
        ticket_order.id AS order_id,
        ticket_order.church_id,
        ticket_order.event_id,
        ticket_order.buyer_user_id,
        ticket_order.transaction_id,
        ticket_order.merchant_reference,
        ticket_order.amount,
        ticket_order.currency_code,
        ticket_order.currency_minor_unit_exponent,
        ticket_order.payment_status,
        ticket_order.ticket_status,
        transaction.id AS tx_id,
        transaction.user_id,
        transaction.payment_type,
        pg_catalog.lower(COALESCE(transaction.payment_method,'')) AS payment_method,
        transaction.status AS transaction_status,
        transaction.merchant_reference AS transaction_reference,
        transaction.amount AS transaction_amount,
        pg_catalog.upper(COALESCE(transaction.currency,'')) AS transaction_currency,
        event_row.church_id AS event_church_id,
        event_row.event_date
    INTO v_order
    FROM public.event_ticket_orders AS ticket_order
    JOIN public.transactions AS transaction
      ON transaction.id=ticket_order.transaction_id
    JOIN public.events AS event_row
      ON event_row.id=ticket_order.event_id
    WHERE ticket_order.id=p_order_id
    FOR UPDATE OF ticket_order,transaction;

    IF NOT FOUND
       OR v_order.buyer_user_id IS DISTINCT FROM v_actor
       OR v_order.user_id IS DISTINCT FROM v_actor
       OR v_order.church_id IS DISTINCT FROM v_order.event_church_id
       OR v_order.payment_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.ticket_status IS DISTINCT FROM 'ISSUED'
       OR v_order.transaction_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.payment_type IS DISTINCT FROM 'event_ticket'
       OR v_order.payment_method IS DISTINCT FROM 'pesapal'
       OR v_order.merchant_reference IS DISTINCT FROM v_order.transaction_reference
       OR v_order.amount IS DISTINCT FROM v_order.transaction_amount
       OR v_order.currency_code IS DISTINCT FROM v_order.transaction_currency
       OR v_order.event_date <= pg_catalog.clock_timestamp()
       OR NOT EXISTS (
            SELECT 1
              FROM public.profiles AS buyer_profile
             WHERE buyer_profile.id=v_actor
               AND buyer_profile.church_id=v_order.church_id
               AND buyer_profile.status='active'
               AND buyer_profile.is_blocked IS FALSE
       )
       OR v_order.merchant_reference !~* '^BM-TICKET-[0-9a-f-]{36}
        RAISE EXCEPTION 'Only your own unused completed Pesapal member ticket at an upcoming event can be submitted for refund.'
            USING ERRCODE='42501';
    END IF;

    IF EXISTS (
        SELECT 1 FROM private.event_checkins AS checkin
         WHERE checkin.event_ticket_order_id=v_order.order_id
    ) THEN
        RAISE EXCEPTION 'A ticket that has already been checked in is not eligible for a refund request.'
            USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM private.event_ticket_provider_confirmations AS confirmation
         WHERE confirmation.transaction_id=v_order.tx_id
           AND confirmation.order_id=v_order.order_id
           AND confirmation.merchant_reference=v_order.merchant_reference
    ) THEN
        RAISE EXCEPTION 'The Pesapal confirmation reference is not available for this payment. Contact Finance for provider verification.'
            USING ERRCODE='55000';
    END IF;

    INSERT INTO private.event_ticket_refund_requests(
        church_id,event_id,order_id,transaction_id,buyer_user_id,requested_by,
        request_reason,refund_amount,currency_code,currency_minor_unit_exponent,status
    )
    VALUES(
        v_order.church_id,v_order.event_id,v_order.order_id,v_order.tx_id,
        v_actor,v_actor,v_reason,v_order.amount,v_order.currency_code,
        v_order.currency_minor_unit_exponent,'requested'
    )
    RETURNING id INTO v_request_id;

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,actor_user_id,action,reason,metadata
    )
    VALUES(
        v_request_id,v_order.church_id,v_actor,'request_created',v_reason,
        pg_catalog.jsonb_build_object(
            'order_id',v_order.order_id,
            'transaction_id',v_order.tx_id,
            'refund_amount',v_order.amount,
            'currency_code',v_order.currency_code,
            'refund_policy','full_refund_only_v1'
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request_id,
        'status','requested',
        'amount',v_order.amount,
        'currency_code',v_order.currency_code
    );
END;
$function$;

ALTER FUNCTION public.request_event_ticket_refund(uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.request_event_ticket_refund(uuid,text) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.request_event_ticket_refund(uuid,text) TO authenticated;

CREATE FUNCTION public.review_event_ticket_refund(
    p_refund_request_id uuid,
    p_decision text,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request record;
    v_decision text := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_decision,'')));
    v_reason text := pg_catalog.btrim(COALESCE(p_reason,''));
    v_next_status text;
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE='42501';
    END IF;

    IF v_decision NOT IN ('approve','reject')
       OR pg_catalog.length(v_reason) NOT BETWEEN 5 AND 1000 THEN
        RAISE EXCEPTION 'Choose approve or reject and provide a reason of at least 5 characters.' USING ERRCODE='22023';
    END IF;

    SELECT *
      INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_request.church_id,'events.refunds.approve');

    IF v_actor=v_request.requested_by THEN
        RAISE EXCEPTION 'The refund requester cannot approve or reject their own request.' USING ERRCODE='42501';
    END IF;

    IF v_request.status IS DISTINCT FROM 'requested' THEN
        RAISE EXCEPTION 'Only a newly requested refund can be approved or rejected.' USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.events AS event_row
         WHERE event_row.id=v_request.event_id
           AND event_row.event_date > pg_catalog.clock_timestamp()
    ) THEN
        RAISE EXCEPTION 'Refund approval is available only before the event starts.' USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.event_ticket_orders AS ticket_order
          JOIN public.transactions AS transaction
            ON transaction.id=ticket_order.transaction_id
         WHERE ticket_order.id=v_request.order_id
           AND ticket_order.payment_status='COMPLETED'
           AND ticket_order.ticket_status='ISSUED'
           AND transaction.status='COMPLETED'
           AND transaction.payment_type='event_ticket'
           AND pg_catalog.lower(COALESCE(transaction.payment_method,''))='pesapal'
    ) THEN
        RAISE EXCEPTION 'The original paid ticket is no longer eligible for a refund submission.' USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM private.event_checkins AS checkin
         WHERE checkin.event_ticket_order_id=v_request.order_id
    ) THEN
        RAISE EXCEPTION 'The ticket was checked in after the request; Finance must review it before approval.' USING ERRCODE='55000';
    END IF;

    v_next_status := CASE WHEN v_decision='approve' THEN 'approved' ELSE 'rejected' END;

    UPDATE private.event_ticket_refund_requests
       SET status=v_next_status,
           reviewed_by=v_actor,
           reviewed_at=pg_catalog.clock_timestamp(),
           review_reason=v_reason,
           updated_at=pg_catalog.clock_timestamp()
     WHERE id=p_refund_request_id;

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,actor_user_id,action,reason
    )
    VALUES(
        p_refund_request_id,v_request.church_id,v_actor,
        CASE WHEN v_decision='approve' THEN 'approved' ELSE 'rejected' END,
        v_reason
    );

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',p_refund_request_id,
        'status',v_next_status
    );
END;
$function$;

ALTER FUNCTION public.review_event_ticket_refund(uuid,text,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.review_event_ticket_refund(uuid,text,text) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.review_event_ticket_refund(uuid,text,text) TO authenticated;

CREATE FUNCTION public.get_event_ticket_refund_submission_context(p_refund_request_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request record;
    v_actor_name text;
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE='42501';
    END IF;

    SELECT *
      INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_request.church_id,'events.refunds.submit');

    IF v_request.status IS DISTINCT FROM 'approved'
       OR v_actor IN (v_request.requested_by,v_request.reviewed_by) THEN
        RAISE EXCEPTION 'A different authorized Finance operator must submit an approved refund.' USING ERRCODE='42501';
    END IF;

    SELECT pg_catalog.left(pg_catalog.btrim(COALESCE(profile.full_name,'')),80)
      INTO v_actor_name
      FROM public.profiles AS profile
     WHERE profile.id=v_actor
       AND profile.church_id=v_request.church_id
       AND profile.status='active'
       AND profile.is_blocked IS FALSE;

    IF v_actor_name IS NULL OR v_actor_name='' THEN
        RAISE EXCEPTION 'The authorized Finance operator profile is unavailable.' USING ERRCODE='42501';
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request.id,
        'church_id',v_request.church_id,
        'transaction_id',v_request.transaction_id,
        'amount',v_request.refund_amount,
        'currency_code',v_request.currency_code,
        'currency_minor_unit_exponent',v_request.currency_minor_unit_exponent,
        'request_reason',v_request.request_reason,
        'username',v_actor_name
    );
END;
$function$;

ALTER FUNCTION public.get_event_ticket_refund_submission_context(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_event_ticket_refund_submission_context(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_event_ticket_refund_submission_context(uuid) TO authenticated;

CREATE FUNCTION public.claim_event_ticket_refund_provider_submission(p_refund_request_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request record;
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE='42501';
    END IF;

    SELECT *
      INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_request.church_id,'events.refunds.submit');

    IF v_actor IN (v_request.requested_by,v_request.reviewed_by) THEN
        RAISE EXCEPTION 'The refund requester and reviewer cannot submit the provider refund.' USING ERRCODE='42501';
    END IF;

    IF v_request.status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'Only an internally approved refund can be submitted to Pesapal.' USING ERRCODE='55000';
    END IF;

    -- Lock the original ticket and payment while the one-time claim is made.
    -- This serializes the claim with a concurrent provider reversal or ticket change.
    PERFORM 1
      FROM public.event_ticket_orders AS ticket_order
      JOIN public.transactions AS transaction
        ON transaction.id=ticket_order.transaction_id
     WHERE ticket_order.id=v_request.order_id
       AND ticket_order.transaction_id=v_request.transaction_id
     FOR UPDATE OF ticket_order,transaction;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The original ticket or payment record no longer exists.' USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.event_ticket_orders AS ticket_order
          JOIN public.transactions AS transaction
            ON transaction.id=ticket_order.transaction_id
         WHERE ticket_order.id=v_request.order_id
           AND ticket_order.transaction_id=v_request.transaction_id
           AND ticket_order.church_id=v_request.church_id
           AND ticket_order.buyer_user_id=v_request.buyer_user_id
           AND ticket_order.amount=v_request.refund_amount
           AND ticket_order.currency_code=v_request.currency_code
           AND ticket_order.payment_status='COMPLETED'
           AND ticket_order.ticket_status='ISSUED'
           AND transaction.id=v_request.transaction_id
           AND transaction.church_id=v_request.church_id
           AND transaction.user_id=v_request.buyer_user_id
           AND transaction.amount=v_request.refund_amount
           AND pg_catalog.upper(COALESCE(transaction.currency,''))=v_request.currency_code
           AND transaction.status='COMPLETED'
           AND transaction.payment_type='event_ticket'
           AND pg_catalog.lower(COALESCE(transaction.payment_method,''))='pesapal'
           AND transaction.merchant_reference=ticket_order.merchant_reference
           AND EXISTS (
                SELECT 1 FROM public.events AS event_row
                 WHERE event_row.id=ticket_order.event_id
                   AND event_row.event_date > pg_catalog.clock_timestamp()
           )
    ) THEN
        RAISE EXCEPTION 'The original completed Pesapal payment or issued ticket changed; refund submission is blocked.'
            USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM private.event_checkins AS checkin
         WHERE checkin.event_ticket_order_id=v_request.order_id
    ) THEN
        RAISE EXCEPTION 'A checked-in ticket cannot be submitted for refund.' USING ERRCODE='55000';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM private.event_ticket_provider_confirmations AS confirmation
         WHERE confirmation.transaction_id=v_request.transaction_id
           AND confirmation.order_id=v_request.order_id
    ) THEN
        RAISE EXCEPTION 'The private Pesapal confirmation reference is unavailable; do not submit a refund.' USING ERRCODE='55000';
    END IF;

    IF EXISTS (
        SELECT 1 FROM private.event_ticket_refund_provider_events AS provider_event
         WHERE provider_event.transaction_id=v_request.transaction_id
           AND provider_event.event_type='submission_started'
    ) THEN
        RAISE EXCEPTION 'A provider refund request has already been attempted for this payment. Reconcile it manually; do not resubmit.' USING ERRCODE='55000';
    END IF;

    UPDATE private.event_ticket_refund_requests
       SET status='provider_submitting',
           submitted_by=v_actor,
           submission_started_at=pg_catalog.clock_timestamp(),
           updated_at=pg_catalog.clock_timestamp()
     WHERE id=p_refund_request_id;

    INSERT INTO private.event_ticket_refund_provider_events(
        refund_request_id,transaction_id,actor_user_id,event_type
    )
    VALUES(p_refund_request_id,v_request.transaction_id,v_actor,'submission_started');

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,actor_user_id,action
    )
    VALUES(p_refund_request_id,v_request.church_id,v_actor,'provider_submission_started');

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request.id,
        'church_id',v_request.church_id,
        'transaction_id',v_request.transaction_id,
        'amount',v_request.refund_amount,
        'currency_code',v_request.currency_code,
        'currency_minor_unit_exponent',v_request.currency_minor_unit_exponent,
        'request_reason',v_request.request_reason
    );
END;
$function$;

ALTER FUNCTION public.claim_event_ticket_refund_provider_submission(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.claim_event_ticket_refund_provider_submission(uuid) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.claim_event_ticket_refund_provider_submission(uuid) TO authenticated;

CREATE FUNCTION public.record_event_ticket_refund_provider_result(
    p_refund_request_id uuid,
    p_provider_status text,
    p_provider_message text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_role text := COALESCE(auth.role(),pg_catalog.current_setting('request.jwt.claim.role',TRUE),'');
    v_request record;
    v_status text := pg_catalog.lower(pg_catalog.btrim(COALESCE(p_provider_status,'')));
    v_message text := pg_catalog.left(pg_catalog.btrim(COALESCE(p_provider_message,'')),500);
    v_action text;
    v_provider_event_type text;
BEGIN
    IF v_role IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Only the trusted server refund integration may record Pesapal responses.' USING ERRCODE='42501';
    END IF;

    IF p_refund_request_id IS NULL OR v_status NOT IN ('accepted','rejected','unknown') THEN
        RAISE EXCEPTION 'A valid refund request and provider result are required.' USING ERRCODE='22023';
    END IF;

    SELECT * INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id
     FOR UPDATE;

    IF NOT FOUND OR v_request.status IS DISTINCT FROM 'provider_submitting' THEN
        RAISE EXCEPTION 'The refund request is not awaiting its first provider response.' USING ERRCODE='55000';
    END IF;

    UPDATE private.event_ticket_refund_requests
       SET status=CASE v_status
            WHEN 'accepted' THEN 'provider_accepted'
            WHEN 'rejected' THEN 'provider_rejected'
            ELSE 'provider_outcome_unknown'
       END,
       provider_status=v_status,
       provider_message=NULLIF(v_message,''),
       provider_response_at=pg_catalog.clock_timestamp(),
       updated_at=pg_catalog.clock_timestamp()
     WHERE id=p_refund_request_id;

    v_action := CASE v_status
        WHEN 'accepted' THEN 'provider_request_accepted'
        WHEN 'rejected' THEN 'provider_request_rejected'
        ELSE 'provider_outcome_unknown'
    END;
    v_provider_event_type := CASE v_status
        WHEN 'accepted' THEN 'provider_accepted'
        WHEN 'rejected' THEN 'provider_rejected'
        ELSE 'provider_outcome_unknown'
    END;

    INSERT INTO private.event_ticket_refund_provider_events(
        refund_request_id,transaction_id,event_type,provider_status,provider_message
    )
    VALUES(
        v_request.id,v_request.transaction_id,v_provider_event_type,v_status,NULLIF(v_message,'')
    );

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,action,reason
    )
    VALUES(
        v_request.id,v_request.church_id,v_action,NULLIF(v_message,'')
    );

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request.id,
        'status',CASE v_status
            WHEN 'accepted' THEN 'provider_accepted'
            WHEN 'rejected' THEN 'provider_rejected'
            ELSE 'provider_outcome_unknown'
        END
    );
END;
$function$;

ALTER FUNCTION public.record_event_ticket_refund_provider_result(uuid,text,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.record_event_ticket_refund_provider_result(uuid,text,text)
    FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.record_event_ticket_refund_provider_result(uuid,text,text)
    TO service_role;

CREATE FUNCTION public.confirm_event_ticket_refund_settlement(
    p_refund_request_id uuid,
    p_confirmed_amount numeric,
    p_confirmed_currency text,
    p_settlement_reference text,
    p_settled_at timestamptz,
    p_evidence_note text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request record;
    v_order record;
    v_ticket_used boolean;
    v_reference text := pg_catalog.btrim(COALESCE(p_settlement_reference,''));
    v_currency text := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_confirmed_currency,'')));
    v_note text := pg_catalog.btrim(COALESCE(p_evidence_note,''));
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE='42501';
    END IF;

    IF p_confirmed_amount IS NULL
       OR (p_confirmed_amount::text = ANY (ARRAY['NaN','Infinity','-Infinity']))
       OR pg_catalog.length(v_currency)<>3
       OR v_currency !~ '^[A-Z]{3}

    SELECT * INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_request.church_id,'events.refunds.confirm');

    IF v_request.status NOT IN ('provider_accepted','provider_outcome_unknown')
       OR v_actor IN (v_request.requested_by,v_request.reviewed_by,v_request.submitted_by) THEN
        RAISE EXCEPTION 'Only a different Finance operator may confirm a provider refund that has settlement evidence.' USING ERRCODE='42501';
    END IF;

    SELECT ticket_order.id,ticket_order.church_id,ticket_order.event_id,
           ticket_order.payment_status,ticket_order.ticket_status,
           transaction.id AS transaction_id,transaction.status AS transaction_status,
           transaction.merchant_reference
      INTO v_order
      FROM public.event_ticket_orders AS ticket_order
      JOIN public.transactions AS transaction
        ON transaction.id=ticket_order.transaction_id
     WHERE ticket_order.id=v_request.order_id
       AND ticket_order.transaction_id=v_request.transaction_id
     FOR UPDATE OF ticket_order,transaction;

    IF NOT FOUND
       OR v_order.church_id IS DISTINCT FROM v_request.church_id
       OR v_order.payment_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.ticket_status IS DISTINCT FROM 'ISSUED'
       OR v_order.transaction_status IS DISTINCT FROM 'COMPLETED' THEN
        RAISE EXCEPTION 'The original paid ticket has changed state; settlement must be reconciled manually.' USING ERRCODE='55000';
    END IF;

    IF p_confirmed_amount IS DISTINCT FROM v_request.refund_amount
       OR v_currency IS DISTINCT FROM v_request.currency_code
       OR p_confirmed_amount <> pg_catalog.round(p_confirmed_amount,v_request.currency_minor_unit_exponent::integer) THEN
        RAISE EXCEPTION 'The merchant-confirmed refund amount and currency must exactly match the original full ticket payment.'
            USING ERRCODE='23514';
    END IF;

    SELECT EXISTS (
        SELECT 1 FROM private.event_checkins AS checkin
         WHERE checkin.event_ticket_order_id=v_request.order_id
    ) INTO v_ticket_used;

    INSERT INTO private.event_ticket_refund_settlements(
        refund_request_id,church_id,transaction_id,settled_by,
        amount,currency_code,settled_at,settlement_reference,evidence_note
    )
    VALUES(
        v_request.id,v_request.church_id,v_request.transaction_id,v_actor,
        p_confirmed_amount,v_currency,p_settled_at,v_reference,v_note
    );

    UPDATE private.event_ticket_refund_requests
       SET status='confirmed',
           confirmed_by=v_actor,
           confirmed_at=pg_catalog.clock_timestamp(),
           ticket_used_before_refund=v_ticket_used,
           updated_at=pg_catalog.clock_timestamp()
     WHERE id=v_request.id;

    -- Preserve the original transaction as the immutable record of the amount paid.
    -- Only the ticket-order projection changes after independent settlement evidence.
    UPDATE public.event_ticket_orders
       SET payment_status='REFUNDED',
           ticket_status='REVOKED',
           ticket_revoked_at=COALESCE(ticket_revoked_at,pg_catalog.clock_timestamp()),
           fulfillment_error=CASE WHEN v_ticket_used
               THEN 'Refund confirmed after ticket check-in; attendance and accounting require Finance review.'
               ELSE NULL END
     WHERE id=v_request.order_id;

    -- Keep the registration row as admission history. The refunded order state
    -- prevents future check-in, and the attendee projection is marked revoked.
    UPDATE public.event_attendees
       SET status='revoked',
           updated_at=pg_catalog.clock_timestamp()
     WHERE event_ticket_order_id=v_request.order_id;

    -- Record a separate Accounting review source event; do not rewrite or reverse
    -- the original completed payment transaction automatically.
    INSERT INTO public.accounting_source_events(
        church_id,source_type,source_transaction_id,event_type,source_event_at,
        status,source_reference,source_amount,source_currency,functional_currency,
        exchange_rate,functional_amount,source_currency_minor_unit_exponent,error_message
    )
    SELECT
        v_request.church_id,'pesapal_transaction',v_request.transaction_id,
        'ticket_refund_confirmed',p_settled_at,'requires_review',
        pg_catalog.left(v_order.merchant_reference || ':REFUND',200),
        v_request.refund_amount,v_request.currency_code,NULL,NULL,NULL,
        v_request.currency_minor_unit_exponent,
        CASE WHEN v_ticket_used
             THEN 'Refund settlement confirmed after ticket check-in; verify admission and prepare the appropriate reversing journal.'
             ELSE 'Pesapal refund settlement confirmed; create/review the related accounting reversal separately.' END
    ON CONFLICT(church_id,source_type,source_transaction_id,event_type) DO NOTHING;

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,actor_user_id,action,reason,metadata
    )
    VALUES(
        v_request.id,v_request.church_id,v_actor,'settlement_confirmed',v_note,
        pg_catalog.jsonb_build_object(
            'settlement_reference',v_reference,
            'settled_at',p_settled_at,
            'ticket_used_before_refund',v_ticket_used,
            'accounting_status','requires_review'
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request.id,
        'status','confirmed',
        'ticket_status','REVOKED',
        'ticket_used_before_refund',v_ticket_used,
        'accounting_status','requires_review'
    );
END;
$function$;

ALTER FUNCTION public.confirm_event_ticket_refund_settlement(uuid,numeric,text,text,timestamp with time zone,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.confirm_event_ticket_refund_settlement(uuid,numeric,text,text,timestamp with time zone,text)
    FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.confirm_event_ticket_refund_settlement(uuid,numeric,text,text,timestamp with time zone,text)
    TO authenticated;

-- A provider timeout/ambiguous result must not permanently strand the buyer.
-- A separate Finance confirmer may clear the active hold only after independent
-- evidence that the merchant did not refund the payment. The original one-attempt
-- ledger remains, so no second provider submission is possible.
CREATE FUNCTION public.resolve_event_ticket_refund_not_settled(
    p_refund_request_id uuid,
    p_reconciliation_reference text,
    p_evidence_note text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor uuid := auth.uid();
    v_request record;
    v_reference text := pg_catalog.btrim(COALESCE(p_reconciliation_reference,''));
    v_note text := pg_catalog.btrim(COALESCE(p_evidence_note,''));
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE='42501';
    END IF;

    IF pg_catalog.length(v_reference) NOT BETWEEN 4 AND 200
       OR pg_catalog.length(v_note) NOT BETWEEN 10 AND 1000 THEN
        RAISE EXCEPTION 'A merchant reconciliation reference and evidence note are required.' USING ERRCODE='22023';
    END IF;

    SELECT *
      INTO v_request
      FROM private.event_ticket_refund_requests
     WHERE id=p_refund_request_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_request.church_id,'events.refunds.confirm');

    IF v_request.status NOT IN ('provider_accepted','provider_outcome_unknown')
       OR v_actor IN (v_request.requested_by,v_request.reviewed_by,v_request.submitted_by) THEN
        RAISE EXCEPTION 'A different Finance confirmer must reconcile an accepted/unknown provider attempt.' USING ERRCODE='42501';
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.event_ticket_orders AS ticket_order
          JOIN public.transactions AS transaction
            ON transaction.id=ticket_order.transaction_id
         WHERE ticket_order.id=v_request.order_id
           AND ticket_order.transaction_id=v_request.transaction_id
           AND ticket_order.payment_status='COMPLETED'
           AND ticket_order.ticket_status='ISSUED'
           AND transaction.status='COMPLETED'
           AND transaction.payment_type='event_ticket'
           AND pg_catalog.lower(COALESCE(transaction.payment_method,''))='pesapal'
    ) THEN
        RAISE EXCEPTION 'The original ticket/payment changed state. Finance must investigate rather than release the admission hold.' USING ERRCODE='55000';
    END IF;

    UPDATE private.event_ticket_refund_requests
       SET status='provider_rejected',
           provider_status='merchant_confirmed_not_refunded',
           provider_message=pg_catalog.left(v_reference || ': ' || v_note,500),
           provider_response_at=pg_catalog.clock_timestamp(),
           updated_at=pg_catalog.clock_timestamp()
     WHERE id=v_request.id;

    INSERT INTO private.event_ticket_refund_provider_events(
        refund_request_id,transaction_id,actor_user_id,event_type,provider_status,provider_message
    )
    VALUES(
        v_request.id,v_request.transaction_id,v_actor,
        'provider_rejected','merchant_confirmed_not_refunded',
        pg_catalog.left(v_reference || ': ' || v_note,500)
    );

    INSERT INTO private.event_ticket_refund_audit(
        refund_request_id,church_id,actor_user_id,action,reason,metadata
    )
    VALUES(
        v_request.id,v_request.church_id,v_actor,'provider_request_rejected',v_note,
        pg_catalog.jsonb_build_object(
            'reconciliation_reference',v_reference,
            'resolution','merchant_confirmed_not_refunded',
            'provider_attempt_preserved',true,
            'resubmission_allowed',false
        )
    );

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id',v_request.id,
        'status','provider_rejected',
        'ticket_status','ISSUED',
        'resubmission_allowed',false
    );
END;
$function$;

ALTER FUNCTION public.resolve_event_ticket_refund_not_settled(uuid,text,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.resolve_event_ticket_refund_not_settled(uuid,text,text)
    FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.resolve_event_ticket_refund_not_settled(uuid,text,text)
    TO authenticated;

CREATE FUNCTION public.list_my_event_ticket_refunds()
RETURNS TABLE(
    refund_request_id uuid,
    order_id uuid,
    event_id uuid,
    request_reason text,
    refund_amount numeric,
    currency_code text,
    status text,
    requested_at timestamptz,
    confirmed_at timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT refund.id,refund.order_id,refund.event_id,refund.request_reason,
           refund.refund_amount,refund.currency_code,refund.status,
           refund.created_at,refund.confirmed_at
      FROM private.event_ticket_refund_requests AS refund
     WHERE refund.requested_by=auth.uid()
     ORDER BY refund.created_at DESC,refund.id DESC
     LIMIT 100;
$function$;

ALTER FUNCTION public.list_my_event_ticket_refunds() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.list_my_event_ticket_refunds() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.list_my_event_ticket_refunds() TO authenticated;

CREATE FUNCTION public.list_event_ticket_refunds(p_event_id uuid,p_status text DEFAULT NULL)
RETURNS TABLE(
    refund_request_id uuid,
    order_id uuid,
    event_id uuid,
    buyer_user_id uuid,
    buyer_name text,
    request_reason text,
    refund_amount numeric,
    currency_code text,
    status text,
    requested_at timestamptz,
    reviewed_at timestamptz,
    provider_response_at timestamptz,
    confirmed_at timestamptz,
    ticket_used_before_refund boolean
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_church_id uuid;
BEGIN
    IF auth.uid() IS NULL OR p_event_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and an event are required.' USING ERRCODE='42501';
    END IF;

    SELECT event_row.church_id INTO v_church_id
      FROM public.events AS event_row
     WHERE event_row.id=p_event_id;

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'Event not found.' USING ERRCODE='P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(v_church_id,'events.refunds.read');

    RETURN QUERY
    SELECT refund.id,refund.order_id,refund.event_id,refund.buyer_user_id,
           COALESCE(NULLIF(profile.full_name,''),'Member'),
           refund.request_reason,refund.refund_amount,refund.currency_code,
           refund.status,refund.created_at,refund.reviewed_at,
           refund.provider_response_at,refund.confirmed_at,refund.ticket_used_before_refund
      FROM private.event_ticket_refund_requests AS refund
      JOIN public.profiles AS profile ON profile.id=refund.buyer_user_id
     WHERE refund.event_id=p_event_id
       AND (p_status IS NULL OR refund.status=p_status)
     ORDER BY refund.created_at DESC,refund.id DESC
     LIMIT 200;
END;
$function$;

ALTER FUNCTION public.list_event_ticket_refunds(uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.list_event_ticket_refunds(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.list_event_ticket_refunds(uuid,text) TO authenticated;

-- Extend the event-ticket Accounting vocabulary so a confirmed refund produces
-- a reviewable source event without changing the original payment transaction.
ALTER TABLE public.accounting_source_events
    DROP CONSTRAINT IF EXISTS accounting_source_events_event_ticket_chk;
ALTER TABLE public.accounting_source_events
    ADD CONSTRAINT accounting_source_events_event_ticket_chk
    CHECK (event_type IN (
        'payment_completed',
        'payment_reversed',
        'ticket_payment_completed',
        'ticket_payment_reversed',
        'ticket_revenue_recognized',
        'ticket_refund_confirmed'
    ));

ALTER TABLE public.accounting_source_events
    DROP CONSTRAINT IF EXISTS accounting_source_events_source_currency_chk;
ALTER TABLE public.accounting_source_events
    ADD CONSTRAINT accounting_source_events_source_currency_chk
    CHECK (
        (
            event_type IN (
                'ticket_payment_completed',
                'ticket_payment_reversed',
                'ticket_revenue_recognized',
                'ticket_refund_confirmed'
            )
            AND source_currency ~ '^[A-Z]{3}$'
        )
        OR
        (
            event_type IN ('payment_completed','payment_reversed')
            AND source_currency IN ('UGX','USD')
        )
    );

DO $postflight$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
         WHERE table_schema='private'
           AND table_name='event_ticket_refund_requests'
           AND column_name='status'
    ) THEN
        RAISE EXCEPTION 'Refund V1 private request table postflight failed.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_catalog.pg_trigger
         WHERE tgrelid='private.event_checkins'::regclass
           AND tgname='event_ticket_checkins_refund_guard_trg'
           AND NOT tgisinternal
    ) THEN
        RAISE EXCEPTION 'Refund V1 check-in guard is missing.';
    END IF;

    IF pg_catalog.has_table_privilege('anon','private.event_ticket_refund_requests','SELECT')
       OR pg_catalog.has_table_privilege('authenticated','private.event_ticket_refund_requests','SELECT')
       OR pg_catalog.has_table_privilege('service_role','private.event_ticket_refund_requests','SELECT')
       OR pg_catalog.has_table_privilege('anon','private.event_ticket_refund_audit','SELECT')
       OR pg_catalog.has_table_privilege('authenticated','private.event_ticket_refund_audit','SELECT')
       OR pg_catalog.has_table_privilege('service_role','private.event_ticket_refund_audit','SELECT') THEN
        RAISE EXCEPTION 'Direct API-role table reads are not allowed for private refund records.';
    END IF;
END;
$postflight$;

COMMIT;
