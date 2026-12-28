const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const migrationPath = 'supabase/migrations/20261228180000_event_ticket_event_end_admission_guard.sql';
const migration = read(migrationPath);

function functionBody(source, qualifiedName) {
  const start = source.indexOf('CREATE OR REPLACE FUNCTION ' + qualifiedName);
  const end = source.indexOf('$function$;', start);
  assert.ok(start >= 0 && end > start, 'missing function: ' + qualifiedName);
  return source.slice(start, end);
}

test('EAT admission-end helper uses event end time or next Kampala midnight', () => {
  const helper = functionBody(migration, 'private.event_ticket_admission_end_at');
  assert.match(helper, /p_event_date AT TIME ZONE 'Africa\/Kampala'/);
  assert.match(helper, /p_event_end_time/);
  assert.match(helper, /p_event_end_time IS NOT NULL/);
  assert.match(helper, /date \+ 1/);
  assert.match(migration, /REVOKE ALL ON FUNCTION private\.event_ticket_admission_end_at/);
  assert.doesNotMatch(migration, /GRANT EXECUTE ON FUNCTION private\.event_ticket_admission_end_at/);
});

test('late verified payments remain completed but cannot receive a new admission pass', () => {
  const processor = functionBody(migration, 'public.event_ticket_process_verified_transaction');
  const eventFields = processor.indexOf('e.event_date, e.event_end_time');
  const wasIssued = processor.indexOf('v_was_issued :=');
  const endGuard = processor.indexOf('private.event_ticket_admission_end_at(v_order.event_date, v_order.event_end_time)');
  const failedStatus = processor.indexOf("ticket_status = 'FULFILLMENT_FAILED'", endGuard);
  const issuedStatus = processor.indexOf("SET ticket_status = 'ISSUED'", endGuard);

  assert.ok(eventFields >= 0);
  assert.ok(wasIssued > eventFields);
  assert.ok(endGuard > wasIssued);
  assert.ok(failedStatus > endGuard && issuedStatus > endGuard);
  assert.ok(failedStatus < issuedStatus);
  assert.match(processor.slice(endGuard, issuedStatus), /NOT v_was_issued/);
  assert.match(processor.slice(endGuard, issuedStatus), /payment_status = 'COMPLETED'/);
  assert.match(processor.slice(endGuard, issuedStatus), /retry_required', FALSE/);
  assert.match(processor.slice(endGuard, issuedStatus), /admission_review_required', TRUE/);
  assert.match(processor.slice(endGuard, issuedStatus), /No admission pass was issued/);
});

test('paid and guest-paid check-ins stop at event end, after duplicate check-ins are returned', () => {
  const checkin = functionBody(migration, 'public.event_ticket_check_in');
  const guestExisting = checkin.indexOf('INTO v_guest_existing');
  const guestEnd = checkin.indexOf('private.event_ticket_admission_end_at(v_guest.event_date,v_guest.event_end_time)');
  const guestInsert = checkin.indexOf('INSERT INTO private.event_ticket_guest_checkins', guestEnd);
  const paidExisting = checkin.indexOf('INTO v_existing');
  const paidEnd = checkin.indexOf("v_admission_type = 'paid_ticket'");
  const paidInsert = checkin.indexOf('INSERT INTO private.event_checkins', paidEnd);

  assert.ok(guestExisting >= 0 && guestEnd > guestExisting && guestInsert > guestEnd);
  assert.ok(paidExisting >= 0 && paidEnd > paidExisting && paidInsert > paidEnd);
  assert.match(checkin, /e\.event_date,e\.event_end_time/);
  assert.match(checkin, /New guest admissions can no longer be checked in/);
  assert.match(checkin, /New paid admissions can no longer be checked in/);
  assert.match(checkin, /ERRCODE = '55000'/);
  assert.match(checkin, /already_checked_in/);
});

test('free coupon expiry remains next-day EAT and old check-ins remain readable', () => {
  const checkin = functionBody(migration, 'public.event_ticket_check_in');
  const existing = checkin.indexOf('SELECT c.id, c.checked_in_at, c.checked_in_by, c.admission_type');
  const already = checkin.indexOf("'already_checked_in'", existing);
  const freeGuard = checkin.indexOf("v_admission_type = 'free_coupon'");
  assert.ok(existing >= 0 && already > existing && freeGuard > already);
  assert.match(checkin, /private\.event_ticket_admission_end_at\(v_ticket\.event_date,NULL\)/);
  assert.match(checkin, /Free coupons retain the existing next-day/);
});

test('event fulfilment remains service-role-only and check-in remains authenticated manager-only', () => {
  assert.match(migration, /REVOKE ALL ON FUNCTION public\.event_ticket_process_verified_transaction\(uuid\)[\s\S]*FROM PUBLIC, anon, authenticated, service_role/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.event_ticket_process_verified_transaction\(uuid\) TO service_role/);
  assert.match(migration, /REVOKE ALL ON FUNCTION public\.event_ticket_check_in\(uuid,text\)[\s\S]*FROM PUBLIC, anon, service_role/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.event_ticket_check_in\(uuid,text\) TO authenticated/);
});

test('the migration never marks a late payment failed, reversed or refunded', () => {
  const processor = functionBody(migration, 'public.event_ticket_process_verified_transaction');
  const guardStart = processor.indexOf('private.event_ticket_admission_end_at(v_order.event_date, v_order.event_end_time)');
  const guardEnd = processor.indexOf("SET ticket_status = 'ISSUED'", guardStart);
  const guard = processor.slice(guardStart, guardEnd);
  assert.match(guard, /payment_status = 'COMPLETED'/);
  assert.doesNotMatch(guard, /payment_status = '(FAILED|REVERSED|REFUNDED)'/);
  assert.doesNotMatch(guard, /DELETE FROM public\.transactions/);
});
