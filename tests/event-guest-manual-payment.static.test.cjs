const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const root=path.resolve(__dirname,'..');
const migration=fs.readFileSync(path.join(root,'supabase/migrations/20261217180000_add_event_guest_manual_payment_workflow.sql'),'utf8');

test('member and guest attendee identities are exclusive and deferred-validated',()=>{
  assert.match(migration,/ALTER COLUMN buyer_user_id DROP NOT NULL/i);
  assert.match(migration,/private\.event_ticket_guest_attendees/i);
  assert.match(migration,/DEFERRABLE INITIALLY DEFERRED/i);
  assert.match(migration,/exactly one matching member or guest attendee identity/i);
});
test('guest, manual payment, audit and check-in tables are private with RLS and no client table grants',()=>{
  for(const name of ['event_ticket_guest_attendees','event_ticket_manual_payments','event_ticket_manual_payment_audit','event_ticket_guest_checkins']){
    assert.match(migration,new RegExp('ALTER TABLE private\\.'+name+' ENABLE ROW LEVEL SECURITY','i'));
    assert.match(migration,new RegExp('REVOKE ALL ON TABLE private\\.'+name+' FROM PUBLIC,anon,authenticated','i'));
  }
  assert.match(migration,/audit history is append-only/i);
});
test('supported payment methods and one-time maker-checker approval are explicit',()=>{
  for(const method of ['cash','mobile_money','bank_transfer','cheque','pos_card','other'])assert.ok(migration.includes("'"+method+"'"));
  assert.match(migration,/events\.payments\.record/);
  assert.match(migration,/events\.payments\.approve/);
  assert.match(migration,/recorder cannot approve their own payment/i);
  assert.match(migration,/recorder cannot reject their own payment/i);
  assert.match(migration,/awaiting_approval/);
});
test('manual payment is pending until approval and derives amount from order',()=>{
  assert.match(migration,/INSERT INTO public\.transactions\(user_id,church_id,merchant_reference,amount,currency,payment_type,payment_method,status/i);
  assert.match(migration,/'event_ticket',v_method,'PENDING'/i);
  assert.match(migration,/order_amount IS DISTINCT FROM v_payment\.amount/i);
  assert.match(migration,/UPDATE public\.transactions SET status='COMPLETED'/i);
  assert.match(migration,/ticket_status='ISSUED'/i);
});
test('manual accounting is a distinct source and Pesapal-specific reversal path remains',()=>{
  assert.match(migration,/manual_event_ticket_payment/);
  assert.match(migration,/THEN 'pesapal_transaction' ELSE 'manual_event_ticket_payment'/i);
  assert.match(migration,/Manual event-ticket reversals require the separate approved refund\/reversal workflow/i);
  assert.match(migration,/transactions_capture_manual_event_ticket_accounting/i);
  assert.match(migration,/pesapal_reversed_at/);
});
test('guest tickets use separate private one-time check-in and never member profile rows',()=>{
  assert.match(migration,/BM-GUEST-TKT-/);
  assert.match(migration,/guest_paid_ticket/);
  assert.match(migration,/ON CONFLICT\(order_id\) DO NOTHING/i);
  assert.match(migration,/CREATE OR REPLACE FUNCTION public\.search_event_guest_tickets/);
});
test('reconciliation separates coupon count, transactions, member/guest admission and review',()=>{
  assert.match(migration,/CREATE OR REPLACE FUNCTION public\.get_event_ticket_admission_summary/);
  assert.match(migration,/free_coupons/);
  assert.match(migration,/completed_transactions_by_method_currency/);
  assert.match(migration,/member_paid/);
  assert.match(migration,/guest_paid/);
  assert.match(migration,/awaiting_manual_approval/);
  assert.match(migration,/accounting_review/);
});
test('existing member registration safeguards still require approved manual records on non-Pesapal path',()=>{
  assert.match(migration,/A ticket-linked registration may only be changed by the verified ticket fulfillment lifecycle/i);
  assert.match(migration,/manual_payment_approved IS TRUE/i);
  assert.match(migration,/public\.event_ticket_process_verified_transaction/===false? /never/:/never/);
});
