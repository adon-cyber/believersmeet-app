const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');

const read = (file) => fs.readFileSync(file, 'utf8');

test('Events use Kampala time for visible dates and coupon expiry', () => {
  const events = read('events.html');
  assert.match(events, /timeZone:\s*'Africa\/Kampala'/);
  assert.match(events, /formatKampalaCouponExpiry/);
  assert.match(events, /00:00 EAT/);
  assert.match(events, /hourCycle:\s*'h23'/);
});

test('Member and admin event views are rendered as responsive listings', () => {
  assert.match(read('events.html'), /#events-container[\s\S]*?grid-template-columns:\s*minmax\(0,\s*1fr\)/);
  assert.match(read('admin.html'), /bm-admin-event-list-row/);
});

test('Coupon printing isolates one ticket and waits for the QR canvas', () => {
  const events = read('events.html');
  const qr = read('js/event-ticket-qr.js');
  assert.match(events, /body\.bm-print-coupon > \*:not\(\.bm-print-target\)/);
  assert.match(events, /async function printEventTicketCard/);
  assert.match(events, /qrNode\.querySelector\('canvas'\)/);
  assert.match(qr, /qrcanvas\.qrcanvas/);
  assert.match(qr, /getImageData\(0, 0, canvas\.width, canvas\.height\)/);
  assert.match(qr, /darkModules >= 16/);
  assert.doesNotMatch(qr, /canvas\.setAttribute\(['"](?:width|height)['"]/);
  assert.match(qr, /A-Z0-9_-\]\{2,63\}/);
});

test('Legacy manual event creation uses secure schedule RPC with start and end times', () => {
  const admin = read('admin.html');
  assert.match(admin, /id="evt-start-time"/);
  assert.match(admin, /id="evt-end-time"/);
  assert.match(admin, /create_event_with_schedule_secure/);
  assert.doesNotMatch(admin, /from\('events'\)\.insert/);
});

test('Pastoral Care and Leadership Inbox load the shared Inter font', () => {
  for (const file of ['pastoral-care.html', 'pastoral-care-admin.html', 'leadership-inbox.html']) {
    assert.match(read(file), /fonts\.googleapis\.com\/css2\?family=Inter/);
  }
});

test('Referral source is restored across homepage, member and church registration', () => {
  const index = read('index.html');
  const member = read('join-church.html');
  const church = read('register-church.html');
  assert.match(index, /How did you hear about BelieversMeet\?/);
  assert.match(index, /bm_referral_source/);
  assert.match(member, /referral_source:\s*referralSource/);
  assert.match(church, /referral_source:\s*\$\('referral-source'\)\.value/);
  for (const value of ['social_media','friend_family','church_or_ministry','search_engine','event_conference','online_advertisement','website_article','other','prefer_not_to_say']) {
    assert.ok(index.includes(value), 'missing homepage referral option: ' + value);
  }
});
