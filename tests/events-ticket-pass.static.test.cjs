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

test('only an issued Free-event coupon is rendered as an official admission pass', () => {
  const html = read('events.html');
  const start = html.indexOf('async function renderCouponCards(regList)');
  const end = html.indexOf('function safeCouponColor', start);
  assert.ok(start >= 0 && end > start);
  const renderer = html.slice(start, end);
  assert.match(renderer, /const hasFreeCoupon = isFree && couponCode.length > 0/);
  assert.match(renderer, /hasFreeCoupon \? 'OFFICIAL ENTRY PASS' : 'REGISTRATION CONFIRMATION'/);
  assert.match(renderer, /hasFreeCoupon \? 'Print \/ Download Official Pass' : 'Print Registration Confirmation'/);
  assert.match(renderer, /Your registration is recorded, but an admission coupon has not been issued yet/);
  assert.match(renderer, /Paid admission is displayed separately/);
});

test('Paid ticket references are shown only for completed, issued and non-revoked orders', () => {
  const html = read('events.html');
  const start = html.indexOf('async function loadUserPaidTickets()');
  const end = html.indexOf('async function searchCoupon()', start);
  assert.ok(start >= 0 && end > start);
  const loader = html.slice(start, end);
  assert.match(loader, /paymentStatus === 'COMPLETED'/);
  assert.match(loader, /ticketStatus === 'ISSUED'/);
  assert.match(loader, /Boolean\(order.ticket_issued_at\)/);
  assert.match(loader, /!order.ticket_revoked_at/);
  assert.match(loader, /BM-TICKET-/);
  assert.match(loader, /Paid ticket reference/);
  assert.match(loader, /Present this reference to the event check-in team/);
  assert.doesNotMatch(loader, /CPN-PASS|\|\|\| \| \|\|\|\|/);
});

test('no hard-coded coupon or decorative fake barcode is rendered', () => {
  const html = read('events.html');
  assert.doesNotMatch(html, /CPN-SINGING-001|CPN-PASS/);
  assert.doesNotMatch(html, /\|\|\| \| \|\|\|\|/);
  assert.doesNotMatch(html, /tracking-\[(10|12)px\]/);
});
