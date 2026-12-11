const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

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

test('Join Church member passwords require 8–128 characters and the displayed checks match', () => {
    const html = read('join-church.html');

    assert.match(html, /id="password"[\s\S]*?minlength="8"[\s\S]*?maxlength="128"/);
    assert.match(html, /id="confirm-password"[\s\S]*?minlength="8"[\s\S]*?maxlength="128"/);
    assert.match(html, /value\.length >= 8 && value\.length <= 128/);
    assert.match(html, /password\.length >= 8 && password\.length <= 128/);
    assert.match(html, /8–128 characters/);
    assert.doesNotMatch(html, /password\.length\s*>=\s*10|10–128 characters|minlength="10"/);
});

test('Member signup Edge Function enforces the same eight-character minimum server-side', () => {
    const source = read('supabase/functions/member-signup/index.ts');

    assert.match(source, /password\.length >= 8 && password\.length <= 128/);
    assert.match(source, /password must be 8–128 characters/i);
    assert.doesNotMatch(source, /password\.length\s*>=\s*10|10–128 characters/);
    assert.match(source, /believersmeet-app-git-previ-3c1f29-adoniakasango-3522s-projects\.vercel\.app/);
});

test('Church Admin registration and password reset both use the eight-character minimum', () => {
    const registration = read('register-church.html');
    const reset = read('reset-password.html');

    assert.match(registration, /id="pastor-password" minlength="8" maxlength="128"/);
    assert.match(registration, /password\.length >= 8 && password\.length <= 128/);
    assert.match(registration, /value\.length >= 8 && value\.length <= 128/);
    assert.match(registration, /Password must be 8–128 characters/);
    assert.doesNotMatch(registration, /minlength="10"|password\.length\s*>=\s*10|10–128 characters/);

    assert.match(reset, /id="new-password" minlength="8" maxlength="128"/);
    assert.match(reset, /\.\{8,128\}/);
    assert.match(reset, /at least 8 characters/i);
});

test('Change Password no longer accepts six- or seven-character passwords', () => {
    const html = read('change-password.html');

    assert.match(html, /id="new-password" minlength="8" maxlength="128"/);
    assert.match(html, /id="confirm-password" minlength="8" maxlength="128"/);
    assert.match(html, /newPassword\.length < 8 \|\| newPassword\.length > 128/);
    assert.match(html, /Password must be 8–128 characters long/);
    assert.doesNotMatch(html, /newPassword\.length\s*<\s*6|at least 6 characters/);
});

test('Join Church, Change Password and Password Reset inline scripts parse', () => {
    for (const file of ['join-church.html', 'change-password.html', 'reset-password.html']) {
        const html = read(file);
        const inlineScripts = [...html.matchAll(/<script\\b([^>]*)>([\\s\\S]*?)<\\/script>/gi)]
            .filter(([, attributes, body]) => !/\\bsrc\\s*=/.test(attributes) && body.trim());

        assert.ok(inlineScripts.length > 0, `Expected inline JavaScript in ${file}`);
        for (const [, , source] of inlineScripts) {
            assert.doesNotThrow(() => new vm.Script(source), `${file} inline script must parse`);
        }
    }
});
