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
    assert.match(html, /KES, TZS and USD remain disabled/);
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
