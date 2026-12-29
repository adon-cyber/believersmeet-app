const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('Events page inline JavaScript parses', () => {
  const html = read('events.html');
  const scripts = [...html.matchAll(/<script\b(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/gi)];
  assert.ok(scripts.length > 0);
  for (const [index, match] of scripts.entries()) {
    if (match[1].trim()) {
      assert.doesNotThrow(() => new vm.Script(match[1], { filename: 'events-inline-' + (index + 1) + '.js' }));
    }
  }
});

test('Free coupons and Paid tickets render only after server-issued credentials are verified', () => {
  const html = read('events.html');
  const freeStart = html.indexOf('async function renderCouponCards(regList)');
  const freeEnd = html.indexOf('function escapeHtml(value)', freeStart);
  assert.ok(freeStart >= 0 && freeEnd > freeStart);
  const free = html.slice(freeStart, freeEnd);
  assert.ok(free.includes("pricingType === 'free'"));
  assert.ok(free.includes('reference: couponCode'));
  assert.ok(free.includes('verified: true'));
  assert.ok(free.includes('buildVerifiedAdmissionPassMarkup'));

  const paidStart = html.indexOf('async function loadUserPaidTickets()');
  const paidEnd = html.indexOf('async function searchCoupon()', paidStart);
  assert.ok(paidStart >= 0 && paidEnd > paidStart);
  const paid = html.slice(paidStart, paidEnd);
  assert.ok(paid.includes("rpc('get_my_event_ticket_event_details'"));
  assert.ok(paid.includes("ticketStatus === 'ISSUED'"));
  assert.ok(paid.includes('order.ticket_issued_at'));
  assert.ok(paid.includes('order.ticket_revoked_at'));
  assert.ok(paid.includes('BM-TKT-'));
  assert.ok(paid.includes('verified: true'));
});

test('New admission passes use QR and the scanner still accepts legacy Code 128 references', () => {
  const html = read('events.html');
  assert.ok(html.includes('cdnjs.cloudflare.com/ajax/libs/qrcodejs/1.0.0/qrcode.min.js'));
  assert.ok(html.includes('data-event-ticket-qr'));
  assert.ok(html.includes('new window.QRCode(node'));
  assert.ok(html.includes('function renderEventAdmissionQRCodes(root = document)'));
  assert.ok(html.includes('Html5QrcodeSupportedFormats.QR_CODE'));
  assert.ok(html.includes('Html5QrcodeSupportedFormats.CODE_128'));
  assert.ok(html.includes('formatsToSupport: supportedScanFormats'));
  assert.ok(html.includes('function isEventAdmissionReference(value)'));
  assert.ok(html.includes('BM-GUEST-TKT-'));
});

test('paid ticket pass uses the linked registration reference, not a payment reference', () => {
  const html = read('events.html');
  const start = html.indexOf('async function loadUserPaidTickets()');
  const end = html.indexOf('async function searchCoupon()', start);
  const loader = html.slice(start, end);
  assert.ok(loader.includes("eq('buyer_user_id', loggedInUser.id)"));
  assert.ok(loader.includes('const admissionReference = isIssued && registration?.id'));
  assert.ok(loader.includes('reference: admissionReference'));
  assert.ok(loader.includes('BM-TKT-'));
  assert.ok(!loader.includes('reference: paymentReference'));
});

test('coupon printing targets only the selected compact A6 official pass', () => {
  const html = read('events.html');
  assert.ok(html.includes('function printEventCoupon(index)'));
  assert.ok(html.includes("classList.add('bm-print-target')"));
  assert.ok(html.includes("classList.add('bm-print-coupon')"));
  assert.ok(html.includes("addEventListener('afterprint'"));
  assert.ok(html.includes('body.bm-print-coupon .bm-ticket-coupon.bm-print-target'));
  assert.ok(html.includes('body.bm-print-coupon .bm-ticket-coupon:not(.bm-print-target)'));
  assert.ok(html.includes('@page { size: A6 portrait; margin: 5mm; }'));
});

test('verified coupon contains event name, Kampala schedule, venue, church identity and QR reference without attendee email', () => {
  const html = read('events.html');
  const start = html.indexOf('function buildVerifiedAdmissionPassMarkup(options = {})');
  const end = html.indexOf('function printEventCoupon(index)', start);
  assert.ok(start >= 0 && end > start);
  const builder = html.slice(start, end);
  for (const marker of [
    'evt.title',
    'attendeeName',
    'evt.event_date',
    'evt.event_end_time',
    'evt.location',
    'churchName',
    'logoUrl',
    'formatEventCouponExpiry',
    'START – END TIME',
    'bm-ticket-qr-panel',
    'data-event-ticket-qr',
    'verified !== true'
  ]) assert.ok(builder.includes(marker), 'missing verified pass component: ' + marker);
  assert.ok(!builder.includes('attendeeEmail'));
  assert.ok(builder.includes('Event venue unavailable'));
});
