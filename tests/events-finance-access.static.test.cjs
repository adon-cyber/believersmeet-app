const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = (file) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('Church Admin can assign multiple distinct Finance roles with individual reasons and audited revocation', () => {
  const page = read('accounting-team.html');
  assert.match(page, /more than one distinct financial role/);
  assert.match(page, /Assign each role separately with its own reason/);
  assert.match(page, /Only the Church Admin can assign or remove these roles/);
  assert.match(page, /assign_church_financial_role/);
  assert.match(page, /revoke_church_financial_role/);
  assert.match(page, /p_role_code: roleCode/);
  assert.match(page, /p_reason: reason/);
  assert.match(page, /p_assignment_id: assignmentId/);
  assert.match(page, /cannot assign a financial role to your own account/);
  assert.match(page, /role_code/);
  assert.match(page, /assignment_id/);
});

test('assigned Finance users see Accounting through the server permission RPC while legacy roles remain supported', () => {
  const nav = read('js/workspace-nav.js');
  assert.match(nav, /has_church_financial_permission/);
  assert.match(nav, /p_permission_key: 'accounting\.accounts\.read'/);
  assert.match(nav, /canAccessAccounting === true/);
  assert.match(nav, /'finance', 'church_admin', 'admin'/);
  assert.match(nav, /canAccessAccounting\);/);
  assert.match(nav, /Giving & Finance/);
});

test('Finance inbox visibility is resolved from church financial permissions, not a client-side role label alone', () => {
  const chat = read('chat.html');
  assert.match(chat, /can_access_church_finance_inbox/);
  assert.match(chat, /get_finance_inquiries/);
  assert.match(chat, /get_assigned_church_finance_contact/);
  assert.match(chat, /get_event_finance_contact/);
  assert.match(chat, /get_event_ticket_finance_contact/);
});

test('cross-church Finance messaging is limited to Paid event relationships and assigned receiving officers', () => {
  const sql = read('supabase/migrations/20261209091849_secure_assigned_church_finance_contact_rpc.sql');
  assert.match(sql, /CREATE OR REPLACE FUNCTION public\.can_access_event_finance_message/);
  assert.match(sql, /e\.pricing_type = 'paid'/);
  assert.match(sql, /e\.ticket_price > 0/);
  assert.match(sql, /r\.role_code IN \('finance_administrator', 'treasurer', 'accountant', 'financial_approver'\)/);
  assert.match(sql, /public\.event_ticket_orders/);
  assert.match(sql, /public\.event_invitations/);
  assert.match(sql, /public\.can_view_event\(e\.id\)/);
  assert.match(sql, /public\.can_access_direct_message\(sender_id, receiver_id\)/);
  assert.match(sql, /department = 'general'/);
  assert.match(sql, /department = 'finance'/);
  assert.match(sql, /public\.blocks/);
});

test('Finance contact lookup is bound to the signed-in buyer ticket and receiving church', () => {
  const sql = read('supabase/migrations/20261209091849_secure_assigned_church_finance_contact_rpc.sql');
  assert.match(sql, /CREATE OR REPLACE FUNCTION public\.get_event_ticket_finance_contact/);
  assert.match(sql, /o\.buyer_user_id = p\.id/);
  assert.match(sql, /o\.merchant_reference = NULLIF/);
  assert.match(sql, /actor\.order_church_id/);
  assert.match(sql, /contact\.church_id = actor\.order_church_id/);
  assert.match(sql, /REVOKE ALL ON FUNCTION public\.get_event_ticket_finance_contact/);
  assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.get_event_ticket_finance_contact[\s\S]*TO authenticated/);
});

test('payment return and Events checkout links route to the authorised event Finance contact', () => {
  const events = read('events.html');
  const payment = read('event-payment-success.html');
  const chat = read('chat.html');
  assert.match(events, /buildFinanceContactUrl\(eventRecord/);
  assert.match(events, /event_id: String\(eventRecord\?\.id/);
  assert.match(payment, /get_event_ticket_finance_contact/);
  assert.match(payment, /ticket_ref: merchantReference/);
  assert.match(chat, /get_event_ticket_finance_contact/);
  assert.match(chat, /ticketReference: financeTicketReference/);
  assert.match(chat, /departmentOverride === 'finance'/);
});
