const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const indexHtml = read('index.html');
const publicChurchHtml = read('public-church.html');
const publicChurchJs = read('js/public-church.js');
const adminHtml = read('admin.html');
const workspaceNav = read('js/workspace-nav.js');

test('homepage Find a Church card points to the public church directory', () => {
  assert.match(indexHtml, /<a href="public-church\.html"[^>]*>[\s\S]*?<h3[^>]*>Find a Church<\/h3>/i);
  assert.match(indexHtml, /Explore church profiles, service information, programmes, leadership and ways to connect\./);
  assert.match(publicChurchHtml, /<script src="js\/public-church\.js"><\/script>/i);
});

test('Public Church directory reads only the approved safe church directory view', () => {
  assert.match(publicChurchJs, /\.from\('church_directory'\)/);
  assert.match(publicChurchJs, /const safeColumns = 'id, name, location, description, address, latitude, longitude, logo_url, created_at'/);
  assert.match(publicChurchJs, /\.order\('name', \{ ascending: true \}\)/);
  assert.match(publicChurchJs, /\.maybeSingle\(\)/);
});

test('public spiritual connection request matches Staging RLS defaults and non-null phone column', () => {
  assert.match(publicChurchJs, /status: 'pending'/);
  assert.match(publicChurchJs, /phone_number: contactMethod !== 'email' \? contactDetail : \(document\.getElementById\('fallback-phone'\)\?\.value\.trim\(\) \|\| ''\)/);
  assert.match(publicChurchJs, /consent_given: true/);
  assert.match(publicChurchJs, /consent_timestamp: new Date\(\)\.toISOString\(\)/);
  assert.match(publicChurchJs, /\.from\('conversion_requests'\)\.insert\(\[payload\]\)/);
});

test('public prayer submission relies on the approved church RLS policy and database defaults', () => {
  assert.match(publicChurchJs, /\.from\('prayer_requests'\)\.insert\(\{/);
  assert.match(publicChurchJs, /church_id: currentChurchId/);
  assert.match(publicChurchJs, /full_name: fullName/);
  assert.match(publicChurchJs, /prayer_request: prayerRequestText/);
  assert.doesNotMatch(publicChurchJs, /\.from\('notifications'\)\.insert/);
  assert.doesNotMatch(publicChurchJs, /is_private: false|is_testimony: false/);
});

test('admin prayer-request review uses the authorized church moderation RPC and remains read-only', () => {
  const start = adminHtml.indexOf('async function loadPublicPrayerRequests(churchId, platformAdmin)');
  const end = adminHtml.indexOf('const prayerContainer', start);
  assert.ok(start >= 0 && end > start, 'admin prayer moderation loader must exist');
  const loader = adminHtml.slice(start, end);

  assert.match(loader, /currentUserProfile\?\.role !== 'church_admin'/);
  assert.match(loader, /\.rpc\('get_church_prayer_moderation'/);
  assert.match(loader, /p_church_id:\s*targetChurchId/);
  assert.doesNotMatch(loader, /\.from\(['"]prayer_requests['"]\)/);
  assert.match(loader, /Read-only review\. The request and its status are not changed here\./);
});

test('workspace navigation uses the current Business Listings wording', () => {
  assert.match(workspaceNav, /href: 'directory\.html', label: 'Business Listings', icon: 'fa-store'/);
  assert.doesNotMatch(workspaceNav, /href: 'directory\.html', label: 'People'/);
});


test('public activity cards show a local fallback when images are missing or fail to load', () => {
  const activityRenderer = publicChurchJs.slice(
    publicChurchJs.indexOf('function renderActivities(items)'),
    publicChurchJs.indexOf('async function fetchAndRenderWidgetVerse(query)')
  );
  assert.match(activityRenderer, /const imageUrl = isValidImageUrl\(item\.image_url\)/);
  assert.match(activityRenderer, /data-activity-image/);
  assert.match(activityRenderer, /Church Activity/);
  assert.match(activityRenderer, /image\.addEventListener\('error'/);
  assert.match(activityRenderer, /fallback\.classList\.remove\('hidden'\)/);
  assert.doesNotMatch(activityRenderer, /assets\/images\/default-placeholder\.png/);
});

test('public leadership board reads display-safe columns only', () => {
  const script = publicChurchJs;
  const queryStart = script.indexOf(".from('church_leaders')");
  const queryEnd = script.indexOf(".order('created_at'", queryStart);
  assert.ok(queryStart >= 0 && queryEnd > queryStart);
  const query = script.slice(queryStart, queryEnd);
  assert.match(query, /select\('id, church_id, name, role, bio, image_url, created_at'\)/);
  assert.doesNotMatch(query, /select\('\*'\)/);
});

test('public church script and admin inline scripts parse successfully', () => {
  assert.doesNotThrow(() => new vm.Script(publicChurchJs, { filename: 'public-church.js' }));
  const inlineScripts = [...adminHtml.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)]
    .filter(match => !/\\bsrc\\s*=/.test(match[1]) && match[2].trim());
  assert.ok(inlineScripts.length > 0, 'expected inline admin scripts');
  inlineScripts.forEach((match, index) => {
    assert.doesNotThrow(
      () => new vm.Script(match[2], { filename: 'admin-inline-' + (index + 1) + '.js' })
    );
  });
});

test('admin prayer queue refreshes for the selected church through the moderation RPC', () => {
  assert.match(adminHtml, /loadPublicPrayerRequests\(adminChurchId, isSuperAdmin\)/);
  assert.match(adminHtml, /loadPublicPrayerRequests\(churchId, isSuperAdmin\)/);
  assert.ok(adminHtml.includes(".rpc('get_church_prayer_moderation'"));
  assert.match(adminHtml, /p_church_id:\s*targetChurchId/);
});


test('homepage and How It Works make the public church directory easy to find', () => {
  const home = read('index.html');
  const how = read('system-flow.html');
  assert.ok(home.includes('href="public-church.html"'));
  assert.ok(home.includes('Find a Church'));
  assert.ok(how.includes('href="public-church.html"'));
  assert.ok(how.includes('id="find-a-church"'));
  assert.ok(how.includes('Open the profile’s “Location &amp; Map” section'));
  assert.ok(how.includes('Search by church or location'));
  assert.doesNotMatch(how, /Singles Corner|Singles Meetup/);
});

test('public directory explains name/location discovery and public map availability', () => {
  assert.ok(publicChurchHtml.includes('Find an Approved Church'));
  assert.ok(publicChurchHtml.includes('town or city, region, or address'));
  assert.ok(publicChurchHtml.includes('aria-label="Search by church name"'));
  assert.ok(publicChurchHtml.includes('aria-label="Filter by church location or address"'));
  assert.ok(publicChurchHtml.includes('Church-published address or coordinates and directions'));
  assert.ok(publicChurchJs.includes('const addressParts = [church.address, church.location]'));
  assert.ok(publicChurchJs.includes('church.latitude'));
  assert.ok(publicChurchJs.includes('church.longitude'));
  assert.ok(publicChurchJs.includes("getDirectionsBtn.href = 'https://www.google.com/maps/dir/?api=1&destination='"));
  assert.ok(publicChurchJs.includes('This church has not added its public address or map coordinates yet.'));
});

test('How It Works reflects current member, group, leadership, finance and platform-announcement workflows', () => {
  const how = read('system-flow.html');
  for (const phrase of [
    'reply to a specific message',
    'One-to-one and group video calls',
    'Pastors and Deacons',
    'Finance role',
    'Official Announcements &amp; Church Bulletins',
    'accounting, journal, budgeting and multicurrency tools',
    'join codes',
    'Members of the same approved church are connected automatically',
    'wait for the other member to accept',
    'private file attachments',
    'separate group-chat identity',
    'How did you hear about BelieversMeet?',
    'one-time email verification step',
    'Terms, safety and community reports',
    'protected audit history'
  ]) assert.ok(how.includes(phrase), 'How It Works should describe ' + phrase);
});
