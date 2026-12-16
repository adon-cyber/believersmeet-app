'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

test('Super Admin uses the shared responsive sidebar and does not render a duplicate top navigation', () => {
    const html = read('super-admin.html');
    const navigation = read('js/workspace-nav.js');

    assert.match(html, /<div id="navbar"><\/div>/);
    assert.match(html, /css\/workspace-nav\.css\?v=20261216-sidebar-only-v1/);
    assert.match(html, /js\/workspace-nav\.js\?v=20261216-sidebar-only-v1/);
    assert.doesNotMatch(html, /aria-label="Super Admin navigation"/);
    assert.doesNotMatch(html, /bm-super-admin-primary-nav|bm-super-admin-topbar/);
    assert.match(navigation, /Platform Administration/);
    assert.match(navigation, /class="bm-workspace-sidebar"/);
});

test('Super Admin governance destinations all live in the role-checked sidebar', () => {
    const html = read('super-admin.html');
    const navigation = read('js/workspace-nav.js');
    const ids = new Set([...html.matchAll(/\bid="([^"]+)"/g)].map(match => match[1]));
    const destinations = [
        'super-admin.html',
        'super-admin.html#super-admin-billing-section',
        'super-admin.html#super-admin-churches-section',
        'super-admin.html#super-admin-users-section',
        'super-admin.html#super-admin-announcements-section',
        'super-admin.html#terms-violation-reports-section',
        'super-admin.html#super-admin-moderation-section',
        'super-admin.html#signup-attribution-section',
        'super-admin.html#super-admin-audit-section'
    ];
    for (const destination of destinations) {
        assert.ok(navigation.includes("href: '" + destination + "'"), 'missing sidebar destination: ' + destination);
    }
    for (const id of [
        'super-admin-billing-section',
        'super-admin-churches-section',
        'super-admin-users-section',
        'super-admin-announcements-section',
        'terms-violation-reports-section',
        'super-admin-moderation-section',
        'signup-attribution-section',
        'super-admin-audit-section'
    ]) assert.ok(ids.has(id), 'missing Super Admin section: ' + id);
    assert.equal([...ids].length, [...html.matchAll(/\bid="([^"]+)"/g)].length, 'HTML IDs must be unique');
});

test('Authenticated workspace navigation is sidebar-only and sidebar icons have a guaranteed icon font', () => {
    const navigation = read('js/workspace-nav.js');
    const css = read('css/workspace-nav.css');

    assert.match(navigation, /class="bm-workspace-sidebar"/);
    assert.match(navigation, /ensureIconStylesheet/);
    assert.match(navigation, /bm-workspace-link/);
    assert.doesNotMatch(navigation, /bm-workspace-shortcuts|bm-workspace-shortcut/);
    assert.doesNotMatch(navigation, /bm-workspace-app-launcher|bm-workspace-app-grid/);
    assert.doesNotMatch(navigation, /aria-label="Quick navigation"/);
    assert.doesNotMatch(navigation, /href="chat\\.html" class="bm-workspace-icon-button"/);
    assert.match(css, /\\.bm-workspace-link > i/);
    assert.match(css, /\\.bm-workspace-section > summary > i:first-child/);
    assert.doesNotMatch(css, /bm-workspace-shortcuts|bm-workspace-app-launcher|bm-workspace-app-grid/);
});

test('Super Admin access badge reflects the database allowlist check instead of claiming verification up front', () => {
    const html = read('super-admin.html');
    const js = read('js/super-admin.js');
    assert.match(html, /id="super-admin-badge"[^>]*data-state="checking"/);
    assert.match(html, /Verifying access/);
    assert.doesNotMatch(html, /Super Admin Verified/);
    const permissionCheck = js.indexOf("rpc('is_super_admin')");
    const verifiedState = js.indexOf("setSuperAdminAccessState('verified', 'Super Admin Verified')");
    assert.ok(permissionCheck >= 0 && verifiedState > permissionCheck, 'verified status must be set only after the allowlist check');
});

test('Super Admin user actions reflect server-side protections and supported role assignments', () => {
    const js = read('js/super-admin.js');
    assert.match(js, /const isProtectedAccount =[\s\S]{0,180}user\.role === 'super_admin'/);
    assert.match(js, /const allowedRoles = new Set\(\['member', 'pastor', 'deacon', 'finance', 'church_admin'\]\)/);
    assert.match(js, /const legacyRoleOption/);
    assert.match(js, /function toggleUserRoleUpdate/);
    assert.match(js, /newRole === selectEl\.dataset\.currentRole/);
    assert.match(js, /role-update-btn-/);
    assert.match(js, /Protected/);
    assert.match(js, /Account deletion is disabled until a secure Auth-user deletion workflow/);
    assert.match(js, /'admin', 'church_admin', 'super_admin', 'super-admin'/, 'administrator metrics include Church Admin accounts');
    assert.match(js, /Platform user records could not be loaded\./);
    assert.match(js, /Retry loading users/);
});

test('Super Admin console styles cover the dedicated navigation, legal links and responsive violation report cards', () => {
    const css = read('css/super-admin-console.css');
    assert.match(css, /\.bm-super-admin-hero/);
    assert.match(css, /\.bm-super-admin-stat-grid/);
    assert.match(css, /\.bm-super-admin-panel/);
    assert.doesNotMatch(css, /\.bm-super-admin-topbar|\.bm-super-admin-nav-menu/);
    assert.match(css, /\.bm-super-admin-legal-links/);
    assert.match(css, /\.bm-violation-summary-stats/);
    assert.match(css, /\.bm-violation-summary-card/);
    assert.match(css, /\.bm-violation-summary-footer/);
    assert.match(css, /@media \(max-width: 620px\)/);
    assert.match(css, /@media \(max-width: 720px\)/);
    assert.match(css, /@media \(max-width: 420px\)/);
});
