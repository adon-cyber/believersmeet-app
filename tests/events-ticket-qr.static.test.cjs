const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');
const events = read('events.html');
const qr = read('js/event-ticket-qr.js');

test('QR ticket scanner module parses as browser JavaScript', () => {
    assert.doesNotThrow(() => new vm.Script(qr, { filename: 'event-ticket-qr.js' }));
});

test('ticket rendering and QR-only camera scanner are loaded on the Events page', () => {
    assert.match(events, /qrcanvas@3\.1\.2/);
    assert.match(events, /html5-qrcode@2\.3\.9/);
    assert.match(events, /js\/event-ticket-qr\.js/);
    assert.match(events, /id="event-checkin-qr-start"/);
    assert.match(events, /id="event-checkin-qr-stop"/);
    assert.match(events, /id="event-checkin-qr-reader"/);
    assert.match(qr, /formatsToSupport:\s*\[window\.Html5QrcodeSupportedFormats\.QR_CODE\]/);
    assert.doesNotMatch(qr, /formatsToSupport:[^\]]*(?:EAN_13|CODE_128|UPC_A|AZTEC)/);
});

test('QR payloads are limited to references accepted by the existing check-in service', () => {
    assert.match(qr, /BM-TKT-/);
    assert.match(qr, /BM-GUEST-TKT-/);
    assert.match(qr, /FREE_COUPON/);
    assert.match(qr, /function isAdmissionReference/);
    assert.match(qr, /data-bm-ticket-qr/);
    assert.match(events, /'BM-TKT-' \+ String\(registration\.id\)\.toUpperCase\(\)/);
    assert.match(events, /data-bm-ticket-qr=/);
    assert.doesNotMatch(events, /Barcode scanning is not provided in this view/);
    assert.doesNotMatch(qr, /attendee_name|attendee_email|phone|email/i);
});

test('authorised guest lookup renders official QR passes only for completed, issued and non-revoked orders', () => {
    const start = events.indexOf('function renderGuestEventTicketLookupCard(');
    const end = events.indexOf('async function handleEventCheckinLookup(', start);
    assert.ok(start >= 0 && end > start);
    const renderer = events.slice(start, end);
    assert.ok(events.includes("rpc('search_event_guest_ticket_passes'"));
    assert.ok(renderer.includes("paymentStatus === 'COMPLETED'"));
    assert.ok(renderer.includes("ticketStatus === 'ISSUED'"));
    assert.ok(renderer.includes('Boolean(guest?.ticket_issued_at)'));
    assert.ok(renderer.includes('!guest?.ticket_revoked_at'));
    assert.ok(renderer.includes('BM-GUEST-TKT-'));
    assert.ok(renderer.includes('data-bm-ticket-qr='));
    assert.ok(renderer.includes('Ticket revoked or payment reversed'));
    assert.ok(renderer.includes('ticket needs Finance review'));
    assert.ok(events.includes('window.BelieversMeetEventTicketQR?.render(lookupResults)'));
    assert.ok(events.includes('function printEventGuestTicket(index)'));
});

test('camera scanning requires an explicit click and fills the manual verification form without auto-check-in', () => {
    assert.match(qr, /event-checkin-qr-start[\s\S]*addEventListener\('click', startQrScanner\)/);
    assert.match(qr, /input\.value = reference/);
    assert.match(qr, /input\.dispatchEvent\(new Event\('input'/);
    assert.match(qr, /Review the reference, then select “Verify & Check In”/);
    assert.doesNotMatch(qr, /rpc\(|handleEventCheckin\(|form\.requestSubmit\(/);
    assert.match(events, /Verify & Check In/);
});

test('camera is stopped after accepted scan, on user request and when leaving the page', () => {
    assert.match(qr, /stopQrScanner\(\{ preserveStatus: true \}\)/);
    assert.match(qr, /event-checkin-qr-stop[\s\S]*addEventListener\('click'/);
    assert.match(qr, /addEventListener\('pagehide'/);
    assert.match(qr, /await current\.stop\(\)/);
});

test('Paid and Free admission tickets use individual ticket-only print targets', () => {
    assert.match(events, /function printEventTicketCard\(card\)/);
    assert.match(events, /function printEventPaidTicket\(index\)/);
    assert.match(events, /function printEventCoupon\(index\)/);
    assert.match(events, /body\.bm-print-coupon \.bm-ticket-coupon\.bm-print-target/);
    assert.match(events, /body\.bm-print-coupon \.bm-ticket-coupon:not\(\.bm-print-target\)/);
    assert.match(events, /#paid-ticket-result-container/);
    assert.match(events, /window\.BelieversMeetEventTicketQR\?\.render\(container\)/);
});
