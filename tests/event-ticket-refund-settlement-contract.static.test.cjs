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

test('settlement evidence keeps requester, approver, recorder and verifier identities separate', () => {
    const guard = migration.slice(
        migration.indexOf('CREATE FUNCTION private.event_ticket_refund_guard_settlement_evidence()'),
        migration.indexOf('CREATE FUNCTION private.event_ticket_refund_prevent_evidence_mutation()')
    );
    assert.match(guard, /NEW\.recorded_by_user_id = v_request\.requested_by_user_id/);
    assert.match(guard, /NEW\.verified_by_user_id = v_request\.requested_by_user_id/);
    assert.match(guard, /NEW\.recorded_by_user_id IS NOT DISTINCT FROM v_request\.approver_user_id/);
    assert.match(guard, /NEW\.verified_by_user_id IS NOT DISTINCT FROM v_request\.approver_user_id/);
    assert.match(guard, /NEW\.recorded_by_user_id = NEW\.verified_by_user_id/);
    assert.match(migration, /UNIQUE \(church_id, refund_request_id\)/);
    assert.match(migration, /UNIQUE \(transaction_id\)/);
    assert.match(migration, /BEFORE UPDATE OR DELETE ON private\.event_ticket_refund_settlement_evidence/);
});

test('PostgreSQL contract exercises evidence integrity and proves evidence insertion is not finalization', () => {
    assert.match(runtime, /settlement evidence happy-path fixture uses two distinct active same-church actors/);
    assert.match(runtime, /settlement evidence transaction must match the approved request/);
    assert.match(runtime, /settlement evidence currency must match the approved request currency/);
    assert.match(runtime, /refund requester cannot record settlement evidence/);
    assert.match(runtime, /refund requester cannot verify settlement evidence/);
    assert.match(runtime, /settlement evidence recorder cannot be the verifier/);
    assert.match(runtime, /settlement evidence requires a valid SHA-256 digest/);
    assert.match(runtime, /duplicate final-settlement evidence cannot be recorded for one payment/);
    assert.match(runtime, /approved but not provider-accepted request cannot accept settlement evidence/);
    assert.match(runtime, /recording final-settlement evidence alone does not finalize the refund/);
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
        /CREATE\s+(?:OR\s+REPLACE\s+)?FUNCTION\s+public\.event_ticket_refund_(?:finalize|confirm_settlement|record_settlement)/i
    );
});

test('finalization contract requires separate accounting, attendee and capacity gates', () => {
    assert.match(finalizationContract, /distinct refund-settlement source event and journal source type/i);
    assert.match(finalizationContract, /original transaction status COMPLETED/i);
    assert.match(finalizationContract, /preserve all existing check-in rows/i);
    assert.match(finalizationContract, /same event-scoped advisory lock/i);
    assert.match(finalizationContract, /duplicate finalizer call or duplicate settlement notification cannot free another seat/i);
    assert.match(finalizationContract, /already checked-in ticket is eligible for refund remains unapproved/i);
    assert.match(finalizationContract, /active church users/i);
    assert.match(integrationAudit, /member check-in/i);
    assert.match(integrationAudit, /capacity advisory lock/i);
});

test('evidence-actor eligibility gap remains explicit until the trusted writer is integrated', () => {
    assert.match(finalizationContract, /does not itself prove that the recorder\/verifier are active church users/i);
    assert.match(finalizationContract, /future trusted evidence-recording RPC must validate current actor eligibility and church scope/i);
});
