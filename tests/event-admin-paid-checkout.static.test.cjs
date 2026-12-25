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
    const invitationScript = read('js/admin-events.js');
    assert.match(invitationScript, /id="admin-invite-event-search"/);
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

test('Event, donation and subscription checkouts use top-level Pesapal returns', () => {
    const events = read('events.html');
    const donationPage = read('giving.html');
    const subscriptionPage = read('js/subscriptions.js');
    const eventCheckout = read('api/pesapal-event-ticket-checkout.js');
    const donationCheckout = read('api/pesapal-checkout.js');
    const subscriptionCheckout = read('api/subscription-checkout.js');

    for (const source of [eventCheckout, donationCheckout, subscriptionCheckout]) {
        assert.match(source, /redirect_mode: 'TOP_WINDOW'/);
        assert.doesNotMatch(source, /redirect_mode: 'PARENT_WINDOW'/);
    }
    assert.match(events, /window\.location\.assign\(redirect\.toString\(\)\)/);
    assert.match(donationPage, /window\.location\.assign\(data\.redirect_url\)/);
    assert.match(subscriptionPage, /window\.location\.assign\(paymentUrl\.toString\(\)\)/);
    assert.doesNotMatch(events, /payment-checkout\.html.*flow.*event-ticket/s);
    assert.doesNotMatch(donationPage, /payment-checkout\.html.*flow.*donation/s);
    assert.doesNotMatch(subscriptionPage, /new URL\(['"]payment-checkout\.html/);
    assert.doesNotMatch(subscriptionPage, /checkout\.searchParams\.set\('flow', 'subscription'\)/);
    assert.match(events, /Ticket price per attendee/);
    assert.match(read('event-payment-success.html'), /pesapal-event-ticket-verify/);
    assert.match(read('payment-checkout.html'), /verifySubscriptionCallback/);
    assert.match(donationPage, /pesapal-verify/);
});

test('Events manager listing starts automatically without a manual refresh', () => {
    const listing = read('js/events-admin-listing.js');
    assert.match(listing, /void refreshAdminEventsListing\(\)/);
    assert.match(listing, /state\.refreshPromise/);
});

test('Pesapal callback and IPN URLs support secure Vercel Preview protection bypass', () => {
    const helper = read('lib/pesapal-preview-url.js');
    const eventCheckout = read('api/pesapal-event-ticket-checkout.js');
    const donationCheckout = read('api/pesapal-checkout.js');
    const subscriptionPlatform = read('lib/pesapal-platform.js');

    assert.match(helper, /VERCEL_AUTOMATION_BYPASS_SECRET/);
    assert.match(helper, /PESAPAL_PREVIEW_IPN_PROTECTION_BYPASS/);
    assert.match(helper, /x-vercel-protection-bypass/);
    assert.match(helper, /x-vercel-set-bypass-cookie/);
    assert.match(eventCheckout, /applyPesapalPreviewProtectionBypass/);
    assert.match(eventCheckout, /hasOnlyPesapalPreviewProtectionParams/);
    assert.match(donationCheckout, /applyPesapalPreviewProtectionBypass/);
    assert.match(donationCheckout, /hasOnlyPesapalPreviewProtectionParams/);
    assert.match(subscriptionPlatform, /applyPesapalPreviewProtectionBypass/);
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
