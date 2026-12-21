'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('Automatic subscription invoices are server-issued on the scheduled billing date', () => {
    const sql = read('supabase/migrations/20261220172743_subscription_invoice_automation_and_super_admin_receipts.sql');
    assert.match(sql, /CREATE OR REPLACE FUNCTION public\.issue_due_church_subscription_invoices/);
    assert.match(sql, /COALESCE\(s\.next_invoice_at, s\.current_period_end, s\.trial_ends_at\) <= v_now/);
    assert.match(sql, /FOR UPDATE OF s SKIP LOCKED/);
    assert.match(sql, /INSERT INTO public\.church_invoices/);
    assert.match(sql, /'subscription_invoice_issued'/);
    assert.match(sql, /'believersmeet_billing_scheduler'/);
    assert.match(sql, /Church subscription invoice ready/);
    assert.match(sql, /p\.role = 'church_admin'/);
    assert.match(sql, /'subscriptions\.html'/);
    assert.match(sql, /cron\.schedule/);
    assert.ok(sql.includes("'*/15 * * * *'"), 'invoice issuance must run every 15 minutes');
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.issue_due_church_subscription_invoices\(\)\s+TO postgres/);
    assert.doesNotMatch(sql, /GRANT EXECUTE ON FUNCTION public\.issue_due_church_subscription_invoices\(\)\s+TO authenticated/);
});

test('Church Admin checkout cannot issue an invoice and can only pay an issued invoice', () => {
    const sql = read('supabase/migrations/20261220172743_subscription_invoice_automation_and_super_admin_receipts.sql');
    const start = sql.indexOf('CREATE OR REPLACE FUNCTION public.begin_church_subscription_checkout');
    const end = sql.indexOf('$function$;', start);
    assert.ok(start >= 0 && end > start);
    const body = sql.slice(start, end);
    assert.match(body, /IF p_invoice_id IS NULL THEN/);
    assert.match(body, /BelieversMeet issues subscription invoices automatically/);
    assert.match(body, /i\.id = p_invoice_id/);
    assert.match(body, /v_invoice\.status NOT IN \('issued', 'overdue'\)/);
    assert.doesNotMatch(body, /INSERT INTO public\.church_invoices/);

    const claimStart = sql.indexOf('CREATE OR REPLACE FUNCTION public.claim_church_subscription_checkout');
    const claimEnd = sql.indexOf('$function$;', claimStart);
    assert.ok(claimStart >= 0 && claimEnd > claimStart);
    const claim = sql.slice(claimStart, claimEnd);
    assert.match(claim, /v_invoice\.status NOT IN \('issued', 'overdue'\)/);
    assert.match(claim, /v_payment\.status IS DISTINCT FROM 'pending'/);
    assert.match(claim, /v_payment\.amount IS DISTINCT FROM v_invoice\.total_amount/);
    assert.match(claim, /v_church\.status <> 'approved'/);
});

test('The Super Admin is the platform billing owner and receives in-app payment receipts', () => {
    const sql = read('supabase/migrations/20261220172743_subscription_invoice_automation_and_super_admin_receipts.sql');
    const page = read('super-admin.html');
    const js = read('js/super-admin-billing.js');
    assert.match(sql, /public\.super_admin_get_subscription_collection_account/);
    assert.match(sql, /private\.platform_admins/);
    assert.match(sql, /BelieversMeet Platform Merchant Account/);
    assert.match(sql, /Bank or mobile-money settlement is configured in the BelieversMeet Pesapal merchant profile/);
    assert.match(sql, /private\.notify_platform_admin_on_subscription_payment/);
    assert.match(sql, /'subscription_payment'/);
    assert.match(page, /Platform Subscription Collection Account/);
    assert.match(page, /billing-collection-owner/);
    assert.match(js, /super_admin_get_subscription_collection_account/);
    assert.match(js, /renderCollectionAccount/);
});

test('Checkout receives the church billing identity from the protected claim RPC', () => {
    const sql = read('supabase/migrations/20261220172743_subscription_invoice_automation_and_super_admin_receipts.sql');
    const api = read('api/subscription-checkout.js');
    assert.match(sql, /'church_name', v_church\.name/);
    assert.match(sql, /'country_code', v_church\.country_code/);
    assert.match(api, /claim\.church_name/);
    assert.match(api, /claim\.country_code/);
    assert.doesNotMatch(api, /\.from\('churches'\)/);
});

test('Expired, past-due or unentitled Church Admins are routed to billing after login and cannot open the admin workspace', () => {
    const login = read('login.html');
    const guard = read('js/auth-guard.js');
    const admin = read('admin.html');
    assert.match(login, /get_my_subscription_entitlement/);
    assert.match(login, /subscriptions\.html\?access=expired/);
    assert.match(guard, /get_my_subscription_entitlement/);
    assert.match(guard, /subscriptions\.html\?access=expired/);
    assert.match(admin, /js\/auth-guard\.js/);
    assert.match(admin, /get_my_subscription_entitlement/);
    assert.match(login, /entitlement\?\.has_subscription_entitlement !== true/);
    assert.match(guard, /entitlement\?\.has_subscription_entitlement !== true/);
    assert.match(login, /subscriptionStatus === 'past_due'/);
    assert.match(guard, /status === 'past_due'/);
    assert.doesNotMatch(login, /\['past_due', 'suspended', 'cancelled'\]/);
    assert.doesNotMatch(guard, /\['past_due', 'suspended', 'cancelled'\]/);
});

test('Terms of Use and How It Works describe the automated church billing responsibility correctly', () => {
    const terms = read('terms-of-use.html');
    const flow = read('system-flow.html');
    assert.match(terms, /BelieversMeet, rather than the Church Admin, automatically calculates and issues a subscription invoice/);
    assert.match(terms, /BelieversMeet platform merchant account/);
    assert.match(terms, /designated BelieversMeet Super Admin account oversees platform billing/);
    assert.match(terms, /Church Admins remain able to sign in and access Subscriptions &amp; Billing/);
    assert.match(flow, /How church subscriptions and invoices work/);
    assert.match(flow, /BelieversMeet issues the invoice/);
    assert.match(flow, /platform Pesapal merchant account/);
    assert.match(flow, /When a subscription expires/);
});

test('The old failed pre-provider invoice is voided without deleting payment or attempt history', () => {
    const sql = read('supabase/migrations/20261220172743_subscription_invoice_automation_and_super_admin_receipts.sql');
    assert.match(sql, /The church billing identity could not be loaded/);
    assert.match(sql, /SET status = 'void'/);
    assert.match(sql, /preserved_payment_and_attempt_history/);
    assert.match(sql, /'subscription_invoice_voided'/);
});
