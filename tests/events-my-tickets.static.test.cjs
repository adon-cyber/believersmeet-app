const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = (file) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('Events page inline scripts parse after Paid Tickets and Finance integration', () => {
  const html = read('events.html');
  const scripts = [...html.matchAll(/<script\b(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/gi)];
  assert.ok(scripts.length > 0, 'expected inline scripts');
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

test('Paid ticket lookup is restricted to the signed-in buyer and reads real issued-order fields', () => {
  const html = read('events.html');
  const start = html.indexOf('async function loadUserPaidTickets()');
  const end = html.indexOf('async function searchCoupon()', start);
  assert.ok(start >= 0 && end > start);
  const loader = html.slice(start, end);
  assert.match(loader, /\.from\('event_ticket_orders'\)/);
  assert.match(loader, /\.eq\('buyer_user_id', loggedInUser\.id\)/);
  assert.match(loader, /merchant_reference/);
  assert.match(loader, /payment_status/);
  assert.match(loader, /ticket_status/);
  assert.match(loader, /ticket_issued_at/);
  assert.match(loader, /ticket_revoked_at/);
  assert.match(loader, /get_my_event_ticket_pesapal_tracking_id/);
  assert.match(loader, /p_merchant_reference: order\.merchant_reference/);
  assert.match(loader, /row\?\.pesapal_tracking_id/);
  assert.doesNotMatch(loader, /\.from\('transactions'\)/);
});

test('only completed, issued and non-revoked member orders generate a printable BM-TKT admission pass', () => {
  const html = read('events.html');
  const start = html.indexOf('async function loadUserPaidTickets()');
  const end = html.indexOf('async function searchCoupon()', start);
  assert.ok(start >= 0 && end > start);
  const loader = html.slice(start, end);
  assert.match(loader, /paymentStatus === 'COMPLETED'/);
  assert.match(loader, /ticketStatus === 'ISSUED'/);
  assert.match(loader, /Boolean\(order\.ticket_issued_at\)/);
  assert.match(loader, /!order\.ticket_revoked_at/);
  assert.match(loader, /\.from\('event_registrations'\)/);
  assert.match(loader, /event_ticket_order_id/);
  assert.match(loader, /registration\?\.id/);
  assert.match(loader, /'BM-TKT-' \+ String\(registration\.id\)\.toUpperCase\(\)/);
  assert.match(loader, /buildVerifiedAdmissionPassMarkup/);
  assert.match(loader, /renderEventAdmissionBarcodes\(container\)/);
  assert.doesNotMatch(loader, /data-event-ticket-barcode=.*paymentReference/);
});

test('pending Paid orders offer only a status check for the same existing Pesapal transaction', () => {
  const html = read('events.html');
  const start = html.indexOf('async function loadUserPaidTickets()');
  const end = html.indexOf('async function searchCoupon()', start);
  assert.ok(start >= 0 && end > start);
  const loader = html.slice(start, end);
  assert.match(loader, /isPending && paymentReferenceIsValid/);
  assert.match(loader, /OrderMerchantReference: paymentReference/);
  assert.match(loader, /OrderTrackingId: trackingId/);
  assert.match(loader, /get_my_event_ticket_pesapal_tracking_id/);
  assert.match(loader, /event-payment-success\.html\?/);
  assert.match(loader, /Check existing payment/);
  assert.doesNotMatch(loader, /SubmitOrderRequest|pesapal-event-ticket-checkout/);
});
test('paid-but-unissued orders show Finance review, never a valid ticket credential', () => {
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
  assert.match(html, /No admission pass issued/);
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

test('paid ticket copy action copies the Pesapal payment reference for support, not the admission barcode', () => {
  const html = read('events.html');
  assert.equal((html.match(/async function copyEventTicketReference\(/g) || []).length, 1);
  const loaderStart = html.indexOf('async function loadUserPaidTickets()');
  const loaderEnd = html.indexOf('async function searchCoupon()', loaderStart);
  const loader = html.slice(loaderStart, loaderEnd);
  assert.match(loader, /copyEventTicketReference[\s\S]{0,100}paymentReference/);
  assert.match(html, /navigator\.clipboard\?\.writeText/);
  assert.match(html, /document\.execCommand\('copy'\)/);
});
