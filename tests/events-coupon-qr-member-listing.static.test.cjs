const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const events = read('events.html');
const migration = read('supabase/migrations/20261228130000_event_coupon_qr_eat_schedule.sql');

test('member event feed defaults to a searchable, sortable list with a Cards alternative', () => {
  assert.match(events, /let eventDisplayMode = 'list'/);
  assert.match(events, /id="event-feed-search"/);
  assert.match(events, /id="event-feed-sort"/);
  assert.match(events, /setEventDisplayMode\('list'\)/);
  assert.match(events, /setEventDisplayMode\('cards'\)/);
  assert.match(events, /function renderEventListMarkup\(eventsToRender\)/);
  assert.match(events, /currentCategory !== 'All'/);
  assert.match(events, /sortValue === 'latest'/);
  assert.match(events, /eventDisplayMode === 'list'/);
  assert.match(events, /bm-event-list-table/);
});

test('member event list preserves registration, sold-out, paid ticket and church Finance actions', () => {
  const start = events.indexOf('function buildEventRegistrationAction(evt)');
  const end = events.indexOf('function renderEventListMarkup', start);
  assert.ok(start >= 0 && end > start);
  const actions = events.slice(start, end);
  assert.match(actions, /toggleRsvp/);
  assert.match(actions, /openFreeEventRegistration/);
  assert.match(actions, /openEventTicketCheckout/);
  assert.match(actions, /is_capacity_full/);
  assert.match(events.slice(end, events.indexOf('function renderFilteredEvents()', end)), /buildFinanceContactUrl/);
});

test('new admission passes are portable QR coupons and print only on a compact A6 page', () => {
  assert.match(events, /qrcodejs\/1\.0\.0\/qrcode\.min\.js/);
  assert.doesNotMatch(events, /jsbarcode@3\.12\.3/);
  assert.match(events, /function renderEventAdmissionQRCodes\(root = document\)/);
  assert.match(events, /new window\.QRCode\(node/);
  assert.match(events, /data-event-ticket-qr/);
  assert.match(events, /function buildVerifiedAdmissionPassMarkup\(options = \{\}\)/);
  const start = events.indexOf('function buildVerifiedAdmissionPassMarkup(options = {})');
  const end = events.indexOf('function printEventCoupon(', start);
  const builder = events.slice(start, end);
  for (const field of ['evt.title', 'evt.event_date', 'evt.location', 'formatEventCouponExpiry', 'START – END TIME', 'bm-ticket-qr-panel']) {
    assert.ok(builder.includes(field), 'QR pass must include ' + field);
  }
  assert.match(events, /@page \{ size: A6 portrait; margin: 5mm; \}/);
  assert.match(events, /classList\.add\('bm-print-target'\)/);
  assert.match(events, /body\.bm-print-coupon \.bm-ticket-coupon:not\(\.bm-print-target\)/);
});

test('QR scanner verifies new QR passes while retaining support for old Code 128 passes', () => {
  assert.match(events, /Html5QrcodeSupportedFormats\.QR_CODE/);
  assert.match(events, /Html5QrcodeSupportedFormats\.CODE_128/);
  assert.match(events, /formatsToSupport: supportedScanFormats/);
  assert.match(events, /qrbox: \{ width: 240, height: 240 \}/);
  assert.match(events, /rpc\('event_ticket_check_in'/);
  assert.match(events, /checkinForm\.requestSubmit\(\)/);
});

test('coupon rendering resolves canonical event title, date, venue and church branding before display', () => {
  assert.match(events, /\.select\('id, title, event_date, location, coupon_color, church_id, pricing_type'\)/);
  assert.match(events, /eventsById\.get\(eventId\)/);
  assert.match(events, /church_directory/);
  assert.match(events, /bm-ticket-coupon--compact/);
  assert.doesNotMatch(events.slice(events.indexOf('function buildVerifiedAdmissionPassMarkup'), events.indexOf('function printEventCoupon')), /Date to be announced|Venue to be confirmed/);
});

test('public event schedules continue to use the visibility RPC without direct events-table reads', () => {
  const start = events.indexOf('async function loadEvents()');
  const end = events.indexOf('async function loadAdminEventsDropdown()', start);
  assert.ok(start >= 0 && end > start);
  const loader = events.slice(start, end);
  assert.match(loader, /rpc\('get_visible_events'/);
  assert.doesNotMatch(loader, /\.from\('events'\)/);
  assert.match(events, /formatEventEndTimeKampala\(evt\.event_end_time\)/);
});

test('paid ticket event display details are fetched only through the buyer-scoped RPC', () => {
  const start = events.indexOf('async function loadUserPaidTickets()');
  const end = events.indexOf('async function searchCoupon()', start);
  assert.ok(start >= 0 && end > start);
  const loader = events.slice(start, end);
  assert.match(loader, /rpc\('get_my_event_ticket_event_details'/);
  assert.doesNotMatch(loader, /\.from\('events'\)/);
  assert.match(migration, /CREATE OR REPLACE FUNCTION public\.get_my_event_ticket_event_details\(p_event_ids uuid\[\]\)/);
  assert.match(migration, /ticket_order\.buyer_user_id = \(SELECT auth\.uid\(\)\)/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.get_my_event_ticket_event_details\(uuid\[\]\)[\s\S]*TO authenticated/);
});

test('EAT date and expiry helpers convert Kampala wall time and expire at the next Kampala midnight', () => {
  const start = events.indexOf('    function getKampalaDateTimeParts(value)');
  const end = events.indexOf('    function setEventDisplayMode(mode)', start);
  assert.ok(start >= 0 && end > start);
  const helpers = events.slice(start, end);
  const context = vm.createContext({});
  vm.runInContext(helpers + '\nthis.exposed = { kampalaDateTimeLocalToIso, isoToKampalaDateTimeLocal, getEventKampalaExpiry };', context);
  assert.equal(context.exposed.kampalaDateTimeLocalToIso('2026-12-29T15:30'), '2026-12-29T12:30:00.000Z');
  assert.equal(context.exposed.isoToKampalaDateTimeLocal('2026-12-29T12:00:00.000Z'), '2026-12-29T15:00');
  assert.equal(context.exposed.getEventKampalaExpiry('2026-12-29T12:00:00.000Z').toISOString(), '2026-12-29T21:00:00.000Z');
});

test('event creation and saved drafts carry both the start timestamp and end time', () => {
  assert.match(events, /id="event-date"/);
  assert.match(events, /id="event-end-time"/);
  assert.match(events, /kampalaDateTimeLocalToIso\(eventDateInput\)/);
  assert.match(events, /event_end_time: document\.getElementById\('event-end-time'\)/);
  assert.match(events, /p_event_end_time: eventEndTime/);
  assert.match(events, /same Kampala calendar date/);
  assert.match(events, /formatEventKampalaDateTime/);
});

test('database migration stores EAT end times, validates protected creation and expires check-in server-side', () => {
  assert.match(migration, /ADD COLUMN IF NOT EXISTS event_end_time time without time zone/);
  assert.match(migration, /CREATE FUNCTION public\.create_event_with_capacity_secure\([\s\S]*p_event_end_time time without time zone/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.create_event_with_capacity_secure/);
  assert.match(migration, /CREATE OR REPLACE FUNCTION public\.save_event_draft_with_capacity_secure/);
  assert.match(migration, /CREATE OR REPLACE FUNCTION public\.publish_event_draft_with_capacity_secure/);
  assert.match(migration, /Africa\/Kampala/);
  assert.match(migration, /CREATE OR REPLACE FUNCTION private\.enforce_event_checkin_eat_expiry/);
  assert.match(migration, /BEFORE INSERT ON private\.event_checkins/);
  assert.match(migration, /midnight East Africa Time/);
  assert.match(migration, /CREATE OR REPLACE FUNCTION public\.check_event_active_before_registration/);
});
