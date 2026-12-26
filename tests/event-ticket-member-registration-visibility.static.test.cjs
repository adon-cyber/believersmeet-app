'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

test('paid ticket lookup is scoped to the signed-in buyer and follows the order-to-registration link', () => {
    const html = read('events.html');
    const start = html.indexOf('async function loadUserPaidTickets()');
    const end = html.indexOf('async function searchCoupon()', start);
    assert.ok(start >= 0 && end > start, 'paid ticket loader must exist');
    const loader = html.slice(start, end);

    assert.match(loader, /\.from\('event_ticket_orders'\)/);
    assert.match(loader, /\.eq\('buyer_user_id', loggedInUser\.id\)/);
    assert.match(loader, /payment_status[\s\S]*ticket_status/);
    assert.match(loader, /\.from\('event_registrations'\)/);
    assert.match(loader, /\.select\('id,event_ticket_order_id,event_id,attendee_name,attendee_email,photo_url'\)/);
    assert.match(loader, /\.in\('event_ticket_order_id', issuedOrderIds\)/);
    assert.match(loader, /registrationsByOrder\.get\(order\.id\)/);
    assert.match(loader, /BM-TKT-/);
});

test('registration access grant fails closed unless the existing RLS policy is enabled', () => {
    const sql = read('supabase/migrations/20261226090830_event_ticket_registration_select_access.sql');
    assert.match(sql, /to_regclass\('public\.event_registrations'\)/);
    assert.match(sql, /relrowsecurity/);
    assert.match(sql, /v_rls_enabled IS DISTINCT FROM TRUE/);
    assert.match(sql, /event_registrations_read_own_or_managed/);
    assert.match(sql, /policy\.cmd = 'SELECT'/);
    assert.match(sql, /'authenticated' = ANY\(policy\.roles\)/);
    assert.match(sql, /REVOKE SELECT ON TABLE public\.event_registrations FROM PUBLIC, anon/);
    assert.match(sql, /GRANT SELECT ON TABLE public\.event_registrations TO authenticated/);
    assert.doesNotMatch(sql, /GRANT\s+(?:INSERT|UPDATE|DELETE|ALL)[\s\S]*?TO\s+(?:anon|authenticated|service_role)/i);
});

test('only the existing RLS policy controls which registration rows an authenticated user can read', () => {
    const sql = read('supabase/migrations/20261226090830_event_ticket_registration_select_access.sql');
    assert.doesNotMatch(sql, /CREATE POLICY|DROP POLICY|DISABLE ROW LEVEL SECURITY/i);
    assert.match(sql, /GRANT SELECT ON TABLE public\.event_registrations TO authenticated/);
});

test('Finance and event managers have a visible Guest / Manual Payments entry point when the payment RPC returns authorised events', () => {
    const html = read('events.html');
    const start = html.indexOf('async function loadEventPaymentWorkspace()');
    const end = html.indexOf('async function renderEventPaymentWorkspace()', start);
    assert.ok(start >= 0 && end > start, 'event payment workspace loader must exist');
    const loader = html.slice(start, end);

    assert.match(html, /id="event-payment-workspace-shortcut"/);
    assert.match(html, /Guest \/ Manual Payments/);
    assert.match(html, /get_event_ticket_payment_events/);
    assert.match(loader, /eventPaymentWorkspaceEvents\.length/);
    assert.match(loader, /shortcut\.style\.display = 'inline-flex'/);
    assert.match(loader, /window\.switchPageView\('payments'\)/);
    assert.match(html, /id="event-payment-view-option"[^>]*>💳 Guest \/ Manual Payments &amp; Reconciliation/);
});

test('Finance users are told how Church Admin order creation and independent receipt approval fit together', () => {
    const html = read('events.html');
    assert.match(html, /Church Admin creates the unpaid member \/ guest ticket order first/);
    assert.match(html, /a different Finance Approver approves it/);
    assert.match(html, /event-venue-order-panel/);
    assert.match(html, /event-manual-payment-inbox-panel/);
});
