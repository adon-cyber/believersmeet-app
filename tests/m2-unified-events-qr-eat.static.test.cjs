const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const events = read('events.html');
const branchMigration = read('supabase/migrations/20261229300000_m2_branch_event_eat_schedule.sql');
const sharedMigration = read('supabase/migrations/20261229301000_event_coupon_qr_eat_schedule_forward.sql');

test('member Events defaults to a searchable, sortable list with a Cards alternative', () => {
    assert.match(events, /let eventDisplayMode = 'list'/);
    assert.match(events, /id="event-feed-search"/);
    assert.match(events, /id="event-feed-sort"/);
    assert.match(events, /setEventDisplayMode\('list'\)/);
    assert.match(events, /setEventDisplayMode\('cards'\)/);
    assert.match(events, /function renderEventListMarkup\(eventsToRender\)/);
    assert.match(events, /eventDisplayMode === 'list'/);
    assert.match(events, /bm-event-list-table/);
});

test('admission passes use QR, remain compact A6 and print only the selected coupon', () => {
    assert.match(events, /qrcodejs\/1\.0\.0\/qrcode\.min\.js/);
    assert.doesNotMatch(events, /jsbarcode@3\.12\.3|JsBarcode\.all\.min\.js/);
    assert.match(events, /function renderEventAdmissionQRCodes\(root = document\)/);
    assert.match(events, /new window\.QRCode\(node/);
    assert.match(events, /data-event-ticket-qr/);
    assert.match(events, /function buildVerifiedAdmissionPassMarkup\(options = \{\}\)/);
    const start = events.indexOf('function buildVerifiedAdmissionPassMarkup(options = {})');
    const end = events.indexOf('function printEventCoupon', start);
    assert.ok(start >= 0 && end > start);
    const builder = events.slice(start, end);
    for (const field of ['evt.title', 'evt.event_date', 'evt.location', 'formatEventCouponExpiry', 'START – END TIME', 'bm-ticket-qr-panel']) {
        assert.ok(builder.includes(field), 'The verified pass must include ' + field);
    }
    assert.match(events, /@page \{ size: A6 portrait; margin: 5mm; \}/);
    assert.match(events, /classList\.add\('bm-print-target'\)/);
    assert.match(events, /body\.bm-print-coupon \.bm-ticket-coupon:not\(\.bm-print-target\)/);
});

test('QR scanner verifies new QR passes and continues accepting legacy Code 128 passes', () => {
    assert.match(events, /Html5QrcodeSupportedFormats\.QR_CODE/);
    assert.match(events, /Html5QrcodeSupportedFormats\.CODE_128/);
    assert.match(events, /formatsToSupport: supportedScanFormats/);
    assert.match(events, /qrbox: \{ width: 240, height: 240 \}/);
    assert.match(events, /rpc\('event_ticket_check_in'/);
    assert.match(events, /checkinForm\.requestSubmit\(\)/);
});

test('coupon rendering resolves the canonical event title, date, venue and church branding', () => {
    assert.match(events, /eventsById\.get\(eventId\)/);
    assert.match(events, /church_directory/);
    assert.match(events, /bm-ticket-coupon--compact/);
    const start = events.indexOf('function buildVerifiedAdmissionPassMarkup(options = {})');
    const end = events.indexOf('function printEventCoupon', start);
    assert.ok(start >= 0 && end > start);
    assert.doesNotMatch(events.slice(start, end), /Date to be announced|Venue to be confirmed/);
});

test('event creation and draft operations always use the explicitly selected branch', () => {
    assert.match(events, /id="event-branch-select"/);
    assert.match(events, /id="event-drafts-branch-select"/);
    assert.match(events, /rpc\('list_my_event_management_branches'\)/);
    assert.match(events, /const branchId = currentEventDraftId \? currentEventDraftBranchId : activeEventBranchId/);
    assert.match(events, /rpc\('create_event_with_capacity_for_branch_secure'/);
    assert.match(events, /rpc\('save_event_draft_with_capacity_for_branch_secure'/);
    assert.match(events, /rpc\('publish_event_draft_with_capacity_for_branch_secure'/);
    assert.match(events, /rpc\('list_event_drafts_for_branch_secure'/);
    assert.match(events, /p_church_id: branchId/);
});

test('event creation and draft payloads include a Kampala/EAT end time', () => {
    assert.match(events, /id="event-date"/);
    assert.match(events, /id="event-end-time"/);
    assert.match(events, /Event Date &amp; Start Time \(EAT\)/);
    assert.match(events, /Event End Time \(EAT\)/);
    assert.match(events, /kampalaDateTimeLocalToIso\(eventDateInput\)/);
    assert.match(events, /event_end_time: document\.getElementById\('event-end-time'\)\?\.value/);
    assert.match(events, /p_event_end_time: eventEndTime/);
    assert.match(events, /same Kampala calendar date/);
    assert.match(events, /formatEventEndTimeKampala\(evt\.event_end_time\)/);
});

test('Kampala date helpers convert wall time and expire admission at the next Kampala midnight', () => {
    const start = events.indexOf('function getKampalaDateTimeParts(value)');
    const end = events.indexOf('function setEventDisplayMode(mode)', start);
    assert.ok(start >= 0 && end > start);
    const helpers = events.slice(start, end);
    const context = vm.createContext({});
    vm.runInContext(helpers + '\nthis.exposed = { kampalaDateTimeLocalToIso, isoToKampalaDateTimeLocal, getEventKampalaExpiry };', context);
    assert.equal(context.exposed.kampalaDateTimeLocalToIso('2026-12-29T15:30'), '2026-12-29T12:30:00.000Z');
    assert.equal(context.exposed.isoToKampalaDateTimeLocal('2026-12-29T12:00:00.000Z'), '2026-12-29T15:00');
    assert.equal(context.exposed.getEventKampalaExpiry('2026-12-29T12:00:00.000Z').toISOString(), '2026-12-29T21:00:00.000Z');
});

test('branch EAT RPCs retain the selected-branch authorization boundary', () => {
    assert.match(branchMigration, /CREATE FUNCTION public\.create_event_with_capacity_for_branch_secure\([\s\S]*p_church_id uuid[\s\S]*p_event_end_time time without time zone/);
    assert.match(branchMigration, /public\.create_event_with_capacity_for_branch_secure\([\s\S]*p_church_id/);
    assert.match(branchMigration, /public\.save_event_draft_for_branch_secure\(p_church_id,p_draft_id,p_payload\)/);
    assert.match(branchMigration, /draft\.church_id IS NOT DISTINCT FROM p_church_id/);
    assert.match(branchMigration, /draft\.created_by=auth\.uid\(\)/);
    assert.match(branchMigration, /v_draft_church_id IS DISTINCT FROM p_church_id/);
    assert.match(branchMigration, /public\.publish_event_draft_for_branch_secure\(p_church_id,p_draft_id\)/);
    assert.match(branchMigration, /SET capacity=v_capacity,[\s\S]*event_end_time=v_end_time/);
    assert.match(branchMigration, /Africa\/Kampala/);
    assert.match(branchMigration, /GRANT EXECUTE ON FUNCTION public\.create_event_with_capacity_for_branch_secure/);
    assert.match(branchMigration, /GRANT EXECUTE ON FUNCTION public\.save_event_draft_with_capacity_for_branch_secure/);
    assert.match(branchMigration, /GRANT EXECUTE ON FUNCTION public\.publish_event_draft_with_capacity_for_branch_secure/);
});

test('shared EAT migration adds buyer-scoped paid-ticket details and server-side expiry', () => {
    assert.match(sharedMigration, /ADD COLUMN IF NOT EXISTS event_end_time time without time zone/);
    assert.match(sharedMigration, /events_end_time_after_start_eat_chk/);
    assert.match(sharedMigration, /CREATE OR REPLACE FUNCTION public\.get_my_event_ticket_event_details\(p_event_ids uuid\[\]\)/);
    assert.match(sharedMigration, /ticket_order\.buyer_user_id = \(SELECT auth\.uid\(\)\)/);
    assert.match(sharedMigration, /CREATE OR REPLACE FUNCTION public\.search_event_coupons/);
    assert.match(sharedMigration, /'event_end_time', event_row\.event_end_time/);
    assert.match(sharedMigration, /CREATE OR REPLACE FUNCTION public\.check_event_active_before_registration/);
    assert.match(sharedMigration, /CREATE OR REPLACE FUNCTION private\.enforce_event_checkin_eat_expiry/);
    assert.match(sharedMigration, /BEFORE INSERT ON private\.event_checkins/);
    assert.match(sharedMigration, /midnight East Africa Time/);
});

test('Events inline JavaScript blocks compile without syntax errors', () => {
    const scripts = [...events.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)]
        .filter(match => match[2].trim() && !/\btype\s*=\s*["']application\/(?:ld\+json|json)["']/i.test(match[1]));
    assert.ok(scripts.length > 0);
    for (let i = 0; i < scripts.length; i++) {
        assert.doesNotThrow(() => new vm.Script(scripts[i][2], { filename: 'events-inline-script-' + i + '.js' }));
    }
});
