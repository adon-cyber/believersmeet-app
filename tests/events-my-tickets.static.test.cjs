const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('Events page inline scripts parse after Paid Tickets and QR admission integration', () => {
    const html = read('events.html');
    const scripts = [...html.matchAll(/<script\b(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/gi)];
    assert.ok(scripts.length > 0, 'expected inline page scripts');
    scripts.forEach((match, index) => {
        if (!match[1].trim()) return;
        assert.doesNotThrow(
            () => new vm.Script(match[1], { filename: 'events-inline-' + (index + 1) + '.js' })
        );
    });
});

test('member admission modal keeps Paid Tickets and Free Coupons as separate sections', () => {
    const html = read('events.html');
    assert.match(html, /My Tickets &amp; Coupons|My Tickets & Coupons/);
    assert.match(html, /Paid Admission Tickets/);
    assert.match(html, /Free Admission Coupons/);
    assert.match(html, /id="paid-ticket-result-container"/);
    assert.match(html, /id="coupon-result-container"/);
    assert.match(html, /search_event_coupons/);
});

test('Paid ticket lookup is scoped to the signed-in buyer and resolves their own issued admission reference', () => {
    const html = read('events.html');
    const start = html.indexOf('async function loadUserPaidTickets()');
    const end = html.indexOf('async function searchCoupon()', start);
    assert.ok(start >= 0 && end > start);
    const loader = html.slice(start, end);

    assert.match(loader, /rpc\('get_my_event_ticket_passes'\)/);
    assert.doesNotMatch(loader, /\.from\('event_ticket_orders'\)/);
    assert.doesNotMatch(loader, /\.from\('events'\)/);
    assert.doesNotMatch(loader, /\.from\('event_registrations'\)/);
    assert.match(loader, /order\.buyer_user_id/); // no client-side trust in this field; scope is enforced by the RPC
    assert.match(loader, /registration_id/);
    assert.match(loader, /'BM-TKT-' \+ String\(registration\.id\)\.toUpperCase\(\)/);
    assert.match(loader, /ticket_issued_at/);
    assert.match(loader, /ticket_revoked_at/);
    assert.doesNotMatch(loader, /\.from\('transactions'\)/);

    const migration = read('supabase/migrations/20261228110000_buyer_scoped_paid_event_ticket_pass_lookup.sql');
    assert.match(migration, /o\.buyer_user_id = \(SELECT auth\.uid\(\)\)/);
    assert.match(migration, /public\.is_current_user_active\(\)/);
    assert.match(migration, /REVOKE ALL ON FUNCTION public\.get_my_event_ticket_passes\(\)/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.get_my_event_ticket_passes\(\)/);
});

test('only completed, issued and non-revoked Paid orders receive a scannable admission QR', () => {
    const html = read('events.html');
    const start = html.indexOf('async function loadUserPaidTickets()');
    const end = html.indexOf('async function searchCoupon()', start);
    const loader = html.slice(start, end);

    assert.match(loader, /paymentStatus === 'COMPLETED'/);
    assert.match(loader, /ticketStatus === 'ISSUED'/);
    assert.match(loader, /Boolean\(order\.ticket_issued_at\)/);
    assert.match(loader, /!order\.ticket_revoked_at/);
    assert.match(loader, /hasReadyAdmissionPass = isIssued && Boolean\(ticketReference\)/);
    assert.match(loader, /data-bm-ticket-qr=/);
    assert.match(loader, /ADMISSION QR/);
    assert.match(loader, /BM-TICKET-/);
    assert.match(loader, /BM-TKT-/);
    assert.doesNotMatch(loader, /Barcode scanning is not provided in this view/);
});

test('pending Paid orders offer only a status check for the same existing Pesapal transaction', () => {
    const html = read('events.html');
    const start = html.indexOf('async function loadUserPaidTickets()');
    const end = html.indexOf('async function searchCoupon()', start);
    const loader = html.slice(start, end);

    assert.match(loader, /isPending && merchantReferenceIsValid/);
    assert.match(loader, /OrderMerchantReference: merchantReference/);
    assert.match(loader, /OrderTrackingId: trackingId/);
    assert.match(loader, /get_my_event_ticket_pesapal_tracking_id/);
    assert.match(loader, /event-payment-success\.html\?/);
    assert.match(loader, /Check existing payment/);
    assert.doesNotMatch(loader, /SubmitOrderRequest|pesapal-event-ticket-checkout/);
});

test('paid-but-unissued orders show Finance review and do not receive an admission credential', () => {
    const html = read('events.html');
    assert.match(html, /paymentStatus === 'COMPLETED' && ticketStatus === 'FULFILLMENT_FAILED'/);
    assert.match(html, /ticket needs Finance review/);
    assert.match(html, /Do not pay again while the church Finance team reviews fulfilment/);
    assert.match(html, /buildFinanceContactUrl\(event, 'help with an existing event ticket payment'\)/);
});

test('Paid registration rows without coupon_number never become Free coupons', () => {
    const html = read('events.html');
    assert.match(html, /record\?\.coupon_number/);
    assert.match(html, /Paid ticket registrations deliberately have no coupon_number/);
    assert.match(html, /async function renderCouponCards\(regList\)/);
    assert.match(html, /Coupon code not issued/);
});

test('payment return page offers only the receiving church authorised Finance contact', () => {
    const html = read('event-payment-success.html');
    assert.match(html, /id="finance-contact-link" hidden/);
    assert.match(html, /get_event_ticket_finance_contact/);
    assert.match(html, /p_merchant_reference: merchantReference/);
    assert.match(html, /Ticket reference ending/);
    assert.match(html, /financeContactLink\.hidden = false/);
    assert.match(html, /financeContactLink\.hidden = true/);
    assert.match(html, /CLIENT_VERIFY_TIMEOUT_MS = 42000/);
    assert.match(html, /payment_review_required === true/);
});

test('pending ticket tracking ID comes from the buyer-only RPC, not direct transactions access', () => {
    const api = read('events.html');
    const loaderStart = api.indexOf('async function loadUserPaidTickets()');
    const loaderEnd = api.indexOf('async function searchCoupon()', loaderStart);
    const loader = api.slice(loaderStart, loaderEnd);
    const migration = read('supabase/migrations/20261209091858_allow_member_to_recheck_own_event_ticket_payment.sql');

    assert.match(loader, /get_my_event_ticket_pesapal_tracking_id/);
    assert.match(loader, /p_merchant_reference: order\.merchant_reference/);
    assert.match(loader, /row\?\.pesapal_tracking_id/);
    assert.doesNotMatch(loader, /\.from\('transactions'\)/);
    assert.match(migration, /o\.buyer_user_id = auth\.uid\(\)/);
    assert.match(migration, /o\.payment_status = 'PENDING'/);
    assert.match(migration, /o\.ticket_status = 'NOT_ISSUED'/);
    assert.match(migration, /REVOKE ALL ON FUNCTION/);
});

test('member and guest ticket copy actions accept only valid opaque admission references', () => {
    const html = read('events.html');
    assert.equal((html.match(/async function copyEventTicketReference\(/g) || []).length, 1);
    assert.match(html, /copyEventTicketReference\([\s\S]*ticketReference[\s\S]*\)/);
    assert.match(html, /BM-TKT\|BM-GUEST-TKT/);
    assert.match(html, /navigator\.clipboard\?\.writeText/);
    assert.match(html, /document\.execCommand\('copy'\)/);
});
