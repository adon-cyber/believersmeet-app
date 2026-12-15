const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = (file) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('Pesapal FAILED and INVALID remain distinct provider statuses', () => {
  const verify = read('api/pesapal-event-ticket-verify.js');
  const ipn = read('api/pesapal-ipn.js');

  assert.match(verify, /if \(status === 'FAILED'\) return 'FAILED'/);
  assert.doesNotMatch(verify, /status === 'FAILED' \|\| status === 'INVALID'/);
  assert.match(ipn, /if \(status === 'FAILED'\) return 'FAILED'/);
  assert.doesNotMatch(ipn, /status === 'FAILED' \|\| status === 'INVALID'/);
});

test('a missing provider status code is not coerced to INVALID code zero', () => {
  const verify = read('api/pesapal-event-ticket-verify.js');
  const ipn = read('api/pesapal-ipn.js');

  assert.match(verify, /statusData\.status_code !== null/);
  assert.match(verify, /statusData\.status_code !== undefined/);
  assert.match(verify, /hasProviderStatusCode && providerStatusCode === 0/);
  assert.match(ipn, /payment\.status_code !== null/);
  assert.match(ipn, /payment\.status_code !== undefined/);
  assert.match(ipn, /hasProviderStatusCode && providerStatusCode === 0/);
});

test('status verification does not update a payment or ticket when Pesapal returns INVALID', () => {
  const source = read('api/pesapal-event-ticket-verify.js');
  const invalid = source.indexOf("providerDescription === 'INVALID' || (hasProviderStatusCode && providerStatusCode === 0)");
  const statusUpdate = source.indexOf(".update({ status: nextStatus", invalid);

  assert.ok(invalid >= 0, 'provider INVALID must be handled explicitly');
  assert.ok(statusUpdate > invalid, 'INVALID must be handled before any terminal transaction update');

  const branch = source.slice(invalid, statusUpdate);
  assert.match(branch, /payment_review_required: true/);
  assert.match(branch, /provider_status: 'INVALID'/);
  assert.match(branch, /status: transaction\.status/);
  assert.match(branch, /Do not pay again/);
  assert.match(branch, /providerStatusCode/);
});

test('Pesapal INVALID IPN does not reach transaction status update or ticket fulfillment', () => {
  const source = read('api/pesapal-ipn.js');
  const invalid = source.indexOf("providerDescription === 'INVALID' || (hasProviderStatusCode && providerStatusCode === 0)");
  const verifiedStatus = source.indexOf('const verifiedStatus = mapPaymentStatus', invalid);
  const transactionUpdate = source.indexOf(".update({", invalid);

  assert.ok(invalid >= 0, 'IPN must identify INVALID explicitly');
  assert.ok(verifiedStatus > invalid, 'INVALID must be rejected before normal status mapping');
  assert.ok(transactionUpdate > invalid, 'INVALID branch must run before the normal transaction update');
  const branch = source.slice(invalid, verifiedStatus);
  assert.match(branch, /No payment failure or ticket decision was recorded/);
  assert.match(branch, /providerStatusCode/);
});

test('member payment page shows provider review instead of falsely stating payment failed', () => {
  const source = read('event-payment-success.html');
  const review = source.indexOf('result.payment_review_required === true');
  const failed = source.indexOf("paymentStatus === 'FAILED'");

  assert.ok(review >= 0);
  assert.ok(failed > review);
  const branch = source.slice(review, failed);
  assert.match(branch, /Payment needs Pesapal review/);
  assert.match(branch, /result\.provider_status === 'INVALID'/);
  assert.match(branch, /Do not pay again/);
});

test('Pesapal Pending Payment remains pending and is not confused with INVALID or FAILED', () => {
  const verify = read('api/pesapal-event-ticket-verify.js');
  const ipn = read('api/pesapal-ipn.js');

  assert.match(verify, /status === '500' && message\.toLowerCase\(\) === 'pending payment'/);
  assert.match(verify, /statusData\.__pesapalPendingPayment === true/);
  assert.match(ipn, /providerStatus === '500' && providerMessage\.toLowerCase\(\) === 'pending payment'/);
  assert.match(ipn, /payment\.__pesapalPendingPayment === true/);
});

test('provider diagnostic logs capture only the status, code and reference suffix', () => {
  const verify = read('api/pesapal-event-ticket-verify.js');
  const ipn = read('api/pesapal-ipn.js');

  assert.match(verify, /referenceSuffix: String\(merchantReference\)\.slice\(-8\)/);
  assert.match(verify, /providerStatusCode/);
  assert.match(ipn, /referenceSuffix: String\(merchantReference\)\.slice\(-8\)/);
  assert.match(ipn, /providerStatusCode/);
  assert.doesNotMatch(verify, /console\.(?:info|warn|error)\([^)]*(?:card_number|cvv|consumer_secret)/i);
  assert.doesNotMatch(ipn, /console\.(?:info|warn|error)\([^)]*(?:card_number|cvv|consumer_secret)/i);
});


test('Giving History treats Pesapal INVALID as provider review and warns donors not to pay again', () => {
  const history = read('giving-history.html');
  const review = history.indexOf("result.payment_review_required === true");
  const ordinaryFailure = history.indexOf("if (!response.ok || result.success !== true || result.verified !== true)");
  assert.ok(review >= 0 && ordinaryFailure > review);
  const branch = history.slice(review, ordinaryFailure);
  assert.match(branch, /result\\.provider_status === 'INVALID'/);
  assert.match(branch, /Do not pay again/);
  assert.match(branch, /showNotice\\([\\s\\S]*?'warning'/);
  assert.match(branch, /await loadHistory\\(\\)/);
});
