const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');

const read = (file) => fs.readFileSync(file, 'utf8');

test('member paid ticket wallet gets private event details through a buyer-scoped RPC', () => {
  const events = read('events.html');
  const start = events.indexOf('async function loadUserPaidTickets()');
  const end = events.indexOf('async function searchCoupon()', start);
  assert.ok(start >= 0 && end > start, 'paid ticket wallet function should exist');
  const wallet = events.slice(start, end);

  assert.match(wallet, /rpc\('get_my_event_ticket_passes'\)/);
  assert.doesNotMatch(wallet, /\.from\(['"]events['"]\)/);
  assert.doesNotMatch(wallet, /\.from\(['"]event_registrations['"]\)/);
  assert.match(wallet, /order\.event_title/);
  assert.match(wallet, /order\.registration_id/);
  assert.match(wallet, /eventDetails = \[eventDate, venue\]\.filter\(Boolean\)/);
});

test('buyer-scoped pass RPC cannot expose another buyer or unlock public event reads', () => {
  const migration = read('supabase/migrations/20261228110000_buyer_scoped_paid_event_ticket_pass_lookup.sql');
  assert.match(migration, /SECURITY DEFINER/i);
  assert.match(migration, /SET search_path\s*=\s*''/i);
  assert.match(migration, /o\.buyer_user_id\s*=\s*\(SELECT auth\.uid\(\)\)/i);
  assert.match(migration, /public\.is_current_user_active\(\)/);
  assert.match(migration, /REVOKE ALL ON FUNCTION public\.get_my_event_ticket_passes\(\)[\s\S]*FROM PUBLIC, anon, authenticated/i);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.get_my_event_ticket_passes\(\)[\s\S]*TO authenticated/i);
  assert.doesNotMatch(migration, /GRANT SELECT ON TABLE public\.events/i);
});

test('paid pass is portable and omits unknown event details and unnecessary personal data', () => {
  const events = read('events.html');
  const start = events.indexOf('async function loadUserPaidTickets()');
  const end = events.indexOf('async function searchCoupon()', start);
  const wallet = events.slice(start, end);

  assert.match(wallet, /const eventTitle = String\(order\.event_title \|\| ''\)\.trim\(\) \|\| 'Event admission'/);
  assert.match(wallet, /const eventDateDetail = eventDate\\s*\\?/);
  assert.match(wallet, /venue \? '<div class="bm-ticket-detail"/);
  assert.doesNotMatch(wallet, /Date to be announced|Venue to be confirmed|Church organiser|OFFICIAL CHURCH EVENT/);
  assert.doesNotMatch(wallet, /attendee_email/);
  assert.doesNotMatch(wallet, /Present this pass at event check-in/);

  assert.match(events, /\.bm-ticket-coupon\.is-paid-ticket/);
  assert.match(events, /@page bm-paid-ticket\s*\{\s*size:\s*A6 landscape;\s*margin:\s*4mm;/);
  assert.match(events, /body\.bm-print-paid-ticket \.bm-print-target\s*\{\s*page:\s*bm-paid-ticket;/);
  assert.match(events, /document\.body\.classList\.add\('bm-print-paid-ticket'\)/);
  assert.match(events, /document\.body\.classList\.remove\('bm-print-paid-ticket'\)/);
  assert.match(events, /bm-ticket-qr canvas\s*\{\s*width:25mm !important; height:25mm !important;/);
});
