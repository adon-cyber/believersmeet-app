const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const events = fs.readFileSync(path.join(root, 'events.html'), 'utf8');

test('event view labels describe the task instead of internal admin terminology', () => {
    assert.match(events, /All event areas/);
    assert.match(events, /Upcoming events/);
    assert.match(events, /Past events/);
    assert.match(events, /Volunteer sign-ups/);
    assert.match(events, /Free-event coupons \(admins\)/);
    assert.match(events, /Payments &amp; Reconciliation/);
});

test('payment workspace availability notice is accessible and outside the hidden payment section', () => {
    const notice = events.indexOf('id="event-payment-unavailable-notice"');
    const paymentSection = events.indexOf('id="section-event-payments"');
    assert.ok(notice >= 0, 'payment availability notice exists');
    assert.ok(paymentSection > notice, 'notice is not nested inside the section that is hidden on failure');
    assert.match(events, /id="event-payment-unavailable-notice"[^>]*role="status"[^>]*aria-live="polite"/);
});

test('a failed payment-workspace lookup explains the issue without changing tickets or payments', () => {
    assert.match(events, /rpc\('get_event_ticket_payment_events'\)/);
    assert.match(events, /Event Payments & Reconciliation could not be loaded for this workspace/);
    assert.match(events, /Event listings, registrations and ticket check-in remain available/);
    assert.match(events, /No payment or ticket status was changed/);
    assert.match(events, /notice\.classList\.remove\('hidden'\)/);
    assert.match(events, /window\.eventPaymentWorkspaceEvents = \[\]/);
});

test('event creation, member registration and ticket check-in remain wired separately', () => {
    for (const required of [
        'save_event_draft_secure',
        'publish_event_draft_secure',
        'create_event_secure',
        'register_for_event',
        'event_ticket_check_in',
        'search_event_coupons'
    ]) assert.ok(events.includes(required), 'existing event workflow missing: ' + required);
});
