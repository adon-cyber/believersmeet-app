const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const migration = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261208141907_secure_event_ticket_checkin.sql'),
  'utf8'
);
const eventsHtml = fs.readFileSync(path.join(root, 'events.html'), 'utf8');

test('check-in records are private and one-time per registration', () => {
  assert.match(migration, /CREATE TABLE IF NOT EXISTS private\.event_checkins/i);
  assert.match(migration, /event_registration_id uuid NOT NULL UNIQUE/i);
  assert.match(migration, /ALTER TABLE private\.event_checkins ENABLE ROW LEVEL SECURITY/i);
  assert.match(migration, /REVOKE ALL ON TABLE private\.event_checkins FROM PUBLIC, anon, authenticated/i);
});

test('check-in is limited to an authenticated event manager', () => {
  assert.match(migration, /v_actor uuid := auth\.uid\(\)/i);
  assert.match(migration, /public\.can_manage_event\(p_event_id\)/i);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.event_ticket_check_in\(uuid, text\) TO authenticated/i);
  assert.match(migration, /REVOKE ALL ON FUNCTION public\.event_ticket_check_in\(uuid, text\) FROM anon/i);
});

test('paid admission requires completed payment and issued ticket state', () => {
  assert.match(migration, /v_ticket\.pricing_type = 'paid'/i);
  assert.match(migration, /payment_status IS DISTINCT FROM 'COMPLETED'/i);
  assert.match(migration, /ticket_status IS DISTINCT FROM 'ISSUED'/i);
  assert.match(migration, /transaction_status IS DISTINCT FROM 'COMPLETED'/i);
  assert.match(migration, /payment_type IS DISTINCT FROM 'event_ticket'/i);
  assert.match(migration, /v_ticket\.profile_id IS DISTINCT FROM v_order\.buyer_user_id/i);
  assert.match(migration, /v_ticket\.user_id IS DISTINCT FROM v_order\.buyer_user_id/i);
  assert.match(migration, /v_order\.church_id IS DISTINCT FROM v_ticket\.event_church_id/i);
});

test('free admission requires a separately issued coupon', () => {
  assert.match(migration, /v_ticket\.pricing_type = 'free'/i);
  assert.match(migration, /v_ticket\.coupon_number/);
  assert.match(migration, /v_ticket\.is_free IS DISTINCT FROM TRUE/i);
  assert.match(migration, /COALESCE\(v_ticket\.amount_paid, 0\) <> 0/i);
  assert.match(migration, /event_ticket_order_id IS NOT NULL/i);
});

test('the database returns duplicate check-ins without recording another admission', () => {
  assert.match(migration, /'already_checked_in'/i);
  assert.match(migration, /ON CONFLICT \(event_registration_id\) DO NOTHING/i);
});

test('Events UI calls the protected RPC and handles already-used tickets', () => {
  assert.match(eventsHtml, /id="event-checkin-reference"/);
  assert.match(eventsHtml, /id="event-checkin-form"/);
  assert.match(eventsHtml, /rpc\('event_ticket_check_in'/);
  assert.match(eventsHtml, /already_checked_in/);
  assert.match(eventsHtml, /Do not admit this ticket a second time/);
});

test('event check-in scanner reads QR passes and legacy Code 128 barcodes through the same secure verifier', () => {
  assert.match(eventsHtml, /html5-qrcode@2\.3\.9\/html5-qrcode\.min\.js/);
  assert.match(eventsHtml, /id="event-checkin-scan-start"/);
  assert.match(eventsHtml, /id="event-checkin-scan-stop"/);
  assert.match(eventsHtml, /id="event-checkin-scan-reader"/);
  assert.match(eventsHtml, /id="event-checkin-scan-status"/);
  assert.match(eventsHtml, /Html5QrcodeSupportedFormats\.QR_CODE/);
  assert.match(eventsHtml, /Html5QrcodeSupportedFormats\.CODE_128/);
  assert.match(eventsHtml, /formatsToSupport: supportedScanFormats/);
  assert.match(eventsHtml, /facingMode: 'environment'/);
  assert.match(eventsHtml, /referenceInput\.value = reference/);
  assert.match(eventsHtml, /checkinForm\.requestSubmit\(\)/);
  assert.match(eventsHtml, /rpc\('event_ticket_check_in'/);
  assert.match(eventsHtml, /id="event-checkin-reference"/);
  assert.match(eventsHtml, /qrbox: \{ width: 240, height: 240 \}/);
  assert.match(eventsHtml, /printed QR code/);
  assert.match(eventsHtml, /manual verification field below/);
});

test('guest check-in remains gated by approved manual payment, completed transaction and issued ticket', () => {
  const guestMigration = fs.readFileSync(
    path.join(root, 'supabase/migrations/20261217180000_add_event_guest_manual_payment_workflow.sql'),
    'utf8'
  );
  assert.match(guestMigration, /BM-GUEST-TKT-/);
  assert.match(guestMigration, /mp\.status='approved'/);
  assert.match(guestMigration, /v_guest\.payment_status IS DISTINCT FROM 'COMPLETED'/);
  assert.match(guestMigration, /v_guest\.ticket_status IS DISTINCT FROM 'ISSUED'/);
  assert.match(guestMigration, /v_guest\.transaction_status IS DISTINCT FROM 'COMPLETED'/);
  assert.match(guestMigration, /already_checked_in/);
});
