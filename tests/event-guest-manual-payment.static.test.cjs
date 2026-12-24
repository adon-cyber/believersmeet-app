const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const root=path.resolve(__dirname,'..');
const migration=fs.readFileSync(path.join(root,'supabase/migrations/20261217180000_add_event_guest_manual_payment_workflow.sql'),'utf8');
const contract=fs.readFileSync(path.join(root,'supabase/tests/event_guest_manual_payment_contract.sql'),'utf8');
const fixture=fs.readFileSync(path.join(root,'tests/event_guest_manual_payment_postgres_fixture.sql'),'utf8');
const workflow=fs.readFileSync(path.join(root,'.github/workflows/event-guest-manual-payment-postgres.yml'),'utf8');
const eventDraftWorkflow=fs.readFileSync(path.join(root,'.github/workflows/event-drafts-postgres.yml'),'utf8');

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
});

test('event payment read-only access includes Financial Viewer but not record or approval',()=>{
  assert.match(migration,/events\.payments\.read' AND r\.role_code IN \([^)]*'financial_viewer'/i);
  assert.match(migration,/events\.payments\.record' AND r\.role_code IN \('accountant','finance_administrator'\)/i);
  assert.match(migration,/events\.payments\.approve' AND r\.role_code IN \('finance_administrator','financial_approver','treasurer'\)/i);
});

test('venue member search is restricted to the selected event receiving church',()=>{
  assert.match(migration,/CREATE OR REPLACE FUNCTION public\.search_event_ticket_members\(p_event_id uuid,p_search text\)/);
  assert.match(migration,/SELECT e\.church_id INTO v_church_id[\s\S]*?WHERE e\.id=p_event_id/i);
  assert.match(migration,/WHERE p\.church_id=v_church_id[\s\S]*?p\.status='active'[\s\S]*?COALESCE\(p\.is_blocked,FALSE\) IS FALSE/i);
  const venueStart=migration.indexOf('CREATE OR REPLACE FUNCTION public.create_event_ticket_venue_order(');
  const venueEnd=migration.indexOf('REVOKE ALL ON FUNCTION public.create_event_ticket_venue_order',venueStart);
  const venueOrder=migration.slice(venueStart,venueEnd);
  assert.match(venueOrder,/SELECT p\.id,p\.church_id,p\.full_name,p\.email INTO v_member/);
  assert.match(venueOrder,/v_member\.church_id IS DISTINCT FROM v_event\.church_id/);
  assert.match(venueOrder,/The selected member must belong to the event receiving church/);
});

test('venue order RPC rejects cross-church members and guest identities without contact',()=>{
  const start=migration.indexOf('CREATE OR REPLACE FUNCTION public.create_event_ticket_venue_order(');
  const end=migration.indexOf('REVOKE ALL ON FUNCTION public.create_event_ticket_venue_order',start);
  const venueOrder=migration.slice(start,end);
  assert.match(venueOrder,/v_member\.church_id IS DISTINCT FROM v_event\.church_id/);
  assert.match(venueOrder,/p_buyer_user_id IS NULL AND v_guest_email='' AND v_guest_phone=''/);
  assert.match(venueOrder,/A walk-in guest must provide an email address or phone number/);
  assert.match(contract,/create_event_ticket_venue_order\(v_event,v_foreign_member,NULL,NULL,NULL\)/);
  assert.match(contract,/The venue-order RPC accepted a member from a different church/);
  assert.match(contract,/create_event_ticket_venue_order\(v_event,NULL,'Walk-in No Contact',NULL,NULL\)/);
  assert.match(contract,/A guest order without an email or phone number was accepted/);
  assert.match(contract,/create_event_ticket_venue_order\(v_event,NULL,'Walk-in Guest','guest@venue\.example',NULL\)/);
  assert.match(contract,/attendee_email='guest@venue\.example'/);
});


test('venue-order runtime uses an isolated ISO currency to avoid duplicate catalogue fixtures',()=>{
  const start=contract.indexOf('DO $venue_order_scope
  assert.match(fixture,/FUNCTION public\.accounting_currency_minor_unit/);
  assert.match(fixture,/FUNCTION public\.accounting_event_ticket_checkout_is_ready/);
  for (const source of [workflow,eventDraftWorkflow]) {
    const supplement=source.indexOf('tests/event-pesapal-currency-capabilities.supplement.sql');
    const contractStep=source.indexOf('supabase/tests/event_guest_manual_payment_contract.sql');
    assert.ok(supplement>=0 && contractStep>supplement,'currency catalogue supplement must run before the venue-order contract');
  }
});
);
  const end=contract.indexOf('$venue_order_scope$;',start);
  const venueScope=contract.slice(start,end);
  assert.match(venueScope,/currency_code\)\s*VALUES\(v_event,v_church,'paid',100,'EUR'/);
  assert.match(venueScope,/VALUES\('EUR','Euro',2,'currency'\)/);
  assert.match(fixture,/WHEN 'EUR' THEN 2/);
});

test('both PostgreSQL workflows prepare currency catalogue before guest/manual-payment contract',()=>{
  assert.match(fixture,/FUNCTION public\.accounting_currency_minor_unit/);
  assert.match(fixture,/FUNCTION public\.accounting_event_ticket_checkout_is_ready/);
  for (const source of [workflow,eventDraftWorkflow]) {
    const supplement=source.indexOf('tests/event-pesapal-currency-capabilities.supplement.sql');
    const contractStep=source.indexOf('supabase/tests/event_guest_manual_payment_contract.sql');
    assert.ok(supplement>=0 && contractStep>supplement,'currency catalogue supplement must run before the venue-order contract');
  }
});
