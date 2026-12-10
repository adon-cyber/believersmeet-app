const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8').replace(/\r\n/g, '\n');

test('unaffiliated signed-in donors may choose an approved church; affiliated members cannot redirect giving', () => {
  const source = read('api/pesapal-checkout.js');
  assert.match(source, /if \(authenticatedUser && profile\?\.church_id\)/);
  assert.match(source, /churchId = String\(profile\.church_id\)\.trim\(\)/);
  assert.match(source, /churchId = requestedChurchId/);
  assert.match(source, /Choose an approved church before proceeding with your donation/);
  assert.match(source, /String\(church\.status \|\| ''\)\.toLowerCase\(\) !== 'approved'/);
  assert.match(source, /!church\.pesapal_consumer_key \|\| !church\.pesapal_consumer_secret/);
});

test('donation verification preserves explicit Pesapal Pending Payment without mutating the transaction', () => {
  const source = read('api/pesapal-verify.js');
  const pending = source.indexOf('statusData.__pesapalPendingPayment === true');
  const pendingEnd = source.indexOf('// Verify the returned merchant reference.', pending);
  const update = source.indexOf('.update({', pendingEnd);
  assert.ok(pending >= 0, 'donation verifier recognizes the provider pending marker');
  assert.ok(pendingEnd > pending, 'the pending branch has a clear end before normal status verification');
  assert.ok(update > pendingEnd, 'the terminal-status update remains after the complete pending branch');
  const branch = source.slice(pending, pendingEnd);
  assert.match(branch, /transaction\.pesapal_tracking_id !== orderTrackingId/);
  assert.match(branch, /latestTransaction\.merchant_reference !== merchantReference/);
  assert.match(branch, /latestTransaction\.pesapal_tracking_id !== orderTrackingId/);
  assert.match(branch, /const allowedSavedStatuses = \[\s*'PENDING',\s*'COMPLETED',\s*'FAILED',\s*'REVERSED'\s*\]/);
  assert.match(branch, /res\.status\(202\)/);
  assert.match(branch, /verified: !remainsPending/);
  assert.match(branch, /pending: remainsPending/);
  assert.match(branch, /Do not submit another payment/);
  assert.doesNotMatch(branch, /\.update\s*\(/, 'pending response must not mutate transaction state');
  assert.match(source, /providerStatus === '500'/);
  assert.match(source, /providerMessage\.toLowerCase\(\) === 'pending payment'/);
});

test('donation verification treats Pesapal INVALID as review, not failure', () => {
  const source = read('api/pesapal-verify.js');
  assert.match(source, /if \(status === 'FAILED'\) return 'FAILED'/);
  assert.doesNotMatch(source, /status === 'FAILED' \|\| status === 'INVALID'/);
  const invalid = source.indexOf("providerDescription === 'INVALID'");
  const invalidEnd = source.indexOf('const verifiedStatus = mapPesapalStatus(providerDescription);', invalid);
  const update = source.indexOf('.update({', invalidEnd);
  assert.ok(invalid >= 0, 'INVALID provider response has a dedicated review branch');
  assert.ok(invalidEnd > invalid, 'the INVALID review branch ends before normal status mapping');
  assert.ok(update > invalidEnd, 'the terminal-status update is after the complete INVALID review branch');
  const branch = source.slice(invalid, invalidEnd);
  assert.match(branch, /verified: false/);
  assert.match(branch, /payment_review_required: true/);
  assert.match(branch, /status: transaction\.status/);
  assert.match(branch, /Do not pay again/);
  assert.doesNotMatch(branch, /\.update\s*\(/, 'INVALID review must not mutate transaction state');
});

test('donation and event-ticket IPNs both acknowledge a verified Pending Payment without fulfillment', () => {
  const source = read('api/pesapal-ipn.js');
  assert.match(source, /const payment = await readJson\([\s\S]{0,180}true\s*\)/);
  assert.match(source, /payment\.\_\_pesapalPendingPayment === true/);
  assert.match(source, /leave the saved payment status and any fulfillment\/accounting state alone/);
});

test('public donor checkout hides workspace navigation and returns to the selected church', () => {
  const giving = read('giving.html');
  const workspaceNav = read('js/workspace-nav.js');
  const publicChurch = read('js/public-church.js');

  assert.match(giving, /params\.has\('church_id'\)/);
  assert.match(giving, /bm-public-donor-mode/);
  assert.match(giving, /id="public-donor-header"/);
  assert.match(giving, /id="public-donor-back"/);
  assert.match(giving, /public-church\.html\?id=/);
  assert.match(giving, /#navbar/);
  assert.match(workspaceNav, /bm-public-donor-mode/);
  assert.match(workspaceNav, /root\.replaceChildren\(\)/);
  assert.match(publicChurch, /giving\.html\?church_id=/);
});

test('giving page keeps its navigation, checkout form and footer inside the document body', () => {
  const source = read('giving.html');
  const bodyClose = source.indexOf('</body>');
  const navigation = source.indexOf('<!-- Navigation Header Container -->');
  const main = source.indexOf('<main');
  assert.ok(navigation >= 0 && navigation < bodyClose);
  assert.ok(main > navigation && main < bodyClose);
  assert.equal(source.split('</body>').length - 1, 1);
});

test('giving form destination is clear and currency input supports USD cents', () => {
  const source = read('giving.html');
  assert.match(source, /id="giving-destination-note"/);
  assert.match(source, /function updateGivingDestinationNote\(\)/);
  assert.match(source, /Your online gift will be directed to/);
  assert.match(source, /customAmount\.step = usesWholeUnits \? '1' : '0\.01'/);
  assert.match(source, /customAmount\.min = usesWholeUnits \? '1' : '0\.01'/);
  assert.match(source, /result\.payment_review_required === true/);
  assert.match(source, /result\.pending === true/);
});

test('public church giving displays published bank, mobile money and Airtel details only', () => {
  const html = read('public-church.html');
  const script = read('js/public-church.js');
  assert.match(html, /id="airtel-details-card"/);
  assert.match(html, /id="airtel-number"/);
  assert.match(html, /id="airtel-name"/);
  assert.match(script, /givingData\?\.airtel_number/);
  assert.match(script, /givingData\?\.airtel_name/);
  assert.match(script, /airtelDetailsCard\.classList\.toggle\('hidden', !hasAirtel\)/);
  assert.match(html, /Settlement is subject to the church's payment-provider arrangements/);
});

test('terms of use is broad and linked from the homepage and giving/public church pages', () => {
  const terms = read('terms-of-use.html');
  for (const section of [
    'Agreement to these terms', 'Eligibility and account responsibilities',
    'Church, administrator and organiser responsibilities', 'Acceptable use',
    'Donations, giving and payment processing', 'Church subscriptions, trials and billing',
    'Personal information and communications', 'Third-party services and links',
    'Service disclaimers and limits of liability', 'Governing law and disputes'
  ]) assert.ok(terms.includes(section), 'missing terms section: ' + section);
  assert.match(terms, /not legal advice/);
  assert.match(read('index.html'), /href="terms-of-use\.html">Terms of Use/);
  assert.match(read('giving.html'), /href="terms-of-use\.html">Terms of Use/);
  assert.match(read('public-church.html'), /href="terms-of-use\.html">Terms of Use/);
});

test('member and church registration require acceptance of the Terms of Use', () => {
  const member = read('join-church.html');
  const church = read('register-church.html');
  assert.match(member, /id="terms-acceptance" type="checkbox" required/);
  assert.match(member, /href="terms-of-use\.html"/);
  assert.match(church, /id="terms-acceptance" type="checkbox"/);
  assert.match(church, /termsAcceptance\?\.checked/);
  assert.match(church, /Please read and accept the BelieversMeet Terms of Use/);
});

test('the shared footer exposes the Terms of Use across pages and trial-expiry support is BelieversMeet-owned', () => {
  const sharedFooter = read('js/footer.js');
  const expiry = read('subscription-expired.html');
  assert.match(sharedFooter, /href="terms-of-use\.html"/);
  assert.match(expiry, /mailto:adoniakasango@gmail\.com/);
  assert.doesNotMatch(expiry, /reostec/i);
  assert.match(expiry, /href="terms-of-use\.html"/);
});

test('developer profile no longer contains unrelated company references and homepage contact details use Uganda numbers', () => {
  const about = read('about-developer.html');
  const home = read('index.html');
  assert.doesNotMatch(about, /REOSTEC|Scoasoft|Reocare|Reorent/i);
  assert.doesNotMatch(home, /\+257|\+25777778443/);
  assert.match(about, /Developer &amp; Product Lead/);
  assert.match(about, /BelieversMeet/);
  assert.match(home, /href="about-developer\.html"/);
});
