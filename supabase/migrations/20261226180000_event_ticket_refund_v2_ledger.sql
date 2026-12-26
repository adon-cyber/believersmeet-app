-- BelieversMeet — Event Ticket Refund V2 private ledger foundation
-- Private request, decision, provider-attempt and settlement-evidence records.
-- Additive source-only migration. Not applied to Staging or Production.
-- No role mappings are granted by this migration; refund approver assignment
-- remains an explicit product/control-owner decision.
--
-- This tranche creates the protected ledger and its maker-checker/provider-claim
-- RPC contracts. It does not call Pesapal, confirm settlement, change payment
-- transactions, revoke tickets, or authorize a refund eligibility policy.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Event-ticket refund ledger migration must be installed by postgres.';
    END IF;

    IF to_regnamespace('private') IS NULL
       OR to_regclass('public.churches') IS NULL
       OR to_regclass('public.events') IS NULL
       OR to_regclass('public.transactions') IS NULL
       OR to_regclass('public.event_ticket_orders') IS NULL
       OR to_regclass('private.event_ticket_guest_attendees') IS NULL
       OR to_regclass('public.church_financial_roles') IS NULL
       OR to_regclass('public.church_financial_role_permissions') IS NULL
       OR to_regclass('public.church_financial_user_roles') IS NULL
       OR to_regclass('auth.users') IS NULL THEN
        RAISE EXCEPTION 'Refund ledger prerequisites are missing.';
    END IF;

    IF to_regprocedure('auth.uid()') IS NULL
       OR to_regprocedure('auth.role()') IS NULL
       OR to_regprocedure('public.assert_church_accounting_permission(uuid,text)') IS NULL
       OR to_regprocedure('public.has_church_financial_permission(uuid,text)') IS NULL THEN
        RAISE EXCEPTION 'Refund ledger requires the existing Supabase identity and church-financial permission helpers.';
    END IF;

    IF to_regclass('public.transactions_accounting_church_id_id_uk') IS NULL
       OR to_regclass('public.event_ticket_orders_church_id_id_uk') IS NULL THEN
        RAISE EXCEPTION 'Refund ledger requires church-scoped composite keys on transactions and ticket orders.';
    END IF;

    IF EXISTS (
        SELECT 1
          FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'event_ticket_orders'
           AND column_name IN (
               'church_id','event_id','buyer_user_id','merchant_reference',
               'transaction_id','amount','currency_code',
               'currency_minor_unit_exponent','payment_status','ticket_status'
           )
         GROUP BY table_name
        HAVING count(*) <> 10
    ) OR (
        SELECT count(*)
          FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'event_ticket_orders'
           AND column_name IN (
               'church_id','event_id','buyer_user_id','merchant_reference',
               'transaction_id','amount','currency_code',
               'currency_minor_unit_exponent','payment_status','ticket_status'
           )
    ) <> 10 THEN
        RAISE EXCEPTION 'Ticket order schema does not match the audited multicurrency ticket foundation.';
    END IF;

    IF (
        SELECT count(*)
          FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'transactions'
           AND column_name IN (
               'id','church_id','user_id','merchant_reference','amount',
               'currency','payment_type','payment_method','status'
           )
    ) <> 9 THEN
        RAISE EXCEPTION 'Transactions schema does not match the audited event-ticket payment foundation.';
    END IF;

    IF to_regclass('private.event_ticket_refund_requests') IS NOT NULL
       OR to_regclass('private.event_ticket_refund_decisions') IS NOT NULL
       OR to_regclass('private.event_ticket_refund_provider_attempts') IS NOT NULL
       OR to_regclass('private.event_ticket_refund_provider_events') IS NOT NULL
       OR to_regclass('private.event_ticket_refund_settlement_evidence') IS NOT NULL
       OR to_regclass('private.event_ticket_refund_settlement_verifications') IS NOT NULL
       OR to_regclass('private.event_ticket_refund_settlement_evidence_attestations') IS NOT NULL
       OR to_regclass('private.event_ticket_refund_attestation_uses') IS NOT NULL
       OR to_regprocedure('public.event_ticket_refund_attest_settlement_evidence_file(uuid,uuid,uuid,text,text,text,bigint)') IS NOT NULL
       OR to_regprocedure('public.event_ticket_refund_get_settlement_evidence_storage_metadata(uuid)') IS NOT NULL
       OR to_regprocedure('public.event_ticket_refund_assert_settlement_evidence_record_permission(uuid)') IS NOT NULL
       OR to_regprocedure('public.event_ticket_refund_record_settlement_evidence(uuid,text,text,uuid,numeric,text)') IS NOT NULL
       OR to_regprocedure('public.event_ticket_refund_verify_settlement_evidence(uuid,text,uuid)') IS NOT NULL
       OR to_regprocedure('public.event_ticket_refund_decide(uuid,text,text)') IS NOT NULL
       OR to_regprocedure('public.event_ticket_refund_get_submission_context(uuid)') IS NOT NULL
       OR to_regprocedure('private.event_ticket_refund_assert_submitter_permission(uuid,uuid)') IS NOT NULL
       OR to_regprocedure('public.event_ticket_refund_claim_provider_submission(uuid,uuid,uuid)') IS NOT NULL
       OR to_regprocedure('public.event_ticket_refund_record_provider_outcome(uuid,text,text,text,text)') IS NOT NULL
       OR to_regprocedure('public.event_ticket_refund_request(uuid,numeric,text,uuid)') IS NOT NULL
       OR to_regprocedure('public.event_ticket_refund_list(uuid,integer,timestamp with time zone,uuid)') IS NOT NULL THEN
        RAISE EXCEPTION 'One or more refund ledger objects already exist; refusing to overwrite them.';
    END IF;
END;
$preflight$;

-- The request row is a current-state projection. Decision, provider and
-- settlement evidence are separate append-only records.
CREATE TABLE private.event_ticket_refund_requests (
    id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id UUID NOT NULL,
    event_id UUID NOT NULL,
    order_id UUID NOT NULL,
    transaction_id UUID NOT NULL,
    buyer_user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    requested_by_user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    request_source TEXT NOT NULL,
    request_idempotency_key UUID NOT NULL,
    original_amount NUMERIC(20,4) NOT NULL,
    requested_amount NUMERIC(20,4) NOT NULL,
    currency_code TEXT NOT NULL,
    currency_minor_unit_exponent SMALLINT NOT NULL,
    reason TEXT NOT NULL,
    request_status TEXT NOT NULL DEFAULT 'requested',
    created_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT event_ticket_refund_requests_church_id_id_uk
        UNIQUE (church_id, id),
    CONSTRAINT event_ticket_refund_requests_idempotency_uk
        UNIQUE (request_idempotency_key),
    CONSTRAINT event_ticket_refund_requests_order_fk
        FOREIGN KEY (church_id, order_id)
        REFERENCES public.event_ticket_orders(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT event_ticket_refund_requests_transaction_fk
        FOREIGN KEY (church_id, transaction_id)
        REFERENCES public.transactions(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT event_ticket_refund_requests_event_fk
        FOREIGN KEY (event_id)
        REFERENCES public.events(id) ON DELETE RESTRICT,
    CONSTRAINT event_ticket_refund_requests_source_chk
        CHECK (request_source = 'buyer'),
    CONSTRAINT event_ticket_refund_requests_amount_chk
        CHECK (
            original_amount > 0
            AND requested_amount > 0
            AND requested_amount <= original_amount
            AND original_amount::TEXT NOT IN ('NaN','Infinity','-Infinity')
            AND requested_amount::TEXT NOT IN ('NaN','Infinity','-Infinity')
        ),
    CONSTRAINT event_ticket_refund_requests_currency_chk
        CHECK (currency_code ~ '^[A-Z]{3}$'),
    CONSTRAINT event_ticket_refund_requests_exponent_chk
        CHECK (currency_minor_unit_exponent BETWEEN 0 AND 4),
    CONSTRAINT event_ticket_refund_requests_reason_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(reason)) BETWEEN 10 AND 1000),
    CONSTRAINT event_ticket_refund_requests_status_chk
        CHECK (request_status IN (
            'requested',
            'approved',
            'rejected',
            'provider_pending',
            'provider_accepted',
            'provider_rejected',
            'requires_review'
        ))
);

-- One current request may be active for a payment. A later internal request
-- after rejection may be recorded, but the unique provider-attempt constraint
-- still prevents a second Pesapal RefundRequest for that payment.
CREATE UNIQUE INDEX event_ticket_refund_one_active_request_per_payment_uk
    ON private.event_ticket_refund_requests(transaction_id)
    WHERE request_status IN (
        'requested','approved','provider_pending','provider_accepted','requires_review'
    );

CREATE INDEX event_ticket_refund_requests_church_created_idx
    ON private.event_ticket_refund_requests(church_id, created_at DESC);

CREATE INDEX event_ticket_refund_requests_buyer_created_idx
    ON private.event_ticket_refund_requests(buyer_user_id, created_at DESC);

CREATE TABLE private.event_ticket_refund_decisions (
    id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id UUID NOT NULL,
    refund_request_id UUID NOT NULL,
    decision TEXT NOT NULL,
    actor_user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    reason TEXT NOT NULL,
    amount_snapshot NUMERIC(20,4) NOT NULL,
    currency_snapshot TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT event_ticket_refund_decisions_church_id_id_uk
        UNIQUE (church_id, id),
    CONSTRAINT event_ticket_refund_decisions_request_fk
        FOREIGN KEY (church_id, refund_request_id)
        REFERENCES private.event_ticket_refund_requests(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT event_ticket_refund_decisions_one_per_request_uk
        UNIQUE (church_id, refund_request_id),
    CONSTRAINT event_ticket_refund_decisions_decision_chk
        CHECK (decision IN ('approved','rejected')),
    CONSTRAINT event_ticket_refund_decisions_reason_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(reason)) BETWEEN 5 AND 1000),
    CONSTRAINT event_ticket_refund_decisions_amount_chk
        CHECK (
            amount_snapshot > 0
            AND amount_snapshot::TEXT NOT IN ('NaN','Infinity','-Infinity')
            AND currency_snapshot ~ '^[A-Z]{3}$'
        )
);

CREATE INDEX event_ticket_refund_decisions_church_created_idx
    ON private.event_ticket_refund_decisions(church_id, created_at DESC);

-- A single logical provider submission is permitted for each original payment.
-- The row is a mutable state projection; provider_events below is its immutable
-- attempt/response history. No confirmation code or secret is stored here.
CREATE TABLE private.event_ticket_refund_provider_attempts (
    id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id UUID NOT NULL,
    refund_request_id UUID NOT NULL,
    transaction_id UUID NOT NULL,
    submitted_by_user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    idempotency_key UUID NOT NULL,
    attempt_status TEXT NOT NULL DEFAULT 'claimed',
    provider_status_code TEXT,
    provider_reference TEXT,
    safe_message TEXT,
    claimed_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    response_received_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT event_ticket_refund_provider_attempts_church_id_id_uk
        UNIQUE (church_id, id),
    CONSTRAINT event_ticket_refund_provider_attempts_request_uk
        UNIQUE (church_id, refund_request_id),
    CONSTRAINT event_ticket_refund_provider_attempts_transaction_uk
        UNIQUE (transaction_id),
    CONSTRAINT event_ticket_refund_provider_attempts_idempotency_uk
        UNIQUE (idempotency_key),
    CONSTRAINT event_ticket_refund_provider_attempts_request_fk
        FOREIGN KEY (church_id, refund_request_id)
        REFERENCES private.event_ticket_refund_requests(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT event_ticket_refund_provider_attempts_transaction_fk
        FOREIGN KEY (church_id, transaction_id)
        REFERENCES public.transactions(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT event_ticket_refund_provider_attempts_status_chk
        CHECK (attempt_status IN ('claimed','accepted','rejected','unknown')),
    CONSTRAINT event_ticket_refund_provider_attempts_code_chk
        CHECK (provider_status_code IS NULL OR pg_catalog.length(provider_status_code) <= 20),
    CONSTRAINT event_ticket_refund_provider_attempts_reference_chk
        CHECK (provider_reference IS NULL OR pg_catalog.length(provider_reference) <= 128),
    CONSTRAINT event_ticket_refund_provider_attempts_message_chk
        CHECK (safe_message IS NULL OR pg_catalog.length(safe_message) <= 500)
);

CREATE INDEX event_ticket_refund_provider_attempts_church_created_idx
    ON private.event_ticket_refund_provider_attempts(church_id, created_at DESC);

CREATE TABLE private.event_ticket_refund_provider_events (
    id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id UUID NOT NULL,
    provider_attempt_id UUID NOT NULL,
    event_type TEXT NOT NULL,
    provider_status_code TEXT,
    provider_reference TEXT,
    safe_message TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT event_ticket_refund_provider_events_church_id_id_uk
        UNIQUE (church_id, id),
    CONSTRAINT event_ticket_refund_provider_events_attempt_fk
        FOREIGN KEY (church_id, provider_attempt_id)
        REFERENCES private.event_ticket_refund_provider_attempts(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT event_ticket_refund_provider_events_attempt_event_uk
        UNIQUE (provider_attempt_id, event_type),
    CONSTRAINT event_ticket_refund_provider_events_type_chk
        CHECK (event_type IN ('claimed','accepted','rejected','unknown')),
    CONSTRAINT event_ticket_refund_provider_events_code_chk
        CHECK (provider_status_code IS NULL OR pg_catalog.length(provider_status_code) <= 20),
    CONSTRAINT event_ticket_refund_provider_events_reference_chk
        CHECK (provider_reference IS NULL OR pg_catalog.length(provider_reference) <= 128),
    CONSTRAINT event_ticket_refund_provider_events_message_chk
        CHECK (safe_message IS NULL OR pg_catalog.length(safe_message) <= 500)
);

CREATE INDEX event_ticket_refund_provider_events_church_created_idx
    ON private.event_ticket_refund_provider_events(church_id, created_at DESC);

-- Evidence recording and verification are separate authenticated actions.
-- The recorder's identity is derived from auth.uid(); verification is a distinct
-- immutable event authored later by a second authorized actor.
CREATE TABLE private.event_ticket_refund_settlement_evidence (
    id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id UUID NOT NULL,
    refund_request_id UUID NOT NULL,
    transaction_id UUID NOT NULL,
    evidence_type TEXT NOT NULL,
    evidence_reference TEXT NOT NULL,
    storage_object_key TEXT NOT NULL,
    evidence_sha256 TEXT NOT NULL,
    storage_content_type TEXT NOT NULL,
    storage_size_bytes BIGINT NOT NULL,
    storage_attestation_id UUID NOT NULL,
    settlement_amount NUMERIC(20,4) NOT NULL,
    settlement_currency TEXT NOT NULL,
    recorded_by_user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    recorded_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT event_ticket_refund_settlement_evidence_church_id_id_uk
        UNIQUE (church_id, id),
    CONSTRAINT event_ticket_refund_settlement_evidence_request_uk
        UNIQUE (church_id, refund_request_id),
    CONSTRAINT event_ticket_refund_settlement_evidence_transaction_uk
        UNIQUE (transaction_id),
    CONSTRAINT event_ticket_refund_settlement_evidence_request_fk
        FOREIGN KEY (church_id, refund_request_id)
        REFERENCES private.event_ticket_refund_requests(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT event_ticket_refund_settlement_evidence_transaction_fk
        FOREIGN KEY (church_id, transaction_id)
        REFERENCES public.transactions(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT event_ticket_refund_settlement_evidence_type_chk
        CHECK (evidence_type IN ('merchant_portal','provider_notification','settlement_statement')),
    CONSTRAINT event_ticket_refund_settlement_evidence_reference_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(evidence_reference)) BETWEEN 1 AND 200),
    CONSTRAINT event_ticket_refund_settlement_evidence_object_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(storage_object_key)) BETWEEN 1 AND 512),
    CONSTRAINT event_ticket_refund_settlement_evidence_content_type_chk
        CHECK (storage_content_type IN ('application/pdf','image/jpeg','image/png')),
    CONSTRAINT event_ticket_refund_settlement_evidence_size_chk
        CHECK (storage_size_bytes BETWEEN 1 AND 4194304),
    CONSTRAINT event_ticket_refund_settlement_evidence_hash_chk
        CHECK (evidence_sha256 ~ '^[0-9a-f]{64}$'),
    CONSTRAINT event_ticket_refund_settlement_evidence_amount_chk
        CHECK (
            settlement_amount > 0
            AND settlement_amount::TEXT NOT IN ('NaN','Infinity','-Infinity')
            AND settlement_currency ~ '^[A-Z]{3}$'
        )
);

CREATE TABLE private.event_ticket_refund_settlement_verifications (
    id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id UUID NOT NULL,
    settlement_evidence_id UUID NOT NULL,
    verified_by_user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    storage_attestation_id UUID NOT NULL,
    verification_reason TEXT NOT NULL,
    verified_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT event_ticket_refund_settlement_verifications_church_id_id_uk
        UNIQUE (church_id, id),
    CONSTRAINT event_ticket_refund_settlement_verifications_evidence_uk
        UNIQUE (settlement_evidence_id),
    CONSTRAINT event_ticket_refund_settlement_verifications_evidence_fk
        FOREIGN KEY (church_id, settlement_evidence_id)
        REFERENCES private.event_ticket_refund_settlement_evidence(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT event_ticket_refund_settlement_verifications_reason_chk
        CHECK (pg_catalog.length(pg_catalog.btrim(verification_reason)) BETWEEN 10 AND 1000)
);

CREATE TABLE private.event_ticket_refund_settlement_evidence_attestations (
    id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id UUID NOT NULL,
    refund_request_id UUID NOT NULL,
    evidence_id UUID,
    purpose TEXT NOT NULL,
    actor_user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    storage_object_key TEXT NOT NULL,
    evidence_sha256 TEXT NOT NULL,
    storage_content_type TEXT NOT NULL,
    storage_size_bytes BIGINT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT event_ticket_refund_settlement_evidence_attestations_church_id_id_uk
        UNIQUE (church_id, id),
    CONSTRAINT event_ticket_refund_settlement_evidence_attestations_request_fk
        FOREIGN KEY (church_id, refund_request_id)
        REFERENCES private.event_ticket_refund_requests(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT event_ticket_refund_settlement_evidence_attestations_evidence_fk
        FOREIGN KEY (church_id, evidence_id)
        REFERENCES private.event_ticket_refund_settlement_evidence(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT event_ticket_refund_settlement_evidence_attestations_purpose_chk
        CHECK (
            (purpose = 'record' AND evidence_id IS NULL)
            OR (purpose = 'verify' AND evidence_id IS NOT NULL)
        ),
    CONSTRAINT event_ticket_refund_settlement_evidence_attestations_path_chk
        CHECK (
            storage_object_key ~ (
                '^refunds/' || refund_request_id::TEXT || '/[0-9a-f-]{36}[.](pdf|jpg|png)$'
            )
        ),
    CONSTRAINT event_ticket_refund_settlement_evidence_attestations_hash_chk
        CHECK (evidence_sha256 ~ '^[0-9a-f]{64}$'),
    CONSTRAINT event_ticket_refund_settlement_evidence_attestations_content_chk
        CHECK (storage_content_type IN ('application/pdf','image/jpeg','image/png')),
    CONSTRAINT event_ticket_refund_settlement_evidence_attestations_size_chk
        CHECK (storage_size_bytes BETWEEN 1 AND 4194304)
);

ALTER TABLE private.event_ticket_refund_settlement_evidence
    ADD CONSTRAINT event_ticket_refund_settlement_evidence_attestation_fk
    FOREIGN KEY (church_id, storage_attestation_id)
    REFERENCES private.event_ticket_refund_settlement_evidence_attestations(church_id, id)
    ON DELETE RESTRICT;

ALTER TABLE private.event_ticket_refund_settlement_verifications
    ADD CONSTRAINT event_ticket_refund_settlement_verifications_attestation_fk
    FOREIGN KEY (church_id, storage_attestation_id)
    REFERENCES private.event_ticket_refund_settlement_evidence_attestations(church_id, id)
    ON DELETE RESTRICT;

CREATE TABLE private.event_ticket_refund_attestation_uses (
    id UUID PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
    church_id UUID NOT NULL,
    attestation_id UUID NOT NULL,
    evidence_id UUID,
    verification_id UUID,
    consumed_by_user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
    consumed_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.clock_timestamp(),

    CONSTRAINT event_ticket_refund_attestation_uses_id_uk
        UNIQUE (church_id, id),
    CONSTRAINT event_ticket_refund_attestation_uses_once_uk
        UNIQUE (attestation_id),
    CONSTRAINT event_ticket_refund_attestation_uses_attestation_fk
        FOREIGN KEY (church_id, attestation_id)
        REFERENCES private.event_ticket_refund_settlement_evidence_attestations(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT event_ticket_refund_attestation_uses_evidence_fk
        FOREIGN KEY (church_id, evidence_id)
        REFERENCES private.event_ticket_refund_settlement_evidence(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT event_ticket_refund_attestation_uses_verification_fk
        FOREIGN KEY (church_id, verification_id)
        REFERENCES private.event_ticket_refund_settlement_verifications(church_id, id) ON DELETE RESTRICT,
    CONSTRAINT event_ticket_refund_attestation_uses_target_chk
        CHECK (pg_catalog.num_nonnulls(evidence_id, verification_id) = 1)
);

-- Protect every internal ledger table. There are no direct API-role table
-- privileges; narrowly scoped SECURITY DEFINER RPCs are the only write path.
DO $rls$
DECLARE
    v_table TEXT;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'event_ticket_refund_requests',
        'event_ticket_refund_decisions',
        'event_ticket_refund_provider_attempts',
        'event_ticket_refund_provider_events',
        'event_ticket_refund_settlement_evidence',
        'event_ticket_refund_settlement_verifications',
        'event_ticket_refund_settlement_evidence_attestations',
        'event_ticket_refund_attestation_uses'
    ] LOOP
        EXECUTE pg_catalog.format(
            'ALTER TABLE private.%I ENABLE ROW LEVEL SECURITY', v_table
        );
        EXECUTE pg_catalog.format(
            'ALTER TABLE private.%I FORCE ROW LEVEL SECURITY', v_table
        );
        EXECUTE pg_catalog.format(
            'REVOKE ALL ON TABLE private.%I FROM PUBLIC, anon, authenticated, service_role', v_table
        );
    END LOOP;
END;
$rls$;

-- Requests may be appended by a future trusted request-registration function,
-- but their identity and amount snapshots can never be rewritten afterwards.
CREATE FUNCTION private.event_ticket_refund_guard_request()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_order RECORD;
    v_transaction RECORD;
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.request_status IS DISTINCT FROM 'requested' THEN
            RAISE EXCEPTION 'A new refund request must begin in REQUESTED state.' USING ERRCODE = '23514';
        END IF;

        -- Follow the payment-processing lock order: transaction, then order.
        SELECT t.id, t.church_id, t.user_id, t.merchant_reference,
               t.amount, pg_catalog.upper(COALESCE(t.currency,'')) AS currency_code,
               t.payment_type, pg_catalog.lower(COALESCE(t.payment_method,'')) AS payment_method,
               t.status
          INTO v_transaction
          FROM public.transactions t
         WHERE t.church_id = NEW.church_id
           AND t.id = NEW.transaction_id
         FOR KEY SHARE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'The refund request does not reference a payment transaction in the same church.' USING ERRCODE = '23503';
        END IF;

        SELECT o.id, o.church_id, o.event_id, o.buyer_user_id,
               o.merchant_reference, o.transaction_id, o.amount,
               o.currency_code, o.currency_minor_unit_exponent,
               o.payment_status, o.ticket_status
          INTO v_order
          FROM public.event_ticket_orders o
         WHERE o.church_id = NEW.church_id
           AND o.id = NEW.order_id
         FOR KEY SHARE;

        IF NOT FOUND
           OR v_order.event_id IS DISTINCT FROM NEW.event_id
           OR v_order.transaction_id IS DISTINCT FROM NEW.transaction_id
           OR v_order.buyer_user_id IS DISTINCT FROM NEW.buyer_user_id
           OR v_order.amount IS DISTINCT FROM NEW.original_amount
           OR pg_catalog.upper(v_order.currency_code) IS DISTINCT FROM NEW.currency_code
           OR v_order.currency_minor_unit_exponent IS DISTINCT FROM NEW.currency_minor_unit_exponent
           OR v_order.payment_status IS DISTINCT FROM 'COMPLETED'
           OR v_order.ticket_status IS DISTINCT FROM 'ISSUED'
           OR v_transaction.church_id IS DISTINCT FROM v_order.church_id
           OR v_transaction.user_id IS DISTINCT FROM v_order.buyer_user_id
           OR v_transaction.merchant_reference IS DISTINCT FROM v_order.merchant_reference
           OR v_transaction.amount IS DISTINCT FROM v_order.amount
           OR v_transaction.currency_code IS DISTINCT FROM pg_catalog.upper(v_order.currency_code)
           OR v_transaction.payment_type IS DISTINCT FROM 'event_ticket'
           OR v_transaction.payment_method IS DISTINCT FROM 'pesapal'
           OR v_transaction.status IS DISTINCT FROM 'COMPLETED' THEN
            RAISE EXCEPTION 'Refund request order, buyer, church, transaction, amount, currency or completed-ticket state does not match.' USING ERRCODE = '23514';
        END IF;

        IF NEW.request_source = 'buyer'
           AND NEW.requested_by_user_id IS DISTINCT FROM NEW.buyer_user_id THEN
            RAISE EXCEPTION 'A buyer-originated refund request must be submitted by the ticket purchaser.' USING ERRCODE = '42501';
        END IF;

        IF NEW.requested_amount <> pg_catalog.round(
            NEW.requested_amount, NEW.currency_minor_unit_exponent
        ) THEN
            RAISE EXCEPTION 'Requested refund amount exceeds the original payment currency precision.' USING ERRCODE = '22023';
        END IF;

        NEW.created_at := COALESCE(NEW.created_at, pg_catalog.clock_timestamp());
        NEW.updated_at := NEW.created_at;
        RETURN NEW;
    END IF;

    IF NEW.id IS DISTINCT FROM OLD.id
       OR NEW.church_id IS DISTINCT FROM OLD.church_id
       OR NEW.event_id IS DISTINCT FROM OLD.event_id
       OR NEW.order_id IS DISTINCT FROM OLD.order_id
       OR NEW.transaction_id IS DISTINCT FROM OLD.transaction_id
       OR NEW.buyer_user_id IS DISTINCT FROM OLD.buyer_user_id
       OR NEW.requested_by_user_id IS DISTINCT FROM OLD.requested_by_user_id
       OR NEW.request_source IS DISTINCT FROM OLD.request_source
       OR NEW.request_idempotency_key IS DISTINCT FROM OLD.request_idempotency_key
       OR NEW.original_amount IS DISTINCT FROM OLD.original_amount
       OR NEW.requested_amount IS DISTINCT FROM OLD.requested_amount
       OR NEW.currency_code IS DISTINCT FROM OLD.currency_code
       OR NEW.currency_minor_unit_exponent IS DISTINCT FROM OLD.currency_minor_unit_exponent
       OR NEW.reason IS DISTINCT FROM OLD.reason
       OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
        RAISE EXCEPTION 'Refund request identity, requester, reason and amount snapshots are immutable.' USING ERRCODE = '55000';
    END IF;

    IF NEW.request_status IS DISTINCT FROM OLD.request_status
       AND NOT (
           (OLD.request_status = 'requested' AND NEW.request_status IN ('approved','rejected'))
           OR (OLD.request_status = 'approved' AND NEW.request_status = 'provider_pending')
           OR (OLD.request_status = 'provider_pending' AND NEW.request_status IN ('provider_accepted','provider_rejected','requires_review'))
       ) THEN
        RAISE EXCEPTION 'Invalid event-ticket refund request state transition.' USING ERRCODE = '55000';
    END IF;

    NEW.updated_at := pg_catalog.clock_timestamp();
    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.event_ticket_refund_guard_request() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.event_ticket_refund_guard_request() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER event_ticket_refund_requests_guard_trg
BEFORE INSERT OR UPDATE ON private.event_ticket_refund_requests
FOR EACH ROW EXECUTE FUNCTION private.event_ticket_refund_guard_request();

CREATE FUNCTION private.event_ticket_refund_guard_decision()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_request RECORD;
BEGIN
    SELECT r.requested_by_user_id, r.request_status,
           r.requested_amount, r.currency_code
      INTO v_request
      FROM private.event_ticket_refund_requests r
     WHERE r.church_id = NEW.church_id
       AND r.id = NEW.refund_request_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request for this decision was not found.' USING ERRCODE = 'P0002';
    END IF;

    IF NEW.actor_user_id = v_request.requested_by_user_id THEN
        RAISE EXCEPTION 'The refund requester cannot approve or reject their own request.' USING ERRCODE = '42501';
    END IF;

    IF v_request.request_status IS DISTINCT FROM 'requested'
       OR NEW.amount_snapshot IS DISTINCT FROM v_request.requested_amount
       OR NEW.currency_snapshot IS DISTINCT FROM v_request.currency_code THEN
        RAISE EXCEPTION 'Refund decision is stale or the request is no longer awaiting a decision.' USING ERRCODE = '55000';
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.event_ticket_refund_guard_decision() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.event_ticket_refund_guard_decision() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER event_ticket_refund_decisions_guard_trg
BEFORE INSERT ON private.event_ticket_refund_decisions
FOR EACH ROW EXECUTE FUNCTION private.event_ticket_refund_guard_decision();

CREATE FUNCTION private.event_ticket_refund_prevent_request_delete()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Event-ticket refund requests are permanent audit records and cannot be deleted.' USING ERRCODE = '55000';
END;
$function$;

ALTER FUNCTION private.event_ticket_refund_prevent_request_delete() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.event_ticket_refund_prevent_request_delete() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER event_ticket_refund_requests_no_delete_trg
BEFORE DELETE ON private.event_ticket_refund_requests
FOR EACH ROW EXECUTE FUNCTION private.event_ticket_refund_prevent_request_delete();

CREATE FUNCTION private.event_ticket_refund_prevent_ledger_truncate()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Private event-ticket refund ledger records cannot be truncated.' USING ERRCODE = '55000';
END;
$function$;

ALTER FUNCTION private.event_ticket_refund_prevent_ledger_truncate() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.event_ticket_refund_prevent_ledger_truncate() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER event_ticket_refund_requests_no_truncate_trg
BEFORE TRUNCATE ON private.event_ticket_refund_requests
FOR EACH STATEMENT EXECUTE FUNCTION private.event_ticket_refund_prevent_ledger_truncate();

CREATE TRIGGER event_ticket_refund_provider_attempts_no_truncate_trg
BEFORE TRUNCATE ON private.event_ticket_refund_provider_attempts
FOR EACH STATEMENT EXECUTE FUNCTION private.event_ticket_refund_prevent_ledger_truncate();

CREATE FUNCTION private.event_ticket_refund_guard_attempt_update()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'Provider attempt evidence cannot be deleted.' USING ERRCODE = '55000';
    END IF;

    IF NEW.id IS DISTINCT FROM OLD.id
       OR NEW.church_id IS DISTINCT FROM OLD.church_id
       OR NEW.refund_request_id IS DISTINCT FROM OLD.refund_request_id
       OR NEW.transaction_id IS DISTINCT FROM OLD.transaction_id
       OR NEW.submitted_by_user_id IS DISTINCT FROM OLD.submitted_by_user_id
       OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key
       OR NEW.claimed_at IS DISTINCT FROM OLD.claimed_at
       OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
        RAISE EXCEPTION 'Provider attempt identity and idempotency snapshots are immutable.' USING ERRCODE = '55000';
    END IF;

    IF NEW.attempt_status IS DISTINCT FROM OLD.attempt_status
       AND NOT (
           OLD.attempt_status = 'claimed'
           AND NEW.attempt_status IN ('accepted','rejected','unknown')
       ) THEN
        RAISE EXCEPTION 'Invalid event-ticket provider attempt state transition.' USING ERRCODE = '55000';
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.event_ticket_refund_guard_attempt_update() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.event_ticket_refund_guard_attempt_update() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER event_ticket_refund_provider_attempts_guard_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_refund_provider_attempts
FOR EACH ROW EXECUTE FUNCTION private.event_ticket_refund_guard_attempt_update();

CREATE FUNCTION private.event_ticket_refund_guard_settlement_evidence()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_request RECORD;
    v_attestation RECORD;
    v_actor UUID := auth.uid();
BEGIN
    SELECT r.requested_by_user_id, r.requested_amount, r.currency_code,
           r.transaction_id, r.request_status,
           d.actor_user_id AS approver_user_id
      INTO v_request
      FROM private.event_ticket_refund_requests r
      JOIN private.event_ticket_refund_decisions d
        ON d.church_id = r.church_id
       AND d.refund_request_id = r.id
       AND d.decision = 'approved'
     WHERE r.church_id = NEW.church_id
       AND r.id = NEW.refund_request_id
     FOR UPDATE OF r;

    IF NOT FOUND
       OR v_request.transaction_id IS DISTINCT FROM NEW.transaction_id
       OR v_request.request_status NOT IN ('provider_accepted','requires_review')
       OR v_request.requested_amount IS DISTINCT FROM NEW.settlement_amount
       OR v_request.currency_code IS DISTINCT FROM NEW.settlement_currency THEN
        RAISE EXCEPTION 'Settlement evidence does not match an approved, accepted or reviewed refund request.' USING ERRCODE = '23514';
    END IF;

    IF v_actor IS NULL
       OR NEW.recorded_by_user_id IS DISTINCT FROM v_actor
       OR v_actor = v_request.requested_by_user_id
       OR v_actor IS NOT DISTINCT FROM v_request.approver_user_id THEN
        RAISE EXCEPTION 'The authenticated evidence recorder must be independent from the requester and approver.' USING ERRCODE = '42501';
    END IF;

    PERFORM public.assert_church_accounting_permission(
        NEW.church_id,
        'accounting.event_ticket_refunds.evidence.record'
    );

    SELECT a.id, a.purpose, a.actor_user_id, a.refund_request_id,
           a.storage_object_key, a.evidence_sha256, a.storage_content_type,
           a.storage_size_bytes
      INTO v_attestation
      FROM private.event_ticket_refund_settlement_evidence_attestations a
     WHERE a.church_id = NEW.church_id
       AND a.id = NEW.storage_attestation_id
       AND a.purpose = 'record'
       AND a.actor_user_id = v_actor
       AND a.refund_request_id = NEW.refund_request_id
     FOR UPDATE;

    IF NOT FOUND
       OR v_attestation.storage_object_key IS DISTINCT FROM NEW.storage_object_key
       OR v_attestation.evidence_sha256 IS DISTINCT FROM NEW.evidence_sha256
       OR v_attestation.storage_content_type IS DISTINCT FROM NEW.storage_content_type
       OR v_attestation.storage_size_bytes IS DISTINCT FROM NEW.storage_size_bytes
       OR EXISTS (
            SELECT 1
              FROM private.event_ticket_refund_attestation_uses c
             WHERE c.church_id = NEW.church_id
               AND c.attestation_id = v_attestation.id
       ) THEN
        RAISE EXCEPTION 'Evidence requires a fresh server-verified, single-use storage attestation.' USING ERRCODE = '42501';
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.event_ticket_refund_guard_settlement_evidence() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.event_ticket_refund_guard_settlement_evidence() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER event_ticket_refund_settlement_evidence_guard_trg
BEFORE INSERT ON private.event_ticket_refund_settlement_evidence
FOR EACH ROW EXECUTE FUNCTION private.event_ticket_refund_guard_settlement_evidence();

CREATE FUNCTION private.event_ticket_refund_guard_settlement_verification()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_evidence RECORD;
    v_attestation RECORD;
    v_actor UUID := auth.uid();
BEGIN
    SELECT e.church_id, e.refund_request_id, e.recorded_by_user_id,
           e.storage_object_key, e.evidence_sha256, e.storage_content_type,
           e.storage_size_bytes, r.requested_by_user_id, r.request_status,
           d.actor_user_id AS approver_user_id
      INTO v_evidence
      FROM private.event_ticket_refund_settlement_evidence e
      JOIN private.event_ticket_refund_requests r
        ON r.church_id = e.church_id AND r.id = e.refund_request_id
      JOIN private.event_ticket_refund_decisions d
        ON d.church_id = r.church_id
       AND d.refund_request_id = r.id
       AND d.decision = 'approved'
     WHERE e.church_id = NEW.church_id
       AND e.id = NEW.settlement_evidence_id
     FOR UPDATE OF r, e;

    IF NOT FOUND
       OR v_evidence.request_status NOT IN ('provider_accepted','requires_review') THEN
        RAISE EXCEPTION 'Settlement evidence is not eligible for independent verification.' USING ERRCODE = '23514';
    END IF;

    IF v_actor IS NULL
       OR NEW.verified_by_user_id IS DISTINCT FROM v_actor
       OR v_actor = v_evidence.requested_by_user_id
       OR v_actor IS NOT DISTINCT FROM v_evidence.approver_user_id
       OR v_actor IS NOT DISTINCT FROM v_evidence.recorded_by_user_id THEN
        RAISE EXCEPTION 'The authenticated verifier must be independent from the requester, approver and evidence recorder.' USING ERRCODE = '42501';
    END IF;

    PERFORM public.assert_church_accounting_permission(
        NEW.church_id,
        'accounting.event_ticket_refunds.evidence.verify'
    );

    SELECT a.id, a.purpose, a.actor_user_id, a.evidence_id,
           a.storage_object_key, a.evidence_sha256, a.storage_content_type,
           a.storage_size_bytes
      INTO v_attestation
      FROM private.event_ticket_refund_settlement_evidence_attestations a
     WHERE a.church_id = NEW.church_id
       AND a.id = NEW.storage_attestation_id
       AND a.purpose = 'verify'
       AND a.evidence_id = NEW.settlement_evidence_id
       AND a.actor_user_id = v_actor
     FOR UPDATE;

    IF NOT FOUND
       OR v_attestation.storage_object_key IS DISTINCT FROM v_evidence.storage_object_key
       OR v_attestation.evidence_sha256 IS DISTINCT FROM v_evidence.evidence_sha256
       OR v_attestation.storage_content_type IS DISTINCT FROM v_evidence.storage_content_type
       OR v_attestation.storage_size_bytes IS DISTINCT FROM v_evidence.storage_size_bytes
       OR EXISTS (
            SELECT 1
              FROM private.event_ticket_refund_attestation_uses c
             WHERE c.church_id = NEW.church_id
               AND c.attestation_id = v_attestation.id
       ) THEN
        RAISE EXCEPTION 'Verification requires a fresh server-side hash of the retained evidence file.' USING ERRCODE = '42501';
    END IF;

    RETURN NEW;
END;
$function$;

ALTER FUNCTION private.event_ticket_refund_guard_settlement_verification() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.event_ticket_refund_guard_settlement_verification() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER event_ticket_refund_settlement_verification_guard_trg
BEFORE INSERT ON private.event_ticket_refund_settlement_verifications
FOR EACH ROW EXECUTE FUNCTION private.event_ticket_refund_guard_settlement_verification();

CREATE FUNCTION private.event_ticket_refund_prevent_evidence_mutation()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Event-ticket refund decisions, provider events, settlement evidence and trusted file attestations are append-only.' USING ERRCODE = '55000';
END;
$function$;

ALTER FUNCTION private.event_ticket_refund_prevent_evidence_mutation() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.event_ticket_refund_prevent_evidence_mutation() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER event_ticket_refund_decisions_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_refund_decisions
FOR EACH ROW EXECUTE FUNCTION private.event_ticket_refund_prevent_evidence_mutation();

CREATE TRIGGER event_ticket_refund_provider_events_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_refund_provider_events
FOR EACH ROW EXECUTE FUNCTION private.event_ticket_refund_prevent_evidence_mutation();

CREATE TRIGGER event_ticket_refund_settlement_evidence_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_refund_settlement_evidence
FOR EACH ROW EXECUTE FUNCTION private.event_ticket_refund_prevent_evidence_mutation();

CREATE TRIGGER event_ticket_refund_settlement_verifications_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_refund_settlement_verifications
FOR EACH ROW EXECUTE FUNCTION private.event_ticket_refund_prevent_evidence_mutation();

CREATE TRIGGER event_ticket_refund_settlement_evidence_attestations_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_refund_settlement_evidence_attestations
FOR EACH ROW EXECUTE FUNCTION private.event_ticket_refund_prevent_evidence_mutation();

CREATE TRIGGER event_ticket_refund_attestation_uses_immutable_trg
BEFORE UPDATE OR DELETE ON private.event_ticket_refund_attestation_uses
FOR EACH ROW EXECUTE FUNCTION private.event_ticket_refund_prevent_evidence_mutation();

CREATE FUNCTION private.event_ticket_refund_prevent_evidence_truncate()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    RAISE EXCEPTION 'Event-ticket refund evidence cannot be truncated.' USING ERRCODE = '55000';
END;
$function$;

ALTER FUNCTION private.event_ticket_refund_prevent_evidence_truncate() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.event_ticket_refund_prevent_evidence_truncate() FROM PUBLIC, anon, authenticated, service_role;

CREATE TRIGGER event_ticket_refund_decisions_no_truncate_trg
BEFORE TRUNCATE ON private.event_ticket_refund_decisions
FOR EACH STATEMENT EXECUTE FUNCTION private.event_ticket_refund_prevent_evidence_truncate();

CREATE TRIGGER event_ticket_refund_provider_events_no_truncate_trg
BEFORE TRUNCATE ON private.event_ticket_refund_provider_events
FOR EACH STATEMENT EXECUTE FUNCTION private.event_ticket_refund_prevent_evidence_truncate();

CREATE TRIGGER event_ticket_refund_settlement_evidence_no_truncate_trg
BEFORE TRUNCATE ON private.event_ticket_refund_settlement_evidence
FOR EACH STATEMENT EXECUTE FUNCTION private.event_ticket_refund_prevent_evidence_truncate();

CREATE TRIGGER event_ticket_refund_settlement_verifications_no_truncate_trg
BEFORE TRUNCATE ON private.event_ticket_refund_settlement_verifications
FOR EACH STATEMENT EXECUTE FUNCTION private.event_ticket_refund_prevent_evidence_truncate();

CREATE TRIGGER event_ticket_refund_settlement_evidence_attestations_no_truncate_trg
BEFORE TRUNCATE ON private.event_ticket_refund_settlement_evidence_attestations
FOR EACH STATEMENT EXECUTE FUNCTION private.event_ticket_refund_prevent_evidence_truncate();

CREATE TRIGGER event_ticket_refund_attestation_uses_no_truncate_trg
BEFORE TRUNCATE ON private.event_ticket_refund_attestation_uses
FOR EACH STATEMENT EXECUTE FUNCTION private.event_ticket_refund_prevent_evidence_truncate();

-- Buyer request entry point. All church/event/transaction/buyer/price values
-- are derived from the locked order and original transaction; none are accepted
-- from the browser. Event-manager initiation is deliberately not exposed.
CREATE FUNCTION public.event_ticket_refund_request(
    p_order_id UUID,
    p_requested_amount NUMERIC,
    p_reason TEXT,
    p_idempotency_key UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_order_snapshot RECORD;
    v_order RECORD;
    v_transaction RECORD;
    v_existing RECORD;
    v_request_id UUID;
    v_reason TEXT := pg_catalog.btrim(COALESCE(p_reason, ''));
BEGIN
    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'Authentication is required to request a ticket refund.' USING ERRCODE = '42501';
    END IF;

    IF p_order_id IS NULL OR p_idempotency_key IS NULL
       OR p_requested_amount IS NULL
       OR p_requested_amount <= 0
       OR p_requested_amount::TEXT IN ('NaN','Infinity','-Infinity')
       OR pg_catalog.length(v_reason) NOT BETWEEN 10 AND 1000 THEN
        RAISE EXCEPTION 'A ticket order, valid refund amount, reason and idempotency key are required.' USING ERRCODE = '22023';
    END IF;

    -- A previously committed identical request is returned before re-checking
    -- the ticket's current state, so retries remain idempotent after later
    -- lifecycle progress. A reused key with a different payload is rejected.
    SELECT r.id, r.order_id, r.buyer_user_id, r.requested_amount,
           r.reason, r.request_status
      INTO v_existing
      FROM private.event_ticket_refund_requests r
     WHERE r.request_idempotency_key = p_idempotency_key;

    IF FOUND THEN
        IF v_existing.order_id IS DISTINCT FROM p_order_id
           OR v_existing.buyer_user_id IS DISTINCT FROM v_actor
           OR v_existing.requested_amount IS DISTINCT FROM p_requested_amount
           OR v_existing.reason IS DISTINCT FROM v_reason THEN
            RAISE EXCEPTION 'This refund idempotency key has already been used with a different request.' USING ERRCODE = '23505';
        END IF;

        RETURN pg_catalog.jsonb_build_object(
            'refund_request_id', v_existing.id,
            'status', v_existing.request_status,
            'idempotent_replay', TRUE
        );
    END IF;

    -- First read is only to discover the immutable transaction lock key.
    -- Ownership is part of the predicate to avoid disclosing another buyer's
    -- order. All security-relevant values are re-read after locks are taken.
    SELECT o.church_id, o.event_id, o.buyer_user_id, o.merchant_reference,
           o.transaction_id, o.amount, o.currency_code,
           o.currency_minor_unit_exponent, o.payment_status, o.ticket_status
      INTO v_order_snapshot
      FROM public.event_ticket_orders o
     WHERE o.id = p_order_id
       AND o.buyer_user_id = v_actor
       AND NOT EXISTS (
            SELECT 1
              FROM private.event_ticket_guest_attendees guest
             WHERE guest.order_id = o.id
       );

    IF NOT FOUND OR v_order_snapshot.transaction_id IS NULL THEN
        RAISE EXCEPTION 'A paid ticket order owned by this account was not found.' USING ERRCODE = 'P0002';
    END IF;

    -- Serialize all refund request/claim decisions for the original payment.
    PERFORM 1
      FROM public.transactions t
     WHERE t.church_id = v_order_snapshot.church_id
       AND t.id = v_order_snapshot.transaction_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The original ticket payment was not found.' USING ERRCODE = 'P0002';
    END IF;

    -- Follow the established lock order: transaction first, then order.
    SELECT o.church_id, o.event_id, o.buyer_user_id, o.merchant_reference,
           o.transaction_id, o.amount, o.currency_code,
           o.currency_minor_unit_exponent, o.payment_status, o.ticket_status
      INTO v_order
      FROM public.event_ticket_orders o
     WHERE o.church_id = v_order_snapshot.church_id
       AND o.id = p_order_id
       AND o.buyer_user_id = v_actor
       AND NOT EXISTS (
            SELECT 1
              FROM private.event_ticket_guest_attendees guest
             WHERE guest.order_id = o.id
       )
     FOR UPDATE;

    IF NOT FOUND
       OR v_order.transaction_id IS DISTINCT FROM v_order_snapshot.transaction_id THEN
        RAISE EXCEPTION 'The ticket order changed while the refund request was being created.' USING ERRCODE = '40001';
    END IF;

    SELECT t.id, t.church_id, t.user_id, t.merchant_reference,
           t.amount, pg_catalog.upper(COALESCE(t.currency,'')) AS currency_code,
           t.payment_type, pg_catalog.lower(COALESCE(t.payment_method,'')) AS payment_method,
           t.status
      INTO v_transaction
      FROM public.transactions t
     WHERE t.church_id = v_order.church_id
       AND t.id = v_order.transaction_id;

    IF NOT FOUND
       OR v_order.buyer_user_id IS DISTINCT FROM v_actor
       OR v_transaction.user_id IS DISTINCT FROM v_actor
       OR v_transaction.merchant_reference IS DISTINCT FROM v_order.merchant_reference
       OR v_transaction.amount IS DISTINCT FROM v_order.amount
       OR v_transaction.currency_code IS DISTINCT FROM pg_catalog.upper(v_order.currency_code)
       OR v_transaction.payment_type IS DISTINCT FROM 'event_ticket'
       OR v_transaction.payment_method IS DISTINCT FROM 'pesapal'
       OR v_transaction.status IS DISTINCT FROM 'COMPLETED'
       OR v_order.payment_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.ticket_status IS DISTINCT FROM 'ISSUED'
       OR EXISTS (
            SELECT 1
              FROM private.event_ticket_guest_attendees guest
             WHERE guest.order_id = p_order_id
       )
       OR NOT EXISTS (
            SELECT 1
              FROM public.events e
             WHERE e.id = v_order.event_id
               AND e.church_id = v_order.church_id
       ) THEN
        RAISE EXCEPTION 'Only the purchaser of an issued ticket backed by its matching completed Pesapal payment may request a refund.' USING ERRCODE = '23514';
    END IF;

    IF p_requested_amount > v_order.amount
       OR p_requested_amount <> pg_catalog.round(
            p_requested_amount, v_order.currency_minor_unit_exponent
       ) THEN
        RAISE EXCEPTION 'Requested refund amount must be positive, no greater than the original ticket payment, and match its saved currency precision.' USING ERRCODE = '22023';
    END IF;

    -- A provider attempt consumes Pesapal's one-refund-request-per-payment
    -- allowance even if the response was rejected or ambiguous.
    IF EXISTS (
        SELECT 1
          FROM private.event_ticket_refund_provider_attempts a
         WHERE a.transaction_id = v_order.transaction_id
    ) THEN
        RAISE EXCEPTION 'A provider refund submission has already been claimed for this payment. Contact Finance for review.' USING ERRCODE = '55000';
    END IF;

    SELECT r.id, r.request_idempotency_key, r.buyer_user_id,
           r.requested_amount, r.reason, r.request_status
      INTO v_existing
      FROM private.event_ticket_refund_requests r
     WHERE r.transaction_id = v_order.transaction_id
       AND r.request_status IN (
           'requested','approved','provider_pending','provider_accepted','requires_review'
       )
     FOR UPDATE;

    IF FOUND THEN
        IF v_existing.request_idempotency_key = p_idempotency_key
           AND v_existing.buyer_user_id = v_actor
           AND v_existing.requested_amount = p_requested_amount
           AND v_existing.reason = v_reason THEN
            RETURN pg_catalog.jsonb_build_object(
                'refund_request_id', v_existing.id,
                'status', v_existing.request_status,
                'idempotent_replay', TRUE
            );
        END IF;

        RAISE EXCEPTION 'An active refund request already exists for this ticket payment.' USING ERRCODE = '23505';
    END IF;

    INSERT INTO private.event_ticket_refund_requests (
        church_id, event_id, order_id, transaction_id,
        buyer_user_id, requested_by_user_id, request_source,
        request_idempotency_key, original_amount, requested_amount,
        currency_code, currency_minor_unit_exponent, reason
    ) VALUES (
        v_order.church_id, v_order.event_id, p_order_id, v_order.transaction_id,
        v_actor, v_actor, 'buyer',
        p_idempotency_key, v_order.amount, p_requested_amount,
        pg_catalog.upper(v_order.currency_code),
        v_order.currency_minor_unit_exponent, v_reason
    )
    RETURNING id INTO v_request_id;

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id', v_request_id,
        'status', 'requested',
        'idempotent_replay', FALSE
    );
END;
$function$;

ALTER FUNCTION public.event_ticket_refund_request(UUID,NUMERIC,TEXT,UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_refund_request(UUID,NUMERIC,TEXT,UUID)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.event_ticket_refund_request(UUID,NUMERIC,TEXT,UUID)
    TO authenticated;

-- Buyers see only their own request projections. Finance staff see a selected
-- church's requests only with the exact dedicated read permission; there is no
-- platform Super Admin, event-manager or generic accounting-read bypass.
CREATE FUNCTION public.event_ticket_refund_list(
    p_church_id UUID DEFAULT NULL,
    p_limit INTEGER DEFAULT 25,
    p_before_created_at TIMESTAMPTZ DEFAULT NULL,
    p_before_request_id UUID DEFAULT NULL
)
RETURNS TABLE (
    refund_request_id UUID,
    church_id UUID,
    event_id UUID,
    order_id UUID,
    transaction_id UUID,
    buyer_user_id UUID,
    original_amount NUMERIC,
    requested_amount NUMERIC,
    currency_code TEXT,
    currency_minor_unit_exponent SMALLINT,
    reason TEXT,
    request_status TEXT,
    created_at TIMESTAMPTZ,
    updated_at TIMESTAMPTZ
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
BEGIN
    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'Authentication is required to read ticket refund requests.' USING ERRCODE = '42501';
    END IF;

    IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100
       OR ((p_before_created_at IS NULL) IS DISTINCT FROM (p_before_request_id IS NULL)) THEN
        RAISE EXCEPTION 'Refund request page size or cursor is invalid.' USING ERRCODE = '22023';
    END IF;

    IF p_church_id IS NULL THEN
        RETURN QUERY
        SELECT r.id, r.church_id, r.event_id, r.order_id, r.transaction_id,
               r.buyer_user_id, r.original_amount, r.requested_amount,
               r.currency_code, r.currency_minor_unit_exponent, r.reason,
               r.request_status, r.created_at, r.updated_at
          FROM private.event_ticket_refund_requests r
         WHERE r.buyer_user_id = v_actor
           AND (
               p_before_created_at IS NULL
               OR (r.created_at, r.id) < (p_before_created_at, p_before_request_id)
           )
         ORDER BY r.created_at DESC, r.id DESC
         LIMIT p_limit;
        RETURN;
    END IF;

    IF NOT public.has_church_financial_permission(
        p_church_id,
        'accounting.event_ticket_refunds.read'
    ) THEN
        RAISE EXCEPTION 'You are not authorized to read ticket refund requests for this church.' USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT r.id, r.church_id, r.event_id, r.order_id, r.transaction_id,
           r.buyer_user_id, r.original_amount, r.requested_amount,
           r.currency_code, r.currency_minor_unit_exponent, r.reason,
           r.request_status, r.created_at, r.updated_at
      FROM private.event_ticket_refund_requests r
     WHERE r.church_id = p_church_id
       AND (
           p_before_created_at IS NULL
           OR (r.created_at, r.id) < (p_before_created_at, p_before_request_id)
       )
     ORDER BY r.created_at DESC, r.id DESC
     LIMIT p_limit;
END;
$function$;

ALTER FUNCTION public.event_ticket_refund_list(UUID,INTEGER,TIMESTAMPTZ,UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_refund_list(UUID,INTEGER,TIMESTAMPTZ,UUID)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.event_ticket_refund_list(UUID,INTEGER,TIMESTAMPTZ,UUID)
    TO authenticated;

COMMENT ON FUNCTION public.event_ticket_refund_request(UUID,NUMERIC,TEXT,UUID) IS
'Allows only the authenticated purchaser to submit a refund request for their own matching completed Pesapal event ticket. Ownership, amount and order/payment snapshots are server-derived; event-manager initiation is disabled.';
COMMENT ON FUNCTION public.event_ticket_refund_list(UUID,INTEGER,TIMESTAMPTZ,UUID) IS
'Buyer-scoped request reads when p_church_id is NULL; church-wide Finance reads require accounting.event_ticket_refunds.read. Direct private ledger access is never granted.';

CREATE FUNCTION public.event_ticket_refund_decide(
    p_refund_request_id UUID,
    p_decision TEXT,
    p_reason TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_request RECORD;
    v_decision_id UUID;
BEGIN
    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'Authentication is required to decide a refund request.' USING ERRCODE = '42501';
    END IF;

    IF p_refund_request_id IS NULL
       OR p_decision IS NULL
       OR p_decision NOT IN ('approved','rejected')
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason,''))) NOT BETWEEN 5 AND 1000 THEN
        RAISE EXCEPTION 'A refund request, valid decision and decision reason are required.' USING ERRCODE = '22023';
    END IF;

    SELECT r.id, r.church_id, r.transaction_id, r.order_id,
           r.requested_by_user_id, r.requested_amount, r.currency_code,
           r.request_status
      INTO v_request
      FROM private.event_ticket_refund_requests r
     WHERE r.id = p_refund_request_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request was not found.' USING ERRCODE = 'P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(
        v_request.church_id,
        'accounting.event_ticket_refunds.approve'
    );

    IF v_actor = v_request.requested_by_user_id THEN
        RAISE EXCEPTION 'The refund requester cannot approve or reject their own request.' USING ERRCODE = '42501';
    END IF;

    -- Follow the payment-processing lock order: transaction, order, request.
    PERFORM 1
      FROM public.transactions t
     WHERE t.church_id = v_request.church_id
       AND t.id = v_request.transaction_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Original payment transaction was not found.' USING ERRCODE = 'P0002';
    END IF;

    PERFORM 1
      FROM public.event_ticket_orders o
     WHERE o.church_id = v_request.church_id
       AND o.id = v_request.order_id
       AND o.transaction_id = v_request.transaction_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Original ticket order was not found or no longer matches the payment.' USING ERRCODE = '23514';
    END IF;

    SELECT r.id, r.church_id, r.transaction_id, r.order_id,
           r.requested_by_user_id, r.requested_amount, r.currency_code,
           r.request_status
      INTO v_request
      FROM private.event_ticket_refund_requests r
     WHERE r.id = p_refund_request_id
     FOR UPDATE;

    IF NOT FOUND OR v_request.request_status IS DISTINCT FROM 'requested' THEN
        RAISE EXCEPTION 'This refund request is no longer awaiting a decision.' USING ERRCODE = '55000';
    END IF;

    PERFORM 1
      FROM public.transactions t
      JOIN public.event_ticket_orders o
        ON o.church_id = t.church_id
       AND o.transaction_id = t.id
     WHERE t.church_id = v_request.church_id
       AND t.id = v_request.transaction_id
       AND o.id = v_request.order_id
       AND t.status = 'COMPLETED'
       AND t.payment_type = 'event_ticket'
       AND pg_catalog.lower(COALESCE(t.payment_method,'')) = 'pesapal'
       AND o.payment_status = 'COMPLETED'
       AND o.ticket_status = 'ISSUED';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The original payment or issued ticket is no longer eligible for a refund decision.' USING ERRCODE = '55000';
    END IF;

    INSERT INTO private.event_ticket_refund_decisions (
        church_id, refund_request_id, decision, actor_user_id,
        reason, amount_snapshot, currency_snapshot
    ) VALUES (
        v_request.church_id, v_request.id, p_decision, v_actor,
        pg_catalog.btrim(p_reason), v_request.requested_amount, v_request.currency_code
    ) RETURNING id INTO v_decision_id;

    UPDATE private.event_ticket_refund_requests
       SET request_status = p_decision
     WHERE id = v_request.id;

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id', v_request.id,
        'decision_id', v_decision_id,
        'decision', p_decision,
        'status', p_decision
    );
END;
$function$;

ALTER FUNCTION public.event_ticket_refund_decide(UUID,TEXT,TEXT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_refund_decide(UUID,TEXT,TEXT) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.event_ticket_refund_decide(UUID,TEXT,TEXT) TO authenticated;

CREATE FUNCTION public.event_ticket_refund_get_submission_context(
    p_refund_request_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_request RECORD;
    v_username TEXT;
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE = '42501';
    END IF;

    SELECT r.id, r.church_id, r.order_id, r.transaction_id,
           r.requested_by_user_id, r.original_amount, r.requested_amount, r.currency_code,
           r.currency_minor_unit_exponent, r.reason, r.request_status,
           d.actor_user_id AS approver_user_id
      INTO v_request
      FROM private.event_ticket_refund_requests r
      JOIN private.event_ticket_refund_decisions d
        ON d.church_id = r.church_id
       AND d.refund_request_id = r.id
       AND d.decision = 'approved'
     WHERE r.id = p_refund_request_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'An independently approved refund request was not found.' USING ERRCODE = 'P0002';
    END IF;

    PERFORM public.assert_church_accounting_permission(
        v_request.church_id,
        'accounting.event_ticket_refunds.submit'
    );

    IF v_request.request_status IS DISTINCT FROM 'approved'
       OR v_actor IN (v_request.requested_by_user_id, v_request.approver_user_id) THEN
        RAISE EXCEPTION 'The requester and original approver cannot submit this refund.' USING ERRCODE = '42501';
    END IF;

    PERFORM 1
      FROM public.transactions t
      JOIN public.event_ticket_orders o
        ON o.church_id = t.church_id
       AND o.transaction_id = t.id
     WHERE t.church_id = v_request.church_id
       AND t.id = v_request.transaction_id
       AND o.id = v_request.order_id
       AND o.buyer_user_id = v_request.requested_by_user_id
       AND t.user_id = o.buyer_user_id
       AND t.merchant_reference = o.merchant_reference
       AND t.amount = o.amount
       AND pg_catalog.upper(t.currency) = pg_catalog.upper(o.currency_code)
       AND t.payment_type = 'event_ticket'
       AND pg_catalog.lower(COALESCE(t.payment_method,'')) = 'pesapal'
       AND t.status = 'COMPLETED'
       AND o.payment_status = 'COMPLETED'
       AND o.ticket_status = 'ISSUED'
       AND NOT EXISTS (
            SELECT 1
              FROM private.event_ticket_guest_attendees guest
             WHERE guest.order_id = o.id
       );

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The original completed Pesapal payment and issued ticket are no longer eligible.' USING ERRCODE = '55000';
    END IF;

    SELECT pg_catalog.left(pg_catalog.btrim(COALESCE(p.full_name,'')),80)
      INTO v_username
      FROM public.profiles p
     WHERE p.id = v_actor
       AND p.church_id = v_request.church_id
       AND p.status = 'active'
       AND p.is_blocked IS FALSE;

    IF v_username IS NULL OR v_username = '' THEN
        RAISE EXCEPTION 'The authorized Finance operator profile is unavailable.' USING ERRCODE = '42501';
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'refund_request_id', v_request.id,
        'church_id', v_request.church_id,
        'transaction_id', v_request.transaction_id,
        'original_amount', v_request.original_amount::text,
        'amount', v_request.requested_amount::text,
        'currency_code', v_request.currency_code,
        'currency_minor_unit_exponent', v_request.currency_minor_unit_exponent,
        'request_reason', v_request.reason,
        'username', v_username
    );
END;
$function$;

ALTER FUNCTION public.event_ticket_refund_get_submission_context(UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_refund_get_submission_context(UUID)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.event_ticket_refund_get_submission_context(UUID)
    TO authenticated;

-- Validate the verified submitter independently inside the trusted-server
-- claim RPC. The public/authenticated context RPC is a useful preflight, but
-- only the trusted server may reserve a provider attempt.
CREATE FUNCTION private.event_ticket_refund_assert_submitter_permission(
    p_user_id UUID,
    p_church_id UUID
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF p_user_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'A Finance submitter and church are required.' USING ERRCODE = '42501';
    END IF;

    PERFORM 1
      FROM public.profiles p
      JOIN public.churches c
        ON c.id = p.church_id
      JOIN public.church_financial_user_roles ur
        ON ur.church_id = p.church_id
       AND ur.user_id = p.id
      JOIN public.church_financial_roles r
        ON r.id = ur.role_id
      JOIN public.church_financial_role_permissions rp
        ON rp.role_id = r.id
     WHERE p.id = p_user_id
       AND p.church_id = p_church_id
       AND p.status = 'active'
       AND p.is_blocked IS FALSE
       AND c.status = 'approved'
       AND ur.revoked_at IS NULL
       AND r.is_active IS TRUE
       AND rp.permission_key = 'accounting.event_ticket_refunds.submit'
     FOR SHARE OF p, c, ur, r, rp;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The verified Finance submitter is no longer active or lacks the dedicated refund-submit permission.' USING ERRCODE = '42501';
    END IF;
END;
$function$;

ALTER FUNCTION private.event_ticket_refund_assert_submitter_permission(UUID,UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.event_ticket_refund_assert_submitter_permission(UUID,UUID)
    FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION public.event_ticket_refund_claim_provider_submission(
    p_refund_request_id UUID,
    p_idempotency_key UUID,
    p_submitter_user_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_request RECORD;
    v_existing RECORD;
    v_attempt_id UUID;
BEGIN
    IF p_refund_request_id IS NULL OR p_idempotency_key IS NULL OR p_submitter_user_id IS NULL THEN
        RAISE EXCEPTION 'A refund request, idempotency key and verified submitter are required.' USING ERRCODE = '22023';
    END IF;

    SELECT r.id, r.church_id, r.order_id, r.transaction_id,
           r.request_status, r.requested_by_user_id,
           d.actor_user_id AS approver_user_id
      INTO v_request
      FROM private.event_ticket_refund_requests r
      JOIN private.event_ticket_refund_decisions d
        ON d.church_id = r.church_id
       AND d.refund_request_id = r.id
       AND d.decision = 'approved'
     WHERE r.id = p_refund_request_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'An independently approved refund request was not found.' USING ERRCODE = 'P0002';
    END IF;

    PERFORM private.event_ticket_refund_assert_submitter_permission(
        p_submitter_user_id,
        v_request.church_id
    );

    IF p_submitter_user_id IN (v_request.requested_by_user_id, v_request.approver_user_id) THEN
        RAISE EXCEPTION 'The requester and original approver cannot submit this refund.' USING ERRCODE = '42501';
    END IF;

    -- Preserve the payment-processing lock order: transaction, order, request.
    PERFORM 1
      FROM public.transactions t
     WHERE t.church_id = v_request.church_id
       AND t.id = v_request.transaction_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Original payment transaction was not found.' USING ERRCODE = 'P0002';
    END IF;

    PERFORM 1
      FROM public.event_ticket_orders o
     WHERE o.church_id = v_request.church_id
       AND o.id = v_request.order_id
       AND o.transaction_id = v_request.transaction_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Original ticket order was not found or no longer matches the payment.' USING ERRCODE = '23514';
    END IF;

    SELECT r.id, r.church_id, r.order_id, r.transaction_id,
           r.request_status, r.requested_by_user_id,
           d.actor_user_id AS approver_user_id
      INTO v_request
      FROM private.event_ticket_refund_requests r
      JOIN private.event_ticket_refund_decisions d
        ON d.church_id = r.church_id
       AND d.refund_request_id = r.id
       AND d.decision = 'approved'
     WHERE r.id = p_refund_request_id
     FOR UPDATE OF r;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The approved refund decision is no longer available.' USING ERRCODE = '55000';
    END IF;

    -- Re-read the current assignment and permission while holding the
    -- eligible profile/church/assignment/role locks.
    PERFORM private.event_ticket_refund_assert_submitter_permission(
        p_submitter_user_id,
        v_request.church_id
    );

    IF p_submitter_user_id IN (v_request.requested_by_user_id, v_request.approver_user_id) THEN
        RAISE EXCEPTION 'The requester and original approver cannot submit this refund.' USING ERRCODE = '42501';
    END IF;

    SELECT a.id, a.refund_request_id, a.submitted_by_user_id,
           a.attempt_status, a.idempotency_key
      INTO v_existing
      FROM private.event_ticket_refund_provider_attempts a
     WHERE a.transaction_id = v_request.transaction_id
     FOR UPDATE;

    IF FOUND THEN
        IF v_existing.refund_request_id = v_request.id
           AND v_existing.submitted_by_user_id = p_submitter_user_id
           AND v_existing.idempotency_key = p_idempotency_key THEN
            RETURN pg_catalog.jsonb_build_object(
                'attempt_id', v_existing.id,
                'attempt_status', v_existing.attempt_status,
                'idempotent_replay', TRUE,
                'submit_provider_again', FALSE
            );
        END IF;

        RAISE EXCEPTION 'A provider refund submission has already been claimed for this payment. Do not retry it.' USING ERRCODE = '55000';
    END IF;

    IF v_request.request_status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'The refund request is no longer approved for provider submission.' USING ERRCODE = '55000';
    END IF;

    PERFORM 1
      FROM public.transactions t
      JOIN public.event_ticket_orders o
        ON o.church_id = t.church_id
       AND o.transaction_id = t.id
     WHERE t.church_id = v_request.church_id
       AND t.id = v_request.transaction_id
       AND o.id = v_request.order_id
       AND o.buyer_user_id = v_request.requested_by_user_id
       AND t.user_id = o.buyer_user_id
       AND t.merchant_reference = o.merchant_reference
       AND t.amount = o.amount
       AND pg_catalog.upper(t.currency) = pg_catalog.upper(o.currency_code)
       AND t.status = 'COMPLETED'
       AND t.payment_type = 'event_ticket'
       AND pg_catalog.lower(COALESCE(t.payment_method,'')) = 'pesapal'
       AND o.payment_status = 'COMPLETED'
       AND o.ticket_status = 'ISSUED'
       AND NOT EXISTS (
            SELECT 1
              FROM private.event_ticket_guest_attendees guest
             WHERE guest.order_id = o.id
       )
     FOR UPDATE OF t, o;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The original payment is no longer a matching completed Pesapal payment with an issued ticket.' USING ERRCODE = '55000';
    END IF;

    INSERT INTO private.event_ticket_refund_provider_attempts (
        church_id, refund_request_id, transaction_id,
        submitted_by_user_id, idempotency_key
    ) VALUES (
        v_request.church_id, v_request.id, v_request.transaction_id,
        p_submitter_user_id, p_idempotency_key
    )
    RETURNING id INTO v_attempt_id;

    INSERT INTO private.event_ticket_refund_provider_events (
        church_id, provider_attempt_id, event_type
    ) VALUES (
        v_request.church_id, v_attempt_id, 'claimed'
    );

    UPDATE private.event_ticket_refund_requests
       SET request_status = 'provider_pending'
     WHERE id = v_request.id;

    RETURN pg_catalog.jsonb_build_object(
        'attempt_id', v_attempt_id,
        'attempt_status', 'claimed',
        'idempotent_replay', FALSE,
        'submit_provider_again', TRUE
    );
END;
$function$;

ALTER FUNCTION public.event_ticket_refund_claim_provider_submission(UUID,UUID,UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_refund_claim_provider_submission(UUID,UUID,UUID)
    FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.event_ticket_refund_claim_provider_submission(UUID,UUID,UUID)
    TO service_role;

CREATE FUNCTION public.event_ticket_refund_record_provider_outcome(
    p_attempt_id UUID,
    p_outcome TEXT,
    p_provider_status_code TEXT,
    p_provider_reference TEXT,
    p_safe_message TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_role TEXT := COALESCE(auth.role(), pg_catalog.current_setting('request.jwt.claim.role', TRUE), '');
    v_attempt RECORD;
    v_request RECORD;
    v_request_id UUID;
    v_next_request_status TEXT;
BEGIN
    IF v_role IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Only the trusted server may record a Pesapal refund response.' USING ERRCODE = '42501';
    END IF;

    IF p_attempt_id IS NULL
       OR p_outcome IS NULL
       OR p_outcome NOT IN ('accepted','rejected','unknown')
       OR pg_catalog.length(COALESCE(p_provider_status_code,'')) > 20
       OR pg_catalog.length(COALESCE(p_provider_reference,'')) > 128
       OR pg_catalog.length(COALESCE(p_safe_message,'')) > 500 THEN
        RAISE EXCEPTION 'A valid provider attempt and bounded response classification are required.' USING ERRCODE = '22023';
    END IF;

    IF (p_outcome = 'accepted' AND p_provider_status_code IS DISTINCT FROM '200')
       OR (p_outcome = 'rejected' AND p_provider_status_code IS NOT DISTINCT FROM '200') THEN
        RAISE EXCEPTION 'Provider response code does not match the accepted/rejected outcome classification.' USING ERRCODE = '22023';
    END IF;

    -- Lock the request before the attempt, matching the claim/replay path.
    SELECT r.id, r.church_id, r.request_status
      INTO v_request
      FROM private.event_ticket_refund_requests r
      WHERE r.id = (
          SELECT a.refund_request_id
            FROM private.event_ticket_refund_provider_attempts a
           WHERE a.id = p_attempt_id
      )
      FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request for this provider attempt was not found.' USING ERRCODE = 'P0002';
    END IF;

    SELECT a.id, a.church_id, a.refund_request_id, a.transaction_id, a.attempt_status
      INTO v_attempt
      FROM private.event_ticket_refund_provider_attempts a
     WHERE a.id = p_attempt_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Provider refund attempt was not found.' USING ERRCODE = 'P0002';
    END IF;

    IF v_attempt.church_id IS DISTINCT FROM v_request.church_id
       OR v_attempt.refund_request_id IS DISTINCT FROM v_request.id THEN
        RAISE EXCEPTION 'Provider attempt and refund request church scope does not match.' USING ERRCODE = '23514';
    END IF;

    IF v_attempt.attempt_status IS DISTINCT FROM 'claimed' THEN
        IF v_attempt.attempt_status = p_outcome THEN
            RETURN pg_catalog.jsonb_build_object(
                'attempt_id', v_attempt.id,
                'attempt_status', v_attempt.attempt_status,
                'idempotent_replay', TRUE,
                'refund_completed', FALSE
            );
        END IF;
        RAISE EXCEPTION 'A provider attempt has already reached a terminal response classification; do not replay the provider request.' USING ERRCODE = '55000';
    END IF;

    IF v_request.request_status IS DISTINCT FROM 'provider_pending' THEN
        RAISE EXCEPTION 'The refund request is not awaiting a provider response.' USING ERRCODE = '55000';
    END IF;

    v_next_request_status := CASE p_outcome
        WHEN 'accepted' THEN 'provider_accepted'
        WHEN 'rejected' THEN 'provider_rejected'
        ELSE 'requires_review'
    END;

    INSERT INTO private.event_ticket_refund_provider_events (
        church_id, provider_attempt_id, event_type,
        provider_status_code, provider_reference, safe_message
    ) VALUES (
        v_attempt.church_id, v_attempt.id, p_outcome,
        NULLIF(p_provider_status_code,''), NULLIF(p_provider_reference,''),
        NULLIF(p_safe_message,'')
    );

    UPDATE private.event_ticket_refund_provider_attempts
       SET attempt_status = p_outcome,
           provider_status_code = NULLIF(p_provider_status_code,''),
           provider_reference = NULLIF(p_provider_reference,''),
           safe_message = NULLIF(p_safe_message,''),
           response_received_at = pg_catalog.clock_timestamp()
     WHERE id = v_attempt.id;

    UPDATE private.event_ticket_refund_requests
       SET request_status = v_next_request_status
     WHERE id = v_attempt.refund_request_id;

    RETURN pg_catalog.jsonb_build_object(
        'attempt_id', v_attempt.id,
        'attempt_status', p_outcome,
        'refund_request_status', v_next_request_status,
        'idempotent_replay', FALSE,
        'refund_completed', FALSE
    );
END;
$function$;

ALTER FUNCTION public.event_ticket_refund_record_provider_outcome(UUID,TEXT,TEXT,TEXT,TEXT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_refund_record_provider_outcome(UUID,TEXT,TEXT,TEXT,TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.event_ticket_refund_record_provider_outcome(UUID,TEXT,TEXT,TEXT,TEXT) TO service_role;

-- Evidence recording is a church-scoped authenticated action. The current
-- actor is taken from auth.uid(); caller-supplied actor IDs are never accepted.
-- This RPC is callable only with the server's service-role credential after
-- the API has downloaded the retained object and computed its SHA-256 digest.
CREATE FUNCTION public.event_ticket_refund_attest_settlement_evidence_file(
    p_refund_request_id UUID,
    p_evidence_id UUID,
    p_actor_user_id UUID,
    p_storage_object_key TEXT,
    p_evidence_sha256 TEXT,
    p_storage_content_type TEXT,
    p_storage_size_bytes BIGINT
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_role TEXT := COALESCE(NULLIF(pg_catalog.current_setting('request.jwt.claim.role', TRUE),''),'');
    v_request RECORD;
    v_evidence RECORD;
    v_purpose TEXT;
    v_attestation_id UUID;
BEGIN
    IF v_role IS DISTINCT FROM 'service_role' THEN
        RAISE EXCEPTION 'Only the trusted server may attest to retained evidence bytes.' USING ERRCODE = '42501';
    END IF;

    IF p_refund_request_id IS NULL
       OR p_actor_user_id IS NULL
       OR p_storage_object_key IS NULL
       OR p_storage_object_key !~ (
            '^refunds/' || p_refund_request_id::TEXT || '/[0-9a-f-]{36}[.](pdf|jpg|png)$'
       )
       OR p_evidence_sha256 IS NULL
       OR p_evidence_sha256 !~ '^[0-9a-f]{64}$'
       OR p_storage_content_type NOT IN ('application/pdf','image/jpeg','image/png')
       OR p_storage_size_bytes IS NULL
       OR p_storage_size_bytes NOT BETWEEN 1 AND 4194304 THEN
        RAISE EXCEPTION 'Trusted evidence file metadata is invalid.' USING ERRCODE = '22023';
    END IF;

    SELECT p.church_id
      INTO v_request
      FROM public.profiles p
      JOIN public.churches c ON c.id = p.church_id
     WHERE p.id = p_actor_user_id
       AND p.status = 'active'
       AND p.is_blocked IS FALSE
       AND c.status = 'approved';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The evidence actor is not an active member of an approved church.' USING ERRCODE = '42501';
    END IF;

    IF p_evidence_id IS NULL THEN
        v_purpose := 'record';
        SELECT r.church_id, r.requested_by_user_id,
               d.actor_user_id AS approver_user_id, r.request_status,
               a.attempt_status
          INTO v_request
          FROM private.event_ticket_refund_requests r
          JOIN private.event_ticket_refund_decisions d
            ON d.church_id = r.church_id
           AND d.refund_request_id = r.id
           AND d.decision = 'approved'
          JOIN private.event_ticket_refund_provider_attempts a
            ON a.church_id = r.church_id
           AND a.refund_request_id = r.id
           AND a.transaction_id = r.transaction_id
         WHERE r.id = p_refund_request_id;

        IF NOT FOUND
           OR v_request.church_id IS DISTINCT FROM (
                SELECT p.church_id FROM public.profiles p WHERE p.id = p_actor_user_id
           )
           OR v_request.request_status NOT IN ('provider_accepted','requires_review')
           OR (v_request.request_status = 'provider_accepted' AND v_request.attempt_status IS DISTINCT FROM 'accepted')
           OR (v_request.request_status = 'requires_review' AND v_request.attempt_status IS DISTINCT FROM 'unknown')
           OR p_actor_user_id = v_request.requested_by_user_id
           OR p_actor_user_id IS NOT DISTINCT FROM v_request.approver_user_id THEN
            RAISE EXCEPTION 'The actor or refund request is not eligible for evidence recording.' USING ERRCODE = '42501';
        END IF;
    ELSE
        v_purpose := 'verify';
        SELECT e.church_id, e.refund_request_id, e.recorded_by_user_id,
               e.storage_object_key, e.evidence_sha256, e.storage_content_type,
               e.storage_size_bytes, r.requested_by_user_id,
               r.request_status, d.actor_user_id AS approver_user_id
          INTO v_evidence
          FROM private.event_ticket_refund_settlement_evidence e
          JOIN private.event_ticket_refund_requests r
            ON r.church_id = e.church_id AND r.id = e.refund_request_id
          JOIN private.event_ticket_refund_decisions d
            ON d.church_id = r.church_id
           AND d.refund_request_id = r.id
           AND d.decision = 'approved'
         WHERE e.id = p_evidence_id
           AND e.refund_request_id = p_refund_request_id;

        IF NOT FOUND
           OR v_evidence.church_id IS DISTINCT FROM (
                SELECT p.church_id FROM public.profiles p WHERE p.id = p_actor_user_id
           )
           OR v_evidence.request_status NOT IN ('provider_accepted','requires_review')
           OR v_evidence.storage_object_key IS DISTINCT FROM p_storage_object_key
           OR v_evidence.evidence_sha256 IS DISTINCT FROM p_evidence_sha256
           OR v_evidence.storage_content_type IS DISTINCT FROM p_storage_content_type
           OR v_evidence.storage_size_bytes IS DISTINCT FROM p_storage_size_bytes
           OR p_actor_user_id = v_evidence.requested_by_user_id
           OR p_actor_user_id IS NOT DISTINCT FROM v_evidence.approver_user_id
           OR p_actor_user_id IS NOT DISTINCT FROM v_evidence.recorded_by_user_id THEN
            RAISE EXCEPTION 'The retained evidence file or independent verifier does not match the evidence record.' USING ERRCODE = '42501';
        END IF;
    END IF;

    INSERT INTO private.event_ticket_refund_settlement_evidence_attestations(
        church_id, refund_request_id, evidence_id, purpose, actor_user_id,
        storage_object_key, evidence_sha256, storage_content_type, storage_size_bytes
    ) VALUES (
        v_request.church_id, p_refund_request_id, p_evidence_id, v_purpose,
        p_actor_user_id, p_storage_object_key, p_evidence_sha256,
        p_storage_content_type, p_storage_size_bytes
    )
    RETURNING id INTO v_attestation_id;

    RETURN v_attestation_id;
END;
$function$;

ALTER FUNCTION public.event_ticket_refund_attest_settlement_evidence_file(UUID,UUID,UUID,TEXT,TEXT,TEXT,BIGINT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_refund_attest_settlement_evidence_file(UUID,UUID,UUID,TEXT,TEXT,TEXT,BIGINT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.event_ticket_refund_attest_settlement_evidence_file(UUID,UUID,UUID,TEXT,TEXT,TEXT,BIGINT) TO service_role;

-- Authenticated verifier metadata is minimal and is revealed only after the
-- dedicated evidence.verify permission and actor-separation checks succeed.
CREATE FUNCTION public.event_ticket_refund_get_settlement_evidence_storage_metadata(
    p_evidence_id UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_evidence RECORD;
BEGIN
    IF v_actor IS NULL OR p_evidence_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and an evidence ID are required.' USING ERRCODE = '42501';
    END IF;

    SELECT e.church_id, e.refund_request_id, e.id, e.recorded_by_user_id,
           e.storage_object_key, e.evidence_sha256, e.storage_content_type,
           e.storage_size_bytes, r.requested_by_user_id, r.request_status,
           d.actor_user_id AS approver_user_id
      INTO v_evidence
      FROM private.event_ticket_refund_settlement_evidence e
      JOIN private.event_ticket_refund_requests r
        ON r.church_id = e.church_id AND r.id = e.refund_request_id
      JOIN private.event_ticket_refund_decisions d
        ON d.church_id = r.church_id
       AND d.refund_request_id = r.id
       AND d.decision = 'approved'
     WHERE e.id = p_evidence_id;

    IF NOT FOUND
       OR v_evidence.request_status NOT IN ('provider_accepted','requires_review') THEN
        RAISE EXCEPTION 'Settlement evidence is not available for verification.' USING ERRCODE = 'P0002';
    END IF;

    IF v_actor = v_evidence.requested_by_user_id
       OR v_actor IS NOT DISTINCT FROM v_evidence.approver_user_id
       OR v_actor IS NOT DISTINCT FROM v_evidence.recorded_by_user_id THEN
        RAISE EXCEPTION 'The requester, original approver and evidence recorder cannot retrieve verification metadata.' USING ERRCODE = '42501';
    END IF;

    PERFORM public.assert_church_accounting_permission(
        v_evidence.church_id,
        'accounting.event_ticket_refunds.evidence.verify'
    );

    RETURN pg_catalog.jsonb_build_object(
        'bucket_id','event-ticket-refund-evidence',
        'refund_request_id',v_evidence.refund_request_id,
        'evidence_id',v_evidence.id,
        'storage_object_key',v_evidence.storage_object_key,
        'evidence_sha256',v_evidence.evidence_sha256,
        'storage_content_type',v_evidence.storage_content_type,
        'storage_size_bytes',v_evidence.storage_size_bytes
    );
END;
$function$;

ALTER FUNCTION public.event_ticket_refund_get_settlement_evidence_storage_metadata(UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_refund_get_settlement_evidence_storage_metadata(UUID) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.event_ticket_refund_get_settlement_evidence_storage_metadata(UUID) TO authenticated;

-- Read-only preflight so unauthorized users are rejected before file bytes
-- are uploaded. The write RPC repeats every check under its transaction locks.
CREATE FUNCTION public.event_ticket_refund_assert_settlement_evidence_record_permission(
    p_refund_request_id UUID
)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_request RECORD;
BEGIN
    IF v_actor IS NULL OR p_refund_request_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and a refund request are required.' USING ERRCODE = '42501';
    END IF;

    SELECT r.id, r.church_id, r.requested_by_user_id, r.request_status,
           d.actor_user_id AS approver_user_id, a.attempt_status
      INTO v_request
      FROM private.event_ticket_refund_requests r
      JOIN private.event_ticket_refund_decisions d
        ON d.church_id = r.church_id
       AND d.refund_request_id = r.id
       AND d.decision = 'approved'
      JOIN private.event_ticket_refund_provider_attempts a
        ON a.church_id = r.church_id
       AND a.refund_request_id = r.id
       AND a.transaction_id = r.transaction_id
      JOIN public.transactions t
        ON t.church_id = r.church_id AND t.id = r.transaction_id
      JOIN public.event_ticket_orders o
        ON o.church_id = r.church_id
       AND o.id = r.order_id
       AND o.transaction_id = r.transaction_id
     WHERE r.id = p_refund_request_id
       AND (
            (r.request_status = 'provider_accepted' AND a.attempt_status = 'accepted')
            OR (r.request_status = 'requires_review' AND a.attempt_status = 'unknown')
       )
       AND t.status = 'COMPLETED'
       AND t.payment_type = 'event_ticket'
       AND pg_catalog.lower(COALESCE(t.payment_method,'')) = 'pesapal'
       AND o.payment_status = 'COMPLETED'
       AND o.ticket_status = 'ISSUED';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request is not eligible for evidence recording.' USING ERRCODE = '55000';
    END IF;

    IF v_actor = v_request.requested_by_user_id
       OR v_actor IS NOT DISTINCT FROM v_request.approver_user_id THEN
        RAISE EXCEPTION 'The requester and original approver cannot record settlement evidence.' USING ERRCODE = '42501';
    END IF;

    PERFORM public.assert_church_accounting_permission(
        v_request.church_id,
        'accounting.event_ticket_refunds.evidence.record'
    );

    RETURN TRUE;
END;
$function$;

ALTER FUNCTION public.event_ticket_refund_assert_settlement_evidence_record_permission(UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_refund_assert_settlement_evidence_record_permission(UUID) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.event_ticket_refund_assert_settlement_evidence_record_permission(UUID) TO authenticated;

CREATE FUNCTION public.event_ticket_refund_record_settlement_evidence(
    p_refund_request_id UUID,
    p_evidence_type TEXT,
    p_evidence_reference TEXT,
    p_upload_attestation_id UUID,
    p_settlement_amount NUMERIC,
    p_settlement_currency TEXT
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_scope RECORD;
    v_transaction RECORD;
    v_order RECORD;
    v_request RECORD;
    v_attempt_status TEXT;
    v_attestation RECORD;
    v_currency TEXT := pg_catalog.upper(pg_catalog.btrim(COALESCE(p_settlement_currency,'')));
    v_evidence_id UUID;
BEGIN
    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'Authentication required to record settlement evidence.' USING ERRCODE = '42501';
    END IF;

    IF p_refund_request_id IS NULL
       OR p_upload_attestation_id IS NULL
       OR p_evidence_type IS NULL
       OR p_evidence_type NOT IN ('merchant_portal','provider_notification','settlement_statement')
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_evidence_reference,''))) NOT BETWEEN 1 AND 200
       OR p_settlement_amount IS NULL
       OR p_settlement_amount <= 0
       OR p_settlement_amount::TEXT IN ('NaN','Infinity','-Infinity')
       OR v_currency !~ '^[A-Z]{3}$' THEN
        RAISE EXCEPTION 'Settlement evidence metadata is invalid or incomplete.' USING ERRCODE = '22023';
    END IF;

    SELECT r.church_id, r.order_id, r.transaction_id
      INTO v_scope
      FROM private.event_ticket_refund_requests r
     WHERE r.id = p_refund_request_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Refund request was not found.' USING ERRCODE = 'P0002';
    END IF;

    -- Shared callback lock order: transaction, order, church advisory lock,
    -- refund request and then the single-use hash attestation.
    SELECT t.id, t.church_id, t.user_id, t.merchant_reference,
           t.amount, pg_catalog.upper(COALESCE(t.currency,'')) AS currency_code,
           t.payment_type, pg_catalog.lower(COALESCE(t.payment_method,'')) AS payment_method,
           t.status
      INTO v_transaction
      FROM public.transactions t
     WHERE t.church_id = v_scope.church_id
       AND t.id = v_scope.transaction_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Original event-ticket payment was not found.' USING ERRCODE = '23503';
    END IF;

    SELECT o.id, o.church_id, o.event_id, o.buyer_user_id, o.merchant_reference,
           o.transaction_id, o.amount, pg_catalog.upper(o.currency_code) AS currency_code,
           o.currency_minor_unit_exponent, o.payment_status, o.ticket_status
      INTO v_order
      FROM public.event_ticket_orders o
     WHERE o.church_id = v_scope.church_id
       AND o.id = v_scope.order_id
       AND o.transaction_id = v_scope.transaction_id
     FOR UPDATE;

    IF NOT FOUND
       OR v_order.merchant_reference IS DISTINCT FROM v_transaction.merchant_reference
       OR v_order.amount IS DISTINCT FROM v_transaction.amount
       OR v_order.currency_code IS DISTINCT FROM v_transaction.currency_code
       OR v_transaction.status IS DISTINCT FROM 'COMPLETED'
       OR v_transaction.payment_type IS DISTINCT FROM 'event_ticket'
       OR v_transaction.payment_method IS DISTINCT FROM 'pesapal'
       OR v_order.payment_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.ticket_status IS DISTINCT FROM 'ISSUED' THEN
        RAISE EXCEPTION 'Original completed Pesapal payment and issued ticket linkage is no longer valid.' USING ERRCODE = '55000';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_scope.church_id::TEXT, 0)
    );

    SELECT r.id, r.church_id, r.order_id, r.transaction_id,
           r.requested_by_user_id, r.request_status, r.requested_amount,
           r.currency_code, r.currency_minor_unit_exponent,
           d.actor_user_id AS approver_user_id
      INTO v_request
      FROM private.event_ticket_refund_requests r
      JOIN private.event_ticket_refund_decisions d
        ON d.church_id = r.church_id
       AND d.refund_request_id = r.id
       AND d.decision = 'approved'
     WHERE r.id = p_refund_request_id
       AND r.church_id = v_scope.church_id
     FOR UPDATE OF r;

    IF NOT FOUND
       OR v_request.order_id IS DISTINCT FROM v_order.id
       OR v_request.transaction_id IS DISTINCT FROM v_transaction.id
       OR v_request.request_status NOT IN ('provider_accepted','requires_review')
       OR v_request.requested_amount IS DISTINCT FROM p_settlement_amount
       OR v_request.currency_code IS DISTINCT FROM v_currency
       OR pg_catalog.round(p_settlement_amount, v_request.currency_minor_unit_exponent) IS DISTINCT FROM p_settlement_amount THEN
        RAISE EXCEPTION 'Settlement amount, currency or request state does not match an independently approved refund.' USING ERRCODE = '23514';
    END IF;

    IF v_actor = v_request.requested_by_user_id
       OR v_actor IS NOT DISTINCT FROM v_request.approver_user_id THEN
        RAISE EXCEPTION 'The requester and original approver cannot record settlement evidence.' USING ERRCODE = '42501';
    END IF;

    PERFORM public.assert_church_accounting_permission(
        v_request.church_id,
        'accounting.event_ticket_refunds.evidence.record'
    );

    SELECT a.attempt_status INTO v_attempt_status
      FROM private.event_ticket_refund_provider_attempts a
     WHERE a.church_id = v_request.church_id
       AND a.refund_request_id = v_request.id
       AND a.transaction_id = v_request.transaction_id
     FOR UPDATE;

    IF NOT FOUND
       OR (v_request.request_status = 'provider_accepted' AND v_attempt_status IS DISTINCT FROM 'accepted')
       OR (v_request.request_status = 'requires_review' AND v_attempt_status IS DISTINCT FROM 'unknown') THEN
        RAISE EXCEPTION 'A matching accepted or explicitly uncertain provider attempt is required before evidence recording.' USING ERRCODE = '55000';
    END IF;

    SELECT a.id, a.church_id, a.refund_request_id, a.purpose,
           a.actor_user_id, a.storage_object_key, a.evidence_sha256,
           a.storage_content_type, a.storage_size_bytes
      INTO v_attestation
      FROM private.event_ticket_refund_settlement_evidence_attestations a
     WHERE a.id = p_upload_attestation_id
       AND a.church_id = v_request.church_id
       AND a.refund_request_id = v_request.id
       AND a.purpose = 'record'
       AND a.actor_user_id = v_actor
     FOR UPDATE;

    IF NOT FOUND
       OR EXISTS (
            SELECT 1
              FROM private.event_ticket_refund_attestation_uses c
             WHERE c.church_id = v_request.church_id
               AND c.attestation_id = p_upload_attestation_id
       ) THEN
        RAISE EXCEPTION 'A fresh server-verified evidence upload attestation is required.' USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.event_ticket_refund_settlement_evidence(
        church_id, refund_request_id, transaction_id, evidence_type,
        evidence_reference, storage_object_key, evidence_sha256,
        storage_content_type, storage_size_bytes, storage_attestation_id,
        settlement_amount, settlement_currency, recorded_by_user_id
    ) VALUES (
        v_request.church_id, v_request.id, v_request.transaction_id, p_evidence_type,
        pg_catalog.btrim(p_evidence_reference), v_attestation.storage_object_key,
        v_attestation.evidence_sha256, v_attestation.storage_content_type,
        v_attestation.storage_size_bytes, v_attestation.id,
        p_settlement_amount, v_currency, v_actor
    )
    RETURNING id INTO v_evidence_id;

    INSERT INTO private.event_ticket_refund_attestation_uses(
        church_id, attestation_id, evidence_id, consumed_by_user_id
    ) VALUES (
        v_request.church_id, v_attestation.id, v_evidence_id, v_actor
    );

    RETURN v_evidence_id;
END;
$function$;

ALTER FUNCTION public.event_ticket_refund_record_settlement_evidence(UUID,TEXT,TEXT,UUID,NUMERIC,TEXT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_refund_record_settlement_evidence(UUID,TEXT,TEXT,UUID,NUMERIC,TEXT) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.event_ticket_refund_record_settlement_evidence(UUID,TEXT,TEXT,UUID,NUMERIC,TEXT) TO authenticated;

CREATE FUNCTION public.event_ticket_refund_verify_settlement_evidence(
    p_evidence_id UUID,
    p_verification_reason TEXT,
    p_hash_attestation_id UUID
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor UUID := auth.uid();
    v_scope RECORD;
    v_transaction RECORD;
    v_order RECORD;
    v_request RECORD;
    v_evidence RECORD;
    v_attestation RECORD;
    v_verification_id UUID;
BEGIN
    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'Authentication required to verify settlement evidence.' USING ERRCODE = '42501';
    END IF;

    IF p_evidence_id IS NULL
       OR p_hash_attestation_id IS NULL
       OR pg_catalog.length(pg_catalog.btrim(COALESCE(p_verification_reason,''))) NOT BETWEEN 10 AND 1000 THEN
        RAISE EXCEPTION 'An evidence ID, server hash attestation and verification reason are required.' USING ERRCODE = '22023';
    END IF;

    SELECT e.church_id, r.order_id, e.transaction_id, e.refund_request_id
      INTO v_scope
      FROM private.event_ticket_refund_settlement_evidence e
      JOIN private.event_ticket_refund_requests r
        ON r.church_id = e.church_id AND r.id = e.refund_request_id
     WHERE e.id = p_evidence_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Settlement evidence was not found.' USING ERRCODE = 'P0002';
    END IF;

    SELECT t.id, t.status, t.payment_type, pg_catalog.lower(COALESCE(t.payment_method,'')) AS payment_method
      INTO v_transaction
      FROM public.transactions t
     WHERE t.church_id = v_scope.church_id
       AND t.id = v_scope.transaction_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Original payment was not found.' USING ERRCODE = '23503';
    END IF;

    SELECT o.id, o.payment_status, o.ticket_status
      INTO v_order
      FROM public.event_ticket_orders o
     WHERE o.church_id = v_scope.church_id
       AND o.id = v_scope.order_id
       AND o.transaction_id = v_scope.transaction_id
     FOR UPDATE;

    IF NOT FOUND
       OR v_transaction.status IS DISTINCT FROM 'COMPLETED'
       OR v_transaction.payment_type IS DISTINCT FROM 'event_ticket'
       OR v_transaction.payment_method IS DISTINCT FROM 'pesapal'
       OR v_order.payment_status IS DISTINCT FROM 'COMPLETED'
       OR v_order.ticket_status IS DISTINCT FROM 'ISSUED' THEN
        RAISE EXCEPTION 'Original payment and issued-ticket state changed before evidence verification.' USING ERRCODE = '55000';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_scope.church_id::TEXT, 0)
    );

    SELECT r.id, r.church_id, r.requested_by_user_id, r.request_status,
           d.actor_user_id AS approver_user_id
      INTO v_request
      FROM private.event_ticket_refund_requests r
      JOIN private.event_ticket_refund_decisions d
        ON d.church_id = r.church_id
       AND d.refund_request_id = r.id
       AND d.decision = 'approved'
     WHERE r.id = v_scope.refund_request_id
       AND r.church_id = v_scope.church_id
     FOR UPDATE OF r;

    IF NOT FOUND OR v_request.request_status NOT IN ('provider_accepted','requires_review') THEN
        RAISE EXCEPTION 'The refund request is no longer eligible for settlement evidence verification.' USING ERRCODE = '55000';
    END IF;

    SELECT e.id, e.recorded_by_user_id, e.storage_object_key,
           e.evidence_sha256, e.storage_content_type, e.storage_size_bytes
      INTO v_evidence
      FROM private.event_ticket_refund_settlement_evidence e
     WHERE e.church_id = v_scope.church_id
       AND e.id = p_evidence_id
       AND e.refund_request_id = v_request.id
       AND e.transaction_id = v_scope.transaction_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Settlement evidence linkage is invalid.' USING ERRCODE = '23514';
    END IF;

    IF v_actor = v_request.requested_by_user_id
       OR v_actor IS NOT DISTINCT FROM v_request.approver_user_id
       OR v_actor IS NOT DISTINCT FROM v_evidence.recorded_by_user_id THEN
        RAISE EXCEPTION 'The requester, original approver and evidence recorder cannot verify the evidence.' USING ERRCODE = '42501';
    END IF;

    PERFORM public.assert_church_accounting_permission(
        v_request.church_id,
        'accounting.event_ticket_refunds.evidence.verify'
    );

    SELECT a.id, a.church_id, a.refund_request_id, a.evidence_id, a.purpose,
           a.actor_user_id, a.storage_object_key, a.evidence_sha256,
           a.storage_content_type, a.storage_size_bytes
      INTO v_attestation
      FROM private.event_ticket_refund_settlement_evidence_attestations a
     WHERE a.id = p_hash_attestation_id
       AND a.church_id = v_request.church_id
       AND a.refund_request_id = v_request.id
       AND a.evidence_id = p_evidence_id
       AND a.purpose = 'verify'
       AND a.actor_user_id = v_actor
     FOR UPDATE;

    IF NOT FOUND
       OR v_attestation.storage_object_key IS DISTINCT FROM v_evidence.storage_object_key
       OR v_attestation.evidence_sha256 IS DISTINCT FROM v_evidence.evidence_sha256
       OR v_attestation.storage_content_type IS DISTINCT FROM v_evidence.storage_content_type
       OR v_attestation.storage_size_bytes IS DISTINCT FROM v_evidence.storage_size_bytes
       OR EXISTS (
            SELECT 1
              FROM private.event_ticket_refund_attestation_uses c
             WHERE c.church_id = v_request.church_id
               AND c.attestation_id = p_hash_attestation_id
       ) THEN
        RAISE EXCEPTION 'A fresh server-verified hash of the retained evidence file is required.' USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.event_ticket_refund_settlement_verifications(
        church_id, settlement_evidence_id, verified_by_user_id,
        storage_attestation_id, verification_reason
    ) VALUES (
        v_request.church_id, v_evidence.id, v_actor,
        v_attestation.id, pg_catalog.btrim(p_verification_reason)
    )
    RETURNING id INTO v_verification_id;

    INSERT INTO private.event_ticket_refund_attestation_uses(
        church_id, attestation_id, verification_id, consumed_by_user_id
    ) VALUES (
        v_request.church_id, v_attestation.id, v_verification_id, v_actor
    );

    RETURN v_verification_id;
END;
$function$;

ALTER FUNCTION public.event_ticket_refund_verify_settlement_evidence(UUID,TEXT,UUID) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.event_ticket_refund_verify_settlement_evidence(UUID,TEXT,UUID) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.event_ticket_refund_verify_settlement_evidence(UUID,TEXT,UUID) TO authenticated;

COMMENT ON TABLE private.event_ticket_refund_requests IS
'Private church-scoped event-ticket refund request projection. No direct API-role table privileges; requests are created only by the authenticated purchaser through the ownership-validating RPC.';
COMMENT ON TABLE private.event_ticket_refund_decisions IS
'Append-only independent Finance decisions. The requester cannot approve or reject their own request.';
COMMENT ON TABLE private.event_ticket_refund_provider_attempts IS
'One logical Pesapal refund submission claim per original payment. No automatic second submission is permitted.';
COMMENT ON TABLE private.event_ticket_refund_provider_events IS
'Append-only provider submission and response classifications. Accepted means pending provider/merchant processing, not refunded.';
COMMENT ON TABLE private.event_ticket_refund_settlement_evidence IS
'Private immutable settlement evidence recorded by an authenticated user with the dedicated church-scoped evidence.record permission. Evidence is not settlement finality.';
COMMENT ON TABLE private.event_ticket_refund_settlement_verifications IS
'Private immutable second-person verification events. Verifier must have the dedicated church-scoped evidence.verify permission and differ from requester, approver and recorder.';
COMMENT ON TABLE private.event_ticket_refund_settlement_evidence_attestations IS
'Private immutable server-created attestations of actual bytes downloaded from the private evidence bucket. Each attestation is single-use and tied to the authenticated actor and one record/verify action.';
COMMENT ON TABLE private.event_ticket_refund_attestation_uses IS
'Private immutable consumption ledger. A server-created evidence file attestation can be consumed exactly once by an evidence record or independent verification.';

DO $postflight$
DECLARE
    v_table TEXT;
BEGIN
    FOREACH v_table IN ARRAY ARRAY[
        'event_ticket_refund_requests',
        'event_ticket_refund_decisions',
        'event_ticket_refund_provider_attempts',
        'event_ticket_refund_provider_events',
        'event_ticket_refund_settlement_evidence',
        'event_ticket_refund_settlement_verifications',
        'event_ticket_refund_settlement_evidence_attestations',
        'event_ticket_refund_attestation_uses'
    ] LOOP
        IF (SELECT c.relrowsecurity FROM pg_catalog.pg_class c
             WHERE c.oid = pg_catalog.to_regclass('private.' || v_table)) IS NOT TRUE
           OR (SELECT c.relforcerowsecurity FROM pg_catalog.pg_class c
                WHERE c.oid = pg_catalog.to_regclass('private.' || v_table)) IS NOT TRUE THEN
            RAISE EXCEPTION 'Refund ledger RLS/Force-RLS postflight failed for private.%.', v_table;
        END IF;

        IF pg_catalog.has_table_privilege('anon','private.' || v_table,'SELECT')
           OR pg_catalog.has_table_privilege('authenticated','private.' || v_table,'SELECT')
           OR pg_catalog.has_table_privilege('service_role','private.' || v_table,'SELECT')
           OR pg_catalog.has_table_privilege('anon','private.' || v_table,'INSERT')
           OR pg_catalog.has_table_privilege('authenticated','private.' || v_table,'INSERT')
           OR pg_catalog.has_table_privilege('service_role','private.' || v_table,'INSERT') THEN
            RAISE EXCEPTION 'A direct API-role table privilege exists on private.%.', v_table;
        END IF;
    END LOOP;

    IF pg_catalog.has_function_privilege('anon','public.event_ticket_refund_request(uuid,numeric,text,uuid)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_request(uuid,numeric,text,uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_request(uuid,numeric,text,uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_refund_list(uuid,integer,timestamp with time zone,uuid)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_list(uuid,integer,timestamp with time zone,uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_list(uuid,integer,timestamp with time zone,uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_refund_decide(uuid,text,text)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_decide(uuid,text,text)','EXECUTE')
       OR pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_decide(uuid,text,text)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_refund_attest_settlement_evidence_file(uuid,uuid,uuid,text,text,text,bigint)','EXECUTE')
       OR pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_attest_settlement_evidence_file(uuid,uuid,uuid,text,text,text,bigint)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_attest_settlement_evidence_file(uuid,uuid,uuid,text,text,text,bigint)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_refund_get_settlement_evidence_storage_metadata(uuid)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_get_settlement_evidence_storage_metadata(uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_get_settlement_evidence_storage_metadata(uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_refund_assert_settlement_evidence_record_permission(uuid)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_assert_settlement_evidence_record_permission(uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_assert_settlement_evidence_record_permission(uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_refund_record_settlement_evidence(uuid,text,text,uuid,numeric,text)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_record_settlement_evidence(uuid,text,text,uuid,numeric,text)','EXECUTE')
       OR pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_record_settlement_evidence(uuid,text,text,uuid,numeric,text)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_refund_verify_settlement_evidence(uuid,text,uuid)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_verify_settlement_evidence(uuid,text,uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_verify_settlement_evidence(uuid,text,uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_refund_get_submission_context(uuid)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_get_submission_context(uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_get_submission_context(uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_refund_claim_provider_submission(uuid,uuid,uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_claim_provider_submission(uuid,uuid,uuid)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_claim_provider_submission(uuid,uuid,uuid)','EXECUTE')
       OR pg_catalog.has_function_privilege('anon','public.event_ticket_refund_record_provider_outcome(uuid,text,text,text,text)','EXECUTE')
       OR pg_catalog.has_function_privilege('authenticated','public.event_ticket_refund_record_provider_outcome(uuid,text,text,text,text)','EXECUTE')
       OR NOT pg_catalog.has_function_privilege('service_role','public.event_ticket_refund_record_provider_outcome(uuid,text,text,text,text)','EXECUTE') THEN
        RAISE EXCEPTION 'Refund ledger RPC grants do not match the server-side execution contract.';
    END IF;
END;
$postflight$;

COMMIT;
