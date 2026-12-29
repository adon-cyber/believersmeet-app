const test = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relativePath => readFileSync(path.join(root, relativePath), 'utf8');

test('password recovery uses a six-digit recovery OTP and non-enumerating reset request', () => {
  const page = read('forgot-password.html');
  assert.match(page, /resetPasswordForEmail\\(email\\)/);
  assert.match(page, /verifyOtp\\(\\{/);
  assert.match(page, /type:\\s*'recovery'/);
  assert.match(page, /updateUser\\(\\{\\s*password\\s*\\}\\)/);
  assert.match(page, /resend-code-button/);
  assert.match(page, /60/);
  assert.match(page, /sessionStorage/);
  assert.match(page, /signOut\\(\\{\\s*scope:\\s*'local'/);
});

test('branded recovery email uses the one-time Supabase token safely', () => {
  const template = read('supabase/templates/recovery.html');
  assert.match(template, /\\{\\{\\s*\\.Token\\s*\\}\\}/);
  assert.match(template, /\\{\\{\\s*\\.SiteURL\\s*\\}\\}\\/images\\/BELIEVERS\\.LOGO\\.png/);
  assert.match(template, /do not share this code/i);
});

test('password-changed notification is enabled and offers an account recovery route', () => {
  const config = read('supabase/config.toml');
  const template = read('supabase/templates/password_changed_notification.html');
  assert.match(config, /\\[auth\\.email\\.template\\.recovery\\]/);
  assert.match(config, /\\[auth\\.email\\.notification\\.password_changed\\]/);
  assert.match(config, /enabled\\s*=\\s*true/);
  assert.match(template, /Your password was changed/i);
  assert.match(template, /forgot-password\\.html/);
  assert.match(template, /\\{\\{\\s*\\.SiteURL\\s*\\}\\}/);
});

test('auth integration preserves the existing private Agora token function JWT requirement', () => {
  const config = read('supabase/config.toml');
  const section = config.match(/\\[functions\\.agora-token\\]([\\s\\S]*?)(?=\\n\\[|$)/);
  assert.ok(section, 'Agora token function configuration must remain present');
  assert.match(section[1], /verify_jwt\\s*=\\s*true/);
});
