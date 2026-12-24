const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = relative => fs.readFileSync(path.join(__dirname, '..', relative), 'utf8');

const migration = read('supabase/migrations/20261224180000_event_ticket_refund_ledger.sql');
const runtime = read('tests/event-ticket-refund-ledger-postgres-contract.sql');
const integrationAudit = read('docs/EVENT_TICKET_REFUND_ACCOUNTING_ATTENDEE_CAPACITY_INTEGRATION_AUDIT_20261224.md');
const finalizationContract = read('docs/EVENT_TICKET_REFUND_SETTLEMENT_FINALIZATION_CONTRACT_20261224.md');

test('settlement evidence is bound to an accepted or explicitly reviewed refund request', () => {
    assert.match(migration, /CREATE TABLE private\.event_ticket_refund_settlement_evidence/);
    assert.match(migration, /v_request\.request_status NOT IN \('provider_accepted','requires_review'\)/);
    assert.match(migration, /v_request\.transaction_id IS DISTINCT FROM NEW\.transaction_id/);
    assert.match(migration, /v_request\.requested_amount IS DISTINCT FROM NEW\.settlement_amount/);
    assert.match(migration, /v_request\.currency_code IS DISTINCT FROM NEW\.settlement_currency/);
    assert.match(migration, /evidence_sha256 ~ '\^\[0-9a-f\]\{64\}\$'/);
});

test('settlement evidence uses separate authenticated recorder and verifier RPCs', () => {
    const recorder = migration.slice(
        migration.indexOf('CREATE FUNCTION public.event_ticket_refund_record_settlement_evidence('),
        migration.indexOf('CREATE FUNCTION public.event_ticket_refund_verify_settlement_evidence(')
    );
    const verifier = migration.slice(
        migration.indexOf('CREATE FUNCTION public.event_ticket_refund_verify_settlement_evidence('),
        migration.indexOf('COMMENT ON TABLE private.event_ticket_refund_requests')
    );
    assert.match(recorder, /v_actor UUID := auth\.uid\(\)/);
    assert.match(recorder, /accounting\.event_ticket_refunds\.evidence\.record/);
    assert.match(recorder, /v_actor = v_request\.requested_by_user_id/);
    assert.match(recorder, /v_actor IS NOT DISTINCT FROM v_request\.approver_user_id/);
    assert.match(verifier, /v_actor UUID := auth\.uid\(\)/);
    assert.match(verifier, /accounting\.event_ticket_refunds\.evidence\.verify/);
    assert.match(verifier, /v_actor IS NOT DISTINCT FROM v_evidence\.recorded_by_user_id/);

    const recorderTransactionLock = recorder.indexOf('FROM public.transactions t');
    const recorderOrderLock = recorder.indexOf('FROM public.event_ticket_orders o');
    const recorderChurchLock = recorder.indexOf('pg_advisory_xact_lock');
    const verifierTransactionLock = verifier.indexOf('FROM public.transactions t');
    const verifierOrderLock = verifier.indexOf('FROM public.event_ticket_orders o');
    const verifierChurchLock = verifier.indexOf('pg_advisory_xact_lock');

    assert.ok(recorderTransactionLock >= 0 && recorderTransactionLock < recorderOrderLock);
    assert.ok(recorderOrderLock < recorderChurchLock, 'recorder must lock payment/order before church advisory lock');
    assert.ok(verifierTransactionLock >= 0 && verifierTransactionLock < verifierOrderLock);
    assert.ok(verifierOrderLock < verifierChurchLock, 'verifier must lock payment/order before church advisory lock');
    assert.match(migration, /CREATE TABLE private\.event_ticket_refund_settlement_verifications/);
    assert.match(migration, /BEFORE UPDATE OR DELETE ON private\.event_ticket_refund_settlement_evidence/);
    assert.match(migration, /BEFORE UPDATE OR DELETE ON private\.event_ticket_refund_settlement_verifications/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.event_ticket_refund_record_settlement_evidence[\s\S]*?TO authenticated/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.event_ticket_refund_verify_settlement_evidence[\s\S]*?TO authenticated/);
});

test('PostgreSQL contract exercises evidence integrity and proves evidence insertion is not finalization', () => {
    assert.match(runtime, /authorized active same-church recorder is derived from authenticated identity/);
    assert.match(runtime, /active same-church user without evidence permission cannot record evidence/);
    assert.match(runtime, /active same-church user without verification permission cannot verify evidence/);
    assert.match(runtime, /settlement currency must exactly match approved request/);
    assert.match(runtime, /refund requester cannot record settlement evidence/);
    assert.match(runtime, /requester cannot verify settlement evidence even when verification key is mapped/);
    assert.match(runtime, /evidence recorder cannot verify their own evidence even when key is mapped/);
    assert.match(runtime, /settlement evidence requires a valid lowercase SHA-256 digest/);
    assert.match(runtime, /duplicate settlement evidence cannot be recorded for one refund request/);
    assert.match(runtime, /approved but not provider-accepted request cannot accept settlement evidence/);
    assert.match(runtime, /recording evidence alone does not verify or finalize refund/);
    assert.match(runtime, /second active same-church actor independently verifies the evidence/);
    assert.match(runtime, /inactive profile with a mapped evidence permission is rejected/);
    assert.match(runtime, /blocked profile with a mapped evidence permission is rejected/);
    assert.match(runtime, /active user from another church cannot record settlement evidence/);
    assert.match(runtime, /active user from another church cannot verify settlement evidence/);
});

test('current refund-ledger tranche cannot mutate payment, ticket, attendee, accounting or capacity records', () => {
    assert.doesNotMatch(
        migration,
        /UPDATE\s+public\.(?:transactions|event_ticket_orders|event_registrations|event_attendees)\b/i
    );
    assert.doesNotMatch(
        migration,
        /INSERT\s+INTO\s+public\.(?:accounting_source_events|accounting_journals|accounting_journal_lines)\b/i
    );
    assert.doesNotMatch(
        migration,
        /CREATE\s+(?:OR\s+REPLACE\s+)?FUNCTION\s+public\.event_ticket_refund_(?:finalize|confirm_settlement|record_settlement)\\s*\\(/i
    );
});

test('finalization contract requires separate accounting, attendee and capacity gates', () => {
    assert.match(finalizationContract, /distinct refund-settlement source event and journal source type/i);
    assert.match(finalizationContract, /original transaction status COMPLETED/i);
    assert.match(finalizationContract, /preserve all existing check-in rows/i);
    assert.match(finalizationContract, /same event-scoped advisory lock/i);
    assert.match(finalizationContract, /duplicate finalizer call or duplicate settlement notification cannot free another seat/i);
    assert.match(finalizationContract, /already checked-in ticket is eligible for refund remains unapproved/i);
    assert.match(finalizationContract, /active, unblocked membership/i);
    assert.match(integrationAudit, /check-in/i);
    assert.match(integrationAudit, /capacity advisory lock/i);
});

test('evidence-actor eligibility gap remains explicit until the trusted writer is integrated', () => {
    assert.match(finalizationContract, /derives the recorder from `auth\.uid\(\)`/i);
    assert.match(finalizationContract, /evidence\.record/i);
    assert.match(finalizationContract, /evidence\.verify/i);
    assert.match(finalizationContract, /digest must be recomputed by the trusted upload\/evidence service/i);
});
