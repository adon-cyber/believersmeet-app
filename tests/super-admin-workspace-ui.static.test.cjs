'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

test('Super Admin page uses its dedicated platform administration navigation, not the generic workspace bar', () => {
    const html = read('super-admin.html');
    assert.equal((html.match(/aria-label="Super Admin navigation"/g) || []).length, 1);
    assert.doesNotMatch(html, /js\/workspace-nav\.js/);
    assert.doesNotMatch(html, /id="navbar"/);
    assert.match(html, /class="bm-super-admin-topbar"/);
    assert.match(html, /class="bm-super-admin-primary-nav"/);
    assert.match(html, /id="super-admin-nav-link"[^>]*href="#super-admin-heading"/);
    assert.match(html, /id="super-admin-logout-button"[^>]*onclick="logoutSuperAdmin\(event\)"/);
    assert.match(html, /css\/super-admin-console\.css\?v=20261216-super-admin-nav-reports-v2/);
    assert.match(html, /<title>Super Admin Control Center \| BelieversMeet<\/title>/);
});

test('Super Admin Administration dropdown links to every governance and reporting workspace', () => {
    const html = read('super-admin.html');
    const ids = new Set([...html.matchAll(/\bid="([^"]+)"/g)].map(match => match[1]));
    const menuStart = html.indexOf('<div class="bm-super-admin-nav-menu">');
    const menuEnd = html.indexOf('</div>', menuStart);
    assert.ok(menuStart >= 0 && menuEnd > menuStart, 'the platform Administration dropdown must exist');
    const menu = html.slice(menuStart, menuEnd);
    const sectionIds = [
        'super-admin-billing-section',
        'super-admin-churches-section',
        'super-admin-users-section',
        'super-admin-announcements-section',
        'terms-violation-reports-section',
        'super-admin-moderation-section',
        'signup-attribution-section',
        'super-admin-audit-section'
    ];
    for (const id of sectionIds) {
        assert.ok(ids.has(id), 'missing Super Admin section: ' + id);
        assert.ok(menu.includes('href="#' + id + '"'), 'Administration dropdown must link to ' + id);
    }
    assert.equal([...ids].length, [...html.matchAll(/\bid="([^"]+)"/g)].length, 'HTML IDs must be unique');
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
    assert.match(css, /\.bm-super-admin-topbar/);
    assert.match(css, /\.bm-super-admin-nav-menu/);
    assert.match(css, /\.bm-super-admin-legal-links/);
    assert.match(css, /\.bm-violation-summary-stats/);
    assert.match(css, /\.bm-violation-summary-card/);
    assert.match(css, /\.bm-violation-summary-footer/);
    assert.match(css, /@media \(max-width: 620px\)/);
    assert.match(css, /@media \(max-width: 720px\)/);
    assert.match(css, /@media \(max-width: 420px\)/);
});
