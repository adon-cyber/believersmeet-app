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
  assert.match(source, /const canContactChurchFinance = pricingType === 'paid' && Boolean\(evt\.id && evt\.church_id\)/);
  assert.match(source, /pricingType === 'paid' && canContactChurchFinance/);
  assert.match(source, /event_id: String\(eventRecord\?\.id \|\| ''\)/);
  assert.equal((source.match(/getEventImageUrl\(evt\)/g) || []).length, 2);
  assert.doesNotMatch(source, /photo-1511632765486-a01980e01a18/);
  assert.doesNotMatch(source, /canContactChurchFinance/);
});

test('chat resolves the assigned Finance Officer for the selected paid event', () => {
  const source = read('chat.html');
  assert.match(source, /const financeEventId = urlParams\.get\('event_id'\)/);
  assert.match(source, /get_event_finance_contact/);
  assert.match(source, /p_event_id: financeEventId/);
  assert.match(source, /get_assigned_church_finance_contact/);
  assert.ok(
    source.indexOf("deptParam === 'finance' && financeEventId") <
    source.indexOf("['finance', 'admin', 'super_admin'].includes(currentUser.role)"),
    'event-specific Finance routing must take precedence over the generic Finance inbox tab'
  );
});

test('ticket modal provides an event-specific Finance contact action', () => {
  const source = read('events.html');
  assert.match(source, /ticket-checkout-contact-finance/);
  assert.match(source, /buildFinanceContactUrl\(eventRecord/);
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

test('Finance contact RPCs use active assigned roles and the buyer ticket/event scope', () => {
  const sql = read('supabase/migrations/20261207170000_secure_assigned_church_finance_contact_rpc.sql');
  assert.match(sql, /CREATE OR REPLACE FUNCTION public\.can_access_event_finance_message/);
  assert.match(sql, /CREATE OR REPLACE FUNCTION public\.get_event_finance_contact/);
  assert.match(sql, /CREATE OR REPLACE FUNCTION public\.get_event_ticket_finance_contact/);
  assert.match(sql, /CREATE OR REPLACE FUNCTION public\.get_chat_contact/);
  assert.match(sql, /can_access_event_finance_message\(auth\.uid\(\), contact\.id, contact\.id\)/);
  assert.match(sql, /church_financial_user_roles/);
  assert.match(sql, /ur\.revoked_at IS NULL/);
  assert.match(sql, /event_ticket_orders/);
  assert.match(sql, /invited_church_ids/);
  assert.match(sql, /event_invitations/);
  assert.match(sql, /REVOKE ALL ON FUNCTION public\.can_access_event_finance_message/);
  assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.can_access_event_finance_message/);
});

test('cross-church exception applies only to Finance messages; ordinary chat remains direct-message scoped', () => {
  const sql = read('supabase/migrations/20261207170000_secure_assigned_church_finance_contact_rpc.sql');
  assert.match(sql, /department = 'general'[\s\S]*can_access_direct_message/);
  assert.match(sql, /department = 'finance'[\s\S]*can_access_event_finance_message/);
  assert.match(sql, /CREATE POLICY direct_messages_insert_participants/);
  assert.match(sql, /CREATE POLICY direct_messages_select_participants/);
  assert.match(sql, /CREATE POLICY direct_messages_update_read_status/);
  assert.match(sql, /CREATE OR REPLACE FUNCTION public\.get_finance_inquiries/);
  assert.match(sql, /contact\.church_id = lt\.church_id OR lt\.is_event_support/);
});

test('payment status page offers recipient-church Finance contact using only a reference suffix', () => {
  const source = read('event-payment-success.html');
  assert.match(source, /finance-contact-link/);
  assert.match(source, /get_event_ticket_finance_contact/);
  assert.match(source, /merchantReference\.slice\(-8\)/);
  assert.match(source, /Contact Financial Officer/);
});
