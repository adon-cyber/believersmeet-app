const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('Church registration treats a visitor without an Auth session as a normal guest', () => {
    const html = read('register-church.html');
    const initStart = html.indexOf('async function initializeRegistration()');
    const initEnd = html.indexOf('const passwordEyeIcon', initStart);
    assert.ok(initStart >= 0 && initEnd > initStart, 'registration initializer must exist');
    const initializer = html.slice(initStart, initEnd);

    assert.match(initializer, /client\.auth\.getSession\(\)/);
    assert.match(initializer, /if \(sessionData\?\.session\)/);
    assert.match(initializer, /client\.auth\.getUser\(\)/);
    assert.ok(
        initializer.indexOf('if (sessionData?.session)') < initializer.indexOf('client.auth.getUser()'),
        'getUser must only run after an existing session is confirmed'
    );
    assert.match(initializer, /AuthSessionMissingError/);
    assert.match(initializer, /user from sub claim in jwt does not exist/i);
    assert.match(initializer, /orphanedUserSession/);
    assert.match(initializer, /if \(!missingSession && !orphanedUserSession\) throw userError/);
    assert.match(initializer, /clearedOrphanedSession = orphanedUserSession/);
    assert.match(initializer, /client\.auth\.signOut\(\{ scope: 'local' \}\)/);
});

test('Church registration stops duplicate-email signups and offers sign-in/password recovery', () => {
    const html = read('register-church.html');
    assert.match(html, /Array\.isArray\(data\.user\.identities\) && data\.user\.identities\.length === 0/);
    assert.match(html, /showExistingAccount\(email\)/);
    assert.match(html, /BelieversMeet did not create another account/);
    assert.match(html, /login\.html\?resumeChurchRegistration=1/);
    assert.match(html, /forgot-password\.html/);
    assert.match(html, /auth\.resend\(\{/);
});

test('Church registration and ordinary member signup normalize email before Auth account creation', () => {
    const registration = read('register-church.html');
    const memberSignup = read('supabase/functions/member-signup/index.ts');
    const joinPage = read('join-church.html');
    const login = read('login.html');

    assert.match(registration, /\$\('pastor-email'\)\.value\.trim\(\)\.toLowerCase\(\)/);
    assert.match(memberSignup, /body\.email\.trim\(\)\.toLowerCase\(\)/);
    assert.doesNotMatch(memberSignup, /auth\.admin\.createUser|email_confirm\s*:/);
    assert.match(memberSignup, /emailVerificationRequired:\s*true/);
    assert.match(joinPage, /client\.auth\.signUp\(/);
    assert.match(joinPage, /emailRedirectTo:\s*redirectUrl/);
    assert.match(joinPage, /account_identity_type:\s*'member'/);
    assert.match(login, /login-email'\)\.value\.trim\(\)\.toLowerCase\(\)/);
});
test('Two-session database guard serializes logins and retains no more than two sessions', () => {
    const migration = read('supabase/migrations/20261211172024_enforce_two_auth_sessions_per_user.sql');
    assert.match(migration, /CREATE OR REPLACE FUNCTION private\.enforce_two_active_auth_sessions/);
    assert.match(migration, /pg_advisory_xact_lock/);
    assert.match(migration, /AFTER INSERT ON auth\.sessions/);
    assert.match(migration, /LIMIT 2/);
    assert.match(migration, /not_after IS NULL/);
    assert.match(migration, /refreshed_at AT TIME ZONE 'UTC'/);
    assert.match(migration, /REVOKE ALL ON FUNCTION private\.enforce_two_active_auth_sessions\(\)/);
    assert.doesNotMatch(migration, /GRANT EXECUTE ON FUNCTION private\.enforce_two_active_auth_sessions/);
});

test('Login page explains the two-session policy and does not log account identifiers', () => {
    const login = read('login.html');
    assert.match(login, /up to two devices can stay signed in/);
    assert.match(login, /least recently active session/);
    assert.doesNotMatch(login, /LOGIN SESSION CHECK/);
    assert.doesNotMatch(login, /console\.log\([^)]*userId/);
});

test('Church Admin email confirmation supports six-digit OTP verification and a safe app link', () => {
    const html = read('register-church.html');
    assert.match(html, /client\.auth\.verifyOtp\(\{/);
    assert.match(html, /email:\s*verifyEmail/);
    assert.match(html, /token,\s*type:\s*'email'/);
    assert.match(html, /maxlength="6" pattern="\[0-9\]\{6\}"/);
    assert.match(html, /if \(!\/\^\\d\{6\}\$\/\.test\(token\)\)/);
    const redirectStart = html.indexOf('function registrationVerifyRedirectUrl()');
    const redirectEnd = html.indexOf('\n    function ', redirectStart + 1);
    assert.ok(redirectStart >= 0 && redirectEnd > redirectStart, 'Church Admin email confirmation redirect helper must exist');
    const redirectHelper = html.slice(redirectStart, redirectEnd);
    assert.match(redirectHelper, /new URLSearchParams\(\{\s*verify:\s*'1'\s*\}\)/);
    assert.match(redirectHelper, /isOrganizationRegistration.*params\.set\('type', 'organization'\)/);
    assert.match(redirectHelper, /register-church\.html\?\$\{params\.toString\(\)\}/);
    assert.match(html, /client\.auth\.resend\(\{/);
    assert.match(html, /60000/);
    assert.match(html, /auth\.signOut\(\{ scope: 'local' \}\)/);
});

test('Ordinary member signup requires email OTP before church membership is linked', () => {
    const memberSignup = read('supabase/functions/member-signup/index.ts');
    const joinPage = read('join-church.html');
    const churchRegistration = read('register-church.html');

    assert.ok(memberSignup.includes('check_member_signup_request'));
    assert.ok(memberSignup.includes('p_join_code: hasInvitation ? "" : joinCode'));
    assert.ok(memberSignup.includes('invitationTokenIsValid'));
    assert.ok(memberSignup.includes('joinCode.length > 0'));
    assert.ok(memberSignup.includes('check_organization_member_invitation_signup'));
    assert.ok(memberSignup.includes('p_invitation_token: invitationToken'));
    assert.ok(memberSignup.includes('p_email: email'));
    assert.ok(memberSignup.includes('invitationAcceptedViaEmailOtp: hasInvitation'));
    assert.ok(memberSignup.includes('check?.request_allowed'));
    assert.ok(memberSignup.includes('check.church_code_valid'));
    assert.ok(memberSignup.includes('emailVerificationRequired: true'));
    assert.ok(!memberSignup.includes('adminClient.auth.admin.createUser'));
    assert.ok(!memberSignup.includes('email_confirm: true'));

    assert.ok(joinPage.includes("functions.invoke('member-signup'"));
    assert.ok(joinPage.includes('const signupPreflightBody = {'));
    assert.ok(joinPage.includes("joinCode: activeInvitationToken ? '' : churchCode"));
    assert.ok(joinPage.includes('signupPreflightBody.invitationToken = activeInvitationToken'));
    assert.ok(joinPage.includes('client.auth.signUp('));
    assert.ok(joinPage.includes('client.auth.verifyOtp('));
    assert.ok(joinPage.includes("type: 'email'"));
    assert.ok(joinPage.includes("type: 'signup'"));
    assert.ok(joinPage.includes('member-email-verification-panel'));
    assert.ok(joinPage.includes('member-resend-button'));
    assert.ok(joinPage.includes("client.rpc('join_church_by_code'"));
    assert.ok(joinPage.includes("client.rpc('accept_my_organization_member_invitation'"));
    assert.ok(joinPage.includes('pendingMemberInvitationToken'));
    assert.ok(joinPage.includes('const PENDING_MEMBER_JOIN_TTL_MS = 30 * 60 * 1000'));
    assert.ok(joinPage.includes('await acceptMemberInvitation(client, invitationToken)'));
    assert.ok(joinPage.indexOf('client.auth.verifyOtp(') < joinPage.indexOf('await acceptMemberInvitation(client, invitationToken)'));
    assert.ok(joinPage.includes('account_identity_type: \'member\''));
    assert.ok(joinPage.indexOf('client.auth.verifyOtp(') < joinPage.indexOf('await joinChurch(client, joinCode)'));
    assert.ok(!joinPage.includes('client.auth.signInWithPassword'));
    assert.ok(!joinPage.includes('localStorage.setItem(\'password\''));

    // Church Admin registration remains its own email-verified account-creation flow.
    assert.ok(churchRegistration.includes('client.auth.signUp'));
    assert.ok(churchRegistration.includes('client.auth.verifyOtp'));
    assert.ok(churchRegistration.includes('church-email-verification-panel'));
});
test('Church registration and login inline JavaScript parse', () => {
    for (const file of ['register-church.html', 'join-church.html', 'login.html']) {
        const html = read(file);
        const scripts = [...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)]
            .filter(([, attributes, body]) => !/\bsrc\s*=/.test(attributes) && body.trim());

        assert.ok(scripts.length > 0, 'Expected inline JavaScript in ' + file);
        for (const [, , source] of scripts) {
            assert.doesNotThrow(() => new vm.Script(source), file + ' inline JavaScript should parse');
        }
    }
});

test('Church registration duplicate-email screen uses a nested DOM query for its heading', () => {
    const html = read('register-church.html');
    const start = html.indexOf('function showExistingAccount(');
    const end = html.indexOf('function showPendingSuccess(', start);
    assert.ok(start >= 0 && end > start, 'existing-account renderer must exist');
    const renderer = html.slice(start, end);

    assert.match(renderer, /\$\('success-screen'\)\?\.querySelector\('h3'\)/);
    assert.doesNotMatch(renderer, /\$\(['"]success-screen[ .#:[>]/);
});

test('Church registration pending-success renderer uses valid nested DOM selectors', () => {
    const html = read('register-church.html');
    const start = html.indexOf('function showPendingSuccess(');
    const end = html.indexOf('function validateApplicationDocument', start);
    assert.ok(start >= 0 && end > start, 'pending-success renderer must exist');
    const renderer = html.slice(start, end);

    assert.match(renderer, /const successScreen = \$\('success-screen'\)/);
    assert.match(renderer, /successScreen\.querySelector\('h3'\)/);
    assert.match(renderer, /successScreen\.querySelector\('div > p'\)/);
    assert.match(renderer, /successScreen\.querySelector\('\.bg-amber-50'\)/);
    assert.match(renderer, /successScreen\.querySelector\('\.bg-indigo-50'\)/);
    assert.doesNotMatch(renderer, /\$\(['"]success-screen[ .#:[>]/);
    assert.match(renderer, /display-join-code/);
    assert.match(renderer, /check-status-link/);
});

test('Church Admin OTP verification automatically submits the completed church application', () => {
    const html = read('register-church.html');
    const start = html.indexOf("verifyButton.addEventListener('click'");
    const end = html.indexOf("const codeInput", start);
    assert.ok(start >= 0 && end > start, 'OTP verification click handler must exist');
    const handler = html.slice(start, end);

    assert.match(handler, /client\.auth\.verifyOtp\(/);
    assert.match(handler, /const verifiedDraft = savedDraft \|\| readDraft\(\)/);
    assert.match(handler, /verifiedDraft\.termsAccepted !== true/);
    assert.match(handler, /restoreDraft\(verifiedDraft\)/);
    assert.match(handler, /setCredentialsForSignedInUser\(data\.user\)/);
    assert.match(handler, /registrationSubmitButton\.dataset\.submitting = 'false'/);
    assert.match(handler, /registrationForm\.requestSubmit\(\)/);
    assert.doesNotMatch(handler, /window\.location\.replace\('register-church\.html\?resume=1'\)/);

    const draft = html.slice(html.indexOf('function collectDraft'), html.indexOf('function saveDraft'));
    assert.match(draft, /termsAccepted: \$\('terms-acceptance'\)\?\.checked === true/);
    assert.match(html, /terms-acceptance'\)\.checked = draft\.termsAccepted === true/);
    assert.match(handler, /Email verified\. Submitting your church application securely/);
});

test('Church Admin OTP screen uses DOM query selectors safely and renders the verification controls', () => {
    const html = read('register-church.html');
    const start = html.indexOf('function showEmailVerification(email, mode = \'signup\')');
    const end = html.indexOf('\n    function ', start + 20);
    assert.ok(start >= 0 && end > start, 'email verification renderer must exist');
    const renderer = html.slice(start, end);

    assert.match(renderer, /\$\('success-screen'\)\?\.querySelector\('h3'\)/);
    assert.match(renderer, /\$\('success-screen'\)\?\.querySelector\('p'\)/);
    assert.match(renderer, /\$\('success-screen'\)\?\.querySelector\('\.bg-amber-50'\)/);
    assert.match(renderer, /\$\('success-screen'\)\?\.querySelector\('\.bg-indigo-50'\)/);
    assert.doesNotMatch(renderer, /\$\('success-screen[ .#:[>]/);
    assert.match(renderer, /church-email-verification-panel/);
    assert.match(renderer, /church-verify-code-btn/);
    assert.match(renderer, /resend-verification-btn/);
});
