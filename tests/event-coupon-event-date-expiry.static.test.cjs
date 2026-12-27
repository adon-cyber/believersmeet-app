'use strict';
// Contract checks for expiry, one-time admission and attendee-facing status.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('free coupon issuance stops at the end of the event date in Kampala time', () => {
    const sql = read('supabase/migrations/20261227201000_event_coupon_event_date_expiry.sql');
    assert.match(sql, /v_event_date timestamptz/);
    assert.match(sql, /SELECT e\\.pricing_type, e\\.event_date/);
    assert.ok(sql.includes("v_event_date AT TIME ZONE 'Africa/Kampala'"));
    assert.ok(sql.includes("::date + 1)::timestamp AT TIME ZONE 'Africa/Kampala'"));
    assert.match(sql, /This event has expired\\. New coupons can no longer be issued/);
});

test('server-side free coupon check-in rejects expired events before redemption', () => {
    const sql = read('supabase/migrations/20261227201000_event_coupon_event_date_expiry.sql');
    assert.ok(sql.includes("v_ticket.event_date AT TIME ZONE 'Africa/Kampala'"));
    assert.ok(sql.includes("ELSIF v_ticket.pricing_type = 'free' THEN"));
    assert.match(sql, /This event has expired\\. Its free admission coupons are no longer valid/);
});

test('free coupon redemption is one-use and its state is visible to the attendee', () => {
    const sql = read('supabase/migrations/20261227201000_event_coupon_event_date_expiry.sql');
    assert.match(sql, /ON CONFLICT \\(event_registration_id\\) DO NOTHING/);
    assert.match(sql, /'status', 'already_checked_in'/);
    assert.match(sql, /'coupon_redeemed', EXISTS/);
    assert.match(sql, /'coupon_redeemed_at'/);
});

test('expired and redeemed coupons do not receive a usable QR code or print action', () => {
    const html = read('events.html');
    assert.match(html, /function isEventCouponExpired\\(eventDateValue\\)/);
    assert.ok(html.includes("const timeZone = 'Africa/Kampala'"));
    assert.ok(html.includes('formatToParts'));
    assert.match(html, /const couponExpired = hasFreeCoupon && isEventCouponExpired\\(evt\\.event_date\\)/);
    assert.match(html, /const couponRedeemed = hasFreeCoupon && evt\\.coupon_redeemed === true/);
    assert.match(html, /const activeFreeCoupon = hasFreeCoupon && !couponExpired && !couponRedeemed/);
    assert.match(html, /\\$\\{activeFreeCoupon \\? `<div class="bm-ticket-qr-panel"/);
    assert.match(html, /couponExpired \\|\\| couponRedeemed[\\s\\S]*Expired coupons cannot be printed/);
    assert.match(html, /This coupon has already been redeemed at check-in and cannot be used again/);
});
