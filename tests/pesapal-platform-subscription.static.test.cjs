const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8')
  .replace(/^\uFEFF/, '').replace(/\r\n/g, '\n');

const migration = read('supabase/migrations/20261218150000_multi_gateway_payment_qr_foundation.sql');
const pesapal = read('lib/pesapal-platform-payment.js');

test('platform Pesapal credentials are independent from church donation merchant credentials', () => {
  assert.match(pesapal, /PESAPAL_PLATFORM_CONSUMER_KEY/);
  assert.match(pesapal, /PESAPAL_PLATFORM_CONSUMER_SECRET/);
  assert.match(pesapal, /PESAPAL_PLATFORM_IPN_ID/);
  assert.match(pesapal, /PESAPAL_PLATFORM_IPN_URL/);
  assert.match(pesapal, /PESAPAL_PLATFORM_CALLBACK_URL/);
  assert.match(pesapal, /PESAPAL_PLATFORM_ENV/);
  assert.match(pesapal, /Development and Preview deployments are restricted[\s\S]{0,50}Sandbox/);
  assert.doesNotMatch(pesapal, /from\('churches'\)|pesapal_consumer_secret/);
});

test('gateway reservation permits Pesapal subscription only and retains Flutterwave donation references', () => {
  assert.match(migration, /gateway_payment_attempts_provider_check[\s\S]{0,100}provider IN \('flutterwave', 'pesapal', 'mcashpay'\)/);
  assert.match(migration, /IF p_provider NOT IN \('flutterwave', 'pesapal'\)/);
  assert.match(migration, /p_purpose = 'donation' AND p_provider <> 'flutterwave'/);
  assert.match(migration, /WHEN p_provider = 'pesapal' THEN 'BM-PES-SUB-'/);
  assert.match(migration, /INSERT INTO public\.church_payments[\s\S]{0,500}p_provider/);
});

test('Pesapal subscription checkout authenticates Church Admin and reserves through the shared invoice guard', () => {
  const checkout = read('lib/payment-api-handlers/pesapal-subscription-checkout.js');
  assert.match(checkout, /getPlatformPesapalCredentials/);
  assert.match(checkout, /admin\.auth\.getUser\(token\)/);
  assert.match(checkout, /\['admin', 'church_admin'\]/);
  assert.match(checkout, /p_provider: 'pesapal'/);
  assert.match(checkout, /p_purpose: 'subscription'/);
  assert.match(checkout, /create_my_subscription_invoice/);
  assert.match(checkout, /create_gateway_payment_attempt/);
  assert.match(checkout, /pesapal_submission_state: 'submitting'/);
  assert.match(checkout, /pesapal_submission_state: 'ambiguous'/);
  assert.match(checkout, /eq\('updated_at', attempt\.updated_at\)/);
  assert.doesNotMatch(checkout, /churches[\s\S]{0,200}pesapal_consumer_secret/);
});

test('Pesapal order adapter uses the platform account, a same-origin callback/IPN contract and parent-window iframe return', () => {
  assert.match(pesapal, /SubmitOrderRequest/);
  assert.match(pesapal, /redirect_mode: 'PARENT_WINDOW'/);
  assert.match(pesapal, /notification_id: credentials\.ipnId/);
  assert.match(pesapal, /PESAPAL_PLATFORM_IPN_URL/);
  assert.match(pesapal, /PESAPAL_PLATFORM_CALLBACK_URL/);
  assert.match(pesapal, /ipnUrl\.origin !== callbackUrl\.origin/);
  assert.match(pesapal, /redirect\.hostname === 'pesapal\.com'/);
});

test('callback and IPN always re-query Pesapal and validate tracking ID, reference, amount and currency', () => {
  const verify = read('lib/payment-api-handlers/pesapal-subscription-verify.js');
  const ipn = read('lib/payment-api-handlers/pesapal-subscription-ipn.js');
  assert.match(verify, /verifyAndApplyPlatformPesapalSubscription/);
  assert.match(verify, /getSupabaseUserContext/);
  assert.match(verify, /Authorization/);
  assert.ok(verify.includes('const match = /^Bearer\\s+(.+)$/i.exec'), 'the verify endpoint must parse a standard Bearer token');
  assert.match(verify, /profile\.church_id/);
  assert.match(verify, /attempt\.provider_transaction_id/);
  assert.match(verify, /BM-PES-SUB-/);
  assert.match(ipn, /OrderNotificationType/);
  assert.match(ipn, /IPNCHANGE/);
  assert.match(ipn, /verifyAndApplyPlatformPesapalSubscription/);
  assert.match(ipn, /res\.status\(500\)/);
  assert.match(ipn, /ack\(notificationType, trackingId, reference, 500\)/);
  assert.match(pesapal, /GetTransactionStatus/);
  assert.match(pesapal, /returnedCurrency/);
  assert.match(pesapal, /expectedAmount/);
  assert.match(pesapal, /attempt\.provider_transaction_id/);
  assert.match(pesapal, /settlePesapalSubscription/);
  assert.match(pesapal, /const previouslyCompleted = String\(attempt\.status/);
  assert.doesNotMatch(pesapal, /if \(attempt\.status === 'completed'\) \{\s*return/);
  assert.match(pesapal, /provider_status_check_pending/);
  assert.match(pesapal, /FAILED_AFTER_COMPLETION_REVIEW/);
  assert.match(pesapal, /REVERSED_REVIEW/);
  assert.match(pesapal, /original completed state is preserved/);
});


test('replayed provider callbacks cannot roll a church back to an older paid subscription period', () => {
  const pesapalStart = pesapal.indexOf('async function settlePesapalSubscription');
  const pesapalEnd = pesapal.indexOf('export async function verifyAndApplyPlatformPesapalSubscription');
  const pesapalSettlement = pesapal.slice(pesapalStart, pesapalEnd);
  const flutterwave = read('lib/flutterwave-payment.js');
  const flutterwaveStart = flutterwave.indexOf('async function settleSubscriptionInvoice');
  const flutterwaveEnd = flutterwave.indexOf('export async function verifyAndApplyFlutterwaveAttempt');
  const flutterwaveSettlement = flutterwave.slice(flutterwaveStart, flutterwaveEnd);
  for (const settlement of [pesapalSettlement, flutterwaveSettlement]) {
    assert.ok(settlement.includes('current_period_end.is.null,current_period_end.lte.${invoice.billing_period_end}'));
    assert.ok(settlement.includes("Date.parse(String(currentSubscription?.current_period_end || ''))"));
    assert.match(settlement, /A later paid invoice already advanced the subscription/);
  }
});

test('platform Pesapal IPN setup is Preview-only and Super Admin protected', () => {
  const setup = read('lib/payment-api-handlers/pesapal-platform-ipn-setup.js');
  assert.match(setup, /VERCEL_ENV[\s\S]{0,100}production/);
  assert.match(setup, /is_super_admin/);
  assert.match(setup, /ensurePlatformPesapalIpn/);
  assert.match(setup, /PESAPAL_PLATFORM_IPN_ID/);
  assert.doesNotMatch(setup, /PESAPAL_PLATFORM_CONSUMER_SECRET.*json/);
});

test('subscription page offers only configured providers and opens Pesapal in an embedded iframe', () => {
  const page = read('subscription.html');
  const options = read('lib/payment-api-handlers/subscription-payment-options.js');
  assert.match(options, /getPlatformFlutterwaveCredentials/);
  assert.match(options, /getPlatformPesapalCredentials/);
  assert.match(page, /data-payment-provider="flutterwave"/);
  assert.match(page, /data-payment-provider="pesapal"/);
  assert.match(page, /api\/subscription-payment-options/);
  assert.match(page, /api\/pesapal-subscription-checkout/);
  assert.match(page, /api\/pesapal-subscription-verify/);
  assert.match(page, /reconcilePesapalReference/);
  assert.match(page, /verifySavedPesapalAttempt/);
  assert.match(page, /order_tracking_id: data\.order_tracking_id/);
  assert.match(page, /Authorization: 'Bearer ' \+ token/);
  assert.match(page, /pesapal-subscription-frame/);
  assert.match(page, /openPesapalSubscriptionModal/);
  assert.match(page, /payment_review_required/);
  const failedFlutterwaveBranch = page.slice(
    page.indexOf("} else if (result.status === 'FAILED')"),
    page.indexOf("} else {", page.indexOf("} else if (result.status === 'FAILED')"))
  );
  assert.ok(failedFlutterwaveBranch.includes("localStorage.removeItem('bm:subscription-checkout:' + currentProfile.church_id + ':flutterwave')"));
  const pesapalVerifyBranch = page.slice(
    page.indexOf("async function reconcilePesapalReference"),
    page.indexOf("async function verifyPesapalReturn")
  );
  assert.ok(pesapalVerifyBranch.includes("result.status === 'CANCELLED' && result.verified === false"));
  assert.ok(pesapalVerifyBranch.includes("localStorage.removeItem(storageKey)"));

  const pesapalCheckoutBranch = page.slice(
    page.indexOf("if (provider === 'pesapal') {"),
    page.indexOf("if (typeof window.FlutterwaveCheckout !== 'function')")
  );
  const pesapalPreparationFailure = pesapalCheckoutBranch.slice(
    pesapalCheckoutBranch.indexOf("if (!response.ok || data.success !== true) {"),
    pesapalCheckoutBranch.indexOf("throw new Error(data.error || 'Unable to prepare your Pesapal subscription invoice.')")
  );
  assert.ok(pesapalCheckoutBranch.includes("if (data.terminal === true) localStorage.removeItem(storageKey);"));
  assert.ok(pesapalPreparationFailure.includes("if (data.pending === true) {"));
  assert.ok(!pesapalPreparationFailure.includes("data.pending === true || data.terminal === true"));

  const flutterwaveCheckoutBranch = page.slice(
    page.indexOf("const storageKey = 'bm:subscription-checkout:' + currentProfile.church_id + ':flutterwave';"),
    page.indexOf("if (!response.ok || data.success !== true) throw new Error(data.error || 'Unable to prepare your subscription invoice.')")
  );
  assert.ok(flutterwaveCheckoutBranch.includes("if (data.terminal === true) localStorage.removeItem(storageKey);"));
  assert.match(page, /Do not pay again/);
});

test('cancelled Pesapal attempts are restartable while reversed attempts remain under finance review', () => {
  const verify = read('lib/pesapal-platform-payment.js');
  const terminalStart = verify.indexOf('const savedAttemptStatus =');
  const terminalEnd = verify.indexOf('const credentials =', terminalStart);
  const terminal = verify.slice(terminalStart, terminalEnd);
  assert.ok(terminal.includes("payment_review_required: savedAttemptStatus === 'reversed'"));
  assert.ok(terminal.includes("savedAttemptStatus === 'cancelled'"));
  assert.ok(terminal.includes('you may start a new payment attempt'));
  const page = read('subscription.html');
  const verifyBranch = page.slice(
    page.indexOf("async function reconcilePesapalReference"),
    page.indexOf("async function verifyPesapalReturn")
  );
  assert.ok(verifyBranch.includes("result.status === 'CANCELLED' && result.verified === false"));
  assert.ok(verifyBranch.includes("localStorage.removeItem(storageKey)"));
});

test('closed Flutterwave subscription attempts are terminal and cannot reopen provider checkout', () => {
  const checkout = read('lib/payment-api-handlers/flutterwave-subscription-checkout.js');
  assert.ok(checkout.includes("if (['failed', 'cancelled', 'reversed'].includes(String(attempt.attempt_status || '').toLowerCase()))"));
  assert.ok(checkout.includes("terminal: true"));
  assert.ok(checkout.includes("This Flutterwave subscription attempt is already closed"));
});

test('Vercel routes the new payment endpoints through one bounded serverless dispatcher', () => {
  const router = read('api/payments.js');
  const config = JSON.parse(read('vercel.json'));
  const rewrites = config.rewrites || [];
  const names = [
    'flutterwave-donation-checkout', 'flutterwave-subscription-checkout',
    'flutterwave-verify', 'flutterwave-webhook', 'giving-payment-options',
    'payment-gateway-settings', 'pesapal-platform-ipn-setup',
    'pesapal-subscription-checkout', 'pesapal-subscription-ipn',
    'pesapal-subscription-verify', 'subscription-payment-options'
  ];
  for (const name of names) {
    assert.ok(rewrites.some(route => route.source === '/api/' + name &&
      route.destination === '/api/payments?handler=' + name), 'missing rewrite for ' + name);
    assert.ok(router.includes("'" + name + "':"), 'missing dispatcher handler ' + name);
    const handlerPath = path.join(__dirname, '..', 'lib', 'payment-api-handlers', name + '.js');
    assert.ok(fs.existsSync(handlerPath));
    assert.ok(!fs.existsSync(path.join(__dirname, '..', 'api', name + '.js')));
    const source = fs.readFileSync(handlerPath, 'utf8');
    for (const match of source.matchAll(/from\s+['"]((?:\.\.?\/)[^'"]+)['"]/g)) {
      const resolved = path.resolve(path.dirname(handlerPath), match[1]);
      assert.ok(fs.existsSync(resolved), 'unresolved handler import in ' + name + ': ' + match[1]);
    }
  }
  assert.match(router, /return selected\(req, res\)/);
});
