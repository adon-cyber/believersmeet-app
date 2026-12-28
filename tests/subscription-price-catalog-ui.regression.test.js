import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';

const readRepoFile = path => readFile(new URL(path, import.meta.url), 'utf8');

test('Super Admin workspace exposes a controlled subscription price catalogue section', async () => {
    const html = await readRepoFile('../super-admin.html');
    assert.match(html, /id="billing-price-catalog-section"/);
    assert.match(html, /id="billing-price-catalog-status"/);
    assert.match(html, /id="billing-price-catalog-list"/);
    assert.match(html, /Existing subscription and invoice price snapshots are never rewritten/);
    assert.match(html, /KES 1,500 \+ KES 3 per additional member/);
    assert.match(html, /TZS 40,000 \+ TZS 150 per additional member/);
    assert.match(html, /USD 9\.99 \+ USD 0\.05 per additional member/);
    assert.match(html, /remain disabled for new church approvals until the platform Pesapal merchant confirms/);
    assert.match(html, /RWF and ZMW are not in the subscription catalogue yet/);
});

test('Super Admin billing loads subscription prices only through the protected RPC', async () => {
    const js = await readRepoFile('../js/super-admin-billing.js');
    assert.match(js, /client\.rpc\("super_admin_list_subscription_price_catalog"\)/);
    assert.match(js, /client\.rpc\("super_admin_set_subscription_price_catalog"/);
    assert.doesNotMatch(js, /\.from\(["']subscription_price_catalog["']\)/);
    assert.match(js, /p_currency:\s*currency/);
    assert.match(js, /p_monthly_base_fee:\s*baseFee/);
    assert.match(js, /p_monthly_additional_member_fee:\s*additionalFee/);
    assert.match(js, /p_is_enabled:\s*enabled/);
    assert.match(js, /p_provider_confirmation_reference:\s*reference/);
});

test('Price catalogue is optional until the reviewed migration exists', async () => {
    const js = await readRepoFile('../js/super-admin-billing.js');
    assert.match(js, /results\.slice\(0, 4\)/);
    assert.match(js, /if \(results\[5\]\.error\)/);
    assert.match(js, /Existing billing reports remain available/);
});

test('Currency precision comes from ISO metadata with correct TZS fallback', async () => {
    const js = await readRepoFile('../js/super-admin-billing.js');
    assert.match(js, /row\.minor_unit_exponent/);
    assert.match(js, /UGX:\s*0,\s*RWF:\s*0,\s*KES:\s*2,\s*TZS:\s*2,\s*USD:\s*2,\s*ZMW:\s*2/);
    assert.doesNotMatch(js, /currency === "UGX" \|\| currency === "TZS" \? 0 : 2/);
});

test('Non-UGX activation requires a Pesapal confirmation reference in the UI', async () => {
    const js = await readRepoFile('../js/super-admin-billing.js');
    assert.match(js, /enabled && currency !== "UGX" && reference\.length < 6/);
    assert.match(js, /Pesapal API 3\/live merchant support confirmation reference is required/);
});


test('Approved regional prices are seeded disabled and renewals use saved subscription fee snapshots', async () => {
    const migration = await readRepoFile('../supabase/migrations/20261220210000_super_admin_subscription_price_catalog_controls.sql');
    assert.match(migration, /\('KES'::text, 1500\.00::numeric, 3\.00::numeric\)/);
    assert.match(migration, /\('TZS'::text, 40000\.00::numeric, 150\.00::numeric\)/);
    assert.match(migration, /\('USD'::text, 9\.99::numeric, 0\.05::numeric\)/);
    assert.match(migration, /is_enabled = false/);
    assert.match(migration, /provider_confirmation_reference/);
    assert.match(migration, /v_base_fee := v_subscription\.base_fee \* v_months/);
    assert.match(migration, /v_additional_fee := v_subscription\.additional_member_fee \* v_months/);

    assert.match(migration, /ADD COLUMN IF NOT EXISTS pricing_version integer NOT NULL DEFAULT 1/);
    assert.ok(migration.includes('NEW.pricing_version := v_pricing_version'));
    assert.ok(migration.includes('v_subscription.pricing_version'));
    assert.ok(migration.includes("'pricing_version', v_invoice.pricing_version"));
    assert.ok(migration.includes('NEW.currency := OLD.currency'));
    assert.ok(migration.includes('NEW.base_fee := OLD.base_fee'));
    assert.ok(migration.includes('NEW.included_members := OLD.included_members'));
    assert.ok(migration.includes('NEW.additional_member_fee := OLD.additional_member_fee'));
    assert.ok(migration.includes('NEW.pricing_version := OLD.pricing_version'));
    assert.ok(migration.includes('pc.monthly_base_fee = NEW.base_fee'));
    assert.ok(migration.includes('pc.monthly_additional_member_fee = NEW.additional_member_fee'));
    assert.ok(migration.includes('FOR SHARE'));
    assert.ok(migration.includes('BEFORE INSERT OR UPDATE ON public.church_subscriptions'));
    const overviewStart = migration.indexOf('CREATE OR REPLACE FUNCTION public.get_my_church_subscription_overview()');
    const overviewEnd = migration.indexOf('$function$;', overviewStart);
    assert.ok(overviewStart >= 0 && overviewEnd > overviewStart);
    const overviewFunction = migration.slice(overviewStart, overviewEnd);
    assert.ok(overviewFunction.includes("'monthly_base_fee', v_subscription.base_fee"));
    assert.ok(overviewFunction.includes("'monthly_additional_member_fee', v_subscription.additional_member_fee"));
    assert.ok(overviewFunction.includes("'pricing_version', v_subscription.pricing_version"));
    assert.doesNotMatch(overviewFunction, /subscription_price_catalog/);

    const snapshotStart = migration.indexOf('CREATE OR REPLACE FUNCTION public.issue_due_church_subscription_invoices()');
    const snapshotEnd = migration.indexOf('$function$;', snapshotStart);
    assert.ok(snapshotStart >= 0 && snapshotEnd > snapshotStart);
    const snapshotFunction = migration.slice(snapshotStart, snapshotEnd);
    assert.doesNotMatch(snapshotFunction, /subscription_price_catalog/);
});


test('Church registration assigns currencies only to explicitly supported countries', async () => {
    const html = await readRepoFile('../register-church.html');
    assert.match(html, /const COUNTRY_CURRENCY = \{ UG: 'UGX', KE: 'KES', TZ: 'TZS' \};/);
    assert.doesNotMatch(html, /OTHER:\s*['"]USD['"]/);
    assert.match(html, /if \(country === 'OTHER'\)[\s\S]*?must verify the country, payment methods and settlement currency/);
    assert.match(html, /if \(countrySelection === 'OTHER'\)[\s\S]*?Subscription billing has not been configured/);
    assert.match(html, /\$\('other-country-code'\)\.addEventListener\('input',[\s\S]*?updateChurchBillingCurrency\(\)/);
    assert.match(html, /Other countries require country-by-country billing configuration/);
});


test('Vercel ignores work branches and deploys the General Preview release branch', async () => {
    const config = JSON.parse(await readRepoFile('../vercel.json'));
    assert.equal(
        config.ignoreCommand,
        'case "$VERCEL_ENV:$VERCEL_GIT_COMMIT_REF" in preview:work/events-ticket-qr-*|preview:work/event-coupon-*|preview:work/believersmeet-ai-*) exit 1;; *:work/*) exit 0;; *) exit 1;; esac'
    );
    assert.match(config.ignoreCommand, /preview:work\/events-ticket-qr-\*\|preview:work\/event-coupon-\*\|preview:work\/believersmeet-ai-\*\) exit 1/);
    assert.match(config.ignoreCommand, /\*:\s*work\/\*\) exit 0/);
    assert.doesNotMatch(config.ignoreCommand, /work\/pesapal-only-gateway-foundation/);
});


test('Church registration OTP validator accepts valid addresses containing s', async () => {
    const html = await readRepoFile('../register-church.html');
    const start = html.indexOf('async function issueChurchRegistrationOtpChallenge');
    const end = html.indexOf('async function requestChurchApplicationOtp', start);
    assert.ok(start >= 0 && end > start, 'OTP challenge validator must exist');
    const otpValidator = html.slice(start, end);
    const regexLine = otpValidator.match(/if \(!(.+)\.test\(normalizedEmail\)\)/)?.[1];
    assert.ok(regexLine?.startsWith('/') && regexLine.endsWith('/'), 'OTP challenge must use a regex literal');
    const emailPattern = new RegExp(regexLine.slice(1, -1));
    assert.equal(emailPattern.test('pastors@example.com'), true);
    assert.equal(emailPattern.test('admin@example.com'), true);
    assert.equal(emailPattern.test('not-an-email'), false);
    assert.ok(
        otpValidator.includes(String.raw`/^[^\s@]+@[^\s@]+\.[^\s@]+$/`),
        'OTP challenge validator must use whitespace escapes, not literal backslash/s exclusions'
    );
    assert.ok(
        !otpValidator.includes(String.raw`/^[^\\s@]`),
        'OTP challenge validator must not contain the double-escaped character class'
    );
});


test('Church Admin subscription page offers 1, 2, 3, 6 and 12 month billing terms', async () => {
    const html = await readRepoFile('../subscriptions.html');
    const js = await readRepoFile('../js/subscriptions.js');
    const api = await readRepoFile('../api/subscription-checkout.js');
    const migration = await readRepoFile('../supabase/migrations/20261221094117_subscription_multi_month_billing_terms.sql');

    for (const [term,label] of [
        ['monthly','1 Month'],
        ['two_months','2 Months'],
        ['quarterly','3 Months'],
        ['six_months','6 Months'],
        ['annual','12 Months · Save 20%']
    ]) {
        assert.match(html, new RegExp('data-subscription-term="' + term + '"'));
        assert.ok(js.includes("interval: '" + term + "'"));
    }
    assert.match(html, /data-subscription-term="two_months" class="hidden/);
    assert.match(html, /data-subscription-term="quarterly" class="hidden/);
    assert.match(html, /data-subscription-term="six_months" class="hidden/);
    assert.match(html, /20% discount applies to 12 months only/);
    assert.match(js, /const months = selectedTerm\.months/);
    assert.match(js, /selectedTerm\.interval === 'annual' \? 0\.20 : 0/);
    assert.match(api, /'monthly', 'two_months', 'quarterly', 'six_months', 'annual'/);
    assert.match(migration, /make_interval\(months => v_months\)/);
    assert.match(migration, /billing_interval IN \('monthly','two_months','quarterly','six_months','annual'\)/);
    assert.match(migration, /billing_interval = 'annual' AND discount_percentage = 20/);
    assert.match(migration, /billing_period_months/);
    assert.match(migration, /supported_billing_terms/);
    assert.match(js, /supportedBillingIntervals: \['monthly', 'annual'\]/);
    assert.match(js, /Array\.isArray\(sub\.supported_billing_terms\)/);
    assert.match(js, /button\.classList\.toggle\('hidden', !available\)/);
});
