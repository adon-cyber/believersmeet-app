const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const read = (file) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('event payment return page inline JavaScript parses', () => {
  const html = read('event-payment-success.html');
  const scripts = [...html.matchAll(/<script\b(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/gi)];
  assert.ok(scripts.length > 0);
  scripts.forEach((match, index) => {
    if (!match[1].trim()) return;
    assert.doesNotThrow(
      () => new vm.Script(match[1], { filename: 'event-payment-success-inline-' + (index + 1) + '.js' })
    );
  });
});

test('browser stops waiting after a bounded session and verification request', () => {
  const html = read('event-payment-success.html');
  assert.match(html, /CLIENT_VERIFY_TIMEOUT_MS = 42000/);
  assert.match(html, /SESSION_VERIFY_TIMEOUT_MS = 10000/);
  assert.match(html, /Promise\.race/);
  assert.match(html, /new AbortController\(\)/);
  assert.match(html, /controller\.abort\(\)/);
  assert.match(html, /window\.clearTimeout\(timeoutId\)/);
});

test('slow provider response is explained without claiming the payment failed', () => {
  const html = read('event-payment-success.html');
  assert.match(html, /Still checking with Pesapal/);
  assert.match(html, /Verification is taking longer than expected/);
  assert.match(html, /BelieversMeet has not confirmed a failure or issued a ticket/);
  assert.match(html, /Do not pay again/);
  assert.doesNotMatch(html, /timedOut[\s\S]{0,600}showStatus\(\s*'Payment failed'/);
});

test('retry action checks only the same existing payment and cannot submit a new checkout', () => {
  const html = read('event-payment-success.html');
  assert.match(html, /merchant_reference: merchantReference/);
  assert.match(html, /order_tracking_id: trackingId/);
  assert.match(html, /retryButton\.addEventListener\('click', verifyPayment\)/);
  assert.equal((html.match(/fetch\('\/api\/pesapal-event-ticket-verify'/g) || []).length, 1);
  assert.doesNotMatch(html, /pesapal-event-ticket-checkout|SubmitOrderRequest|event_ticket_create_order/);
});

test('verification API applies bounded timeouts to both Pesapal authentication and status response bodies', () => {
  const api = read('api/pesapal-event-ticket-verify.js');
  assert.match(api, /async function fetchPesapalJsonWithTimeout/);
  assert.match(api, /AbortController/);
  assert.match(api, /await response\.text\(\)/);
  assert.match(api, /finally\s*\{\s*clearTimeout\(timeoutId\)/);
  assert.match(api, /'Pesapal authentication', false, 12000/);
  assert.match(api, /'Pesapal transaction status', true, 18000/);
});

test('provider timeout returns retryable 503 without updating payment state or issuing a ticket', () => {
  const api = read('api/pesapal-event-ticket-verify.js');
  const timeoutBranch = api.indexOf("const providerTimedOut = error?.code === 'PESAPAL_TIMEOUT'");
  assert.ok(timeoutBranch >= 0);
  const branch = api.slice(timeoutBranch);
  assert.match(branch, /res\.status\(providerTimedOut \? 503/);
  assert.match(branch, /retryable: providerTimedOut/);
  assert.match(branch, /payment_state_unchanged: providerTimedOut/);
  assert.match(branch, /BelieversMeet has not changed the payment status or issued a ticket/);
  assert.match(branch, /Do not submit another payment/);
});

test('a timed-out Pesapal response happens before any transaction update or fulfillment call', () => {
  const api = read('api/pesapal-event-ticket-verify.js');
  const timeoutHelper = api.indexOf('async function fetchPesapalJsonWithTimeout');
  const timeoutThrow = api.indexOf("timeoutError.code = 'PESAPAL_TIMEOUT'");
  const statusRequest = api.indexOf("const statusData = await fetchPesapalJsonWithTimeout(statusUrl.toString()");
  const transactionUpdate = api.indexOf(".update({ status: nextStatus");
  const fulfillment = api.indexOf("accountAndFulfill(admin, transaction.id, nextStatus)");

  assert.ok(timeoutHelper >= 0);
  assert.ok(timeoutThrow > timeoutHelper, 'provider timeout must throw before returning a response');
  assert.ok(statusRequest > timeoutThrow, 'status response must be obtained through the bounded helper');
  assert.ok(transactionUpdate > statusRequest, 'transaction update must happen only after a provider response');
  assert.ok(fulfillment > statusRequest, 'ticket fulfilment must happen only after a provider response');
});


test('event-ticket verification uses a conditional status update before accounting and fulfillment', () => {
  const api = read('api/pesapal-event-ticket-verify.js');
  const updateStart = api.indexOf('let transactionUpdate = admin');
  const updateEnd = api.indexOf('let fulfillment = null', updateStart);
  assert.ok(updateStart >= 0 && updateEnd > updateStart);
  const updateBlock = api.slice(updateStart, updateEnd);
  assert.match(updateBlock, /\.eq\('id', transaction\.id\)\s*\.eq\('status', transaction\.status\)/);
  assert.match(updateBlock, /transaction\.pesapal_tracking_id\s*\?\s*transactionUpdate\.eq\('pesapal_tracking_id', trackingId\)/);
  assert.match(updateBlock, /transactionUpdate\.is\('pesapal_tracking_id', null\)/);
  assert.match(updateBlock, /transactionUpdate[\s\S]*?\.select\('id'\)\s*\.maybeSingle\(\)/);
  assert.match(updateBlock, /if \(updateError\)[\s\S]*res\.status\(503\)[\s\S]*retryable: true/);
  assert.match(updateBlock, /if \(!updatedTransaction\)[\s\S]*res\.status\(409\)[\s\S]*retryable: true/);
  assert.match(updateBlock, /do not submit another payment/i);
  assert.ok(api.indexOf('accountAndFulfill(admin, transaction.id, nextStatus)') > updateEnd);
});
