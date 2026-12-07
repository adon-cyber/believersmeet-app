const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = (file) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('paid event cards provide a Finance contact and category-specific image fallbacks', () => {
  const source = read('events.html');
  assert.match(source, /function getEventImageUrl\(eventRecord\)/);
  assert.match(source, /function buildFinanceContactUrl\(eventRecord/);
  assert.match(source, /Contact Finance/);
  assert.match(source, /event_id: String\(eventRecord\?\.id \|\| ''\)/);
  assert.match(source, /const canContactChurchFinance = pricingType === 'paid' && Boolean\(evt\.id && evt\.church_id\)/);
  assert.match(source, /pricingType === 'paid' && canContactChurchFinance/);
  assert.equal((source.match(/getEventImageUrl\(evt\)/g) || []).length, 2);
  assert.doesNotMatch(source, /photo-1511632765486-a01980e01a18/);
});

test('chat resolves the assigned Finance Officer for visible paid events and verified ticket references', () => {
  const source = read('chat.html');
  assert.match(source, /const financeEventId = urlParams\.get\('event_id'\)/);
  assert.match(source, /const financeTicketReference = urlParams\.get\('ticket_ref'\)/);
  assert.match(source, /get_event_finance_contact/);
  assert.match(source, /get_event_ticket_finance_contact/);
  assert.match(source, /p_event_id: financeEventId/);
  assert.match(source, /p_merchant_reference: financeTicketReference/);
  assert.match(source, /selectUser\(financeContact\.id, 'finance', \{/);
  assert.match(source, /eventFinanceAuthorized/);
  assert.match(source, /can_access_church_finance_inbox/);
  assert.match(source, /get_assigned_church_finance_contact/);
});

test('event Finance cross-church routing retains the verified event or ticket context', () => {
  const source = read('chat.html');
  assert.match(source, /eventFinanceContext\?\.eventId/);
  assert.match(source, /eventFinanceContext\?\.ticketReference/);
  assert.match(source, /route\.set\('event_id'/);
  assert.match(source, /route\.set\('ticket_ref'/);
  assert.match(source, /Cross-church messaging requires an accepted connection first/);
  assert.match(source, /!eventFinanceAuthorized/);
  assert.match(source, /'event_id', 'ticket_ref'/);
});

test('payment-status Finance contact sends a ticket reference, not an unverified user id', () => {
  const source = read('event-payment-success.html');
  assert.match(source, /finance-contact-link/);
  assert.match(source, /get_event_ticket_finance_contact/);
  assert.match(source, /ticket_ref: merchantReference/);
  assert.match(source, /Contact Financial Officer/);
  assert.doesNotMatch(source, /user: financeContact\.id/);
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

test('Finance contact resolution follows active church financial-role assignments, not legacy profile role alone', () => {
  const sql = read('supabase/migrations/20261207170000_secure_assigned_church_finance_contact_rpc.sql');
  assert.match(sql, /CREATE OR REPLACE FUNCTION public\.can_access_church_finance_inbox/);
  assert.match(sql, /CREATE OR REPLACE FUNCTION public\.can_access_finance_message/);
  assert.match(sql, /CREATE OR REPLACE FUNCTION public\.can_access_event_finance_message/);
  assert.match(sql, /CREATE OR REPLACE FUNCTION public\.get_event_finance_contact/);
  assert.match(sql, /CREATE OR REPLACE FUNCTION public\.get_event_ticket_finance_contact/);
  assert.match(sql, /church_financial_user_roles/);
  assert.match(sql, /ur\.revoked_at IS NULL/);
  assert.match(sql, /financial_approver/);
  assert.doesNotMatch(sql, /contact\.role IN \('finance', 'church_admin'\)/);
  assert.match(sql, /REVOKE ALL ON FUNCTION public\.can_access_church_finance_inbox/);
  assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.can_access_church_finance_inbox/);
});

test('cross-church exception is limited to Finance messages and event/ticket relationships', () => {
  const sql = read('supabase/migrations/20261207170000_secure_assigned_church_finance_contact_rpc.sql');
  assert.match(sql, /department = 'general'[\s\S]*can_access_direct_message/);
  assert.match(sql, /department = 'finance'[\s\S]*can_access_event_finance_message/);
  assert.match(sql, /CREATE POLICY direct_messages_insert_participants/);
  assert.match(sql, /CREATE POLICY direct_messages_select_participants/);
  assert.match(sql, /CREATE POLICY direct_messages_update_read_status/);
  assert.match(sql, /CREATE OR REPLACE FUNCTION public\.get_chat_contact/);
  assert.match(sql, /can_access_event_finance_message\(auth\.uid\(\), contact\.id, contact\.id\)/);
  assert.match(sql, /CREATE OR REPLACE FUNCTION public\.get_finance_inquiries/);
  assert.match(sql, /public\.can_access_church_finance_inbox\(\)/);
  assert.match(sql, /contact\.church_id = lt\.church_id OR lt\.is_event_support/);
});

test('assigned financial-role holders can discover Accounting in the shared workspace navigation', () => {
  const nav = read('js/workspace-nav.js');
  assert.match(nav, /has_church_financial_permission/);
  assert.match(nav, /p_permission_key: 'accounting\.accounts\.read'/);
  assert.match(nav, /canAccessAccounting === true/);
  assert.match(nav, /open: canSeeAccounting/);
  assert.match(nav, /\['finance', 'church_admin', 'admin'\]\.includes\(role\)/);
});

test('Church Admin role assignment is audited, reasoned, and not granted to Finance staff', () => {
  const page = read('accounting-team.html');
  const roleMigration = read('supabase/migrations/20261127190000_church_admin_managed_financial_roles.sql');
  const roleFoundation = read('supabase/migrations/20261120110000_church_financial_roles_permissions.sql');
  assert.match(page, /profile\.role !== 'church_admin'/);
  assert.match(page, /can_manage_church_financial_roles/);
  assert.match(page, /assign_church_financial_role/);
  assert.match(page, /p_church_id: state\.churchId/);
  assert.match(page, /p_user_id: userId/);
  assert.match(page, /p_role_code: roleCode/);
  assert.match(page, /p_reason: reason/);
  assert.match(page, /revoke_church_financial_role/);
  assert.match(page, /A member may hold more than one distinct financial role/);
  assert.match(roleMigration, /p\.role = 'church_admin'/);
  assert.match(roleMigration, /church_financial_role_audit/);
  assert.match(roleFoundation, /You are not authorized to assign financial roles/);
  assert.match(roleFoundation, /INSERT INTO public\.church_financial_role_audit/);
});

test('payment-status Finance contact page exposes only the verified support route', () => {
  const source = read('event-payment-success.html');
  assert.match(source, /get_event_ticket_finance_contact/);
  assert.match(source, /ticket_ref: merchantReference/);
  assert.match(source, /merchantReference\.slice\(-8\)/);
});
