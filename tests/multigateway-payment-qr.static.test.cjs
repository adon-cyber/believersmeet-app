const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8')
  .replace(/^\uFEFF/, '').replace(/\r\n/g, '\n');

const migration = read('supabase/migrations/20261218150000_multi_gateway_payment_qr_foundation.sql');

test('gateway credentials and payment attempts are server-only with RLS enabled', () => {
  assert.match(migration, /CREATE TABLE IF NOT EXISTS public\.payment_gateway_credentials/);
  assert.match(migration, /ALTER TABLE public\.payment_gateway_credentials ENABLE ROW LEVEL SECURITY/);
  assert.match(migration, /REVOKE ALL ON TABLE public\.payment_gateway_credentials\s+FROM PUBLIC, anon, authenticated/);
  assert.match(migration, /GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public\.payment_gateway_credentials\s+TO service_role/);
  assert.match(migration, /CREATE TABLE IF NOT EXISTS public\.gateway_payment_attempts/);
  assert.match(migration, /ALTER TABLE public\.gateway_payment_attempts ENABLE ROW LEVEL SECURITY/);
  assert.match(migration, /REVOKE ALL ON TABLE public\.gateway_payment_attempts\s+FROM PUBLIC, anon, authenticated/);
  assert.match(migration, /GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public\.gateway_payment_attempts\s+TO service_role/);
});

test('payment reservation RPC is restricted to the backend service role', () => {
  assert.match(migration, /REVOKE ALL ON FUNCTION public\.create_gateway_payment_attempt\([\s\S]*?\)\s+FROM PUBLIC, anon, authenticated, service_role/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.create_gateway_payment_attempt\([\s\S]*?\)\s+TO service_role/);
  assert.match(migration, /UNIQUE \(provider, request_id\)/);
  assert.match(migration, /request_fingerprint text NOT NULL/);
});

test('Flutterwave donation checkout derives the receiving church and reserves before opening checkout', () => {
  const api = read('lib/payment-api-handlers/flutterwave-donation-checkout.js');
  assert.match(api, /admin\.auth\.getUser\(token\)/);
  assert.match(api, /user && profile\?\.church_id/);
  assert.match(api, /church\.status[\s\S]{0,80}approved/i);
  assert.match(api, /create_gateway_payment_attempt/);
  assert.match(api, /p_provider:\s*'flutterwave'/);
  assert.match(api, /p_purpose:\s*'donation'/);
  assert.match(api, /payload_hash/);
  assert.doesNotMatch(api, /service_role|SUPABASE_SERVICE_ROLE_KEY/);
});

test('Flutterwave subscription checkout is limited to active Church Admins and platform credentials', () => {
  const api = read('lib/payment-api-handlers/flutterwave-subscription-checkout.js');
  assert.match(api, /getPlatformFlutterwaveCredentials/);
  assert.match(api, /admin\.auth\.getUser\(token\)/);
  assert.match(api, /\['admin', 'church_admin'\]/);
  assert.match(api, /create_my_subscription_invoice/);
  assert.match(api, /create_gateway_payment_attempt/);
  assert.match(api, /p_purpose:\s*'subscription'/);
  
});

test('Flutterwave verification confirms provider transaction ID, reference, currency and exact amount', () => {
  const verify = read('lib/payment-api-handlers/flutterwave-verify.js');
  const library = read('lib/flutterwave-payment.js');
  assert.match(verify, /verifyAndApplyFlutterwaveAttempt/);
  assert.match(library, /fetchFlutterwaveTransaction/);
  assert.match(library, /providerTransaction\.tx_ref/);
  assert.match(library, /returnedCurrency !== attempt\.currency/);
  assert.match(library, /returnedMinor !== expectedMinor/);
  assert.match(library, /providerTransaction\.status/);
});

test('Flutterwave webhook authenticates its signing hash and re-verifies with the provider API', () => {
  const webhook = read('lib/payment-api-handlers/flutterwave-webhook.js');
  assert.match(webhook, /verif-hash/);
  assert.match(webhook, /safeCompareSecret/);
  assert.match(webhook, /verifyAndApplyFlutterwaveAttempt/);
  assert.match(webhook, /result\.pending === true/);
  assert.match(webhook, /status\(503\)/);
  assert.doesNotMatch(webhook, /data\.status\s*===\s*['"]successful['"][\s\S]{0,100}\.update\(/);
});

test('church gateway settings authenticate the church owner and encrypt provider secrets', () => {
  const api = read('lib/payment-api-handlers/payment-gateway-settings.js');
  const crypto = read('lib/payment-credential-crypto.js');
  assert.match(api, /admin\.auth\.getUser\(token\)/);
  assert.match(api, /profile\.church_id/);
  assert.match(api, /Only an active Church Admin/);
  assert.match(api, /encryptPaymentCredential\(secretKey\)/);
  assert.match(api, /encryptPaymentCredential\(webhookSecret\)/);
  assert.match(api, /secret_key_encrypted/);
  assert.match(crypto, /createCipheriv\('aes-256-gcm'/);
  assert.match(crypto, /createDecipheriv\('aes-256-gcm'/);
  assert.match(crypto, /PAYMENT_CREDENTIALS_ENCRYPTION_KEY/);
  assert.doesNotMatch(api, /secret_key:\s*data\.secret_key_encrypted/);
  assert.doesNotMatch(api, /webhook_secret:\s*data\.webhook_secret_encrypted/);
});

test('giving exposes only providers that are configured for the approved receiving church', () => {
  const options = read('lib/payment-api-handlers/giving-payment-options.js');
  const giving = read('giving.html');
  assert.match(options, /church\.status !== 'approved'/);
  assert.match(options, /providers\.push\('pesapal'\)/);
  assert.match(options, /providers\.push\('flutterwave'\)/);
  assert.match(options, /verification_status === 'verified'/);
  assert.match(giving, /for \(const provider of \['flutterwave', 'pesapal'\]\)/);
  assert.match(giving, /api\/flutterwave-donation-checkout/);
  assert.match(giving, /api\/pesapal-checkout/);
});

test('church QR supports a reusable church link and a prefilled amount, currency and category', () => {
  const dashboard = read('church-dashboard.html');
  const giving = read('giving.html');
  assert.match(dashboard, /QRCode\.toCanvas/);
  assert.match(dashboard, /url\.searchParams\.set\('church_id', userChurchId\)/);
  assert.match(dashboard, /url\.searchParams\.set\('amount', String\(amount\)\)/);
  assert.match(dashboard, /url\.searchParams\.set\('currency', currencyValue\)/);
  assert.match(dashboard, /url\.searchParams\.set\('category', categoryValue\)/);
  assert.match(dashboard, /download-church-giving-qr/);
  assert.match(giving, /function applyGivingQrPrefill\(\)/);
  assert.match(giving, /This QR has prefilled the donation details/);
});

test('subscription screen presents an in-page Flutterwave checkout and permits active-period renewal', () => {
  const page = read('subscription.html');
  const api = read('lib/payment-api-handlers/flutterwave-subscription-checkout.js');
  assert.match(page, /Current period ends/);
  assert.match(page, /while your trial or current paid period is still active/);
  assert.match(page, /window\.FlutterwaveCheckout\(/);
  assert.match(page, /api\/flutterwave-subscription-checkout/);
  assert.match(page, /api\/flutterwave-verify/);
  assert.match(api, /create_my_subscription_invoice/);
});

test('a subscription invoice cannot receive parallel pending provider charges from different request IDs', () => {
  const api = read('lib/payment-api-handlers/flutterwave-subscription-checkout.js');
  const invoiceLookup = migration.indexOf('SELECT i.total_amount, i.currency');
  const invoiceLock = migration.indexOf('FOR UPDATE', invoiceLookup);
  const pendingGuard = migration.indexOf('This invoice already has a pending payment');
  const paymentInsert = migration.indexOf('INSERT INTO public.church_payments');
  assert.ok(invoiceLookup >= 0 && invoiceLock > invoiceLookup && pendingGuard > invoiceLock && paymentInsert > pendingGuard);
  assert.match(migration, /WHERE cp\.invoice_id = p_invoice_id\s+AND cp\.status = 'pending'/);
  assert.match(migration, /FOR UPDATE/);
  assert.match(api, /message\.includes\('already has a pending payment'\)/);
  assert.match(api, /Do not pay again; check the existing payment status/);
});

test('subscription invoice generation applies the approved annual discount and reuses outstanding invoices', () => {
  assert.match(migration, /v_discount_percent := CASE WHEN p_billing_interval = 'annual' THEN 20 ELSE 0 END/);
  assert.match(migration, /i\.status IN \('draft', 'issued', 'overdue'\)/);
  assert.match(migration, /UPDATE public\.church_invoices AS i\s+SET status = 'issued'/);
  assert.match(migration, /greatest\([\s\S]{0,400}current_period_end/);
});

test('MCashPay is fail-closed and is not shown as a live checkout option without its verified API contract', () => {
  const dashboard = read('church-dashboard.html');
  const options = read('lib/payment-api-handlers/giving-payment-options.js');
  const checkout = read('giving.html');
  assert.match(dashboard, /MCashPay remains a future candidate until its full API, payment-verification and webhook contract is confirmed/);
  assert.doesNotMatch(options, /providers\.push\('mcashpay'\)/);
  assert.doesNotMatch(checkout, /provider of \[[^\]]*mcashpay/);
});

test('Pesapal payment opens inside the BelieversMeet page and returns to its parent window', () => {
  const checkout = read('api/pesapal-checkout.js');
  const giving = read('giving.html');
  assert.match(checkout, /redirect_mode:\s*'PARENT_WINDOW'/);
  assert.match(giving, /function openPesapalEmbeddedCheckout\(redirectUrl, merchantReference\)/);
  assert.match(giving, /frame\.src = paymentUrl\.toString\(\)/);
  assert.match(giving, /data\.redirect_url, data\.merchant_reference/);
  assert.doesNotMatch(giving, /window\.location\.assign\(data\.redirect_url\)/);
  assert.match(giving, /GetTransactionStatus|api\/pesapal-verify/);
});

test('provider-neutral accounting migration terminates its function before applying owner and ACL statements', () => {
  const accountingMigration = read('supabase/migrations/20261218160000_provider_neutral_payment_accounting.sql');
  assert.match(
    accountingMigration,
    /\$function\$;\s+ALTER FUNCTION public\.accounting_process_gateway_transaction\(uuid, numeric\)\s+OWNER TO postgres/
  );
  assert.match(accountingMigration, /REVOKE ALL ON FUNCTION public\.accounting_process_gateway_transaction\(uuid, numeric\)/);
  assert.match(accountingMigration, /GRANT EXECUTE ON FUNCTION public\.accounting_process_gateway_transaction\(uuid, numeric\)\s+TO service_role/);
});

test('Pesapal checkout and verification source remain present and are not replaced by Flutterwave', () => {
  const checkout = read('api/pesapal-checkout.js');
  const verify = read('api/pesapal-verify.js');
  const ipn = read('api/pesapal-ipn.js');
  assert.match(checkout, /SubmitOrderRequest/);
  assert.match(verify, /GetTransactionStatus/);
  assert.match(ipn, /GetTransactionStatus/);
  assert.match(verify, /Pending Payment/);
});
