'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const cacheVersion = '20261223-dashboard-role-v2';
const workspacePages = [
  "accounting-team.html",
  "accounting.html",
  "admin.html",
  "attendance.html",
  "believersmeet-ai.html",
  "chat.html",
  "church-dashboard.html",
  "church-status.html",
  "counseling.html",
  "directory.html",
  "documents.html",
  "edit-profile.html",
  "events.html",
  "feed.html",
  "gallery.html",
  "giving-history.html",
  "giving.html",
  "group-chat.html",
  "group-video-call.html",
  "groups.html",
  "leadership-inbox.html",
  "leadership-routing.html",
  "member-menu.html",
  "member-profile.html",
  "pastoral-care-admin.html",
  "pastoral-care.html",
  "prayer-wall.html",
  "profile.html",
  "programmes.html",
  "public-profile.html",
  "sermons.html",
  "settings.html",
  "subscriptions.html",
  "testimonies.html",
  "visitors.html",
  "volunteer.html"
];

test('every workspace page loads the fresh shared navigation version after role-permission changes', () => {
    for (const page of workspacePages) {
        const html = fs.readFileSync(path.join(root, page), 'utf8');
        const matches = [...html.matchAll(/<script\\b[^>]*\\bsrc=["']([^"']*workspace-nav\\.js[^"']*)["'][^>]*>/gi)];
        assert.equal(matches.length, 1, page + ' must load shared workspace navigation exactly once');
        assert.ok(
            matches[0][1].includes('?v=' + cacheVersion),
            page + ' must bypass older cached navigation builds'
        );
    }
});

test('the shared navigation cache marker is a deliberate versioned release identifier', () => {
    const nav = fs.readFileSync(path.join(root, 'js/workspace-nav.js'), 'utf8');
    assert.ok(nav.includes('const canSeeChurchDashboard = active && profile?.is_blocked === false && role === \'church_admin\';'));
    assert.equal(cacheVersion, '20261223-dashboard-role-v2');
});
