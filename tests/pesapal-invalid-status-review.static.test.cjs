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

test('donation verifier and shared Pesapal IPN both preserve FAILED against a stale PENDING response', () => {
  const verify = read('api/pesapal-verify.js');
  const ipn = read('api/pesapal-ipn.js');

  for (const [label, source] of [['manual verifier', verify], ['shared IPN', ipn]]) {
    const statusDecision = source.indexOf('let nextStatus = verifiedStatus');
    const compare = source.indexOf(".eq('status', transaction.status)", statusDecision);
    assert.ok(statusDecision >= 0, label + ' must calculate the next payment state');
    assert.ok(compare > statusDecision, label + ' must retain its compare-and-set update');

    const decisionBlock = source.slice(statusDecision, compare);
    assert.match(
      decisionBlock,
      /transaction\.status === 'FAILED'[\s\S]*?verifiedStatus === 'PENDING'[\s\S]*?nextStatus = 'FAILED'/
    );
    assert.match(
      decisionBlock,
      /transaction\.status === 'COMPLETED'[\s\S]*?nextStatus = 'COMPLETED'/
    );
    assert.match(decisionBlock, /transaction\.status === 'REVERSED'[\s\S]*?nextStatus = 'REVERSED'/);
  }
});

test('a stale Pending IPN for a failed transaction does not reach fulfillment as Pending', () => {
  const ipn = read('api/pesapal-ipn.js');
  const statusDecision = ipn.indexOf('let nextStatus = verifiedStatus');
  const update = ipn.indexOf(".update({", statusDecision);
  const ticketFulfillment = ipn.indexOf("event_ticket_process_verified_transaction", update);

  assert.ok(statusDecision >= 0 && update > statusDecision);
  const decisionBlock = ipn.slice(statusDecision, update);
  assert.match(decisionBlock, /transaction\.status === 'FAILED'[\s\S]*?verifiedStatus === 'PENDING'[\s\S]*?nextStatus = 'FAILED'/);
  assert.ok(ticketFulfillment > update, 'event-ticket fulfillment must happen only after the guarded status update');
});

test('all Pesapal status-check routes preserve FAILED against stale PENDING provider replies', () => {
  const donationVerify = read('api/pesapal-verify.js');
  const sharedIpn = read('api/pesapal-ipn.js');
  const ticketVerify = read('api/pesapal-event-ticket-verify.js');

  const donationDecision = donationVerify.slice(
    donationVerify.indexOf('let nextStatus = verifiedStatus'),
    donationVerify.indexOf(".eq('status', transaction.status)")
  );
  const ipnDecision = sharedIpn.slice(
    sharedIpn.indexOf('let nextStatus = verifiedStatus'),
    sharedIpn.indexOf(".eq('status', transaction.status)")
  );
  const ticketUpdate = ticketVerify.indexOf(".update({ status: nextStatus");
  const ticketDecision = ticketVerify.slice(
    ticketVerify.indexOf('let nextStatus = providerStatus'),
    ticketUpdate
  );

  assert.ok(ticketUpdate > ticketVerify.indexOf('let nextStatus = providerStatus'));

  for (const [label, decision] of [
    ['donation verification', donationDecision],
    ['shared Pesapal IPN', ipnDecision],
    ['event-ticket verification', ticketDecision]
  ]) {
    assert.ok(decision.length > 0, label + ' must expose its state transition before the update');
    assert.match(
      decision,
      /transaction\.status === 'FAILED'[\s\S]*?(?:verifiedStatus|providerStatus) === 'PENDING'[\s\S]*?nextStatus = 'FAILED'/
    );
    assert.match(
      decision,
      /transaction\.status === 'COMPLETED'[\s\S]*?nextStatus = 'COMPLETED'/
    );
    assert.match(
      decision,
      /transaction\.status === 'REVERSED'[\s\S]*?nextStatus = 'REVERSED'/
    );
  }
});
