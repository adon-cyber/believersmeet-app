const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');

const root=path.resolve(__dirname,'..');
const page=fs.readFileSync(path.join(root,'events.html'),'utf8');

test('event payments have a separate navigation view and workspace',()=>{
  assert.match(page,/<option value="payments" id="event-payment-view-option"/);
  assert.match(page,/id="section-event-payments"/);
  assert.match(page,/id="event-payment-workspace-event-select"/);
  assert.match(page,/await loadEventPaymentWorkspace\(\)/);
  assert.match(page,/'payments': \['section-event-payments'\]/);
});

test('venue order UI supports a member or event-only guest without account creation',()=>{
  assert.match(page,/create_event_ticket_venue_order/);
  assert.match(page,/search_event_ticket_members/);
  assert.match(page,/p_buyer_user_id: type === 'member'/);
  assert.match(page,/p_guest_name: type === 'guest'/);
  assert.match(page,/Guests receive an event-only identity; BelieversMeet will not create a member account/);
  assert.match(page,/No admission ticket has been issued/);
});

test('manual payment UI sends the immutable order reference and supported payment method details',()=>{
  assert.match(page,/record_event_ticket_manual_payment/);
  for(const method of ['cash','mobile_money','bank_transfer','cheque','pos_card','other']){
    assert.match(page,new RegExp('value="' + method + '"'));
  }
  for(const key of ['p_order_id','p_payment_method','p_payment_reference','p_payment_date','p_payer_name','p_payer_email','p_payer_phone','p_method_description','p_notes']){
    assert.ok(page.includes(key),'missing RPC argument '+key);
  }
  assert.match(page,/No admission ticket is valid until the independent Finance Approver approves it/);
});

test('Finance inbox only presents decision controls to users with approval capability',()=>{
  assert.match(page,/get_event_ticket_manual_payment_inbox/);
  assert.match(page,/evt\.can_approve_payment === true && pending/);
  assert.match(page,/approve_event_ticket_manual_payment/);
  assert.match(page,/reject_event_ticket_manual_payment/);
  assert.match(page,/recorded_by|recorder_name/);
});

test('summary reports coupons, member/guest admissions, check-ins, and payment methods separately',()=>{
  assert.match(page,/get_event_ticket_admission_summary/);
  for(const key of ['free_coupons','paid_orders','member_paid','guest_paid','free_coupon','completed_transactions_by_method_currency','awaiting_manual_approval','accounting_review','completed_member','completed_guest','orders.not_issued','orders.pending','orders.failed','completedPaymentCount']){
    assert.ok(page.includes(key),'missing reconciliation metric '+key);
  }
  assert.match(page,/Paid orders not issued/);
  assert.match(page,/Completed payments/);
});

test('guest tickets use the authorised issued-pass lookup and remain distinct at check-in',()=>{
  assert.match(page,/search_event_guest_ticket_passes/);
  assert.match(page,/renderGuestEventTicketLookupCard/);
  assert.match(page,/BM-GUEST-TKT/);
  assert.match(page,/Verified guest paid ticket/);
  assert.match(page,/event_ticket_check_in/);
  assert.match(page,/ticketStatus === 'ISSUED'/);
  assert.match(page,/ticket_issued_at/);
  assert.match(page,/ticket_revoked_at/);
});

test('event payment workspace uses RPCs and does not directly query private payment or guest tables',()=>{
  assert.match(page,/get_event_ticket_payment_events/);
  assert.doesNotMatch(page,/\.from\(['"]event_ticket_manual_payments/);
  assert.doesNotMatch(page,/\.from\(['"]event_ticket_guest_attendees/);
  assert.doesNotMatch(page,/\.from\(['"]event_ticket_manual_payment_audit/);
});
