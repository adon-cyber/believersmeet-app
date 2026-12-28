const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('Admin donation receipt resolves the church from the transaction church_id', () => {
    const admin = read('admin.html');
    const loaderStart = admin.indexOf('async function loadFinanceTransactions()');
    const loaderEnd = admin.indexOf('function formatReceiptAmount', loaderStart);
    assert.ok(loaderStart >= 0 && loaderEnd > loaderStart);
    const loader = admin.slice(loaderStart, loaderEnd);

    assert.ok(loader.includes(".from('transactions')"));
    assert.ok(loader.includes("select('id, church_id,"));
    assert.ok(loader.includes(".from('churches')"));
    assert.ok(loader.includes(".select('id, name, logo_url')"));
    assert.ok(loader.includes(".in('id', transactionChurchIds)"));
    assert.ok(loader.includes('receivingChurchesById'));
    assert.ok(loader.includes('receiving_church_logo_url: receivingChurch.logo_url'));
    assert.ok(loader.includes('receiving_church_name:'));

    const receiptStart = admin.indexOf('function populateAndShowReceipt(tx)');
    const receiptEnd = admin.indexOf('function closeGivingReceipt()', receiptStart);
    assert.ok(receiptStart >= 0 && receiptEnd > receiptStart);
    const receipt = admin.slice(receiptStart, receiptEnd);

    assert.ok(admin.includes('Receiving church</dt><dd id="receipt-org"'));
    assert.ok(receipt.includes('const transactionChurchId = String(tx.church_id'));
    assert.ok(receipt.includes('tx.receiving_church_name'));
    assert.ok(receipt.includes('window._financeReceivingChurchesById'));
    assert.ok(receipt.includes('Receiving church name unavailable'));
    assert.ok(!receipt.includes('admin-church-name'));
    assert.ok(!receipt.includes('Assigned Church'));
    assert.ok(!receipt.includes('BelieversMeet Church'));
    assert.ok(receipt.includes('receiving church ID'));
});

test('receipt rendering preserves the transaction payment status and performs no database mutation', () => {
    const admin = read('admin.html');
    const start = admin.indexOf('function populateAndShowReceipt(tx)');
    const end = admin.indexOf('function closeGivingReceipt()', start);
    const receipt = admin.slice(start, end);

    assert.ok(receipt.includes("const rawStatus = String(tx.status"));
    assert.ok(receipt.includes("'COMPLETED', 'SUCCESS', 'PAID'"));
    assert.ok(receipt.includes('transaction record only'));
    assert.ok(!receipt.includes('window.sbClient.from'));
    assert.ok(!receipt.includes('.update('));
});

test('Giving History receipts resolve the church linked to the donation transaction', () => {
    const history = read('giving-history.html');
    const loaderStart = history.indexOf('async function loadHistory()');
    const loaderEnd = history.indexOf('function checkPaymentStatus(', loaderStart);
    assert.ok(loaderStart >= 0 && loaderEnd > loaderStart);
    const loader = history.slice(loaderStart, loaderEnd);

    assert.ok(loader.includes("select('id, church_id, amount"));
    assert.ok(loader.includes(".from('church_directory')"));
    assert.ok(loader.includes(".select('id, name, logo_url')"));
    assert.ok(loader.includes(".in('id', receivingChurchIds)"));
    assert.ok(history.includes('Receiving church</dt>'));
    assert.ok(history.includes('state.receivingChurchesById[receivingChurchId]'));
    assert.ok(history.includes('Receiving church name unavailable'));
    const openStart = history.indexOf('function openGivingReceipt');
    const closeStart = history.indexOf('function closeGivingReceipt', openStart);
    const openFunction = history.slice(openStart, closeStart);
    assert.ok(!openFunction.includes('Assigned Church'));
    assert.ok(!openFunction.includes('admin-church-name'));
});

test('event coupon print action targets a single selected coupon and cleans up after printing', () => {
    const events = read('events.html');

    assert.ok(events.includes('function printEventCoupon(index)'));
    assert.ok(events.includes('document.getElementById(`couponCard-'));
    assert.ok(events.includes("classList.add('bm-print-target')"));
    assert.ok(events.includes("classList.add('bm-print-coupon')"));
    assert.ok(events.includes("addEventListener('afterprint'"));
    assert.ok(events.includes('onclick="printEventCoupon('));
    assert.ok(events.includes('body.bm-print-coupon .bm-ticket-coupon.bm-print-target'));
    assert.ok(events.includes('body.bm-print-coupon .bm-ticket-coupon:not(.bm-print-target)'));
    assert.ok(events.includes('@page { size: A5 portrait; margin: 5mm; }'));
    assert.ok(events.includes('body.bm-print-coupon > *:not(.bm-print-target)'));
    assert.ok(events.includes('async function printEventTicketCard'));
});

test('printed coupon uses BelieversMeet branding and only real event and admission details', () => {
    const events = read('events.html');
    const start = events.indexOf('async function renderCouponCards(regList)');
    const end = events.indexOf('function escapeHtml(value)', start);
    assert.ok(start >= 0 && end > start);
    const renderer = events.slice(start, end);

    for (const field of [
        'safeCouponLogoUrl(evt.church_logo_url)',
        'churchMark',
        'OFFICIAL CHURCH EVENT',
        'const hasFreeCoupon = isFree && couponCode.length > 0',
        'OFFICIAL ENTRY PASS',
        'REGISTRATION ONLY',
        'UNIQUE ADMISSION COUPON',
        'couponCode',
        'attendeeName',
        'attendeeEmail',
        'eventDate',
        'venue',
        'This document is not valid for event entry',
        'Present this exact code to the event check-in team'
    ]) {
        assert.ok(renderer.includes(field), 'coupon renderer must include ' + field);
    }

    assert.ok(!renderer.includes('images/BELIEVERS.LOGO.png'));
    assert.ok(!renderer.includes('<strong>BelieversMeet</strong>'));
    assert.ok(renderer.includes('Attendee name not recorded'));
    assert.ok(renderer.includes('Attendee email not recorded'));
    assert.ok(renderer.includes('Venue to be confirmed'));
    assert.ok(!renderer.includes('CPN-SINGING-001'));
    assert.ok(!renderer.includes('Kasango Adonia'));
    assert.ok(!renderer.includes('Jinja Main Hall'));
    assert.ok(!renderer.includes('<canvas'));
    assert.ok(!renderer.includes('<svg'));
});
