const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const migration = fs.readFileSync(
  path.join(__dirname, '..', 'supabase/migrations/20261217183000_event_manual_ticket_payments.sql'),
  'utf8'
);

test('guests have a private event-only identity and never a member account', () => {
  assert.match(migration, /CREATE TABLE private\.event_guest_attendees/i);
  assert.match(migration, /ALTER COLUMN buyer_user_id DROP NOT NULL/i);
  assert.match(migration, /ADD COLUMN guest_attendee_id uuid/i);
  assert.match(migration, /event_ticket_orders_one_buyer_identity_chk/i);
  assert.match(migration, /BM-GUEST-TKT-/);
  assert.match(migration, /REVOKE ALL ON TABLE private\.event_guest_attendees FROM PUBLIC,anon,authenticated,service_role/i);
  assert.doesNotMatch(migration, /INSERT INTO auth\.users/i);
  assert.doesNotMatch(migration, /INSERT INTO public\.profiles/i);
});

test('manual methods are explicitly enumerated and amount/currency derive from the order', () => {
  for (const method of ['cash','mobile_money','bank_transfer','cheque','pos_card','other']) {
    assert.ok(migration.includes("'" + method + "'"), 'missing ' + method);
  }
  assert.match(migration, /v_order\.amount/);
  assert.match(migration, /v_order\.currency_code/);
  assert.match(migration, /currency_minor_unit_exponent/);
});

test('maker-checker permissions and self-approval prevention are database enforced', () => {
  assert.match(migration, /events\.payments\.record/);
  assert.match(migration, /events\.payments\.approve/);
  assert.match(migration, /v_payment\.recorded_by=v_actor/);
  assert.match(migration, /approved_by\s*<>\s*recorded_by/);
  assert.match(migration, /REVOKE ALL ON TABLE private\.event_manual_payments FROM PUBLIC,anon,authenticated,service_role/i);
});

test('manual approval creates a transaction and issues member or guest tickets atomically', () => {
  assert.match(migration, /INSERT INTO public\.transactions/);
  assert.match(migration, /'event_ticket',v_payment\.payment_method,'COMPLETED'/);
  assert.match(migration, /ticket_status='ISSUED'/);
  assert.match(migration, /event_registrations AS current_registration/);
  assert.match(migration, /event_attendees AS current_attendee/);
});

test('manual payment accounting is a separate source type but retains deferred revenue recognition', () => {
  assert.match(migration, /manual_event_ticket_payment/);
  assert.match(migration, /accounting_event_ticket_accounting_snapshots/);
  assert.match(migration, /accounting_event_ticket_create_journal/);
  assert.match(migration, /v_manual\.approved_at/);
  assert.match(migration, /ticket_revenue_recognized/);
});

test('guest and member check-in both require completed orders and independently approved manual payment evidence', () => {
  assert.match(migration, /guest_paid_ticket/);
  assert.match(migration, /private\.event_guest_checkins/);
  assert.match(migration, /private\.event_manual_payments mp/);
  assert.match(migration, /recorded_by IS DISTINCT FROM mp\.approved_by/);
  assert.match(migration, /already_checked_in/);
});

test('manual payment audit is append-only and private records are closed to browser roles', () => {
  assert.match(migration, /prevent_event_manual_payment_audit_mutation/);
  assert.match(migration, /BEFORE UPDATE OR DELETE ON private\.event_manual_payment_audit/);
  assert.match(migration, /REVOKE ALL ON TABLE private\.event_manual_payment_audit FROM PUBLIC,anon,authenticated,service_role/i);
  assert.match(migration, /REVOKE ALL ON TABLE private\.event_guest_checkins FROM PUBLIC,anon,authenticated,service_role/i);
});

test('original Pesapal payment capture remains unchanged and source event allowlist is extended', () => {
  assert.match(migration, /CREATE OR REPLACE FUNCTION private\.accounting_process_manual_event_ticket_transaction/);
  assert.match(migration, /IS DISTINCT FROM 'pesapal'/i);
  assert.match(migration, /source_type IN \('pesapal_transaction','manual_event_ticket_payment'\)/);
});


test('receipt evidence is immutable after one finance decision and cannot be deleted', () => {
  assert.match(migration, /guard_event_manual_payment_update/);
  assert.match(migration, /BEFORE UPDATE OR DELETE ON private\.event_manual_payments/);
  assert.match(migration, /OLD\.status <> 'pending_approval'/);
  assert.match(migration, /Manual payment receipt evidence is immutable/);
});

test('Finance Approver receives a church-scoped pending payment inbox without guest contact disclosure', () => {
  assert.match(migration, /event_manual_payment_inbox/);
  assert.match(migration, /assert_church_accounting_permission\(p_church_id,'events\.payments\.approve'\)/);
  assert.match(migration, /mp\.status='pending_approval'/);
  assert.match(migration, /COALESCE\(g\.attendee_name,p\.full_name,'Member'\)/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.event_manual_payment_inbox\(uuid,uuid\) TO authenticated/);
  assert.doesNotMatch(migration, /SELECT g\.email|SELECT g\.phone/);
});


test('venue member lookup is event-manager scoped and only returns active church members', () => {
  assert.match(migration, /event_manual_member_lookup/);
  assert.match(migration, /public\.can_manage_event\(p_event_id\)/);
  assert.match(migration, /p\.church_id=v_church_id/);
  assert.match(migration, /p\.status='active'/);
  assert.match(migration, /LIMIT 25/);
});

test('reconciliation keeps coupons, paid tickets, guest admissions and transactions as separate totals', () => {
  assert.match(migration, /event_ticket_reconciliation_summary/);
  for (const key of [
    'free_coupons_issued','free_coupons_redeemed',
    'paid_member_tickets_issued','paid_guest_tickets_issued',
    'paid_member_checkins','paid_guest_checkins',
    'manual_payments_awaiting_approval','manual_payments_approved',
    'completed_transactions_by_method_currency',
    'completed_payments_without_issued_ticket',
    'completed_orders_without_completed_transaction',
    'order_transaction_mismatches'
  ]) assert.ok(migration.includes("'" + key + "'"), 'missing reconciliation metric ' + key);
  assert.match(migration, /event_ticket_reconciliation_summary\(uuid,uuid\) TO authenticated/);
});
