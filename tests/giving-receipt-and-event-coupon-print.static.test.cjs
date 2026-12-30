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

test('event admission pass print action targets one selected official pass and cleans up', () => {
    const events = read('events.html');
    assert.ok(events.includes('function printEventCoupon(index)'));
    assert.ok(events.includes("couponCard"));
    assert.ok(events.includes("paidTicketCard"));
    assert.ok(events.includes("guestTicketCard"));
    assert.ok(events.includes("classList.add('bm-print-target')"));
    assert.ok(events.includes("classList.add('bm-print-coupon')"));
    assert.ok(events.includes("addEventListener('afterprint'"));
    assert.ok(events.includes('onclick="printEventCoupon('));
    assert.ok(events.includes('body.bm-print-coupon .bm-ticket-coupon.bm-print-target'));
    assert.ok(events.includes('body.bm-print-coupon .bm-ticket-coupon:not(.bm-print-target)'));
    assert.ok(events.includes('@page { size: A4 portrait; margin: 12mm; }'));
});

test('Free coupons, paid member tickets and approved guest tickets share the same verified QR pass renderer', () => {
    const events = read('events.html');
    const couponStart = events.indexOf('async function renderCouponCards(regList)');
    const couponEnd = events.indexOf('function escapeHtml(value)', couponStart);
    const renderer = events.slice(couponStart, couponEnd);
    assert.ok(couponStart >= 0 && couponEnd > couponStart);
    assert.ok(renderer.includes('buildVerifiedAdmissionPassMarkup'));
    assert.ok(renderer.includes("reference: couponCode"));
    assert.ok(renderer.includes('admissionType: \'Free admission coupon\''));

    const builderStart = events.indexOf('function buildVerifiedAdmissionPassMarkup(options = {})');
    const builderEnd = events.indexOf('function printEventCoupon(index)', builderStart);
    const builder = events.slice(builderStart, builderEnd);
    assert.ok(builder.includes('safeCouponLogoUrl(evt.church_logo_url'));
    assert.ok(builder.includes('churchMark'));
    assert.ok(builder.includes('VERIFIED ENTRY PASS'));
    assert.ok(builder.includes('UNIQUE ADMISSION REFERENCE'));
    assert.ok(builder.includes('data-event-ticket-qr'));

    const paidStart = events.indexOf('async function loadUserPaidTickets()');
    const paidEnd = events.indexOf('async function searchCoupon()', paidStart);
    const paidLoader = events.slice(paidStart, paidEnd);
    assert.ok(paidLoader.includes("reference: admissionReference"));
    assert.ok(paidLoader.includes("'BM-TKT-' + String(registration.id).toUpperCase()"));
    assert.ok(paidLoader.includes('ticketStatus === \'ISSUED\''));
    assert.ok(paidLoader.includes('ticket_issued_at'));
    assert.ok(paidLoader.includes('!order.ticket_revoked_at'));

    assert.ok(events.includes("admissionType: 'Approved guest paid ticket'"));
    assert.ok(events.includes("order?.ticket_status === 'ISSUED'"));
    assert.ok(events.includes('BM-GUEST-TKT-'));
    assert.ok(events.includes("correctLevel: window.QRCode.CorrectLevel.M"));
    assert.ok(events.includes("lineColor: '#111827'"));
    assert.ok(events.includes("background: '#ffffff'"));
});
