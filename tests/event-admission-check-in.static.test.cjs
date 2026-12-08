const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = (file) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('Events page inline scripts parse with admission check-in enabled', () => {
  const html = read('events.html');
  const scripts = [...html.matchAll(/<script\b(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/gi)];
  assert.ok(scripts.length > 0);
  scripts.forEach((match, index) => {
    if (!match[1].trim()) return;
    assert.doesNotThrow(() => new vm.Script(match[1], {
      filename: 'events-check-in-inline-' + (index + 1) + '.js'
    }));
  });
});

test('event manager check-in panel uses only events they manage and manual admission references', () => {
  const html = read('events.html');
  assert.match(html, /Event Admission Check-In/);
  assert.match(html, /admin-checkin-event-select/);
  assert.match(html, /admin-admission-reference/);
  assert.match(html, /admin-checkin-feedback/);
  assert.match(html, /get_managed_events/);
  assert.match(html, /Verify & Check In/);
  assert.match(html, /check_in_event_admission/);
  assert.match(html, /No payment is taken here/);
});

test('check-in UI calls the server RPC and handles duplicate check-ins idempotently', () => {
  const html = read('events.html');
  const start = html.indexOf('async function checkInEventAdmission(event)');
  const end = html.indexOf('async function handleAdminRegister', start);
  assert.ok(start >= 0 && end > start);
  const handler = html.slice(start, end);
  assert.match(handler, /window\.sbClient\.rpc\('check_in_event_admission'/);
  assert.match(handler, /p_event_id: eventId/);
  assert.match(handler, /p_admission_reference: reference/);
  assert.match(handler, /already_checked_in/);
  assert.match(handler, /No duplicate check-in was created/);
  assert.match(handler, /You are not authorised to check in attendees/);
  assert.match(handler, /No Paid ticket or Free-event coupon matches/);
});

test('check-in history is loaded through the manager-only RPC and refreshed after a scan', () => {
  const html = read('events.html');
  const sql = read('supabase/migrations/20261208120000_add_event_admission_check_in.sql');
  assert.match(html, /Recent check-ins/);
  assert.match(html, /get_event_admission_check_ins/);
  assert.match(html, /loadEventAdmissionCheckIns/);
  assert.match(html, /await loadEventAdmissionCheckIns\(\)/);
  assert.match(sql, /CREATE OR REPLACE FUNCTION public\.get_event_admission_check_ins/);
  assert.match(sql, /public\.can_manage_event\(p_event_id\)/);
  assert.match(sql, /LIMIT 100/);
  assert.match(sql, /checked_in_by_name/);
  assert.match(sql, /REVOKE ALL ON FUNCTION public\.get_event_admission_check_ins/);
  assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.get_event_admission_check_ins[\s\S]*TO authenticated/);
});

test('database check-in table is append-only, private and unique per admission source', () => {
  const sql = read('supabase/migrations/20261208120000_add_event_admission_check_in.sql');
  assert.match(sql, /CREATE TABLE IF NOT EXISTS public\.event_admission_check_ins/);
  assert.match(sql, /ENABLE ROW LEVEL SECURITY/);
  assert.match(sql, /REVOKE ALL ON TABLE public\.event_admission_check_ins FROM PUBLIC, anon, authenticated/);
  assert.match(sql, /UNIQUE \(event_id, admission_reference\)/);
  assert.match(sql, /UNIQUE \(event_ticket_order_id\)/);
  assert.match(sql, /UNIQUE \(event_registration_id\)/);
  assert.match(sql, /ON DELETE RESTRICT/);
});

test('Paid admission check-in requires a valid completed, issued and non-revoked ticket', () => {
  const sql = read('supabase/migrations/20261208120000_add_event_admission_check_in.sql');
  assert.match(sql, /v_event\.pricing_type = 'paid'/);
  assert.match(sql, /BM-TICKET-/);
  assert.match(sql, /v_ticket\.payment_status IS DISTINCT FROM 'COMPLETED'/);
  assert.match(sql, /v_ticket\.ticket_status IS DISTINCT FROM 'ISSUED'/);
  assert.match(sql, /v_ticket\.ticket_revoked_at IS NOT NULL/);
  assert.match(sql, /admission_type = 'paid_ticket'/);
});

test('Free admission check-in requires the matching explicit zero-value Free coupon', () => {
  const sql = read('supabase/migrations/20261208120000_add_event_admission_check_in.sql');
  assert.match(sql, /v_event\.pricing_type = 'free'/);
  assert.match(sql, /pg_catalog\.upper\(r\.coupon_number\) = v_reference/);
  assert.match(sql, /v_registration\.is_free IS DISTINCT FROM TRUE/);
  assert.match(sql, /v_registration\.amount_paid IS DISTINCT FROM 0/);
  assert.match(sql, /admission_type = 'free_coupon'/);
  assert.match(sql, /Admission check-in is unavailable until this event has an explicit Free or Paid price/);
});

test('check-in RPC is event-manager protected and returns an existing record for duplicate scans', () => {
  const sql = read('supabase/migrations/20261208120000_add_event_admission_check_in.sql');
  assert.match(sql, /SECURITY DEFINER/);
  assert.match(sql, /SET search_path = ''/);
  assert.match(sql, /auth\.uid\(\)/);
  assert.match(sql, /public\.can_manage_event\(e\.id\)/);
  assert.match(sql, /ON CONFLICT DO NOTHING/);
  assert.match(sql, /already_checked_in/);
  assert.match(sql, /REVOKE ALL ON FUNCTION public\.check_in_event_admission/);
  assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.check_in_event_admission[\s\S]*TO authenticated/);
});
