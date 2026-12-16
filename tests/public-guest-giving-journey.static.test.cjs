const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8').replace(/^\uFEFF/, '').replace(/\r\n/g, '\n');

test('public church online giving carries the selected church into the shared checkout', () => {
    const church = read('public-church.html');
    const churchScript = read('js/public-church.js');

    assert.match(church, /Continue to Secure Online Giving/);
    assert.match(church, /No BelieversMeet account or sign-in is needed/);
    assert.match(churchScript, /function handleOnlineGiving\(\)/);
    assert.match(churchScript, /giving\.html\?church_id=\$\{encodeURIComponent\(currentChurchId\)\}/);
});

test('public giving explains guest checkout and that guest gifts are not in member history', () => {
    const giving = read('giving.html');

    assert.match(giving, /id="guest-giving-explainer"/);
    assert.match(giving, /Give as a guest — no account or sign-in required/);
    assert.match(giving, /Guest gifts are not linked to a BelieversMeet account/);
    assert.match(giving, /will not appear in My Giving History/);
    assert.match(giving, /guest-giving-explainer'\)\?\.classList\.remove\('hidden'\)/);
});

test('a church coming from a public profile is preselected and identified before payment', () => {
    const giving = read('giving.html');

    assert.match(giving, /requestedPublicGivingChurchId = new URLSearchParams\(window\.location\.search\)\.get\('church_id'/);
    assert.match(giving, /You came from \$\{selectedName\}'s public church profile/);
    assert.match(giving, /preselected as the receiving church/);
    assert.match(giving, /Change the selection only if you intend to support a different approved church/);
    assert.match(giving, /Your online gift will be directed to \$\{selectedName\}/);
    assert.match(giving, /Your signed-in account is linked to \$\{selectedName\}/);
});

test('homepage Giving entry explains guest giving', () => {
    const home = read('index.html');

    assert.match(home, /href="giving\.html"/);
    assert.match(home, /Guest giving does not require an account/);
});

test('signed-out visitors and provider returns use a standalone donor shell', () => {
    const giving = read('giving.html');

    assert.match(giving, /params\.has\('OrderTrackingId'\) && params\.has\('OrderMerchantReference'\)/);
    assert.match(giving, /#navbar \{ display: none !important; \}/);
    assert.match(giving, /if \(!loggedInUser\) \{[\s\S]{0,380}bm-public-donor-mode/);
    assert.match(giving, /if \(loggedInUser && !document\.documentElement\.classList\.contains\('bm-public-donor-mode'\)\)/);
    assert.match(giving, /Browse churches/);
});

test('public profile destination takes precedence for a guest, while an authenticated church member stays with their church', () => {
    const giving = read('giving.html');

    assert.match(giving, /selectedGivingChurchId = currentGivingIsSuperAdmin/);
    assert.match(giving, /profileChurchId \|\| requestedChurchId/);
    assert.match(giving, /currentGivingProfile\?\.church_id && !currentGivingIsSuperAdmin/);
});

test('direct bank and mobile-money instructions are distinguished from Pesapal checkout', () => {
    const church = read('public-church.html');
    const giving = read('giving.html');

    assert.match(church, /Prefer a direct transfer\? Use the church details below/);
    assert.match(church, /Online Pesapal checkout is available only when this church has completed its payment setup/);
    assert.match(church, /Direct transfers are separate from Pesapal checkout/);
    assert.match(giving, /Prefer not to use Pesapal\?/);
    assert.match(giving, /separate from online checkout/);
    assert.match(giving, /manual-giving-intro/);
});

test('phone calling code and payer country are explained separately', () => {
    const giving = read('giving.html');

    assert.match(giving, /Choose the calling code beside the phone field/);
    assert.match(giving, /Country \/ Region You Are Paying From/);
    assert.match(giving, /onlyCountries: \['ug', 'us', 'gb', 'ca', 'au', 'de', 'fr', 'nl', 'ie', 'za', 'ke', 'tz', 'rw', 'ng', 'gh'\]/);
    assert.match(giving, /Online checkout accepts UGX or USD/);
});

test('guest checkout stays on the server reservation RPC and never inserts a browser transaction', () => {
    const api = read('api/pesapal-checkout.js');

    assert.match(api, /let authenticatedUser = null/);
    assert.match(api, /const accessToken = getBearerToken\(req\)/);
    assert.match(api, /rpc\('begin_donation_checkout_attempt'/);
    assert.match(api, /p_user_id:\s*authenticatedUser\?\.id\s*\|\|\s*null/);
    assert.doesNotMatch(api, /\.from\(['"]transactions['"]\)\s*\.insert/);
});

test('Giving inline scripts remain syntactically valid after public guest-flow integration', () => {
    const giving = read('giving.html');
    const inlineScripts = [...giving.matchAll(/<script\b(?![^>]*\bsrc=)[^>]*>([\s\S]*?)<\/script>/gi)];

    assert.ok(inlineScripts.length > 0);
    inlineScripts.forEach((match, index) => {
        assert.doesNotThrow(() => new Function(match[1]), `Giving inline script ${index + 1} must parse`);
    });
});
