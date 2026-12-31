const test = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relativePath => readFileSync(path.join(root, relativePath), 'utf8');

test('password recovery uses a six-digit recovery OTP and non-enumerating reset request', () => {
  const page = read('forgot-password.html');
  assert.ok(page.includes('resetPasswordForEmail(email)'));
  assert.ok(page.includes('verifyOtp({'));
  assert.ok(page.includes("type: 'recovery'"));
  assert.ok(page.includes('authClient.auth.updateUser({ password })'));
  assert.ok(page.includes('resend-code-button'));
  assert.ok(page.includes('60'));
  assert.ok(page.includes('sessionStorage'));
  assert.ok(page.includes("signOut({ scope: 'local' })"));
});

test('branded recovery email uses the one-time Supabase token safely', () => {
  const template = read('supabase/templates/recovery.html');
  assert.ok(template.includes('{{ .Token }}'));
  assert.ok(template.includes('{{ .SiteURL }}/images/BELIEVERS.LOGO.png'));
  assert.ok(template.toLowerCase().includes('do not share this code'));
});

test('password-changed notification is enabled and offers an account recovery route', () => {
  const config = read('supabase/config.toml');
  const template = read('supabase/templates/password_changed_notification.html');
  assert.ok(config.includes('[auth.email.template.recovery]'));
  assert.ok(config.includes('[auth.email.notification.password_changed]'));
  assert.ok(config.includes('enabled = true'));
  assert.ok(template.toLowerCase().includes('your password was changed'));
  assert.ok(template.includes('forgot-password.html'));
  assert.ok(template.includes('{{ .SiteURL }}'));
});

test('auth integration preserves the existing private Agora token function JWT requirement', () => {
  const config = read('supabase/config.toml');
  const start = config.indexOf('[functions.agora-token]');
  assert.notEqual(start, -1);
  const rest = config.slice(start);
  const nextSection = rest.indexOf('\n[' , 1);
  const section = nextSection === -1 ? rest : rest.slice(0, nextSection);
  assert.ok(section.includes('verify_jwt = true'));
});
