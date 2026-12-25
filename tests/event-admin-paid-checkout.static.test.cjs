const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = relative => fs.readFileSync(path.join(__dirname, '..', relative), 'utf8');

test('Admin Events uses responsive searchable listings and loads its invitation module before initialization', () => {
    const html = read('admin.html');
    const moduleIndex = html.indexOf('<script src="js/admin-events.js"></script>');
    const inlineInitIndex = html.indexOf('<!-- Script Logic -->');
    assert.ok(moduleIndex >= 0 && inlineInitIndex > moduleIndex, 'invitation functions must be defined before initPage can call them');
    assert.match(html, /id="admin-event-registration-search"/);
    assert.match(html, /id="admin-event-registration-status"/);
    assert.match(html, /id="admin-events-selector-tbody"/);
    assert.match(html, /id="admin-invite-event-search"/);
    assert.match(html, /css\/admin-events-listing\.css/);
});

test('Event Registrations listing preserves authorised event, statistics and roster RPCs', () => {
    const html = read('admin.html');
    assert.match(html, /rpc\('get_managed_events'/);
    assert.match(html, /rpc\('get_event_registration_stats'/);
    assert.match(html, /rpc\('get_event_roster'/);
    assert.match(html, /function renderAdminEventRegistrationRows/);
    assert.match(html, /function bindAdminEventRegistrationFilters/);
});

test('Invite-only access is table-first and keeps invitation RPCs and bounded member search', () => {
    const js = read('js/admin-events.js');
    assert.match(js, /admin-invite-events-tbody/);
    assert.match(js, /data-admin-invite-toggle/);
    assert.match(js, /rpc\('get_managed_events'/);
    assert.match(js, /rpc\('get_event_registration_stats'/);
    assert.match(js, /rpc\('get_event_invitable_churches'/);
    assert.match(js, /search_event_invitable_members/);
    assert.match(js, /invite_member_to_event/);
    assert.match(js, /invite_church_to_event/);
});

test('Paid event checkout uses a top-level Pesapal redirect and verifies before ticket issuance', () => {
    const events = read('events.html');
    const checkout = read('api/pesapal-event-ticket-checkout.js');
    const verify = read('api/pesapal-event-ticket-verify.js');
    assert.match(checkout, /redirect_mode: 'TOP_WINDOW'/);
    assert.match(events, /window\.location\.assign\(redirect\.toString\(\)\)/);
    assert.doesNotMatch(events, /payment-checkout\.html.*flow.*event-ticket/s);
    assert.match(events, /Ticket price per attendee/);
    assert.match(verify, /GetTransactionStatus|COMPLETED|status_code/);
    assert.match(events, /payment verification|Payment is confirmed|payment_status/);
});

test('Digest timezone explains local delivery windows and preferences use the account RPCs', () => {
    const settings = read('settings.html');
    const script = read('js/notification-preferences.js');
    assert.match(settings, /Time zone for email digests/);
    assert.match(settings, /Africa\/Kampala/);
    assert.match(settings, /8:00–9:00 AM/);
    assert.match(script, /get_my_notification_preferences/);
    assert.match(script, /update_my_notification_preferences/);
});
