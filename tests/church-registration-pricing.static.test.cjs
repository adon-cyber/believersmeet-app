const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const html = fs.readFileSync(
    path.join(__dirname, '..', 'register-church.html'),
    'utf8'
);

test('church registration shares the in-flight approved-pricing lookup', () => {
    assert.match(html, /let currencyCataloguePromise = null;/);
    assert.match(html, /if \(!currencyCataloguePromise\) \{/);
    assert.match(html, /return currencyCataloguePromise;/);
    assert.match(html, /currencyCataloguePromise = null;\s*throw error;/);
    assert.match(html, /async function ensurePricingCatalogueReady\(client = null\)/);
    assert.match(html, /await loadEnabledCurrencies\(activeClient\);/);
});

test('Next waits for approved subscription pricing before validating Step 1', () => {
    assert.match(
        html,
        /\$\('next-to-step-2'\)\.addEventListener\('click', async \(\) => \{[\s\S]*?await ensurePricingCatalogueReady\(client\);[\s\S]*?validateChurchDetails\(\);/
    );
    assert.match(html, /button\.textContent = 'Checking subscription pricing…';/);
});

test('form submission waits for pricing when submitted directly from Step 1', () => {
    assert.match(
        html,
        /if \(\$\('step-2-container'\)\.classList\.contains\('hidden'\)\) \{[\s\S]*?await ensurePricingCatalogueReady\(client\);[\s\S]*?validateChurchDetails\(\);/
    );
});

test('final application submission rechecks pricing before validating church details', () => {
    assert.match(
        html,
        /const client = await waitForSupabase\(\);\s*await ensurePricingCatalogueReady\(client\);\s*const church = validateChurchDetails\(\);/
    );
});
test('registration form sizing excludes checkboxes and radio controls from full-width text input styles', () => {
    assert.match(html, /input:not\(\[type="file"\]\):not\(\[type="checkbox"\]\):not\(\[type="radio"\]\)/);
    assert.match(html, /input:not\(\[type="file"\]\):not\(\[type="checkbox"\]\):not\(\[type="radio"\]\):focus/);
    assert.match(html, /id="terms-acceptance" type="checkbox" class="[^"]*h-4 w-4[^"]*flex-shrink-0/);
});
