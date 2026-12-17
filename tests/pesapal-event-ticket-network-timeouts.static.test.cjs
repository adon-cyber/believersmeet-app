const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = (file) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('shared Pesapal IPN bounds both authentication and transaction-status network requests', () => {
  const source = read('api/pesapal-ipn.js');

  assert.match(source, /async function fetchPesapalResponseWithTimeout\(/);
  assert.match(source, /new AbortController\(\)/);
  assert.match(source, /signal: controller\.signal/);
  assert.match(source, /await response\.text\(\)/);
  assert.match(source, /timeoutError\.code = 'PESAPAL_TIMEOUT'/);
  assert.match(source, /'Pesapal authentication',[\s\S]{0,80}12000/);
  assert.match(source, /'Pesapal transaction verification', 18000/);
  assert.equal((source.match(/await fetch\(/g) || []).length, 1,
    'only the timeout helper itself should call fetch directly');
});

test('IPN provider timeout reaches the retryable HTTP 500 acknowledgement path before payment mutation', () => {
  const source = read('api/pesapal-ipn.js');
  const providerStatus = source.indexOf('const payment = await readJson(');
  const update = source.indexOf('.update({', providerStatus);
  const pendingBranch = source.indexOf('payment.__pesapalPendingPayment === true', providerStatus);
  const catchStatus = source.lastIndexOf('return res.status(500).json');

  assert.ok(providerStatus >= 0);
  assert.ok(update > providerStatus);
  assert.ok(pendingBranch > providerStatus && pendingBranch < update);
  assert.ok(catchStatus > update);
  assert.match(source, /A 500 acknowledgement allows Pesapal to retry the notification/);
});

test('ticket checkout bounds Pesapal authentication, IPN lookup, IPN registration and order submission', () => {
  const source = read('api/pesapal-event-ticket-checkout.js');

  assert.match(source, /'Pesapal authentication', 12000/);
  assert.match(source, /'Pesapal registered IPN list', 12000/);
  assert.match(source, /'Pesapal IPN registration', 15000/);
  assert.match(source, /'Pesapal event-ticket order submission', 18000/);
  assert.match(source, /async function fetchPesapalResponseWithTimeout\(/);
  assert.match(source, /await response\.text\(\)/);
  assert.equal((source.match(/await fetch\(/g) || []).length, 1,
    'only the timeout helper itself should call fetch directly');
});

test('ticket checkout records the single-submission claim before calling Pesapal', () => {
  const source = read('api/pesapal-event-ticket-checkout.js');
  const claim = source.indexOf(".update({ pesapal_submission_started_at: new Date().toISOString() })");
  const submit = source.indexOf("'Pesapal event-ticket order submission', 18000");

  assert.ok(claim >= 0);
  assert.ok(submit > claim);
  assert.match(source, /\.is\('pesapal_submission_started_at', null\)/);
});

test('timeout before submission is retryable but timeout after submission is treated as ambiguous and blocked', () => {
  const source = read('api/pesapal-event-ticket-checkout.js');
  const catchStart = source.lastIndexOf("} catch (error) {");
  const catchBlock = source.slice(catchStart);

  assert.match(catchBlock, /const providerTimedOut = error\?\.code === 'PESAPAL_TIMEOUT'/);
  assert.match(catchBlock, /checkout_submission_started: submissionStarted/);
  assert.match(catchBlock, /contact_finance: providerTimedOut && submissionStarted/);
  assert.match(catchBlock, /retryable: providerTimedOut && !submissionStarted/);
  assert.match(catchBlock, /Do not submit again or pay again/);
  assert.match(catchBlock, /It may have received the request/);

  const events = read('events.html');
  assert.match(events, /result\?\.contact_finance === true \|\| result\?\.checkout_submission_started === true/);
  assert.match(events, /Do not make another payment/);
  assert.match(events, /submit\.disabled = true/);
});
