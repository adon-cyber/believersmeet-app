'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const page = fs.readFileSync(path.join(root, 'events.html'), 'utf8');

test('Events opens on the upcoming-events workspace instead of showing every section', () => {
    assert.match(page, /<option value="upcoming" selected>/);
    assert.match(page, /window\.switchPageView\?\.\('upcoming'\)/);
    assert.match(page, /<option value="all">🌟 Show all sections \(advanced\)<\/option>/);
    assert.match(page, /Choose an event task/);
    assert.match(page, /<option value="archive">📁 Past Events<\/option>/);
    assert.match(page, /<option value="roster">🤝 Volunteer Roster<\/option>/);
});

test('the optional free-event coupon form is collapsed and separate from paid payments', () => {
    assert.match(page, /<details id="admin-free-coupon-tools"/);
    assert.match(page, /Issue a free-event coupon/);
    assert.match(page, /id="admin-register-form"/);
    assert.match(page, /Free admission only/);
    assert.match(page, /id="admin-amount-paid"[^>]*disabled/);
    assert.match(page, /a free coupon never proves payment/);
});

test('attendee check-in remains directly available in the authorised event operations workspace', () => {
    assert.match(page, /id="section-admin"/);
    assert.match(page, /Attendee check-in &amp; free-event coupons/);
    assert.match(page, /id="event-checkin-lookup-form"/);
    assert.match(page, /id="event-checkin-form"/);
    assert.match(page, /search_event_guest_tickets/);
    assert.match(page, /event_ticket_check_in/);
});

test('venue payment and Finance approval remain in their separate permission-scoped workspace', () => {
    assert.match(page, /id="section-event-payments"/);
    assert.match(page, /get_event_ticket_payment_events/);
    assert.match(page, /evt\.can_record_payment === true/);
    assert.match(page, /evt\.can_approve_payment === true && pending/);
    for (const rpc of [
        'create_event_ticket_venue_order',
        'record_event_ticket_manual_payment',
        'get_event_ticket_manual_payment_inbox',
        'approve_event_ticket_manual_payment',
        'reject_event_ticket_manual_payment',
        'get_event_ticket_admission_summary'
    ]) assert.ok(page.includes(rpc), 'missing event workflow RPC: ' + rpc);
});

test('event payment workspace failures are explained without disrupting normal event operations', () => {
    const notice = page.indexOf('id="event-payment-unavailable-notice"');
    const paymentSection = page.indexOf('id="section-event-payments"');
    assert.ok(notice >= 0, 'payment workspace notice exists');
    assert.ok(paymentSection > notice, 'failure notice remains outside the section hidden on error');
    assert.match(page, /id="event-payment-unavailable-notice"[^>]*role="status"[^>]*aria-live="polite"/);
    assert.match(page, /Event Payments & Reconciliation could not be loaded for this workspace/);
    assert.match(page, /Event listings, registrations and ticket check-in remain available/);
    assert.match(page, /No payment or ticket status was changed/);
    assert.match(page, /notice\.classList\.remove\('hidden'\)/);
    assert.match(page, /window\.eventPaymentWorkspaceEvents = \[\]/);
    assert.match(page, /register_for_event/);
    assert.match(page, /event_ticket_check_in/);
});

test('the explicit all-sections view remains available for users who prefer the legacy overview', () => {
    assert.match(page, /'all': \['widget-upcoming', 'widget-archive', 'widget-registrations', 'section-admin'/);
    assert.match(page, /'payments': \['section-event-payments'\]/);
    assert.match(page, /'admin': \['section-admin'\]/);
});

