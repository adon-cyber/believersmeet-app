const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const html = fs.readFileSync(path.join(root, 'fellowship-connect.html'), 'utf8');
const client = fs.readFileSync(path.join(root, 'js/fellowship-connect.js'), 'utf8');
const migration = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261228200325_fellowship_stories_24h.sql'),
  'utf8'
);

test('Fellowship Connect renders Stories above member discovery', () => {
  assert.match(html, /id="fellowship-stories-section"/);
  assert.match(html, /id="fellowship-stories-strip"/);
  assert.match(html, /id="fellowship-story-compose-dialog"/);
  assert.match(html, /id="fellowship-story-viewer-dialog"/);
  assert.match(html, /id="fellowship-story-viewers-list"/);
  assert.ok(html.indexOf('fellowship-stories-section') < html.indexOf('discover-believers-heading'));
});

test('Stories client supports text/photo posting, viewing, viewers, deletion and expiry refresh', () => {
  for (const name of [
    'get_fellowship_stories',
    'create_fellowship_text_story',
    'create_fellowship_image_story',
    'mark_fellowship_story_viewed',
    'get_fellowship_story_viewers',
    'delete_fellowship_story',
    'list_my_expired_fellowship_stories'
  ]) assert.ok(client.includes(name), 'Missing RPC integration: ' + name);
  assert.match(client, /24 hours/);
  assert.match(client, /const nextExpiry = stories\.reduce/);
  assert.match(client, /fellowshipStoryRefreshTimer = setTimeout/);
  assert.match(client, /ownerId === loggedInUser\?\.id/);
  assert.match(client, /Date\.parse\(story\.expires_at\) - Date\.now\(\)\) \+ 25/);
  assert.match(client, /crypto\.randomUUID\(\)/);
  assert.match(client, /\.download\(story\.media_path\)/);
  assert.equal((client.match(/let fellowshipStoryGroups = new Map\(\);/g) || []).length, 1);
  assert.doesNotMatch(client, /getPublicUrl\(/);
});

test('Stories use private media and server-authoritative exact 24-hour expiry', () => {
  assert.match(migration, /CREATE TABLE public\.fellowship_stories/i);
  assert.match(migration, /CREATE TABLE public\.fellowship_story_views/i);
  assert.match(migration, /CHECK \(expires_at = created_at \+ INTERVAL '24 hours'\)/i);
  assert.match(migration, /'fellowship-stories',[\s\S]*?false,[\s\S]*?4194304/i);
  assert.match(migration, /CREATE POLICY fellowship_stories_private_read_connected[\s\S]*?private\.can_read_fellowship_story_media/i);
  assert.match(migration, /CREATE POLICY fellowship_stories_private_upload_owner/i);
  assert.match(migration, /CREATE POLICY fellowship_stories_private_delete_owner/i);
  assert.match(migration, /private\.can_access_fellowship_story_owner/i);
});

test('Database gates story discovery and media through active approved connections and blocks', () => {
  assert.match(migration, /actor_church\.status = 'approved'/);
  assert.match(migration, /owner_church\.status = 'approved'/);
  assert.match(migration, /connection_row\.status = 'accepted'/);
  assert.match(migration, /block_row\.blocker_id = actor\.id/);
  assert.match(migration, /block_row\.blocker_id = owner_profile\.id/);
  assert.match(migration, /story\.expires_at > pg_catalog\.statement_timestamp\(\)/);
  assert.match(migration, /REVOKE ALL ON TABLE public\.fellowship_stories FROM PUBLIC, anon, authenticated/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.get_fellowship_stories\(\) TO authenticated/);
});
