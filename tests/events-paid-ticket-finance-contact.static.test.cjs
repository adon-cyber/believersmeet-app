const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = (file) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('paid event cards provide a church Finance contact and category-specific image fallbacks', () => {
  const source = read('events.html');
  assert.match(source, /function getEventImageUrl\(eventRecord\)/);
  assert.match(source, /function buildFinanceContactUrl\(eventRecord/);
  assert.match(source, /Contact Finance/);
  assert.match(source, /evt\.church_id === currentUserProfile\.church_id/);
  assert.match(source, /contact\.hidden = !canContactChurchFinance/);
  assert.equal((source.match(/getEventImageUrl\(evt\)/g) || []).length, 2);
  assert.doesNotMatch(source, /photo-1511632765486-a01980e01a18/);
});

test('ticket modal links members to the Finance inbox and the inbox resolves an assigned officer', () => {
  const events = read('events.html');
  const chat = read('chat.html');
  assert.match(events, /ticket-checkout-contact-finance/);
  assert.match(events, /buildFinanceContactUrl\(eventRecord/);
  assert.match(chat, /get_assigned_church_finance_contact/);
});

test('completed payments are not presented as retryable checkout orders', () => {
  const api = read('api/pesapal-event-ticket-checkout.js');
  assert.match(api, /order\.payment_status === 'COMPLETED'/);
  assert.match(api, /contact_finance: true/);
  assert.match(api, /retryable: false/);
  const page = read('events.html');
  assert.match(page, /result\?\.contact_finance === true/);
  assert.match(page, /Payment already recorded/);
  assert.match(page, /result\?\.already_issued === true/);
});

test('Finance contact RPC is limited to the member own church and active assigned officers', () => {
  const sql = read('supabase/migrations/20261207170000_secure_assigned_church_finance_contact_rpc.sql');
  assert.match(sql, /auth\.uid\(\)/);
  assert.match(sql, /church_financial_user_roles/);
  assert.match(sql, /ur\.revoked_at IS NULL/);
  assert.match(sql, /c\.status = 'approved'/);
  assert.match(sql, /can_access_direct_message/);
  assert.match(sql, /get_event_ticket_finance_contact/);
  assert.match(sql, /p_merchant_reference/);
  assert.match(sql, /order_church_id/);
  assert.match(sql, /REVOKE ALL[\s\S]*FROM PUBLIC, anon/);
  assert.match(sql, /GRANT EXECUTE[\s\S]*TO authenticated/);
  const chat = read('chat.html');
  assert.match(chat, /get_assigned_church_finance_contact/);
});

test('payment status page offers Finance contact for payment exceptions using only a reference suffix', () => {
  const source = read('event-payment-success.html');
  assert.match(source, /finance-contact-link/);
  assert.match(source, /get_event_ticket_finance_contact/);
  assert.match(source, /merchantReference\.slice\(-8\)/);
  assert.match(source, /Contact Financial Officer/);
});
