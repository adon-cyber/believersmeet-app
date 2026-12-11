const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const html = fs.readFileSync(path.join(root, 'groups.html'), 'utf8');

test('Small Groups creation assigns leaders and Group Admins from church members', () => {
  assert.match(html, /id="group-name-input"[^>]*required/);
  assert.match(html, /id="group-location-input"/);
  assert.match(html, /id="group-meeting-time-input"/);
  assert.match(html, /<select id="group-leader-input" required/);
  assert.match(html, /<select id="group-admin-input" required/);
  assert.match(html, /<select id="edit-group-leader" required/);
  assert.match(html, /<select id="edit-group-admin" required/);
  assert.match(html, /id="group-join-policy"/);
  assert.match(html, /value="approval" selected/);
  assert.match(html, /value="open"/);
  assert.match(html, /id="group-creation-feedback"/);

  const start = html.indexOf("document.getElementById('group-creation-form').addEventListener");
  const end = html.indexOf('async function deleteGroup(id)', start);
  assert.ok(start >= 0 && end > start, 'group creation handler must exist');
  const createHandler = html.slice(start, end);

  // INSERT must respect existing column-level grants.
  assert.match(createHandler, /const newGroup = \{ name: groupName, church_id: churchId, location: location \|\| null \}/);
  assert.match(createHandler, /\.from\('groups'\)[\s\S]*?\.insert\(\[newGroup\]\)[\s\S]*?\.select\('id'\)/);
  assert.match(createHandler, /meeting_time: meetingTime \|\| null/);
  assert.match(createHandler, /leader_user_id: leaderUserId/);
  assert.match(createHandler, /group_admin_user_id: groupAdminUserId/);
  assert.match(html, /get_church_group_members/);
  assert.match(createHandler, /allow_instant_join: joinPolicy === 'open'/);
  assert.match(createHandler, /\.update\(groupDetails\)/);
  assert.match(createHandler, /\.delete\(\)/);
  assert.match(createHandler, /incomplete group was removed/);
});

test('Small Groups controls remain protected by the database group-management check', () => {
  assert.match(html, /rpc\('can_manage_church_content'/);
  assert.match(html, /canManageChurchGroups = !permissionResult\.error && permissionResult\.data === true/);
  assert.match(html, /if \(!canManageChurchGroups\)/);
  assert.match(html, /group-creation-form/);
});

test('Small Groups page uses the shared BelieversMeet blue, indigo and neutral palette', () => {
  assert.match(html, /class="bm-groups-page[^"]*text-slate-800/);
  assert.match(html, /linear-gradient\(118deg, #0f172a 0%, #1e3a8a 56%, #1d4ed8 100%\)/);
  assert.match(html, /bg-blue-50\/70/);
  assert.match(html, /bm-group-card/);
  assert.match(html, /bm-btn-primary/);
  assert.doesNotMatch(html, /dark:bg-gray-800/);
});

test('Small Groups inline JavaScript parses without syntax errors', () => {
  const scripts = [...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)]
    .filter(([, attributes, body]) => !/\bsrc\s*=/.test(attributes) && body.trim());
  assert.ok(scripts.length > 0, 'expected inline Small Groups scripts');
  for (const [, , source] of scripts) {
    assert.doesNotThrow(() => new vm.Script(source), 'Small Groups inline script must parse');
  }
});
