const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = (file) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('admin coupon form explains account eligibility and Free/Paid/legacy pricing states', () => {
  const html = read('events.html');
  assert.match(html, /admin-coupon-pricing-status/);
  assert.match(html, /exactly one active, approved BelieversMeet account/);
  assert.match(html, /My Tickets &amp; Coupons|My Tickets & Coupons/);
  assert.match(html, /Paid tickets must go through verified checkout|Paid tickets use verified Pesapal checkout or the separately audited venue payment and Finance Approver workflow/);
  assert.match(html, /This is a Paid event/);
  assert.match(html, /legacy-unpriced events cannot receive a manual coupon/i);
  assert.match(html, /id="admin-register-submit" disabled/);
  assert.doesNotMatch(html, /id="admin-free-checkbox"/);
});

test('coupon issuance remains server-authoritative and always sends zero for a Free event', () => {
  const html = read('events.html');
  assert.match(html, /selectedEventOption\?\.dataset\?\.pricingType !== 'free'/);
  assert.match(html, /const amountPaid = 0/);
  assert.match(html, /const isFree = true/);
  assert.match(html, /p_amount_paid: amountPaid/);
  assert.match(html, /p_is_free: isFree/);
  assert.match(html, /exactly one active, approved BelieversMeet account/);
});

test('coupon codes are generated with browser cryptographic randomness', () => {
  const html = read('events.html');
  assert.match(html, /window\.crypto\?\.getRandomValues/);
  assert.match(html, /new Uint8Array\(5\)/);
  assert.match(html, /CPN-\$\{token\}/);
  assert.doesNotMatch(html, /Math\.random\(\)/);
  assert.match(html, /That coupon code is already in use for this event/);
});

test('attendee photo upload uses the private bucket, consent, type and size validation', () => {
  const html = read('events.html');
  assert.match(html, /id="admin-photo-consent"/);
  assert.match(html, /has authorised use of this photo/);
  assert.match(html, /image\/jpeg/);
  assert.match(html, /5 \* 1024 \* 1024/);
  assert.match(html, /from\('event-attendee-photos'\)/);
  assert.match(html, /storage:event-attendee-photos\//);
  assert.match(html, /createSignedUrl\(objectPath, 3600\)/);
  assert.doesNotMatch(html, /from\('attendee-photos'\)/);
  assert.doesNotMatch(html, /getPublicUrl\(uploadedPhotoPath\)/);
});

test('attendee photos are private and restricted by event manager or registration ownership', () => {
  const sql = read('supabase/migrations/20261209091852_private_event_attendee_photo_storage.sql');
  assert.match(sql, /'event-attendee-photos',[\s\S]*false,[\s\S]*5242880/);
  assert.match(sql, /ARRAY\['image\/jpeg', 'image\/png', 'image\/webp'\]/);
  assert.match(sql, /CREATE OR REPLACE FUNCTION public\.can_upload_event_attendee_photo/);
  assert.match(sql, /CREATE OR REPLACE FUNCTION public\.can_read_event_attendee_photo/);
  assert.match(sql, /public\.can_manage_event\(v_event_id\)/);
  assert.match(sql, /r\.profile_id = auth\.uid\(\)/);
  assert.match(sql, /r\.photo_url = 'storage:event-attendee-photos\/' \|\| p_object_name/);
  assert.match(sql, /CREATE POLICY event_attendee_photos_authorised_upload/);
  assert.match(sql, /CREATE POLICY event_attendee_photos_authorised_read/);
  assert.match(sql, /CREATE POLICY event_attendee_photos_authorised_delete/);
  assert.match(sql, /REVOKE ALL[\s\S]*FROM PUBLIC, anon/);
  assert.doesNotMatch(sql, /TO anon/);
});

test('coupon pass displays the real coupon code and does not invent attendee details or fake barcode bars', () => {
  const html = read('events.html');
  assert.match(html, /Present this exact code to the event check-in team/);
  assert.match(html, /Attendee name not recorded/);
  assert.match(html, /Attendee email not recorded/);
  assert.match(html, /Venue to be confirmed/);
  assert.doesNotMatch(html, /CPN-SINGING-001|Kasango Adonia|Jinja Main Hall/);
  assert.equal((html.match(/async function searchCoupon\(/g) || []).length, 1);
});

test('all inline JavaScript blocks on the Events page parse successfully', () => {
  const vm = require('node:vm');
  const html = read('events.html');
  const scripts = [...html.matchAll(/<script\b(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/gi)];
  assert.ok(scripts.length > 0, 'expected inline scripts to validate');
  scripts.forEach((match, index) => {
    if (!match[1].trim()) return;
    assert.doesNotThrow(
      () => new vm.Script(match[1], { filename: `events-inline-${index + 1}.js` }),
      `inline script ${index + 1} must parse`
    );
  });
});

test('event page uses correct HTML escaping before rendering user-supplied coupon and attendee details', () => {
  const html = read('events.html');
  assert.match(html, /'&': '&amp;'/);
  assert.match(html, /'<': '&lt;'/);
  assert.match(html, /'>': '&gt;'/);
  assert.match(html, /'"': '&quot;'/);
  assert.match(html, /"'": '&#39;'/);
});

test('event coupon printing targets only the selected real coupon and uses a clean one-page A5 ticket layout', () => {
  const html = read('events.html');
  assert.match(html, /function printEventCoupon\(index\)/);
  assert.match(html, /onclick="printEventCoupon\(\$\{index\}\)"/);
  assert.match(html, /classList\.add\('bm-print-target'\)/);
  assert.match(html, /classList\.add\('bm-print-coupon'\)/);
  assert.match(html, /addEventListener\('afterprint'/);
  assert.match(html, /body\.bm-print-coupon \.bm-ticket-coupon\.bm-print-target/);
  assert.match(html, /body\.bm-print-coupon \.bm-ticket-coupon:not\(\.bm-print-target\)/);
  assert.match(html, /size: A5 portrait/);
  assert.match(html, /body\\.bm-print-coupon > \\*:not\\(\\.bm-print-target\\)/);
  assert.ok(html.includes('body.bm-print-coupon #coupon-modal > div {'));
  assert.ok(html.includes('overflow: visible !important;'));
  assert.ok(html.includes('body.bm-print-coupon #coupon-result-container,'));
  assert.ok(html.includes('body.bm-print-coupon #paid-ticket-result-container {'));
  assert.ok(html.includes('max-height: none !important;'));
  assert.match(html, /Print \/ Save Official Pass/);
  const rendererStart = html.indexOf('async function renderCouponCards(regList)');
  const rendererEnd = html.indexOf('function escapeHtml(value)', rendererStart);
  const renderer = html.slice(rendererStart, rendererEnd);
  assert.ok(renderer.includes('safeCouponLogoUrl(evt.church_logo_url)'));
  assert.ok(renderer.includes('churchMark'));
  assert.ok(renderer.includes('OFFICIAL CHURCH EVENT'));
  assert.ok(!renderer.includes('images/BELIEVERS.LOGO.png'));
  assert.ok(!renderer.includes('<strong>BelieversMeet</strong>'));
});
