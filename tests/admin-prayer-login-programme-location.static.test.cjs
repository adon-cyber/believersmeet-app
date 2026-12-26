const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('Pastor and Deacon sign-ins open the role-aware guide before their assignment-scoped Leadership Inbox', () => {
  const login = read('login.html');
  const guard = read('js/auth-guard.js');
  const guide = read('js/workspace-guide.js');

  assert.match(login, /if \(role === 'pastor' \|\| role === 'deacon'\)/);
  assert.match(login, /window\.location\.replace\('workspace-guide\.html'\)/);
  assert.match(guard, /\['pastor', 'deacon'\]\.includes\(profileRole\)/);
  assert.match(guard, /workspace-guide\.html/);
  assert.match(guide, /role === 'pastor'/);
  assert.match(guide, /role === 'deacon'/);
  assert.match(guide, /leadership-inbox\.html/);
});
test('Admin prayer moderation uses the installed authorization RPC, not direct table access', () => {
  const admin = read('admin.html');
  const start = admin.indexOf('async function loadPublicPrayerRequests');
  const end = admin.indexOf('const prayerContainer', start);
  assert.ok(start >= 0 && end > start, 'prayer moderation loader must exist');

  const loader = admin.slice(start, end);
  assert.match(loader, /\.rpc\('get_church_prayer_moderation'/);
  assert.match(loader, /p_church_id:\s*targetChurchId/);
  assert.doesNotMatch(loader, /\.from\(['"]prayer_requests['"]\)/);
  assert.match(admin, /Pending Public Prayer Requests/);
});

test('Church Admin can publish a programme venue using the granted location column', () => {
  const dashboard = read('church-dashboard.html');
  const publicProgrammes = read('programmes.html');
  const publicChurch = read('js/public-church.js');

  assert.match(dashboard, /id="prog-location"/);
  assert.match(dashboard, /location:\s*location\s*\|\|\s*null/);
  assert.match(dashboard, /locationDisplay\s*=\s*p\.location\s*\|\|\s*p\.venue/);
  assert.match(publicProgrammes, /programmeLocationMarkup/);
  assert.match(publicProgrammes, /google\.com\/maps\/search/);
  assert.match(publicChurch, /locationMarkup/);
  assert.match(publicChurch, /eventLocationMarkup/);
});

test('Church location details and GPS coordinates are saved through the authorized server endpoint', () => {
  const dashboard = read('church-dashboard.html');
  const admin = read('admin.html');
  const api = read('api/pesapal-settings.js');

  assert.match(dashboard, /id="church-location-text"/);
  assert.match(dashboard, /id="church-address-text"/);
  assert.match(dashboard, /saveChurchLocation\(latitude, longitude, location, address\)/);
  assert.match(dashboard, /location,\s*address/);
  assert.match(api, /location, address, trial_ends_at/);
  assert.match(api, /body\.location/);
  assert.match(api, /body\.address/);
  assert.match(api, /latitudeProvided !== longitudeProvided/);
  assert.match(api, /\.update\(updates\)/);

  // Both the Church Dashboard and Super Admin / Admin workspace must use
  // the server-authorized location route; authenticated browsers must not
  // write directly to the sensitive churches table.
  assert.match(admin, /async function saveActiveChurchGpsCoordinates\(latitude, longitude\)/);
  assert.match(admin, /fetch\(['"]\/api\/pesapal-settings['"]/);
  assert.match(admin, /action:\s*['"]update_location['"]/);
  assert.match(admin, /church_id:\s*activeDashboardChurchId/);
  assert.match(admin, /Authorization:\s*`Bearer \$\{accessToken\}`/);
  assert.doesNotMatch(admin, /window\.sbClient\.from\(['"]churches['"]\)\.update/);
});

test('Public Church maps use the selected church coordinates or address, never a placeholder map', () => {
  const html = read('public-church.html');
  const script = read('js/public-church.js');

  assert.match(html, /id="church-map-iframe" src="about:blank"/);
  assert.match(html, /id="church-map-empty-state"/);
  assert.doesNotMatch(html, /123 Faith Avenue|3d-1\.286389/);
  assert.match(script, /address, latitude, longitude/);
  assert.match(script, /hasCoordinates/);
  assert.match(script, /maps\.google\.com\/maps\?q=/);
  assert.match(script, /google\.com\/maps\/dir/);
});


test('Church Dashboard inline JavaScript parses without syntax errors', () => {
  const html = read('church-dashboard.html');
  const scripts = [...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)]
    .filter(([, attributes, body]) => !/\bsrc\s*=/.test(attributes) && body.trim());

  assert.ok(scripts.length > 0, 'expected inline Church Dashboard scripts');
  for (const [, , source] of scripts) {
    assert.doesNotThrow(() => new vm.Script(source), 'inline script must parse');
  }
});

test('Virtual programme venues are not presented as physical map destinations', () => {
  const programmes = read('programmes.html');
  const publicChurch = read('js/public-church.js');
  assert.match(programmes, /programmeIsRemote/);
  assert.match(publicChurch, /programmeIsRemote/);
  assert.match(publicChurch, /eventIsRemote/);
  assert.match(programmes, /fa-video/);
  assert.match(publicChurch, /fa-video/);
});
