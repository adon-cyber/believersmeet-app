const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const cacheVersion = '20261210-space-v1';

const activeUiPages = [
  'about-developer.html', 'accounting-team.html', 'accounting.html', 'activate-trial.html',
  'admin.html', 'change-password.html', 'chat.html', 'church-dashboard.html',
  'church-status.html', 'counseling.html', 'directory.html', 'documents.html',
  'edit-profile.html', 'events.html', 'feed.html', 'forgot-password.html', 'gallery.html',
  'giving-history.html', 'giving.html', 'group-chat.html', 'group-video-call.html',
  'groups.html', 'index.html', 'join-church.html', 'leadership-inbox.html',
  'leadership-routing.html', 'login.html', 'member-menu.html', 'member-profile.html',
  'payment-success.html', 'prayer-wall.html', 'privacy-notice.html', 'profile.html',
  'programmes.html', 'public-church.html', 'public-profile.html', 'register-church.html',
  'reset-password.html', 'sermons.html', 'settings.html', 'signup.html',
  'subscription-expired.html', 'super-admin.html', 'system-flow.html', 'terms-of-use.html',
  'testimonies.html', 'video-call.html', 'volunteer.html'
];

const standardizedPages = [
  'about-developer.html', 'accounting-team.html', 'accounting.html', 'admin.html',
  'church-dashboard.html', 'counseling.html', 'directory.html', 'documents.html',
  'edit-profile.html', 'events.html', 'group-chat.html',
  'groups.html', 'leadership-inbox.html', 'leadership-routing.html', 'member-menu.html',
  'member-profile.html', 'prayer-wall.html', 'privacy-notice.html', 'profile.html',
  'programmes.html', 'public-church.html', 'public-profile.html', 'sermons.html',
  'settings.html', 'super-admin.html', 'terms-of-use.html', 'testimonies.html', 'volunteer.html'
];

test('all active screens use the same refreshed BelieversMeet brand stylesheet', () => {
  for (const page of activeUiPages) {
    assert.match(read(page), new RegExp('css/believersmeet-brand\\.css\\?v=' + cacheVersion),
      page + ' must load the shared spacing stylesheet version');
  }
});

test('content screens opt into the shared responsive page layout system', () => {
  for (const page of standardizedPages) {
    assert.match(read(page), /<main\b[^>]*class="[^"]*\bbm-page-layout\b/i,
      page + ' must use the common page layout container');
  }
});

test('the shared spacing scale and responsive layout primitives exist', () => {
  const css = read('css/believersmeet-brand.css');
  for (const token of [
    '--bm-space-1', '--bm-space-2', '--bm-space-3', '--bm-space-4',
    '--bm-space-6', '--bm-layout-gutter', '--bm-layout-section-gap'
  ]) assert.ok(css.includes(token), 'missing shared token ' + token);
  for (const selector of [
    '.bm-page-layout', '.bm-page-stack', '.bm-section-stack',
    '.bm-content-grid', '.bm-toolbar', '.bm-section-heading'
  ]) assert.ok(css.includes(selector), 'missing shared layout primitive ' + selector);
});
