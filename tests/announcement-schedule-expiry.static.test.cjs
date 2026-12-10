const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('church location text fields are granted only to the server role', () => {
  const migration = read('supabase/migrations/20261210201051_announcement_schedule_and_church_location_permissions.sql');
  const api = read('api/pesapal-settings.js');

  assert.match(migration, /GRANT SELECT \(location, address\)[\s\S]*?ON TABLE public\.churches TO service_role/);
  assert.match(migration, /GRANT UPDATE \(location, address\)[\s\S]*?ON TABLE public\.churches TO service_role/);
  assert.doesNotMatch(migration, /GRANT (?:SELECT|UPDATE)\s*\([^)]*\)\s*ON TABLE public\.churches TO authenticated/);
  assert.match(api, /authorizeChurchSettings\(/);
  assert.match(api, /\.from\('churches'\)\s*\.update\(updates\)/);
});

test('announcement schedule columns preserve existing publish dates and validate expiry', () => {
  const migration = read('supabase/migrations/20261210201051_announcement_schedule_and_church_location_permissions.sql');

  assert.match(migration, /ADD COLUMN IF NOT EXISTS starts_at timestamptz/);
  assert.match(migration, /ADD COLUMN IF NOT EXISTS expires_at timestamptz/);
  assert.match(migration, /SET starts_at = created_at\s+WHERE starts_at IS NULL/);
  assert.match(migration, /announcements_valid_schedule_chk/);
  assert.match(migration, /expires_at > starts_at/);
  assert.match(migration, /CREATE POLICY announcements_scoped_select/);
  assert.match(migration, /starts_at <= now\(\)/);
  assert.match(migration, /expires_at IS NULL OR expires_at > now\(\)/);
  assert.match(migration, /public\.is_super_admin\(\)/);
  assert.match(migration, /GRANT INSERT \(title, content, pinned, church_id, starts_at, expires_at\)/);
  assert.match(migration, /GRANT INSERT \(title, content, sender_id, target_type, target_id, created_at, starts_at, expires_at\)/);
});

test('Super Admin official broadcasts require a start and expiry window', () => {
  const html = read('super-admin.html');
  const script = read('js/super-admin.js');

  assert.match(html, /id="broadcast-starts-at" required/);
  assert.match(html, /id="broadcast-expires-at" required/);
  assert.match(script, /function getBroadcastSchedule\(\)/);
  assert.match(script, /expiresAt\.getTime\(\) <= startsAt\.getTime\(\)/);
  assert.match(script, /expiresAt\.getTime\(\) <= Date\.now\(\)/);
  assert.match(script, /starts_at: schedule\.starts_at/);
  assert.match(script, /expires_at: schedule\.expires_at/);
});

test('Church bulletins also require a valid date range', () => {
  const html = read('admin.html');

  assert.match(html, /id="ann-starts-at" required/);
  assert.match(html, /id="ann-expires-at" required/);
  assert.match(html, /getChurchBulletinSchedule\(\)/);
  assert.match(html, /starts_at: schedule\.starts_at/);
  assert.match(html, /expires_at: schedule\.expires_at/);
  assert.match(html, /Expired/);
  assert.match(html, /Scheduled/);
});

test('member feed loads recipient-scoped official broadcasts and hides them outside their date window', () => {
  const feed = read('js/feed.js');
  const html = read('feed.html');

  assert.match(feed, /\.is\('church_id', null\)/);
  assert.match(feed, /startsAt <= now/);
  assert.match(feed, /expiresAt > now/);
  assert.match(feed, /Official/);
  assert.match(html, /Official Announcements & Church Bulletins/);
  assert.match(html, /js\/feed\.js\?v=20261210-announcement-expiry-v1/);
});

test('Super Admin broadcast script parses without syntax errors', () => {
  const script = read('js/super-admin.js');
  assert.doesNotThrow(() => new vm.Script(script));
});
