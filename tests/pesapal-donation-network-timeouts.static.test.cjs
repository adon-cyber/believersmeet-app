const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = (file) => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

function assertBoundedProviderFetch(source, label) {
  assert.match(source, /async function fetchPesapalResponseWithTimeout\(/, label);
  assert.match(source, /new AbortController\(\)/, label);
  assert.match(source, /signal: controller\.signal/, label);
  assert.match(source, /await response\.text\(\)/, label);
  assert.match(source, /finally\s*\{\s*clearTimeout\(timeoutId\)/, label);
  assert.match(source, /timeoutError\.code = 'PESAPAL_TIMEOUT'/, label);
  assert.equal((source.match(/await fetch\(/g) || []).length, 1,
    `${label}: only the timeout helper itself may call fetch directly`);
}

test('donation checkout bounds authentication, IPN lookup, IPN registration and order submission', () => {
  const source = read('api/pesapal-checkout.js');
  assertBoundedProviderFetch(source, 'donation checkout');

  assert.match(source, /'Pesapal authentication', 12000/);
  assert.match(source, /'Pesapal registered IPN list', 12000/);
  assert.match(source, /'Pesapal IPN registration', 15000/);
  assert.match(source, /'Pesapal donation order submission', 18000/);
});

test('a donation order timeout after the submission claim remains ambiguous and is not auto-retried', () => {
  const source = read('api/pesapal-checkout.js');
  const claim = source.indexOf("normalizedSubmissionClaim?.state !== 'SUBMITTING'");
  const submissionMarker = source.indexOf('orderSubmissionMayHaveReachedPesapal = true');
  const providerCall = source.indexOf("'Pesapal donation order submission', 18000");
  const catchStart = source.lastIndexOf('} catch (error) {');
  const catchBlock = source.slice(catchStart);

  assert.ok(claim >= 0 && submissionMarker > claim);
  assert.ok(providerCall > submissionMarker);
  assert.match(catchBlock, /p_ambiguous: orderSubmissionMayHaveReachedPesapal/);
  assert.match(catchBlock, /res\.status\(orderSubmissionMayHaveReachedPesapal \? 202 : 500\)/);
  assert.match(catchBlock, /retryable_before_submission: retryableBeforeSubmission/);
});

test('donation verification bounds authentication and status lookup before any local status update', () => {
  const source = read('api/pesapal-verify.js');
  assertBoundedProviderFetch(source, 'donation verification');

  assert.match(source, /'Pesapal authentication', 12000/);
  assert.match(source, /'Pesapal transaction status', 18000/);

  const providerCall = source.indexOf("'Pesapal transaction status', 18000");
  const statusUpdate = source.indexOf(".update({", providerCall);
  assert.ok(providerCall >= 0 && statusUpdate > providerCall,
    'provider status must be received before local transaction status is changed');
});

test('Pesapal merchant settings bounds authentication, IPN lookup and registration', () => {
  const source = read('api/pesapal-settings.js');
  assertBoundedProviderFetch(source, 'Pesapal merchant settings');

  assert.match(source, /'Pesapal authentication', 12000/);
  assert.match(source, /'Pesapal registered IPN list', 12000/);
  assert.match(source, /'Pesapal IPN registration', 15000/);
  assert.match(source, /error\?\.code === 'PESAPAL_TIMEOUT'/);
  assert.match(source, /ipn_list_timeout/);
  assert.match(source, /ipn_register_timeout/);
});
