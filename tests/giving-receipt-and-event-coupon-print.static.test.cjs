const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('Donation receipt identifies the church from the transaction church_id, not the admin assignment label', () => {
    const admin = read('admin.html');
    const start = admin.indexOf('async function loadFinanceTransactions()');
    const end = admin.indexOf('function formatReceiptAmount', start);
    assert.ok(start >= 0 && end > start, 'finance transaction loader and receipt helpers must exist');
    const loader = admin.slice(start, end);

    assert.match(loader, /\.from\('transactions'\)/);
    assert.match(loader, /select\('id, church_id,/);
    assert.match(loader, /\.from\('churches'\)/);
    assert.match(loader, /\.select\('id, name'\)/);
    assert.match(loader, /\.in\('id', transactionChurchIds\)/);
    assert.match(loader, /receivingChurchesById/);
    assert.match(loader, /receiving_church_name:/);

    const receiptStart = admin.indexOf('function populateAndShowReceipt(tx)');
    const receiptEnd = admin.indexOf('function closeGivingReceipt()', receiptStart);
    assert.ok(receiptStart >= 0 && receiptEnd > receiptStart);
    const receipt = admin.slice(receiptStart, receiptEnd);

    assert.match(admin, /Receiving church<\/dt><dd id="receipt-org"/);
    assert.match(receipt, /const transactionChurchId = String\(tx\.church_id/);
    assert.match(receipt, /tx\.receiving_church_name/);
    assert.match(receipt, /window\._financeReceivingChurchesById/);
    assert.match(receipt, /Receiving church name unavailable/);
    assert.doesNotMatch(receipt, /window\\.sbClient\\.from|\\.update\\(/i);
    assert.match(receipt, /receiving church ID/);
});

test('receipt does not change payment status or call a payment action when rendered', () => {
    const admin = read('admin.html');
    const start = admin.indexOf('function populateAndShowReceipt(tx)');
    const end = admin.indexOf('function closeGivingReceipt()', start);
    const receipt = admin.slice(start, end);

    assert.match(receipt, /const rawStatus = String\(tx\.status/);
    assert.match(receipt, /COMPLETED.*SUCCESS.*PAID/);
    assert.match(receipt, /transaction record only/);
    assert.doesNotMatch(receipt, /pesapal|checkout|payment.*submit|\.update\(/i);
});

test('event coupon print action marks exactly one real coupon for printing', () => {
    const events = read('events.html');

    assert.match(events, /function printEventCoupon\(index\)/);
    assert.match(events, /getElementById\(\x60couponCard-\$\{index\}\x60\)/);
    assert.match(events, /classList\.add\('bm-print-target'\)/);
    assert.match(events, /classList\.add\('bm-print-coupon'\)/);
    assert.match(events, /addEventListener\('afterprint'/);
    assert.match(events, /onclick="printEventCoupon\(\$\{index\}\)"/);
    assert.match(events, /body\.bm-print-coupon \.bm-ticket-coupon:not\(\.bm-print-target\)\s*\{\s*display: none !important/);
    assert.match(events, /@page \{ size: A4 portrait; margin: 12mm; \}/);
});

test('coupon card uses BelieversMeet branding and distinguishes issued passes from confirmations', () => {
    const events = read('events.html');
    const start = events.indexOf('async function renderCouponCards(regList)');
    const end = events.indexOf('function escapeHtml(value)', start);
    const renderer = events.slice(start, end);

    assert.match(renderer, /images\/BELIEVERS\.LOGO\.png/);
    assert.match(renderer, /const hasFreeCoupon = isFree && couponCode\.length > 0/);
    assert.match(renderer, /OFFICIAL ENTRY PASS/);
    assert.match(renderer, /REGISTRATION ONLY/);
    assert.match(renderer, /UNIQUE ADMISSION COUPON/);
    assert.match(renderer, /couponCode/);
    assert.match(renderer, /attendeeName/);
    assert.match(renderer, /attendeeEmail/);
    assert.match(renderer, /eventDate/);
    assert.match(renderer, /venue/);
    assert.match(renderer, /This document is not valid for event entry/);
    assert.doesNotMatch(renderer, /CPN-SINGING-001|Kasango Adonia|Jinja Main Hall/);
});

test('all Events inline scripts remain syntactically valid after adding the print helper', () => {
    const html = read('events.html');
    const scripts = [...html.matchAll(/<script\b(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/gi)];
    assert.ok(scripts.length > 0);
    scripts.forEach((match, index) => {
        if (!match[1].trim()) return;
        assert.doesNotThrow(
            () => new vm.Script(match[1], { filename: 'coupon-inline-' + (index + 1) + '.js' })
        );
    });
});

test('Giving History receipts resolve the church linked to the donation transaction', () => {
    const history = read('giving-history.html');
    const loaderStart = history.indexOf('async function loadHistory()');
    const loaderEnd = history.indexOf('function checkPaymentStatus(', loaderStart);
    assert.ok(loaderStart >= 0 && loaderEnd > loaderStart);
    const loader = history.slice(loaderStart, loaderEnd);

    assert.match(loader, /select\('id, church_id, amount/);
    assert.match(loader, /\.from\('church_directory'\)/);
    assert.match(loader, /\.select\('id, name'\)/);
    assert.match(loader, /\.in\('id', receivingChurchIds\)/);
    assert.match(history, /Receiving church<\/dt>/);
    assert.match(history, /state\.receivingChurchesById\[receivingChurchId\]/);
    assert.match(history, /Receiving church name unavailable/);
    assert.doesNotMatch(history.slice(history.indexOf('function openGivingReceipt'), history.indexOf('function closeGivingReceipt')), /Assigned Church|admin-church-name/);
});
