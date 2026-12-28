const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('avatars bucket receives server-side 2 MiB and image MIME restrictions', () => {
  const migration = read('supabase/migrations/20261228160000_avatar_bucket_upload_limits.sql');
  assert.match(migration, /UPDATE storage\.buckets/);
  assert.match(migration, /file_size_limit = 2097152/);
  assert.ok(migration.includes("ARRAY['image/jpeg', 'image/png', 'image/webp']::text[]"));
  assert.match(migration, /WHERE id = 'avatars'\s+AND public IS TRUE/);
});

test('avatar upload migration fails closed if existing objects exceed the new contract', () => {
  const migration = read('supabase/migrations/20261228160000_avatar_bucket_upload_limits.sql');
  assert.match(migration, /FROM storage\.objects AS o/);
  assert.match(migration, /o\.bucket_id = 'avatars'/);
  assert.match(migration, /metadata->>'size'/);
  assert.match(migration, /metadata->>'mimetype'/);
  assert.match(migration, /IF v_invalid_objects > 0 THEN/);
  assert.match(migration, /Review them before applying this change/);
  assert.doesNotMatch(migration, /\b(DELETE FROM|TRUNCATE|DROP TABLE)\b/i);
});

test('all active avatar and church-logo upload interfaces share the same 2 MiB JPEG/PNG/WebP contract', () => {
  const shared = read('js/church-profile-settings.js');
  const editProfile = read('edit-profile.html');
  const settings = read('settings.html');
  const profile = read('profile.html');

  for (const source of [shared, editProfile, settings, profile]) {
    assert.match(source, /image\/jpeg/);
    assert.match(source, /image\/png/);
    assert.match(source, /image\/webp/);
    assert.match(source, /2\s*\*\s*1024\s*\*\s*1024/);
  }
});
