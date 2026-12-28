const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('events page inline JavaScript parses', () => {
    const html = read('events.html');
    const scripts = [...html.matchAll(/<script\b(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/gi)];
    assert.ok(scripts.length > 0, 'expected inline page scripts');
    scripts.forEach((match, index) => {
        if (!match[1].trim()) return;
        assert.doesNotThrow(
            () => new vm.Script(match[1], { filename: 'events-inline-' + (index + 1) + '.js' })
        );
    });
});

test('only an issued Free-event coupon is rendered as an official admission pass with QR', () => {
    const html = read('events.html');
    const start = html.indexOf('async function renderCouponCards(regList)');
    const end = html.indexOf('function escapeHtml(value)', start);
    assert.ok(start >= 0 && end > start);
    const renderer = html.slice(start, end);

    assert.ok(renderer.includes('const hasFreeCoupon = isFree && couponCode.length > 0'));
    assert.ok(renderer.includes("activeFreeCoupon ? 'OFFICIAL ENTRY PASS' : couponExpired ? 'EXPIRED COUPON'"));
    assert.ok(renderer.includes("couponRedeemed ? 'ALREADY REDEEMED'"));
    assert.ok(renderer.includes('isEventCouponExpired(evt.event_date)'));
    assert.ok(renderer.includes('couponRedeemed'));
    assert.ok(renderer.includes('activeFreeCoupon ? `<div class=\"bm-ticket-qr-panel\"'));
    assert.ok(renderer.includes('couponExpired || couponRedeemed'));
    assert.ok(renderer.includes('Print / Save Official Pass'));
    assert.ok(renderer.includes('Print Registration Confirmation'));
    assert.ok(renderer.includes('this document does not grant entry until a coupon is issued'));
    assert.ok(renderer.includes('Paid admission requires a completed and issued ticket'));
    assert.ok(renderer.includes('Coupon code not issued'));
    assert.ok(renderer.includes('data-bm-ticket-qr='));
    assert.ok(renderer.includes('SCAN AT EVENT CHECK-IN'));
    assert.ok(renderer.includes('window.BelieversMeetEventTicketQR?.render(container)'));
});

test('event coupon pass prints only the selected issued record with proper print layout', () => {
    const html = read('events.html');
    const rendererStart = html.indexOf('async function renderCouponCards(regList)');
    const rendererEnd = html.indexOf('function escapeHtml(value)', rendererStart);
    const renderer = html.slice(rendererStart, rendererEnd);
    assert.ok(rendererStart >= 0 && rendererEnd > rendererStart);

    assert.ok(html.includes('function printEventTicketCard(card)'));
    assert.ok(html.includes('function printEventCoupon(index)'));
    assert.ok(html.includes('couponCard-'));
    assert.ok(html.includes('function printEventPaidTicket(index)'));
    assert.ok(html.includes('paidTicketCard-'));
    assert.ok(html.includes('onclick="printEventCoupon('));
    assert.ok(html.includes('onclick="printEventPaidTicket('));
    assert.ok(html.includes("classList.add('bm-print-target')"));
    assert.ok(html.includes("classList.add('bm-print-coupon')"));
    assert.ok(html.includes("addEventListener('afterprint'"));
    assert.ok(html.includes('body.bm-print-coupon .bm-ticket-coupon.bm-print-target'));
    assert.ok(html.includes('body.bm-print-coupon .bm-ticket-coupon:not(.bm-print-target)'));
    assert.ok(html.includes('@page { size: A5 portrait; margin: 5mm; }'));
    assert.ok(html.includes('body.bm-print-coupon > *:not(.bm-print-target)'));
    assert.ok(html.includes('async function printEventTicketCard(card)'));
    assert.ok(renderer.includes('safeCouponLogoUrl(evt.church_logo_url)'));
    assert.ok(renderer.includes('churchMark'));
    assert.ok(renderer.includes('OFFICIAL CHURCH EVENT'));
    assert.ok(!renderer.includes('images/BELIEVERS.LOGO.png'));
    assert.ok(!renderer.includes('<strong>BelieversMeet</strong>'));
});

test('printed coupon includes only actual event, attendee, venue, date and server-issued coupon details', () => {
    const html = read('events.html');
    const start = html.indexOf('async function renderCouponCards(regList)');
    const end = html.indexOf('function escapeHtml(value)', start);
    const renderer = html.slice(start, end);

    for (const field of [
        'evt.title',
        'attendeeName',
        'attendeeEmail',
        'eventDate',
        'venue',
        'couponCode',
        'UNIQUE ADMISSION COUPON',
        'Present this exact code to the event check-in team'
    ]) {
        assert.ok(renderer.includes(field), 'coupon renderer should use ' + field);
    }

    assert.ok(renderer.includes('Attendee name not recorded'));
    assert.ok(renderer.includes('Attendee email not recorded'));
    assert.ok(renderer.includes('Venue to be confirmed'));
    assert.doesNotMatch(renderer, /CPN-SINGING-001|Kasango Adonia|Jinja Main Hall/);
    assert.doesNotMatch(renderer, /<canvas|<svg/i);
});

test('no decorative barcode or invented coupon is rendered', () => {
    const html = read('events.html');
    assert.doesNotMatch(html, /CPN-SINGING-001|CPN-PASS/);
    assert.doesNotMatch(html, /\|\|\| \| \|\|\|\|/);
    assert.doesNotMatch(html, /tracking-\[(10|12)px\]/);
});
