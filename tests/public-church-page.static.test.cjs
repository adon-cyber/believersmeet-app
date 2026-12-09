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
  assert.match(publicChurchJs, /const safeColumns = 'id, name, location, address, description, logo_url'/);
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

test('admin prayer-request review is read-only and scoped to a selected church', () => {
  assert.match(adminHtml, /async function loadPublicPrayerRequests\(churchId, platformAdmin\)/);
  assert.match(adminHtml, /currentUserProfile\?\.role !== 'church_admin'/);
  assert.match(adminHtml, /\.eq\('church_id', targetChurchId\)/);
  assert.match(adminHtml, /\.eq\('is_testimony', false\)/);
  assert.match(adminHtml, /\.select\('id, church_id, full_name, contact_info, prayer_request, is_private, status, created_at'\)/);
  assert.match(adminHtml, /Read-only review\. The request and its status are not changed here\./);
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

test('admin prayer queue refreshes for the selected church without adding write access', () => {
  assert.match(adminHtml, /loadPublicPrayerRequests\(adminChurchId, isSuperAdmin\)/);
  assert.match(adminHtml, /loadPublicPrayerRequests\(churchId, isSuperAdmin\)/);
  assert.ok(adminHtml.includes(".from('prayer_requests')"));
  assert.match(adminHtml, /Read-only review\. The request and its status are not changed here\./);
});
