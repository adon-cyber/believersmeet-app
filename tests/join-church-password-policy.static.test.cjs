const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

// Keep the visual regression assertions scoped to the entire membership card, including nested session panels.
test('Join Church uses the BelieversMeet brand and a responsive, guided membership layout', () => {
    const html = read('join-church.html');

    assert.match(html, /images\/BELIEVERS\.LOGO\.png/);
    assert.match(html, /Faith grows stronger when we grow together\./);
    assert.match(html, /Get your church join code/);
    assert.match(html, /Create or use your account/);
    assert.match(html, /Connect and belong/);
    assert.match(html, /lg:grid-cols-\[0\.9fr_1\.1fr\]/);
    assert.match(html, /id="setup-form"/);
    assert.match(html, /id="church-id-input"/);
    assert.match(html, /id="existing-session-panel"/);
    assert.match(html, /id="submit-button"/);
});

test('Join Church light card keeps high-contrast text regardless of OS dark mode', () => {
    const html = read('join-church.html');
    const start = html.indexOf('aria-labelledby="join-form-title"');
    const end = html.indexOf('</main>', start);
    assert.ok(start >= 0 && end > start, 'Join Church card must exist');
    const card = html.slice(start, end);

    assert.match(card, /text-slate-900/);
    assert.match(card, /text-slate-700/);
    assert.match(card, /bg-slate-50/);
    assert.match(card, /bg-white/);
    assert.doesNotMatch(card, /dark:text-white|dark:text-slate|dark:text-gray|dark:bg-slate|dark:border-slate/);
    assert.match(html, /items-start gap-8 lg:grid-cols-\[0\.9fr_1\.1fr\]/);
    assert.match(html, /sm:grid-cols-2/);
});

test('Member signup accepts exactly eight characters and displays the same rule', () => {
    const html = read('join-church.html');

    assert.match(html, /id="password"[\s\S]*?minlength="8"[\s\S]*?maxlength="8"/);
    assert.match(html, /id="confirm-password"[\s\S]*?minlength="8"[\s\S]*?maxlength="8"/);
    assert.match(html, /value\.length === 8/);
    assert.match(html, /password\.length === 8/);
    assert.match(html, /Exactly 8 characters/);
    assert.doesNotMatch(html, /maxlength="128"|8–128 characters|at least 8 characters/i);
});

test('Member signup Edge Function validates the join code and rate limit but never creates or confirms an Auth account', () => {
    const source = read('supabase/functions/member-signup/index.ts');

    assert.match(source, /check_member_signup_request/);
    assert.match(source, /p_join_code: joinCode/);
    assert.match(source, /check\?\.request_allowed/);
    assert.match(source, /check\.church_code_valid/);
    assert.match(source, /emailVerificationRequired:\s*true/);
    assert.doesNotMatch(source, /auth\.admin\.createUser|email_confirm:\s*true/);
    assert.match(source, /believersmeet-app-git-previ-0d217b-adoniakasango-3522s-projects\.vercel\.app/);
    assert.match(source, /isAllowedOrigin\(origin\)/);
    assert.match(source, /hostname\.startsWith\("believersmeet-"\)/);
    assert.match(source, /hostname\.endsWith\("-adoniakasango-3522s-projects\.vercel\.app"\)/);
});

test('Church Admin registration requires exactly eight characters', () => {
    const registration = read('register-church.html');

    assert.match(registration, /id="pastor-password" minlength="8" maxlength="8"/);
    assert.match(registration, /id="pastor-confirm-password" minlength="8" maxlength="8"/);
    assert.match(registration, /password\.length === 8/);
    assert.match(registration, /value\.length === 8/);
    assert.match(registration, /Password must be exactly 8 characters/);
    assert.doesNotMatch(registration, /maxlength="128"|password\.length\s*>=\s*8|8–128 characters/i);
});

test('Password reset requires exactly eight characters with mixed character classes', () => {
    const reset = read('reset-password.html');

    assert.match(reset, /id="new-password" minlength="8" maxlength="8"/);
    assert.match(reset, /\(\?=\.\{8\}\$\)/);
    assert.match(reset, /value\.length === 8/);
    assert.match(reset, /Password must be exactly 8 characters/i);
    assert.doesNotMatch(reset, /maxlength="128"|\{8,128\}|at least 8 characters/i);
});

test('Change Password rejects anything other than exactly eight characters', () => {
    const html = read('change-password.html');

    assert.match(html, /id="new-password" minlength="8" maxlength="8"/);
    assert.match(html, /id="confirm-password" minlength="8" maxlength="8"/);
    assert.match(html, /newPassword\.length !== 8/);
    assert.match(html, /Password must be exactly 8 characters long/);
    assert.doesNotMatch(html, /maxlength="128"|newPassword\.length\s*<\s*8|newPassword\.length\s*>\s*128/);
});

test('Join Church, Change Password and Password Reset inline scripts parse', () => {
    for (const file of ['join-church.html', 'change-password.html', 'reset-password.html']) {
        const html = read(file);
        const inlineScripts = [...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)]
            .filter(([, attributes, body]) => !/\bsrc\s*=/.test(attributes) && body.trim());

        assert.ok(inlineScripts.length > 0, `Expected inline JavaScript in ${file}`);
        for (const [, , source] of inlineScripts) {
            assert.doesNotThrow(() => new vm.Script(source), `${file} inline script must parse`);
        }
    }
});
