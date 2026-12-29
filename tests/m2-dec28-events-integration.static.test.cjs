const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const events = read('events.html');
const migration = read('supabase/migrations/20261229300000_m2_branch_event_eat_schedule.sql');

test('member Events defaults to a searchable, sortable list with a Cards alternative', () => {
  assert.match(events, /let eventDisplayMode = 'list'/);
  assert.match(events, /id="event-feed-search"/);
  assert.match(events, /id="event-feed-sort"/);
  assert.match(events, /setEventDisplayMode\('list'\)/);
  assert.match(events, /setEventDisplayMode\('cards'\)/);
  assert.match(events, /function renderEventListMarkup\(eventsToRender\)/);
  assert.match(events, /function renderFilteredEvents\(\)/);
  assert.match(events, /bm-event-list-table/);
});

test('new admission passes are QR-only, compact A6 and print only the selected coupon', () => {
  assert.match(events, /qrcodejs\/1\.0\.0\/qrcode\.min\.js/);
  assert.doesNotMatch(events, /jsbarcode@3\.12\.3/);
  assert.match(events, /function renderEventAdmissionQRCodes\(root = document\)/);
  assert.match(events, /new window\.QRCode\(node/);
  assert.match(events, /data-event-ticket-qr/);
  assert.match(events, /function buildVerifiedAdmissionPassMarkup\(options = \{\}\)/);
  const start = events.indexOf('function buildVerifiedAdmissionPassMarkup(options = {})');
  const end = events.indexOf('function printEventCoupon(', start);
  assert.ok(start >= 0 && end > start);
  const builder = events.slice(start, end);
  for (const field of ['evt.title', 'evt.event_date', 'evt.location', 'formatEventCouponExpiry', 'START – END TIME', 'bm-ticket-qr-panel']) {
    assert.ok(builder.includes(field), 'QR pass must include ' + field);
  }
  assert.match(events, /@page \{ size: A6 portrait; margin: 5mm; \}/);
  assert.match(events, /classList\.add\('bm-print-target'\)/);
  assert.match(events, /body\.bm-print-coupon \.bm-ticket-coupon:not\(\.bm-print-target\)/);
});

test('QR scanner checks new QR passes and retains legacy Code 128 support', () => {
  assert.match(events, /Html5QrcodeSupportedFormats\.QR_CODE/);
  assert.match(events, /Html5QrcodeSupportedFormats\.CODE_128/);
  assert.match(events, /formatsToSupport: supportedScanFormats/);
  assert.match(events, /qrbox: \{ width: 240, height: 240 \}/);
  assert.match(events, /rpc\('event_ticket_check_in'/);
  assert.match(events, /checkinForm\.requestSubmit\(\)/);
});

test('selected branch and branch-scoped event RPCs are used by the Events UI', () => {
  assert.match(events, /id="event-branch-select"/);
  assert.match(events, /id="event-drafts-branch-select"/);
  assert.match(events, /rpc\('list_my_event_management_branches'\)/);
  assert.match(events, /rpc\('get_event_pricing_options_for_branch'/);
  assert.match(events, /rpc\('create_event_with_capacity_for_branch_secure'/);
  assert.match(events, /rpc\('save_event_draft_with_capacity_for_branch_secure'/);
  assert.match(events, /rpc\('list_event_drafts_for_branch_secure'/);
  assert.match(events, /p_church_id: branchId/);
  assert.match(events, /p_event_end_time: eventEndTime/);
  assert.match(events, /rpc\('delete_event_draft_for_branch_secure'/);
  assert.doesNotMatch(events, /rpc\('create_event_with_capacity_secure'/);
  assert.doesNotMatch(events, /rpc\('save_event_draft_with_capacity_secure'/);
});

test('event schedules use Kampala wall time and coupon expiry at the following Kampala midnight', () => {
  assert.match(events, /id="event-end-time"/);
  assert.match(events, /function kampalaDateTimeLocalToIso\(value\)/);
  assert.match(events, /function isoToKampalaDateTimeLocal\(value\)/);
  assert.match(events, /function getEventKampalaExpiry\(value\)/);
  assert.match(events, /function formatEventCouponExpiry\(value\)/);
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

test('branch event EAT migration keeps the selected branch and validates create and draft schedules', () => {
  assert.match(migration, /CREATE FUNCTION public\.create_event_with_capacity_for_branch_secure\([\s\S]*?p_event_end_time time without time zone/);
  assert.match(migration, /v_event_id := public\.create_event_with_capacity_for_branch_secure\([\s\S]*?p_currency_code,p_capacity\s*\)/);
  assert.match(migration, /p_event_end_time <= v_start_time/);
  assert.match(migration, /SET event_end_time=p_event_end_time/);
  assert.match(migration, /CREATE OR REPLACE FUNCTION public\.save_event_draft_with_capacity_for_branch_secure/);
  assert.match(migration, /CREATE OR REPLACE FUNCTION public\.publish_event_draft_with_capacity_for_branch_secure/);
  assert.match(migration, /v_draft_church_id IS DISTINCT FROM p_church_id/);
  assert.match(migration, /event_end_time=v_end_time/);
  assert.match(migration, /Africa\/Kampala/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.create_event_with_capacity_for_branch_secure\([\s\S]*?TO authenticated/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.save_event_draft_with_capacity_for_branch_secure\(uuid,uuid,jsonb\)[\s\S]*?TO authenticated/);
});

test('inline Events page JavaScript compiles after the combined branch/QR/EAT integration', () => {
  const scripts = [...events.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)]
    .filter(match => match[2].trim() && !/\btype\s*=\s*["']application\/(?:ld\+json|json)["']/i.test(match[1]));
  assert.ok(scripts.length > 0);
  for (let i = 0; i < scripts.length; i += 1) {
    assert.doesNotThrow(
      () => new vm.Script(scripts[i][2], { filename: 'events-inline-script-' + i + '.js' }),
      'Events inline script ' + i + ' must parse.'
    );
  }
});
