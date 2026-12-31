const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const migration = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261209060308_event_ticket_reference_search.sql'),
  'utf8'
);
const eventsHtml = fs.readFileSync(path.join(root, 'events.html'), 'utf8');

test('ticket reference search supports attendee name, email, coupon, UUID and BM-TKT reference', () => {
  assert.match(migration, /r\.attendee_name ILIKE/i);
  assert.match(migration, /r\.attendee_email ILIKE/i);
  assert.match(migration, /r\.coupon_number ILIKE/i);
  assert.match(migration, /r\.id::text ILIKE/i);
  assert.match(migration, /'BM-TKT-' \|\| pg_catalog\.upper\(r\.id::text\)/i);
});

test('ticket reference search stays scoped to own registrations or managed events', () => {
  assert.match(migration, /r\.profile_id = auth\.uid\(\)/i);
  assert.match(migration, /public\.is_current_user_active\(\)/i);
  assert.match(migration, /public\.can_manage_event\(r\.event_id\)/i);
  assert.match(migration, /SET search_path TO ''/i);
  assert.match(migration, /REVOKE ALL ON FUNCTION public\.search_event_coupons\(text\) FROM PUBLIC/i);
  assert.match(migration, /REVOKE EXECUTE ON FUNCTION public\.search_event_coupons\(text\) FROM anon/i);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.search_event_coupons\(text\) TO authenticated/i);
});

test('check-in helper finds and loads an attendee reference for the selected event', () => {
  assert.match(eventsHtml, /id="event-checkin-lookup-form"/);
  assert.match(eventsHtml, /id="event-checkin-lookup-query"/);
  assert.match(eventsHtml, /rpc\('search_event_coupons'/);
  assert.match(eventsHtml, /registration\.event_id/);
  assert.match(eventsHtml, /BM-TKT-/);
  assert.match(eventsHtml, /data-use-event-checkin-reference/);
});

test('check-in result clearly displays the attendee name and the reference', () => {
  assert.match(eventsHtml, /attendeeName/);
  assert.match(eventsHtml, /Attendee name/);
  assert.match(eventsHtml, /ticket_reference/);
  assert.match(eventsHtml, /checked_in_at/);
});

test('organisers can print guest passes only after the guest order is fully issued', () => {
  assert.match(eventsHtml, /rpc\('search_event_guest_tickets'/);
  assert.match(eventsHtml, /guest\.payment_status === 'COMPLETED'/);
  assert.match(eventsHtml, /order\?\.payment_status === 'COMPLETED'/);
  assert.match(eventsHtml, /order\?\.ticket_status === 'ISSUED'/);
  assert.match(eventsHtml, /Boolean\(order\?\.ticket_issued_at\)/);
  assert.match(eventsHtml, /!order\?\.ticket_revoked_at/);
  assert.match(eventsHtml, /BM-GUEST-TKT-/);
  assert.match(eventsHtml, /data-event-ticket-qr/);
  assert.match(eventsHtml, /cardId: passId/);
  assert.match(eventsHtml, /admissionType: 'Approved guest paid ticket'/);
  assert.match(eventsHtml, /data-event-ticket-barcode/);
});
