const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');

const migrationPath = require('node:path').join(
  __dirname,
  '..',
  'supabase',
  'migrations',
  '20261226180000_event_ticket_refund_v2_ledger.sql'
);
const sql = fs.readFileSync(migrationPath, 'utf8');

test('V2 uses one unique, additive migration version and fails closed on missing dependencies', () => {
  assert.match(sql, /^-- BelieversMeet — Event Ticket Refund V2 private ledger foundation/m);
  assert.match(sql, /SET LOCAL lock_timeout = '5s'/);
  assert.match(sql, /SET LOCAL statement_timeout = '60s'/);
  assert.match(sql, /current_user <> 'postgres'/);
  assert.match(sql, /Refund ledger prerequisites are missing/);
  assert.match(sql, /refusing to overwrite them/);
});

test('V2 keeps the private ledger and direct-table-access boundary', () => {
  for (const table of [
    'event_ticket_refund_requests',
    'event_ticket_refund_decisions',
    'event_ticket_refund_provider_attempts',
    'event_ticket_refund_provider_events',
    'event_ticket_refund_settlement_evidence',
    'event_ticket_refund_settlement_verifications',
    'event_ticket_refund_settlement_evidence_attestations',
    'event_ticket_refund_attestation_uses'
  ]) {
    assert.ok(sql.includes('private.' + table), 'missing private table ' + table);
  }
  assert.match(sql, /ENABLE ROW LEVEL SECURITY/);
  assert.match(sql, /FORCE ROW LEVEL SECURITY/);
  assert.match(sql, /FROM PUBLIC, anon, authenticated, service_role/);
  assert.match(sql, /has_table_privilege/);
});

test('V2 uses the existing dedicated Accounting permission namespace without auto-seeding roles', () => {
  for (const permission of [
    'accounting.event_ticket_refunds.read',
    'accounting.event_ticket_refunds.approve',
    'accounting.event_ticket_refunds.submit',
    'accounting.event_ticket_refunds.evidence.record',
    'accounting.event_ticket_refunds.evidence.verify'
  ]) {
    assert.ok(sql.includes(permission), 'missing dedicated permission ' + permission);
  }
  assert.doesNotMatch(sql, /INSERT\s+INTO\s+public\.church_financial_role_permissions/i);
  assert.doesNotMatch(sql, /events\.refunds\./);
});

test('V2 preserves the original payment and ticket until a future verified finalizer exists', () => {
  assert.match(sql, /request_source TEXT NOT NULL/);
  assert.match(sql, /CHECK \(request_source = 'buyer'\)/);
  assert.match(sql, /UNIQUE \(transaction_id\)/);
  assert.match(sql, /submit_provider_again/);
  assert.match(sql, /submitted_by_user_id UUID NOT NULL/);
  assert.match(sql, /event_ticket_refund_get_submission_context/);
  assert.ok(sql.includes('CREATE FUNCTION public.event_ticket_refund_claim_provider_submission('));
  assert.ok(sql.includes('p_submitter_user_id UUID'));
  assert.ok(sql.includes('GRANT EXECUTE ON FUNCTION public.event_ticket_refund_claim_provider_submission(UUID,UUID,UUID)'));
  assert.ok(sql.includes('TO service_role;'));
  assert.doesNotMatch(sql, /GRANT EXECUTE ON FUNCTION public\.event_ticket_refund_claim_provider_submission\(UUID,UUID,UUID\)[\s\S]{0,120}TO authenticated/i);
  assert.match(sql, /CREATE FUNCTION private\.event_ticket_refund_assert_submitter_permission/);
  assert.match(sql, /accounting\.event_ticket_refunds\.submit/);
  assert.match(sql, /requires_review/);
  assert.doesNotMatch(sql, /UPDATE\s+public\.transactions/i);
  assert.doesNotMatch(sql, /UPDATE\s+public\.event_ticket_orders/i);
  assert.doesNotMatch(sql, /INSERT\s+INTO\s+public\.accounting_source_events/i);
  assert.doesNotMatch(sql, /UPDATE\s+public\.event_attendees/i);
  assert.doesNotMatch(sql, /UPDATE\s+public\.event_registrations/i);
});

test('all public security-definer RPCs pin an empty search_path', () => {
  const functions = [...sql.matchAll(/CREATE FUNCTION public\.([a-z0-9_]+)\([\s\S]*?AS \$function\$[\s\S]*?\$function\$;/gi)];
  assert.ok(functions.length >= 10, 'expected the V2 public RPC set');
  for (const fn of functions) {
    const declaration = fn[0];
    assert.match(declaration, /SECURITY DEFINER/i, fn[1] + ' must be SECURITY DEFINER');
    assert.match(declaration, /SET search_path TO ''/i, fn[1] + ' must pin an empty search_path');
  }
});
