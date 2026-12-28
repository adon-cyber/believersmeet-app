'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('Subscription pricing and payment periods are calculated in protected database RPCs', () => {
    const sql = read('supabase/migrations/20261219132512_church_subscription_checkout_and_renewal.sql');
    assert.match(sql, /CREATE TABLE IF NOT EXISTS private\.church_subscription_checkout_attempts/);
    assert.match(sql, /CREATE OR REPLACE FUNCTION public\.get_my_church_subscription_overview/);
    assert.match(sql, /CREATE OR REPLACE FUNCTION public\.begin_church_subscription_checkout/);
    assert.match(sql, /p_request_id uuid/);
    assert.match(sql, /p_billing_interval text/);
    assert.match(sql, /monthly_base_fee/);
    assert.match(sql, /monthly_additional_member_fee/);
    assert.match(sql, /v_discount_pct := 20/);
    assert.match(sql, /v_period_start := GREATEST/);
    assert.match(sql, /FOR UPDATE/);
    assert.match(sql, /Only an active Church Admin/);
    assert.match(sql, /An unpaid invoice already exists/);
    assert.match(sql, /REVOKE ALL ON TABLE private\.church_subscription_checkout_attempts/);
});

test('A church-owned subscription checkout can be resumed by another active Church Admin of the same church only', () => {
    const sql = read('supabase/migrations/20261219132512_church_subscription_checkout_and_renewal.sql');
    const start = sql.indexOf('CREATE OR REPLACE FUNCTION public.get_my_subscription_checkout_attempt');
    const end = sql.indexOf('$function$;', start);
    assert.ok(start >= 0 && end > start, 'checkout attempt RPC must be defined');
    const reader = sql.slice(start, end);
    assert.match(reader, /p\.role = 'church_admin'/);
    assert.match(reader, /p\.status = 'active'/);
    assert.match(reader, /c\.status = 'approved'/);

    assert.match(reader, /COALESCE\(p\.is_blocked, false\) IS FALSE/);
    assert.match(reader, /a\.church_id = v_church_id/);
    assert.doesNotMatch(reader, /a\.created_by = v_user_id/);
    const runtime = read('tests/subscription-checkout.runtime.sql');
    assert.match(runtime, /A second authorised Church Admin must be able to resume the same church checkout/);
    assert.match(runtime, /A Church Admin from another church must not read this checkout attempt/);
});

test('Payment submission, callback settlement and idempotency are server controlled', () => {
    const sql = read('supabase/migrations/20261219132512_church_subscription_checkout_and_renewal.sql');
    const checkout = read('api/subscription-checkout.js');
    const verify = read('api/subscription-verify.js');
    const ipn = read('api/pesapal-subscription-ipn.js');
    assert.match(checkout, /getSupabaseUserContext/);
    assert.match(checkout, /getPlatformPesapalConfig/);
    assert.match(checkout, /claim_church_subscription_checkout/);
    assert.match(checkout, /finalize_church_subscription_checkout/);
    assert.match(checkout, /finalized\?\.state === 'completed'/);
    assert.match(checkout, /redirect_mode: 'PARENT_WINDOW'/);
    assert.match(checkout, /validatePesapalIframeUrl/);
    assert.match(checkout, /p_redirect_url: iframeUrl/);

    assert.match(checkout, /amount: Number\(claim\.amount\)/);
    assert.doesNotMatch(checkout, /body\.amount/);
    assert.match(verify, /getVerifiedPesapalStatus/);
    assert.match(verify, /settle_church_subscription_payment/);
    const timestampFix = read('supabase/migrations/20261220184350_subscription_verified_at_statement_timestamp_alignment.sql');
    const runtime = read('tests/subscription-checkout.runtime.sql');
    assert.ok(timestampFix.includes('verified_at = statement_timestamp()'));
    assert.ok(!timestampFix.includes('verified_at = clock_timestamp()'));
    assert.ok(runtime.includes('p.verified_at <= pg_catalog.statement_timestamp()'));
    assert.ok(runtime.includes('20261220184350_subscription_verified_at_statement_timestamp_alignment.sql'));
    assert.match(ipn, /OrderNotificationType/);
    assert.match(ipn, /IPNCHANGE/);
    assert.match(ipn, /getVerifiedPesapalStatus/);
    assert.match(ipn, /settle_church_subscription_payment/);
    assert.match(sql, /IF v_status = 'PENDING' THEN/);
    assert.match(sql, /v_attempt\.state = 'completed'/);
    assert.match(sql, /UPDATE public\.church_invoices[\s\S]{0,100}SET status = 'paid'/);
    assert.match(sql, /current_period_end = GREATEST/);
    assert.match(sql, /private\.church_has_subscription_entitlement/);
    assert.match(sql, /current_period_start <= p_as_of/);
    assert.match(sql, /trial_ends_at <= v_now/);
    assert.match(sql, /An existing Pesapal order for this invoice needs reconciliation/);
    assert.match(sql, /v_subscription\.is_internal_test IS TRUE/);
    assert.match(sql, /CREATE OR REPLACE FUNCTION public\.get_my_subscription_entitlement/);
    assert.match(sql, /WHEN 'trial' THEN/);
    assert.doesNotMatch(sql, /GRANT EXECUTE ON FUNCTION private\.church_has_subscription_entitlement/);
});

test('Branded checkout embeds only the expected Pesapal API 3 iframe URL', () => {
    const shell = read('payment-checkout.html');
    assert.match(shell, /id="pesapal-payment-frame"/);
    assert.match(shell, /cybqa\.pesapal\.com/);
    assert.match(shell, /pay\.pesapal\.com/);
    assert.match(shell, /pesapaliframe\/PesapalIframe3\/Index/);
    assert.match(shell, /OrderTrackingId/);
    assert.match(shell, /id="checkout-subscription-summary"/);
    assert.match(shell, /get_my_subscription_checkout_attempt/);
    assert.match(shell, /attempt\.provider_tracking_id/);
    assert.match(shell, /loadEmbeddedPayment\(safeUrl\)/);
    assert.doesNotMatch(shell, /checkout-open-provider|target="_blank"/i);
    assert.match(shell, /api\/subscription-verify/);
    assert.match(shell, /Do not pay again/);
    assert.doesNotMatch(shell, /<iframe[^>]+sandbox=/i);
    assert.ok(shell.includes("retryButton.textContent = 'Checking...'"));
    assert.ok(shell.includes("retryButton.setAttribute('aria-busy', 'true')"));
    assert.ok(shell.includes("cache: 'no-store'"));
    assert.ok(shell.includes("Your request was received. BelieversMeet is contacting Pesapal now."));
    assert.ok(shell.includes("[subscription-checkout] status check failed:"));
});

test('Church Admin subscription page saves billing frequency and only pays system-issued invoices', () => {
    const page = read('subscriptions.html');
    const js = read('js/subscriptions.js');
    const nav = read('js/workspace-nav.js');
    const expired = read('subscription-expired.html');
    assert.match(page, /Subscriptions & Billing/);
    assert.match(page, /Save billing preference/);
    assert.match(page, /12 Months · Save 20%/);
    assert.match(page, /Invoice history/);
    assert.match(page, /Payment history/);
    assert.match(page, /BelieversMeet issues the invoice automatically/);
    assert.doesNotMatch(page, /Subscribe \/ Renew now/);

    assert.match(js, /set_my_church_subscription_billing_interval/);
    assert.match(js, /api\/subscription-checkout/);
    assert.match(js, /BelieversMeet only accepts payment for an invoice that has already been issued/);
    assert.match(js, /if \(!invoiceId\)/);
    assert.match(js, /invoice_id/);
    assert.match(js, /sessionStorage/);
    assert.match(js, /payment-checkout\.html/);
    assert.match(js, /checkout\.searchParams\.set\('flow', 'subscription'\)/);
    assert.match(js, /window\.location\.assign\(checkout\.toString\(\)\)/);
    assert.doesNotMatch(js, /window\.location\.assign\(data\.redirect_url\)/);
    assert.doesNotMatch(js, /startCheckout\(state\.billingInterval\)/);

    assert.match(nav, /active && role === 'church_admin'[\s\S]{0,180}subscriptions\.html/);
    assert.match(expired, /href="subscriptions\.html"/);
    assert.match(expired, /Manage Subscription/);
});

test('Giving and event Pesapal payments also use the shared branded iframe shell', () => {
    const giving = read('giving.html');
    const events = read('events.html');
    const donationApi = read('api/pesapal-checkout.js');
    const eventApi = read('api/pesapal-event-ticket-checkout.js');
    assert.match(giving, /payment-checkout\.html/);
    assert.match(giving, /flow', 'donation'/);
    assert.match(events, /payment-checkout\.html/);
    assert.match(events, /flow', 'event-ticket'/);
    assert.match(donationApi, /redirect_mode: 'PARENT_WINDOW'/);
    assert.match(eventApi, /redirect_mode: 'PARENT_WINDOW'/);
    assert.match(donationApi, /getDeploymentOrigin/);
    assert.match(donationApi, /configuredOrDeploymentUrl\(process\.env\.PESAPAL_IPN_URL, '\/api\/pesapal-ipn'/);
    assert.match(donationApi, /configuredOrDeploymentUrl\(process\.env\.PESAPAL_CALLBACK_URL, '\/giving.html'/);
    assert.match(eventApi, /getDeploymentOrigin/);
    assert.match(eventApi, /configuredOrDeploymentUrl\(process\.env\.PESAPAL_EVENT_CALLBACK_URL, '\/event-payment-success.html'/);
});


test('Subscription checkout migration fails closed before DDL when Staging prerequisites or security baseline are not met', () => {
    const sql = read('supabase/migrations/20261219132512_church_subscription_checkout_and_renewal.sql');
    const preflight = sql.indexOf('DO $preflight$');
    const table = sql.indexOf('CREATE TABLE IF NOT EXISTS private.church_subscription_checkout_attempts');
    assert.ok(preflight >= 0 && table > preflight, 'preflight must run before the checkout-attempt table is created');
    const guard = sql.slice(preflight, table);
    assert.match(guard, /current_user IS DISTINCT FROM 'postgres'/);
    assert.match(guard, /required Supabase roles are missing/);
    assert.match(guard, /auth\.uid\(\)/);
    assert.match(guard, /auth\.role\(\)/);
    assert.match(guard, /required base tables are missing/);
    assert.match(guard, /required billing columns are missing/);
    assert.match(guard, /church_subscription_checkout_attempts already exists/);
    assert.match(guard, /relrowsecurity IS NOT TRUE/);
    assert.match(guard, /has_table_privilege\('authenticated'/);
    assert.match(guard, /partial state; expected both helpers or neither/);
    assert.match(guard, /empty-search_path contract/);

    const runtime = read('tests/subscription-checkout.runtime.sql');
    for (const table of ['church_subscriptions', 'church_invoices', 'church_payments', 'subscription_price_catalog', 'subscription_events']) {
        assert.ok(
            runtime.includes(`ALTER TABLE public.${table} ENABLE ROW LEVEL SECURITY;`),
            `runtime fixture must enable RLS on public.${table}`
        );
    }
});

test('Subscriptions page loads church-owned branding before the shared workspace navigation', () => {
    const html = read('subscriptions.html');
    const nav = read('js/workspace-nav.js');
    assert.ok(html.includes('css/workspace-nav.css'));
    assert.ok(html.includes('js/church-branding.js?v=20261211-church-owned-brand-v1'));
    assert.ok(html.includes('js/workspace-nav.js'));
    assert.ok(nav.includes('BelieversMeetChurchBranding?.refresh'));
});

test('Subscription page uses a fresh cache key for its billing controller', () => {
    const html = read('subscriptions.html');
    assert.match(html, /js\/subscriptions\.js\?v=20261221-multimonth-billing-terms-v2/);
    assert.doesNotMatch(html, /js\/subscriptions\.js\?v=20261219-billing-identity-cache-refresh-v1/);
});

test('completed subscription checkout attempts are rechecked with Pesapal so later reversals can be detected', () => {
    const verify = read('api/subscription-verify.js');
    const statusLookup = verify.indexOf('getVerifiedPesapalStatus(config, token, trackingId)');
    const attemptValidation = verify.indexOf("attempt.merchant_reference !== merchantReference");
    const settlement = verify.indexOf("settle_church_subscription_payment");
    assert.ok(attemptValidation >= 0 && statusLookup > attemptValidation);
    assert.ok(settlement > statusLookup);
    assert.doesNotMatch(verify, /if \(attempt\.state === 'completed'\)\s*\{\s*return res\.status\(200\)/);
    assert.match(verify, /A later provider reversal must reach the settlement RPC/);
});

test('subscription IPN and user verification route both delegate reversals to the same settlement function', () => {
    const verify = read('api/subscription-verify.js');
    const ipn = read('api/pesapal-subscription-ipn.js');
    const sql = read('supabase/migrations/20261219132512_church_subscription_checkout_and_renewal.sql');
    assert.match(verify, /settle_church_subscription_payment/);
    assert.match(ipn, /settle_church_subscription_payment/);
    assert.match(sql, /IF v_status = 'REVERSED' THEN/);
    assert.match(sql, /provider_status = 'REVERSED'/);
    assert.match(sql, /subscription_payment_review/);
});

test('subscription settlement preserves saved failed/review state when Pesapal later reports pending', () => {
    const sql = read('supabase/migrations/20261219132512_church_subscription_checkout_and_renewal.sql');
    const start = sql.indexOf('CREATE OR REPLACE FUNCTION public.settle_church_subscription_payment');
    const end = sql.indexOf('$function$;', start);
    const fn = sql.slice(start, end);
    const pending = fn.indexOf("IF v_status = 'PENDING' THEN");
    const reviewGuard = fn.indexOf("IF v_attempt.state = 'review' THEN", pending);
    const failedGuard = fn.indexOf("IF v_attempt.state = 'failed' OR v_payment.status = 'failed' THEN", pending);
    const genericPending = fn.indexOf("payment_status', 'pending'", pending);
    assert.ok(pending >= 0 && reviewGuard > pending && failedGuard > reviewGuard && genericPending > failedGuard);
    assert.match(fn.slice(reviewGuard, failedGuard), /payment_status', 'review'/);
    assert.match(fn.slice(failedGuard, genericPending), /payment_status', 'failed'/);
});
