const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

const sources = [
    'social_media',
    'friend_family',
    'church_or_ministry',
    'search_engine',
    'event_conference',
    'online_advertisement',
    'website_article',
    'other',
    'prefer_not_to_say'
];

test('Homepage referral prompt carries an optional choice into the registration journey', () => {
    const html = read('index.html');
    assert.match(html, /id="how-did-you-hear"/);
    assert.match(html, /How did you hear about BelieversMeet\?/);
    assert.match(html, /id="homepage-referral-source"/);
    assert.match(html, /sessionStorage\.setItem\('bm_referral_source'/);
    assert.match(html, /window\.location\.href = 'signup\.html'/);
    for (const source of sources) assert.match(html, new RegExp('value="' + source + '"'));
});

test('Member registration validates and forwards the optional referral category', () => {
    const html = read('join-church.html');
    const edge = read('supabase/functions/member-signup/index.ts');
    assert.match(html, /id="referral-source"/);
    assert.match(html, /validReferralSources\.has\(referralSource\)/);
    assert.match(html, /referralSource \}/);
    assert.match(edge, /const REFERRAL_SOURCES = new Set/);
    assert.match(edge, /!REFERRAL_SOURCES\.has\(referralSource\)/);
    assert.match(edge, /account_identity_type: "member"/);
    assert.match(edge, /referral_source: referralSource/);
    for (const source of sources) assert.ok(edge.includes('"' + source + '"'));
});

test('Church registration preserves the referral category through email-verification drafts', () => {
    const html = read('register-church.html');
    assert.match(html, /id="referral-source"/);
    assert.match(html, /referralSource: VALID_REFERRAL_SOURCES\.has/);
    assert.match(html, /draft\.referralSource/);
    assert.match(html, /referral_source: \$\('referral-source'\)\.value/);
    assert.match(html, /account_identity_type: 'church'/);
});

test('Referral attribution is private, validated, resilient and aggregate-only', () => {
    const sql = read('supabase/migrations/20261213083800_add_signup_referral_attribution.sql');
    assert.match(sql, /CREATE TABLE IF NOT EXISTS private\.signup_attributions/);
    assert.match(sql, /ALTER TABLE private\.signup_attributions ENABLE ROW LEVEL SECURITY/);
    assert.match(sql, /REVOKE ALL ON TABLE private\.signup_attributions FROM PUBLIC, anon, authenticated, service_role/);
    assert.match(sql, /CREATE TRIGGER on_auth_user_signup_attribution[\s\S]*?AFTER INSERT ON auth\.users/);
    assert.match(sql, /NEW\.raw_user_meta_data ->> 'referral_source'/);
    assert.match(sql, /WHEN OTHERS THEN[\s\S]*?RETURN NEW/);
    assert.match(sql, /public\.is_super_admin\(\)/);
    assert.match(sql, /GROUP BY a\.account_type, a\.referral_source/);
    assert.match(sql, /REVOKE ALL ON FUNCTION public\.super_admin_get_signup_attribution_summary/);
    assert.match(sql, /GRANT EXECUTE ON FUNCTION public\.super_admin_get_signup_attribution_summary\(integer\) TO authenticated/);
    assert.doesNotMatch(sql, /GRANT SELECT ON TABLE private\.signup_attributions/);
});

test('Super Admin reports only aggregate referral-source counts and the Privacy Notice discloses the optional category', () => {
    const html = read('super-admin.html');
    const js = read('js/super-admin.js');
    const privacy = read('privacy-notice.html');
    assert.match(html, /id="signup-attribution-section"/);
    assert.match(html, /id="signup-attribution-tbody"/);
    assert.match(js, /rpc\('super_admin_get_signup_attribution_summary'/);
    assert.match(js, /p_days: 90/);
    assert.match(js, /loadSignupAttributionSummary\(\)/);
    assert.match(privacy, /Optional referral information/);
    assert.match(privacy, /aggregate referral-source counts/);
    assert.match(privacy, /Optional referral-source category/);
});
