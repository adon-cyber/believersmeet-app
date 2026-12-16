const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('Church Admin registration requires fresh email OTP for new and existing sessions', () => {
    const page = read('register-church.html');
    assert.ok(page.includes('client.auth.signUp('));
    assert.ok(page.includes('client.auth.verifyOtp({'));
    assert.ok(page.includes("type: 'email'"));
    assert.ok(page.includes('client.auth.signInWithOtp({'));
    assert.ok(page.includes('shouldCreateUser: false'));
    assert.ok(page.includes("churchEmailOtpMode === 'signin'"));
    assert.ok(page.includes('churchEmailOtpVerifiedAt'));
    assert.ok(page.includes('CHURCH_EMAIL_OTP_FRESH_MS'));
    assert.ok(page.includes("showEmailVerification(email, 'signup')"));
    assert.ok(page.includes('await requestChurchApplicationOtp(client, applicantEmail)'));
    assert.ok(page.includes('await requestChurchApplicationOtp(client, email)'));
    assert.ok(page.includes('verificationMode: verificationPending ? churchEmailOtpMode : null'));
    assert.ok(page.includes("signInWithOtp({\n                                email: verifyEmail,"));
    assert.ok(!page.includes('if (!session) {\n                    showEmailVerification(email);\n                    return;\n                }\n                saveDraft(false);'));
});

test('An existing Auth session cannot reuse an earlier OTP for a new church application', () => {
    const page = read('register-church.html');
    assert.ok(!page.includes('getRecentEmailOtpTimestamp'));
    const initialize = page.slice(
        page.indexOf('async function initializeRegistration'),
        page.indexOf("if (currentProfile.church_id)")
    );
    assert.match(initialize, /churchEmailOtpVerifiedAt = 0;/);
    const otpGateStart = page.indexOf('if (!churchEmailOtpVerifiedAt');
    const otpGateEnd = page.indexOf('const profile = await waitForProfile', otpGateStart);
    assert.ok(otpGateStart >= 0 && otpGateEnd > otpGateStart);
    assert.match(page.slice(otpGateStart, otpGateEnd), /await requestChurchApplicationOtp\(client, applicantEmail\)/);
    const verifyStart = page.indexOf('client.auth.verifyOtp({');
    const verifyEnd = page.indexOf('catch (verifyError)', verifyStart);
    assert.ok(verifyStart >= 0 && verifyEnd > verifyStart);
    assert.match(page.slice(verifyStart, verifyEnd), /churchEmailOtpVerifiedAt = Date\.now\(\)/);
});

test('Church Admin application RPCs require a recent server-verified email OTP claim', () => {
    const migration = read('supabase/migrations/20261216101942_require_recent_email_otp_for_church_applications.sql');
    assert.match(migration, /CREATE OR REPLACE FUNCTION private\.assert_recent_email_otp\(\)/);
    assert.match(migration, /u\.email_confirmed_at IS NOT NULL/);
    assert.match(migration, /auth\.jwt\(\) -> 'amr'/);
    assert.match(migration, /'otp', 'email\/signup', 'magiclink'/);
    assert.match(migration, /INTERVAL '15 minutes'/);
    assert.match(migration, /REVOKE ALL ON FUNCTION private\.assert_recent_email_otp\(\)/);
    const submit = migration.slice(
        migration.indexOf('CREATE OR REPLACE FUNCTION public.submit_church_application(p_name'),
        migration.indexOf('CREATE OR REPLACE FUNCTION public.resubmit_church_application(p_name')
    );
    const resubmit = migration.slice(migration.indexOf('CREATE OR REPLACE FUNCTION public.resubmit_church_application(p_name'));
    assert.match(submit, /PERFORM private\.assert_recent_email_otp\(\)/);
    assert.match(resubmit, /PERFORM private\.assert_recent_email_otp\(\)/);
});

test('Auth guide documents both signup and existing-account OTP templates', () => {
    const guide = read('docs/AUTH_SECURITY_AND_EMAIL_DELIVERY.md');
    assert.match(guide, /Confirm sign up/);
    assert.match(guide, /Magic link or OTP/);
    assert.match(guide, /shouldCreateUser:\s*false/);
    assert.match(guide, /recent.*OTP/i);
});
