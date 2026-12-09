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

test('paid ticket pass shows a unique reference derived from the registration record', () => {
  const html = read('events.html');
  assert.match(html, /hasVerifiedPaidTicket = pricingType === 'paid'/);
  assert.equal((html.match(/ticketReference = hasVerifiedPaidTicket && reg\.id/g) || []).length, 2);
  assert.match(html, /'BM-TKT-' \+ String\(reg\.id\)\.toUpperCase\(\)/);
  assert.match(html, /Paid admission — payment verified/);
  assert.match(html, /Unique Ticket Reference/);
});

test('free registrations without a coupon are not presented as admission passes', () => {
  const html = read('events.html');
  assert.match(html, /hasFreeCoupon = pricingType === 'free' && couponNumber\.length > 0/);
  assert.match(html, /hasAdmissionPass = hasFreeCoupon \|\| hasVerifiedPaidTicket/);
  assert.match(html, /REGISTRATION CONFIRMATION/);
  assert.match(html, /admission coupon has not yet been issued/);
});

test('no hard-coded coupon or decorative fake barcode is rendered', () => {
  const html = read('events.html');
  assert.doesNotMatch(html, /CPN-SINGING-001|CPN-PASS/);
  assert.doesNotMatch(html, /\|\|\| \| \|\|\|\|/);
  assert.doesNotMatch(html, /tracking-\[(10|12)px\]/);
});
