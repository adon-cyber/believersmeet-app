const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('Forgot Password requests a recovery code and keeps account existence private', () => {
  const html = read('forgot-password.html');
  assert.match(html, /resetPasswordForEmail\(email, \{ redirectTo \}\)/);
  assert.match(html, /reset-password\.html/);
  assert.match(html, /Send Verification Code/);
  assert.match(html, /If an account exists for this email address/);
  assert.match(html, /resetUrl\.searchParams\.set\('email', email\)/);
  assert.doesNotMatch(html, /Send Reset Link|sent you a link to reset your password/);
  assert.doesNotMatch(html, /signInWithOtp|verifyOtp/);
});

test('Reset Password verifies a six-digit recovery OTP before updating the password', () => {
  const html = read('reset-password.html');
  const initializeStart = html.indexOf('async function initializePasswordRecovery()');
  const initializeEnd = html.indexOf('\ninitializePasswordRecovery();', initializeStart);
  assert.ok(initializeStart >= 0 && initializeEnd > initializeStart);
  const flow = html.slice(initializeStart, initializeEnd);
  assert.match(html, /id="recovery-email"/);
  assert.match(html, /id="recovery-code"[^>]*maxlength="6"/);
  assert.match(html, /id="confirm-password"/);
  assert.match(flow, /auth\.verifyOtp\(\{[\s\S]*?email,[\s\S]*?token,[\s\S]*?type: 'recovery'/);
  assert.match(flow, /if \(!data\?\.session \|\| !data\?\.user\)/);
  assert.match(flow, /recoverySessionReady = true/);
  assert.match(flow, /if \(!recoverySessionReady\)/);
  assert.ok(flow.indexOf("await sb.auth.verifyOtp(") < flow.indexOf("await sb.auth.updateUser({ password: newPassword })"), 'OTP verification must precede password update');
  assert.match(flow, /await sb\.auth\.signOut\(\{ scope: 'local' \}\)/);
});

test('Password recovery retains the existing eight-character mixed password policy', () => {
  const html = read('reset-password.html');
  assert.match(html, /id="new-password" minlength="8" maxlength="8"/);
  assert.match(html, /id="confirm-password" minlength="8" maxlength="8"/);
  assert.match(html, /\(\?=\.\{8\}\$\)/);
  assert.match(html, /\[A-Z\]/);
  assert.match(html, /\[a-z\]/);
  assert.match(html, /\[\^A-Za-z0-9\]/);
  assert.match(html, /The passwords do not match/);
});

test('Recovery resend uses the same reset request, a page cooldown and non-enumerating copy', () => {
  const html = read('reset-password.html');
  const start = html.indexOf("resendButton.addEventListener('click'");
  const end = html.indexOf("form.addEventListener('submit'", start);
  assert.ok(start >= 0 && end > start);
  const resend = html.slice(start, end);
  assert.match(resend, /resetPasswordForEmail\(email, \{ redirectTo \}\)/);
  assert.match(resend, /startResendCooldown\(60\)/);
  assert.match(resend, /If an account exists for this email address/);
});

test('Previously issued Supabase recovery links remain supported without weakening OTP verification', () => {
  const html = read('reset-password.html');
  assert.match(html, /hasLegacyRecoveryCallback/);
  assert.match(html, /event === 'PASSWORD_RECOVERY'/);
  assert.match(html, /legacyLinkRecovery = true/);
  assert.match(html, /emailInput\.disabled = true/);
  assert.match(html, /codeInput\.disabled = true/);
});

test('Supabase recovery email template sends a code and links only to the app entry page', () => {
  const template = read('supabase/templates/recovery.html');
  const config = read('supabase/config.toml');
  assert.match(template, /\{\{ \.Token \}\}/);
  assert.match(template, /\{\{ \.RedirectTo \}\}/);
  assert.doesNotMatch(template, /\{\{ \.ConfirmationURL \}\}/);
  assert.match(config, /\[auth\.email\.template\.recovery\]/);
  assert.match(config, /content_path = "\.\/supabase\/templates\/recovery\.html"/);
});

test('Forgot Password and Reset Password inline JavaScript parses', () => {
  for (const file of ['forgot-password.html', 'reset-password.html']) {
    const html = read(file);
    const scripts = [...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)]
      .filter(([, attributes, body]) => !/\bsrc\s*=/.test(attributes) && body.trim());
    assert.ok(scripts.length > 0, 'Expected inline JavaScript in ' + file);
    for (const [, , source] of scripts) {
      assert.doesNotThrow(() => new vm.Script(source), file + ' inline JavaScript should parse');
    }
  }
});
