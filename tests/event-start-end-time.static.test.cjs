'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('event schedule migration adds paired local clock times and preserves same-day ordering', () => {
    const sql = read('supabase/migrations/20261228100000_event_start_end_times.sql');
    assert.match(sql, /ADD COLUMN IF NOT EXISTS event_start_time time without time zone/);
    assert.match(sql, /ADD COLUMN IF NOT EXISTS event_end_time time without time zone/);
    assert.match(sql, /event_start_time < event_end_time/);
    assert.match(sql, /p_event_start_time time without time zone/);
    assert.match(sql, /p_event_end_time time without time zone/);
});

test('event create, draft-save and draft-publish RPCs persist the schedule securely', () => {
    const sql = read('supabase/migrations/20261228100000_event_start_end_times.sql');
    assert.match(sql, /CREATE (OR REPLACE )?FUNCTION public\.create_event_with_schedule_secure/);
    assert.match(sql, /public\.create_event_with_capacity_secure/);
    assert.match(sql, /CREATE OR REPLACE FUNCTION public\.save_event_draft_with_schedule_secure/);
    assert.match(sql, /public\.save_event_draft_with_capacity_secure/);
    assert.match(sql, /CREATE OR REPLACE FUNCTION public\.publish_event_draft_with_schedule_secure/);
    assert.match(sql, /public\.publish_event_draft_with_capacity_secure/);
    assert.match(sql, /draft\.created_by = auth\.uid\(\)/);
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.create_event_with_schedule_secure/);
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.save_event_draft_with_schedule_secure/);
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.publish_event_draft_with_schedule_secure/);
});

test('public event schedule feed exposes only the current safe event fields plus start/end times', () => {
    const sql = read('supabase/migrations/20261228100000_event_start_end_times.sql');
    assert.match(sql, /CREATE OR REPLACE FUNCTION public\.get_visible_events_with_schedule/);
    assert.match(sql, /WHERE public\.can_view_event\(event_row\.id\)/);
    assert.match(sql, /event_row\.event_start_time/);
    assert.match(sql, /event_row\.event_end_time/);
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.get_visible_events_with_schedule\(\)\s+TO anon, authenticated/);
});

test('event form captures a Kampala date and explicit start/end times', () => {
    const html = read('events.html');
    assert.match(html, /type="date" id="event-date"/);
    assert.match(html, /type="time" id="event-start-time"/);
    assert.match(html, /type="time" id="event-end-time"/);
    assert.match(html, /Event Date \(EAT\)/);
    assert.match(html, /Start Time \(EAT\)/);
    assert.match(html, /End Time \(EAT\)/);
    assert.match(html, /Africa\/Kampala/);
});

test('event publishing validates the end time and passes the schedule to secure RPCs', () => {
    const html = read('events.html');
    assert.match(html, /endTime <= startTime/);
    assert.match(html, /create_event_with_schedule_secure/);
    assert.match(html, /p_event_start_time: startTime/);
    assert.match(html, /p_event_end_time: endTime/);
    assert.match(html, /save_event_draft_with_schedule_secure/);
    assert.match(html, /publish_event_draft_with_schedule_secure/);
    assert.match(html, /new Date\(dateValue \+ 'T00:00:00\+03:00'\)/);
});

test('published event cards, attendee tickets and admin listings display the schedule in Kampala time', () => {
    const html = read('events.html');
    const admin = read('js/events-admin-listing.js');
    const guestMigration = read('supabase/migrations/20261227190000_event_guest_ticket_pass_lookup.sql');
    const couponMigration = read('supabase/migrations/20261227201000_event_coupon_event_date_expiry.sql');

    assert.match(html, /function formatEventTimeRange\(eventRecord\)/);
    assert.match(html, /get_visible_events_with_schedule/);
    const paidWalletStart = html.indexOf('async function loadUserPaidTickets()');
    const paidWalletEnd = html.indexOf('async function searchCoupon()', paidWalletStart);
    const paidWallet = html.slice(paidWalletStart, paidWalletEnd);
    assert.match(paidWallet, /get_my_event_ticket_passes/);
    assert.match(paidWallet, /event_start_time/);
    assert.match(paidWallet, /event_end_time/);
    assert.match(couponMigration, /'event_start_time', e\.event_start_time/);
    assert.match(couponMigration, /'event_end_time', e\.event_end_time/);
    assert.match(guestMigration, /event_start_time time without time zone/);
    assert.match(guestMigration, /event_end_time time without time zone/);
    assert.match(admin, /timeZone: 'Africa\/Kampala'/);
    assert.match(admin, /eventRecord\?\.event_start_time/);
    assert.match(admin, /eventRecord\?\.event_end_time/);
    assert.match(admin, /start \+ ' – ' \+ end \+ ' EAT'/);
});

test('Kampala midnight expiry is shared by coupon UI and event archive classification', () => {
    const html = read('events.html');
    const admin = read('js/events-admin-listing.js');
    assert.match(html, /function getKampalaEventExpiry\(value\)/);
    assert.match(html, /function isEventCouponExpired\(eventDateValue\)/);
    assert.match(html, /const expiry = getKampalaEventExpiry\(eventDateValue\)/);
    assert.match(admin, /function getKampalaEventExpiry\(value\)/);
    assert.match(admin, /Date\.now\(\) >= expiry\.getTime\(\)/);

    // An event date of 2026-12-28 in Kampala expires at 00:00 EAT on
    // 2026-12-29, which is 21:00 UTC on 2026-12-28.
    const nextKampalaMidnight = new Date('2026-12-29T00:00:00+03:00');
    assert.equal(nextKampalaMidnight.toISOString(), '2026-12-28T21:00:00.000Z');
});

test('inline Events scripts and the administrator listing remain syntactically valid', () => {
    const html = read('events.html');
    const admin = read('js/events-admin-listing.js');
    assert.doesNotThrow(() => new vm.Script(admin, { filename: 'events-admin-listing.js' }));
    const scripts = [...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)];
    const executable = scripts.filter(match => !/\bsrc\s*=/.test(match[1]));
    assert.ok(executable.length > 0);
    for (const [index, script] of executable.entries()) {
        assert.doesNotThrow(() => new vm.Script(script[2], { filename: 'events-inline-' + index + '.js' }));
    }
});
