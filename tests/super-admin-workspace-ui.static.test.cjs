'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

test('Super Admin keeps its dedicated governance navigation, not the generic workspace sidebar', () => {
    const html = read('super-admin.html');
    const js = read('js/super-admin.js');
    assert.match(html, /<header class="bm-super-admin-topbar"/);
    assert.match(html, /aria-label="Super Admin navigation"/);
    assert.match(html, /class="bm-super-admin-nav-link is-current"[^>]*href="#super-admin-heading"/);
    assert.match(html, /id="super-admin-administration-menu"/);
    assert.match(html, /id="super-admin-logout-button"[^>]*aria-label="Log out"[^>]*onclick="logoutSuperAdmin\(event\)"/);
    assert.doesNotMatch(html, /js\/workspace-nav\.js|id="navbar"|bm-workspace-sidebar/);
    assert.match(js, /async function logoutSuperAdmin\(event\)/);
});

test('Super Admin Administration dropdown links to every platform governance area', () => {
    const html = read('super-admin.html');
    const destinations = [
        '#super-admin-billing-section', '#super-admin-churches-section', '#super-admin-users-section',
        '#super-admin-announcements-section', '#terms-violation-reports-section',
        '#super-admin-moderation-section', '#signup-attribution-section', '#super-admin-audit-section'
    ];
    for (const destination of destinations) {
        assert.ok(html.includes('href="' + destination + '"'), 'missing Administration destination: ' + destination);
    }
    const ids = [...html.matchAll(/\bid="([^"]+)"/g)].map(match => match[1]);
    for (const id of [
        'super-admin-billing-section', 'super-admin-churches-section', 'super-admin-users-section',
        'super-admin-announcements-section', 'terms-violation-reports-section',
        'super-admin-moderation-section', 'signup-attribution-section', 'super-admin-audit-section'
    ]) assert.ok(ids.includes(id), 'missing Super Admin panel: ' + id);
    assert.equal(new Set(ids).size, ids.length, 'HTML IDs must be unique');
});

test('Super Admin notifications are inserted into the dedicated navigation action group', () => {
    const html = read('super-admin.html');
    const notifications = read('js/notifications.js');
    assert.match(html, /class="bm-super-admin-topbar-actions flex items-center gap-2"/);
    assert.match(html, /js\/notifications\.js\?v=20261216-super-admin-dedicated-nav-v1/);
    assert.match(html, /id="super-admin-logout-button"[^>]*aria-label="Log out"/);
    assert.match(notifications, /button\[aria-label\*="Log out"\]/);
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
    assert.match(js, /'admin', 'church_admin', 'super_admin', 'super-admin'/);
    assert.match(js, /Platform user records could not be loaded\./);
    assert.match(js, /Retry loading users/);
});

test('Super Admin console styles provide the responsive dedicated navigation and governance workspace', () => {
    const css = read('css/super-admin-console.css');
    assert.match(css, /\.bm-super-admin-topbar/);
    assert.match(css, /\.bm-super-admin-primary-nav/);
    assert.match(css, /\.bm-super-admin-nav-dropdown/);
    assert.match(css, /\.bm-super-admin-nav-menu/);
    assert.match(css, /\.bm-super-admin-logout-button/);
    assert.match(css, /\.bm-super-admin-hero/);
    assert.match(css, /\.bm-super-admin-stat-grid/);
    assert.match(css, /\.bm-super-admin-panel/);
    assert.match(css, /@media \(max-width: 920px\)/);
    assert.match(css, /@media \(max-width: 520px\)/);
    assert.match(css, /\.bm-super-admin-legal-links/);
    assert.match(css, /\.bm-violation-summary-stats/);
});
