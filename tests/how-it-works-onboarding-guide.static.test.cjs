'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const flow = read('system-flow.html');
const nav = read('js/workspace-nav.js');

test('How It Works contains a complete self-guided module directory with direct workspace links', () => {
  for (const id of [
    'module-directory',
    'church-onboarding-playbook',
    'task-walkthroughs',
    'attendance-and-care',
    'roles-and-safety'
  ]) {
    assert.ok(flow.includes('id="' + id + '"'), 'missing guide section: ' + id);
  }

  for (const page of [
    'public-church.html', 'register-church.html', 'signup.html', 'join-church.html',
    'feed.html', 'chat.html', 'groups.html', 'events.html', 'group-video-call.html', 'video-call.html', 'volunteer.html',
    'sermons.html', 'programmes.html', 'prayer-wall.html', 'attendance.html',
    'visitors.html', 'pastoral-care.html', 'pastoral-care-admin.html', 'counseling.html', 'admin-counseling.html',
    'leadership-inbox.html', 'leadership-routing.html', 'giving.html',
    'giving-history.html', 'accounting.html', 'accounting-team.html',
    'subscriptions.html', 'church-dashboard.html', 'admin.html',
    'documents.html', 'member-menu.html', 'member-profile.html', 'profile.html', 'settings.html', 'admin-events.html', 'admin-bulletins.html', 'believersmeet-ai.html'
  ]) {
    assert.ok(flow.includes('href="' + page + '"'), 'missing direct guide link: ' + page);
  }
});

test('every local HTML destination linked by How It Works exists in the repository', () => {
  const links = [...flow.matchAll(/\bhref=["']([^"']+)["']/g)].map(match => match[1]);
  const localHtml = links.filter(href =>
    !/^(?:https?:|mailto:|tel:|\/\/|#|javascript:)/i.test(href) &&
    /\.html(?:[?#].*)?$/i.test(href)
  );

  for (const href of localHtml) {
    const clean = href.split(/[?#]/, 1)[0];
    assert.ok(fs.existsSync(path.join(root, clean)), 'How It Works links to a missing page: ' + href);
  }
});

test('visitor welcome instructions use the church-generated link or QR, not the incomplete bare page URL', () => {
  assert.match(flow, /church-specific welcome URL or display\/print its QR code/i);
  assert.match(flow, /generated URL includes the church identifier/i);
  assert.match(flow, /generated inside Visitors &amp; Follow-Up/i);
  assert.match(flow, /bare visitor-welcome\.html address is not a shareable church link/i);
  assert.doesNotMatch(flow, /href=["']visitor-welcome\.html(?:[?#][^"']*)?["']/i);
});

test('Pastoral Care walkthrough accurately communicates the controlled activation gate', () => {
  assert.match(flow, /P2\.1 database rollout/);
  assert.match(flow, /trusted scheduled retention purge/);
  assert.match(flow, /within the last 48 hours/);
  assert.match(flow, /Missing migrations, missing scheduler configuration or a stale heartbeat must keep intake closed/i);
  assert.match(flow, /only their current assigned requests/i);
  assert.match(flow, /not for emergencies, medical or clinical information/i);
});

test('the signed-in workspace offers How It Works from the Resources navigation', () => {
  assert.match(nav, /label: 'Resources'[\s\S]*?href: 'system-flow\.html', label: 'How It Works & Help'/);
});

test('role guide covers members, Church Admins, finance roles, ministry leads, visitors and platform administrators', () => {
  for (const heading of [
    'Members',
    'Church administrators',
    'Finance and accounting roles',
    'Pastors and Deacons',
    'Group Leaders and ministry workers',
    'Visitors and guests',
    'Platform administrators'
  ]) {
    assert.ok(flow.includes('>' + heading + '</h3>'), 'missing role guidance for ' + heading);
  }
});
