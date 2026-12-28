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
    assert.ok(sql.includes('v_event_date timestamptz'));
    assert.ok(sql.includes('SELECT e.pricing_type, e.event_date'));
    assert.ok(sql.includes("v_event_date AT TIME ZONE 'Africa/Kampala'"));
    assert.ok(sql.includes("::date + 1)::timestamp AT TIME ZONE 'Africa/Kampala'"));
    assert.ok(sql.includes('This event has expired. New coupons can no longer be issued'));
});

test('server-side free coupon check-in rejects expired events before redemption', () => {
    const sql = read('supabase/migrations/20261227201000_event_coupon_event_date_expiry.sql');
    assert.ok(sql.includes("v_ticket.event_date AT TIME ZONE 'Africa/Kampala'"));
    assert.ok(sql.includes("ELSIF v_ticket.pricing_type = 'free' THEN"));
    assert.ok(sql.includes('This event has expired. Its free admission coupons are no longer valid'));
});

test('free coupon redemption is one-use and its state is visible to the attendee', () => {
    const sql = read('supabase/migrations/20261227201000_event_coupon_event_date_expiry.sql');
    assert.ok(sql.includes('ON CONFLICT (event_registration_id) DO NOTHING'));
    assert.ok(sql.includes("'status', 'already_checked_in'"));
    assert.ok(sql.includes("'coupon_redeemed', EXISTS"));
    assert.ok(sql.includes("'coupon_redeemed_at'"));
});

test('expired and redeemed coupons do not receive a usable QR code or print action', () => {
    const html = read('events.html');
    assert.ok(html.includes('function isEventCouponExpired(eventDateValue)'));
    assert.ok(html.includes("timeZone: 'Africa/Kampala'"));
    assert.ok(html.includes('function getKampalaEventExpiry(value)'));
    assert.ok(html.includes('const expiry = getKampalaEventExpiry(eventDateValue)'));
    assert.ok(html.includes('formatToParts'));
    assert.ok(html.includes('const couponExpired = hasFreeCoupon && isEventCouponExpired(evt.event_date)'));
    assert.ok(html.includes('const couponRedeemed = hasFreeCoupon && evt.coupon_redeemed === true'));
    assert.ok(html.includes('const activeFreeCoupon = hasFreeCoupon && !couponExpired && !couponRedeemed'));
    assert.ok(html.includes('${activeFreeCoupon ? `<div class="bm-ticket-qr-panel"'));
    assert.ok(html.includes('couponExpired || couponRedeemed'));
    assert.ok(html.includes('Expired coupons cannot be printed'));
    assert.ok(html.includes('This coupon has already been redeemed at check-in and cannot be used again'));
});
