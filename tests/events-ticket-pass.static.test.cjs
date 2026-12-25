const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = (file) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('events page inline JavaScript parses', () => {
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

test('Free coupons and Paid member tickets both render official admission passes only after their respective server-issued credentials exist', () => {
  const html = read('events.html');
  const couponStart = html.indexOf('async function renderCouponCards(regList)');
  const couponEnd = html.indexOf('function escapeHtml(value)', couponStart);
  const renderer = html.slice(couponStart, couponEnd);
  assert.ok(couponStart >= 0 && couponEnd > couponStart);
  assert.match(renderer, /const hasFreeCoupon = pricingType === 'free' && couponCode\.length > 0/);
  assert.match(renderer, /cardId: 'couponCard-' \+ index/);
  assert.match(renderer, /reference: couponCode/);
  assert.match(renderer, /verified: true/);
  assert.match(renderer, /buildVerifiedAdmissionPassMarkup/);

  const paidStart = html.indexOf('async function loadUserPaidTickets()');
  const paidEnd = html.indexOf('async function searchCoupon()', paidStart);
  const paidLoader = html.slice(paidStart, paidEnd);
  assert.match(paidLoader, /paymentStatus === 'COMPLETED'/);
  assert.match(paidLoader, /ticketStatus === 'ISSUED'/);
  assert.match(paidLoader, /Boolean\(order\.ticket_issued_at\)/);
  assert.match(paidLoader, /!order\.ticket_revoked_at/);
  assert.match(paidLoader, /'BM-TKT-' \+ String\(registration\.id\)\.toUpperCase\(\)/);
  assert.match(paidLoader, /cardId: 'paidTicketCard-' \+ index/);
  assert.match(paidLoader, /verified: true/);
  assert.match(html, /VERIFIED ENTRY PASS/);
});

test('the printed pass uses the same Code 128 reference that the check-in RPC validates', () => {
  const html = read('events.html');
  assert.match(html, /jsbarcode@3\.12\.3\/dist\/JsBarcode\.all\.min\.js/);
  assert.match(html, /format: 'CODE128'/);
  assert.match(html, /data-event-ticket-barcode/);
  assert.match(html, /function isEventAdmissionReference\(value\)/);
  assert.match(html, /BM-TKT-/);
  assert.match(html, /BM-GUEST-TKT-/);
  assert.match(html, /window\.JsBarcode\(svg, reference/);
  assert.match(html, /lineColor: '#111827'/);
  assert.match(html, /background: '#ffffff'/);
  assert.match(html, /renderEventAdmissionBarcodes\(container\)/);
  assert.match(html, /Scan this Code 128 barcode at event check-in/);
});

test('paid ticket barcode is built from the linked event registration ID, not the Pesapal merchant reference', () => {
  const html = read('events.html');
  const start = html.indexOf('async function loadUserPaidTickets()');
  const end = html.indexOf('async function searchCoupon()', start);
  const loader = html.slice(start, end);
  assert.match(loader, /\.from\('event_ticket_orders'\)/);
  assert.match(loader, /\.eq\('buyer_user_id', loggedInUser\.id\)/);
  assert.match(loader, /\.from\('event_registrations'\)/);
  assert.match(loader, /\.in\('event_ticket_order_id', issuedOrderIds\)/);
  assert.match(loader, /const admissionReference = isIssued && registration\?\.id/);
  assert.match(loader, /'BM-TKT-' \+ String\(registration\.id\)\.toUpperCase\(\)/);
  assert.match(loader, /reference: admissionReference/);
  assert.match(loader, /paymentReferenceIsValid/);
  assert.doesNotMatch(loader, /reference: paymentReference/);
});

test('event coupon and paid ticket printing targets only the selected issued pass', () => {
  const html = read('events.html');
  assert.match(html, /function printEventCoupon\(index\)/);
  assert.match(html, /paidTicketCard/);
  assert.match(html, /guestTicketCard/);
  assert.match(html, /classList\.add\('bm-print-target'\)/);
  assert.match(html, /classList.add\('bm-print-coupon'\)/);
  assert.match(html, /addEventListener\('afterprint'/);
  assert.match(html, /body\.bm-print-coupon \.bm-ticket-coupon\.bm-print-target/);
  assert.match(html, /body\.bm-print-coupon \.bm-ticket-coupon:not\(\.bm-print-target\)/);
  assert.match(html, /@page \{ size: A4 portrait; margin: 12mm; \}/);
  assert.match(html, /classList\.contains\('is-official-pass'\)/);
});

test('verified pass includes actual event, attendee, venue, date, church branding and server-issued reference', () => {
  const html = read('events.html');
  const start = html.indexOf('function buildVerifiedAdmissionPassMarkup(options = {})');
  const end = html.indexOf('function printEventCoupon(index)', start);
  const builder = html.slice(start, end);
  assert.ok(start >= 0 && end > start);
  for (const field of [
    'evt.title',
    'attendeeName',
    'attendeeEmail',
    'evt.event_date',
    'evt.location',
    'churchName',
    'churchLogoUrl',
    'UNIQUE ADMISSION REFERENCE',
    'data-event-ticket-barcode',
    'verified !== true'
  ]) {
    assert.ok(builder.includes(field), 'pass builder should use ' + field);
  }
  assert.match(builder, /Attendee name not recorded/);
  assert.match(builder, /Attendee email not recorded/);
  assert.match(builder, /Venue to be confirmed/);
  assert.doesNotMatch(builder, /CPN-SINGING-001|Kasango Adonia|Jinja Main Hall/);
  assert.match(html, /safeCouponLogoUrl/);
});
