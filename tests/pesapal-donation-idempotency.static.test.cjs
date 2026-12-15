const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = file => fs.readFileSync(
  path.join(__dirname, '..', file),
  'utf8'
).replace(/^\uFEFF/, '').replace(/\r\n/g, '\n');

test('donation attempt ledger is private and unavailable to browser roles', () => {
  const sql = read('supabase/migrations/20261215094919_donation_checkout_attempt_idempotency.sql');

  assert.match(sql, /CREATE TABLE IF NOT EXISTS private\.donation_checkout_attempts/);
  assert.match(sql, /REVOKE ALL ON SCHEMA private\s+FROM PUBLIC, anon;/);
  assert.doesNotMatch(sql, /REVOKE ALL ON SCHEMA private\s+FROM PUBLIC, anon, authenticated;/);
  assert.match(sql, /request_id uuid PRIMARY KEY/);
  assert.match(sql, /request_fingerprint text NOT NULL/);
  assert.match(sql, /merchant_reference text NOT NULL UNIQUE/);
  assert.match(sql, /state text NOT NULL DEFAULT 'RESERVED'/);
  assert.match(sql, /lease_id uuid/);
  assert.match(sql, /lease_expires_at timestamptz/);
  assert.match(sql, /ALTER TABLE private\.donation_checkout_attempts ENABLE ROW LEVEL SECURITY/);
  assert.match(sql, /REVOKE ALL ON TABLE private\.donation_checkout_attempts\s+FROM PUBLIC, anon, authenticated, service_role/);
});

test('donation reservation serializes duplicate requests and locks the existing attempt', () => {
  const sql = read('supabase/migrations/20261215094919_donation_checkout_attempt_idempotency.sql');

  assert.match(sql, /ON CONFLICT \(request_id\) DO NOTHING/);
  assert.match(sql, /WHERE request_id = p_request_id\s+FOR UPDATE/);
  assert.match(sql, /v_attempt\.request_fingerprint <> p_request_fingerprint/);
  assert.match(sql, /'state', 'CONFLICT'/);
  assert.match(sql, /'state', 'PENDING'/);
  assert.match(sql, /'state', 'SUBMIT'/);
  assert.match(sql, /state = 'RESERVED'/);
  assert.match(sql, /lease_expires_at > pg_catalog\.now\(\)/);
  assert.match(sql, /lease_id = p_lease_id/);
});

test('only the service role can execute the donation attempt RPCs', () => {
  const sql = read('supabase/migrations/20261215094919_donation_checkout_attempt_idempotency.sql');

  assert.match(sql, /REVOKE ALL ON FUNCTION public\.begin_donation_checkout_attempt\([\s\S]*?\) FROM PUBLIC, anon, authenticated, service_role/);
  assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.begin_donation_checkout_attempt\([\s\S]*?\) TO service_role/);
  assert.match(sql, /REVOKE ALL ON FUNCTION public\.mark_donation_checkout_submitting\([\s\S]*?\) FROM PUBLIC, anon, authenticated, service_role/);
  assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.mark_donation_checkout_submitting\([\s\S]*?\) TO service_role/);
  assert.match(sql, /REVOKE ALL ON FUNCTION public\.finalize_donation_checkout_attempt\([\s\S]*?\) FROM PUBLIC, anon, authenticated, service_role/);
  assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.finalize_donation_checkout_attempt\([\s\S]*?\) TO service_role/);
});

test('safe pre-submission retry preserves the failed transaction and creates a fresh transaction', () => {
  const sql = read('supabase/migrations/20261215094919_donation_checkout_attempt_idempotency.sql');
  const api = read('api/pesapal-checkout.js');

  const retryStart = sql.indexOf("IF v_attempt.state = 'FAILED_BEFORE_SUBMISSION' THEN");
  const retryEnd = sql.indexOf("RAISE EXCEPTION 'Donation checkout attempt has an unsupported state.'", retryStart);
  const retryBranch = sql.slice(retryStart, retryEnd);

  assert.ok(retryStart >= 0 && retryEnd > retryStart);
  assert.match(retryBranch, /v_transaction_status <> 'FAILED'/);
  assert.match(retryBranch, /p_merchant_reference = v_attempt\.merchant_reference/);
  assert.match(retryBranch, /UPDATE private\.donation_checkout_attempts[\s\S]*?merchant_reference = p_merchant_reference/);
  assert.match(retryBranch, /INSERT INTO public\.transactions/);
  assert.doesNotMatch(retryBranch, /UPDATE public\.transactions[\s\S]*?status = 'PENDING'/);
  assert.match(retryBranch, /'merchant_reference', p_merchant_reference/);
  assert.match(api, /candidateMerchantReference = `BM-GIVE-\$\{randomUUID\(\)\}`/);
});

test('ambiguous submission remains blocked and successful attempt stores its redirect', () => {
  const sql = read('supabase/migrations/20261215094919_donation_checkout_attempt_idempotency.sql');

  assert.match(sql, /state = 'AMBIGUOUS'/);
  assert.match(sql, /state = 'SUBMITTED'/);
  assert.match(sql, /pesapal_tracking_id = p_tracking_id/);
  assert.match(sql, /redirect_url = p_redirect_url/);
  assert.match(sql, /'state', 'SUBMITTED'/);
});

test('donation checkout API uses the atomic reservation RPC rather than direct transaction inserts', () => {
  const api = read('api/pesapal-checkout.js');

  assert.match(api, /checkout_request_id/);
  assert.match(api, /createHash\('sha256'\)/);
  assert.match(api, /rpc\('begin_donation_checkout_attempt'/);
  assert.match(api, /p_lease_id:\s*checkoutLeaseId/);
  assert.match(api, /reservationCallStarted = true/);
  assert.match(api, /reservationError\.code === 'PGRST202'/);
  assert.match(api, /No Pesapal order was submitted/);
  assert.match(api, /res\.status\(missingReservationRpc \? 503 : 500\)/);
  assert.ok(
    api.indexOf("rpc('begin_donation_checkout_attempt'") <
    api.indexOf('/api/Transactions/SubmitOrderRequest')
  );
  assert.doesNotMatch(api, /\.from\(['"]transactions['"]\)\s*\.insert/);
});

test('donation checkout API finalizes provider success and preserves ambiguous attempts', () => {
  const api = read('api/pesapal-checkout.js');

  assert.match(api, /rpc\('mark_donation_checkout_submitting'/);
  assert.match(api, /normalizedSubmissionClaim\?\.state !== 'SUBMITTING'/);
  assert.ok(
    api.indexOf("rpc('mark_donation_checkout_submitting'") <
    api.indexOf("fetch(`${baseUrl}/api/Transactions/SubmitOrderRequest`")
  );
  assert.match(api, /rpc\('finalize_donation_checkout_attempt'/);
  assert.match(api, /p_lease_id:\s*checkoutLeaseId/);
  assert.match(api, /p_tracking_id:\s*orderData\.order_tracking_id/);
  assert.match(api, /p_redirect_url:\s*redirectUrl\.toString\(\)/);
  assert.match(api, /p_ambiguous:\s*orderSubmissionMayHaveReachedPesapal/);
  assert.match(api, /orderSubmissionMayHaveReachedPesapal \? 202 : 500/);
  assert.match(api, /pending:\s*true/);
});

test('giving page persists one request ID and sends it with checkout', () => {
  const giving = read('giving.html');

  assert.match(giving, /believersmeet:donation-checkout-attempt:v1/);
  assert.match(giving, /window\.localStorage\.getItem/);
  assert.match(giving, /window\.localStorage\.setItem/);
  assert.match(giving, /window\.crypto\.randomUUID\(\)/);
  assert.match(giving, /checkout_request_id:\s*checkoutAttempt\.request_id/);
});

test('giving page does not unlock or replace an unresolved pending donation', () => {
  const giving = read('giving.html');

  assert.match(giving, /existing\.fingerprint !== fingerprint/);
  assert.match(giving, /data\?\.pending === true/);
  assert.match(giving, /proceedBtn\.disabled = false/);
  assert.match(giving, /Do not submit another payment/);
});

test('giving page clears a retained attempt only after a verified terminal status', () => {
  const giving = read('giving.html');

  assert.match(
    giving,
    /if \(paymentStatus === 'COMPLETED' \|\| paymentStatus === 'FAILED'\)\s*\{\s*clearDonationCheckoutAttempt\(transactionReference\);/
  );
});

test('donation verifier preserves FAILED against a stale PENDING provider response', () => {
  const verify = read('api/pesapal-verify.js');

  assert.match(verify, /transaction\.status === 'FAILED'\s*&&\s*verifiedStatus === 'PENDING'/);
  assert.match(verify, /nextStatus = 'FAILED'/);
});

test('event ticket checkout and shared IPN source remain outside the donation attempt integration', () => {
  const ticketCheckout = read('api/pesapal-event-ticket-checkout.js');
  const ipn = read('api/pesapal-ipn.js');

  assert.doesNotMatch(ticketCheckout, /begin_donation_checkout_attempt|finalize_donation_checkout_attempt/);
  assert.doesNotMatch(ipn, /begin_donation_checkout_attempt|finalize_donation_checkout_attempt/);
});

test('giving page persists a digest rather than raw donor details', () => {
  const giving = read('giving.html');

  assert.match(giving, /window\.crypto\?\.subtle\?\.digest/);
  assert.match(giving, /window\.crypto\.subtle\.digest\(/);
  assert.match(giving, /await getOrCreateDonationCheckoutAttempt\(/);
  assert.doesNotMatch(giving, /const fingerprint = JSON\.stringify\(details\)/);
});

test('donation verifier uses conditional status updates to avoid stale overwrites', () => {
  const verify = read('api/pesapal-verify.js');

  assert.match(verify, /let transactionUpdate = supabaseAdmin/);
  assert.match(verify, /\.eq\('id', transaction\.id\)\s*\.eq\('status', transaction\.status\)/);
  assert.match(verify, /transaction\.pesapal_tracking_id\s*\?\s*transactionUpdate\.eq\('pesapal_tracking_id', orderTrackingId\)/);
  assert.match(verify, /transactionUpdate\.is\('pesapal_tracking_id', null\)/);
  assert.match(verify, /transactionUpdate[\s\S]*?\.select\('id'\)\s*\.maybeSingle\(\)/);
  assert.match(verify, /if \(updateError \|\| !updatedTransaction\)/);
  assert.match(verify, /payment status changed during verification/);
  assert.match(verify, /transaction\.pesapal_tracking_id\s*\?\s*transactionUpdate\.eq\('pesapal_tracking_id', orderTrackingId\)/);
  assert.match(verify, /transactionUpdate\.is\('pesapal_tracking_id', null\)/);
});

test('shared Pesapal IPN uses conditional status updates and requests retry on concurrent changes', () => {
  const ipn = read('api/pesapal-ipn.js');

  assert.match(ipn, /let transactionUpdate = supabase/);
  assert.match(ipn, /\.eq\('id', transaction\.id\)\s*\.eq\('status', transaction\.status\)/);
  assert.match(ipn, /transaction\.pesapal_tracking_id\s*\?\s*transactionUpdate\.eq\('pesapal_tracking_id', trackingId\)/);
  assert.match(ipn, /transactionUpdate\.is\('pesapal_tracking_id', null\)/);
  assert.match(ipn, /transactionUpdate[\s\S]*?\.select\('id'\)\s*\.maybeSingle\(\)/);
  assert.match(ipn, /if \(updateError \|\| !updatedTransaction\)/);
  assert.match(ipn, /notification retry is required/);
  assert.match(ipn, /transaction\.pesapal_tracking_id\s*\?\s*transactionUpdate\.eq\('pesapal_tracking_id', trackingId\)/);
  assert.match(ipn, /transactionUpdate\.is\('pesapal_tracking_id', null\)/);
});


test('stale reservations are reclaimable only through an expired owner lease', () => {
  const sql = read('supabase/migrations/20261215094919_donation_checkout_attempt_idempotency.sql');

  assert.match(sql, /state text NOT NULL DEFAULT 'RESERVED'/);
  assert.match(sql, /lease_expires_at timestamptz/);
  assert.match(sql, /lease_expires_at > pg_catalog\.now\(\)/);
  assert.match(sql, /lease_id = p_lease_id/);
  assert.match(sql, /state = 'SUBMITTING'/);
});

test('provider submission requires the active reservation lease before fetch', () => {
  const api = read('api/pesapal-checkout.js');

  const claim = api.indexOf("rpc('mark_donation_checkout_submitting'");
  const submit = api.indexOf("fetch(`${baseUrl}/api/Transactions/SubmitOrderRequest`");

  assert.ok(claim >= 0);
  assert.ok(submit > claim);
  assert.match(api, /normalizedSubmissionClaim\?\.state !== 'SUBMITTING'/);
  assert.match(api, /orderSubmissionMayHaveReachedPesapal = true/);
});

test('completed, failed and reversed transactions are never sent back to a saved redirect', () => {
  const sql = read('supabase/migrations/20261215094919_donation_checkout_attempt_idempotency.sql');

  assert.match(sql, /v_transaction_status IN \('COMPLETED', 'FAILED', 'REVERSED'\)/);
  assert.match(sql, /'state', 'TERMINAL'/);
  assert.match(sql, /v_transaction_tracking_id = v_attempt\.pesapal_tracking_id/);
});

test('ambiguous attempts with a provider tracking ID can be verified instead of redirected', () => {
  const sql = read('supabase/migrations/20261215094919_donation_checkout_attempt_idempotency.sql');
  const api = read('api/pesapal-checkout.js');
  const giving = read('giving.html');

  assert.match(sql, /'state', 'VERIFY'/);
  assert.match(api, /reservation\.state === 'VERIFY'/);
  assert.match(giving, /data\?\.state === 'VERIFY'/);
  assert.match(giving, /handlePesapalSuccessCallback\(/);
});

test('pre-submission failure is retryable only after a conditional PENDING-to-FAILED update', () => {
  const sql = read('supabase/migrations/20261215094919_donation_checkout_attempt_idempotency.sql');
  const api = read('api/pesapal-checkout.js');
  const giving = read('giving.html');

  assert.match(sql, /AND status = 'PENDING'\s+AND pesapal_tracking_id IS NULL/);
  assert.match(sql, /state = 'FAILED_BEFORE_SUBMISSION'/);
  assert.match(api, /retryableBeforeSubmission = true/);
  assert.match(giving, /data\?\.retryable_before_submission === true/);
  assert.match(giving, /markDonationCheckoutAttemptSafeToRetry\(checkoutAttempt\.request_id\)/);
});

test('donation attempt creation is coordinated across browser tabs', () => {
  const giving = read('giving.html');

  assert.match(giving, /window\.navigator\?\.locks/);
  assert.match(giving, /locks\.request\(/);
  assert.match(giving, /existing\.safe_to_retry = false/);
  assert.match(giving, /believersmeet:donation-checkout-attempt/);
});

test('donors can recheck the same payment when the Pesapal tracking ID is available', () => {
  const giving = read('giving.html');

  assert.match(giving, /order_tracking_id: null/);
  assert.match(giving, /saveDonationTrackingIdForReference\(/);
  assert.match(giving, /id="modal-check-status-btn"/);
  assert.match(giving, /async function recheckDonationPaymentStatus\(/);
  assert.match(giving, /await handlePesapalSuccessCallback\(/);
});

test('shared IPN concurrency conflicts request Pesapal retry and preserve event-ticket fulfilment path', () => {
  const ipn = read('api/pesapal-ipn.js');

  const cas = ipn.indexOf("const { data: updatedTransaction, error: updateError }");
  const ticketFulfillment = ipn.indexOf("rpc('event_ticket_process_verified_transaction'");
  const catchBlock = ipn.indexOf("return res.status(500).json", ticketFulfillment);

  assert.ok(cas >= 0);
  assert.ok(ticketFulfillment > cas);
  assert.ok(catchBlock > ticketFulfillment);
  assert.match(ipn, /Transaction status changed concurrently; notification retry is required/);
  assert.match(ipn, /rpc\('accounting_process_event_ticket_transaction'/);
  assert.match(ipn, /rpc\('event_ticket_process_verified_transaction'/);
});

test('finalizer cannot mark a terminal or non-pending transaction safe to retry', () => {
  const sql = read('supabase/migrations/20261215094919_donation_checkout_attempt_idempotency.sql');

  assert.match(sql, /v_attempt\.state <> 'RESERVED'/);
  assert.match(sql, /AND status = 'PENDING'\s+AND pesapal_tracking_id IS NULL/);
  assert.match(sql, /expected PENDING state during safe finalization/);
});


test('only a server-confirmed pre-submission failure allows changing the saved donation details', () => {
  const giving = read('giving.html');

  assert.match(giving, /existing\.safe_to_retry === true/);
  assert.match(giving, /markDonationCheckoutAttemptSafeToRetry/);
  assert.match(giving, /existing\.fingerprint !== fingerprint/);
  const safeRetryBranch = giving.slice(
    giving.indexOf('existing.safe_to_retry === true'),
    giving.indexOf('if (existing) return existing')
  );
  assert.match(safeRetryBranch, /localStorage\.removeItem/);
});

test('a live reservation is distinguished from a potentially submitted Pesapal order', () => {
  const sql = read('supabase/migrations/20261215094919_donation_checkout_attempt_idempotency.sql');
  const api = read('api/pesapal-checkout.js');

  assert.match(sql, /'state', 'RESERVED'/);
  assert.match(sql, /'state', 'PENDING'/);
  assert.match(api, /reservation\.state === 'RESERVED'/);
  assert.match(api, /reserved: true/);
});

test('submitted redirect reuse requires the same tracking ID recorded on the transaction', () => {
  const sql = read('supabase/migrations/20261215094919_donation_checkout_attempt_idempotency.sql');

  assert.match(sql, /v_transaction_tracking_id = v_attempt\.pesapal_tracking_id/);
  const terminalGuard = sql.slice(
    sql.indexOf("IF v_attempt.state <> 'FAILED_BEFORE_SUBMISSION'"),
    sql.indexOf("IF v_attempt.state = 'SUBMITTED' THEN")
  );
  const submittedBranch = sql.slice(
    sql.indexOf("IF v_attempt.state = 'SUBMITTED' THEN"),
    sql.indexOf("IF v_attempt.state IN ('SUBMITTING', 'AMBIGUOUS')")
  );
  assert.match(terminalGuard, /'state', 'TERMINAL'/);
  assert.match(submittedBranch, /'state', 'VERIFY'/);
  assert.match(submittedBranch, /'state', 'PENDING'/);
});


test('donation Pending Payment response reloads the latest saved transaction before reporting status', () => {
  const verify = read('api/pesapal-verify.js');
  const pending = verify.indexOf("if (statusData.__pesapalPendingPayment === true)");
  const nextStatusBlock = verify.indexOf("const savedStatus = String(latestTransaction.status", pending);
  const latestRead = verify.indexOf(".from('transactions')", pending);
  const returnBlock = verify.indexOf("return res.status(202).json({", pending);
  assert.ok(pending >= 0 && latestRead > pending && nextStatusBlock > latestRead && returnBlock > nextStatusBlock);
  const branch = verify.slice(pending, returnBlock);
  assert.match(branch, /\.eq\('id', transaction\.id\)\s*\.maybeSingle\(\)/);
  assert.match(branch, /latestTransaction\.merchant_reference !== merchantReference/);
  assert.match(branch, /latestTransaction\.pesapal_tracking_id !== orderTrackingId/);
  assert.match(branch, /latestTransaction\.status/);
  assert.doesNotMatch(branch, /transaction\.status/);
});


test('donation verification bounds Pesapal authentication and status calls without changing payment state on timeout', () => {
  const verify = read('api/pesapal-verify.js');
  assert.match(verify, /async function fetchPesapalJsonWithTimeout/);
  assert.match(verify, /new AbortController\(\)/);
  assert.match(verify, /controller\.signal/);
  assert.match(verify, /finally\s*\{\s*clearTimeout\(timeoutId\)/);
  assert.match(verify, /'Pesapal authentication',\s*false,\s*12000/);
  assert.match(verify, /'Pesapal transaction status',\s*true,\s*18000/);

  const timeoutCatch = verify.indexOf("const providerTimedOut = error?.code === 'PESAPAL_TIMEOUT'");
  assert.ok(timeoutCatch >= 0);
  const catchBlock = verify.slice(timeoutCatch);
  assert.match(catchBlock, /res\.status\(providerTimedOut \? 503 : 500\)/);
  assert.match(catchBlock, /retryable: providerTimedOut/);
  assert.match(catchBlock, /payment_state_unchanged: providerTimedOut/);
  assert.match(catchBlock, /BelieversMeet has not changed this donation payment status/);
  assert.match(catchBlock, /Do not submit another payment/);
});


test('shared Pesapal IPN bounds authentication and status requests and returns a retryable acknowledgement on timeout', () => {
  const ipn = read('api/pesapal-ipn.js');

  assert.ok(ipn.includes('async function fetchPesapalResponseWithTimeout('));
  assert.ok(ipn.includes('new AbortController()'));
  assert.ok(ipn.includes('setTimeout(() => controller.abort(), timeoutMs)'));
  assert.ok(ipn.includes('const responseText = await response.text()'));
  assert.ok(ipn.includes('finally {'));
  assert.ok(ipn.includes('clearTimeout(timeoutId)'));
  assert.ok(ipn.includes("'Pesapal authentication',\n        12000"));
  assert.ok(ipn.includes("'Pesapal transaction verification',\n            18000"));
  assert.ok(ipn.includes("timeoutError.code = 'PESAPAL_TIMEOUT'"));
  assert.ok(ipn.includes('No payment status was changed; Pesapal should retry this notification.'));
  assert.ok(ipn.includes("return res.status(500).json"));
  assert.ok(ipn.includes("const payment = await readJson(statusResponse, 'Pesapal transaction verification', true)"));
});
