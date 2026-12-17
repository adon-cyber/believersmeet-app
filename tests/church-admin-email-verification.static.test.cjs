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
    assert.ok(page.includes('await requestChurchApplicationOtp(client, email, { challengeAlreadyIssued: true })'));
    assert.ok(page.includes('verificationMode: verificationPending ? churchEmailOtpMode : null'));
    assert.match(page, /client\.auth\.signInWithOtp\(\{\s*email:\s*verifyEmail,\s*options:\s*\{\s*shouldCreateUser:\s*false,\s*emailRedirectTo:\s*redirectUrl\s*\}\s*\}\)/);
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

test('Every Church Admin signup, sign-in and resend OTP is preceded by a server-issued registration challenge', () => {
    const page = read('register-church.html');
    assert.match(page, /async function issueChurchRegistrationOtpChallenge\(client, email\)/);
    assert.match(page, /client\.functions\.invoke\('church-registration-otp-challenge'/);

    const requestStart = page.indexOf('async function requestChurchApplicationOtp');
    const requestEnd = page.indexOf('function showEmailVerification', requestStart);
    const requestBlock = page.slice(requestStart, requestEnd);
    assert.ok(requestStart >= 0 && requestEnd > requestStart);
    assert.ok(requestBlock.indexOf('await issueChurchRegistrationOtpChallenge(client, normalizedEmail)') <
        requestBlock.indexOf('client.auth.signInWithOtp({'));

    const signupStart = page.indexOf('client.auth.signUp({');
    const signupChallenge = page.lastIndexOf('await issueChurchRegistrationOtpChallenge(client, email)', signupStart);
    assert.ok(signupStart >= 0 && signupChallenge >= 0 && signupChallenge < signupStart);

    const resendStart = page.indexOf("resendButton.addEventListener('click'");
    const resendEnd = page.indexOf('updateCooldown();', resendStart);
    const resendBlock = page.slice(resendStart, resendEnd);
    assert.ok(resendStart >= 0 && resendEnd > resendStart);
    const sendPositions = [
        resendBlock.indexOf('client.auth.signInWithOtp({'),
        resendBlock.indexOf('client.auth.resend({')
    ].filter(position => position >= 0);
    assert.equal(sendPositions.length, 2);
    assert.ok(
        resendBlock.indexOf('await issueChurchRegistrationOtpChallenge(client, verifyEmail)') <
        Math.min(...sendPositions)
    );
});

test('Registration OTP challenge migration binds the signed OTP time to a live single-use challenge', () => {
    const migration = read('supabase/migrations/20261216170039_bind_church_application_otp_to_registration_challenge.sql');
    assert.match(migration, /CREATE TABLE private\.church_registration_otp_challenges/);
    assert.match(migration, /CREATE OR REPLACE FUNCTION public\.issue_church_registration_otp_challenge/);
    assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.issue_church_registration_otp_challenge\(text, text\)[\s\n]+TO service_role/);
    assert.match(migration, /REVOKE ALL ON FUNCTION public\.issue_church_registration_otp_challenge\(text, text\)[\s\n]+FROM PUBLIC, anon, authenticated/);
    assert.match(migration, /ORDER BY c\.issued_at DESC[\s\S]*FOR UPDATE/);
    assert.match(migration, /v_recent_email_otp_at < v_challenge_issued_at/);
    assert.match(migration, /date_trunc\('second', pg_catalog\.clock_timestamp\(\)\)/);
    assert.match(migration, /SET consumed_at = pg_catalog\.clock_timestamp\(\)/);
    assert.match(migration, /expires_at > v_now/);
    assert.match(migration, /LANGUAGE plpgsql[\s\S]*VOLATILE/);
});

test('Challenge issuer Edge Function is app-origin limited and uses server-side service credentials', () => {
    const fn = read('supabase/functions/church-registration-otp-challenge/index.ts');
    const config = read('supabase/config.toml');
    assert.match(config, /\[functions\.church-registration-otp-challenge\][\s\S]*?verify_jwt = false/);
    assert.match(fn, /isAllowedOrigin\(origin\)/);
    assert.match(fn, /https:\/\/believersmeet-app-git-staging-adoniakasango-3522s-projects\.vercel\.app/);
    assert.doesNotMatch(fn, /https:\/\/believersmeet-app\.vercel\.app/);
    assert.match(fn, /cf-connecting-ip/);
    assert.match(fn, /crypto\.subtle\.sign\("HMAC"/);
    assert.match(fn, /SUPABASE_SERVICE_ROLE_KEY/);
    assert.match(fn, /rpc\("issue_church_registration_otp_challenge"/);
    assert.match(fn, /Cache-Control/);
    assert.doesNotMatch(fn, /console\.log\([^\n]*email/i);
});

test('Auth guide documents both signup and existing-account OTP templates', () => {
    const guide = read('docs/AUTH_SECURITY_AND_EMAIL_DELIVERY.md');
    assert.match(guide, /Confirm sign up/);
    assert.match(guide, /Magic link or OTP/);
    assert.match(guide, /shouldCreateUser:\s*false/);
    assert.match(guide, /recent.*OTP/i);
});
