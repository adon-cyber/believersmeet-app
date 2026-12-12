'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

test('Super Admin page uses the shared workspace navigation only once', () => {
    const html = read('super-admin.html');
    assert.equal((html.match(/id="navbar"/g) || []).length, 1);
    assert.equal((html.match(/js\/workspace-nav\.js/g) || []).length, 1);
    assert.doesNotMatch(html, /aria-label="Super Admin navigation"/);
    assert.doesNotMatch(html, /<nav class="bg-blue-600 sticky/);
    assert.match(html, /css\/super-admin-console\.css/);
    assert.match(html, /<title>Super Admin Control Center \| BelieversMeet<\/title>/);
});

test('Super Admin management panels are navigated from the shared sidebar, not a second hero nav', () => {
    const html = read('super-admin.html');
    const nav = read('js/workspace-nav.js');
    const ids = new Set([...html.matchAll(/\bid="([^"]+)"/g)].map(match => match[1]));
    const heroStart = html.indexOf('<section class="bm-super-admin-hero"');
    const heroEnd = html.indexOf('</section>', heroStart);
    assert.ok(heroStart >= 0 && heroEnd > heroStart, 'the Super Admin hero must exist');
    const hero = html.slice(heroStart, heroEnd);
    assert.doesNotMatch(hero, /<a\b/, 'the hero must not introduce another navigation row');
    assert.doesNotMatch(html, /bm-super-admin-shortcuts/);
    assert.equal([...ids].length, [...html.matchAll(/\bid="([^"]+)"/g)].length, 'HTML IDs must be unique');
    for (const id of [
        'super-admin-billing-section',
        'super-admin-churches-section',
        'super-admin-users-section',
        'super-admin-announcements-section',
        'super-admin-moderation-section'
    ]) {
        assert.ok(ids.has(id), `management section ${id} must exist`);
        const sectionKey = id.replace('super-admin-', '').replace('-section', '');
        assert.ok(nav.includes(`super-admin.html#${id}`), `shared sidebar must link to ${sectionKey}`);
    }
});

test('Platform-only management links live in the shared workspace sidebar', () => {
    const nav = read('js/workspace-nav.js');
    assert.match(nav, /if \(isPlatformAdmin\) \{\s*sections\.push\(\{\s*label: 'Platform Administration'/);
    for (const id of ['billing', 'churches', 'users', 'announcements', 'moderation']) {
        assert.ok(nav.includes(`super-admin.html#super-admin-${id}-section`), `sidebar must link to ${id}`);
    }
    assert.doesNotMatch(nav, /label: 'Super Admin', icon: 'fa-shield-halved'/, 'the old one-link Administration entry is replaced by the platform section');
    assert.match(nav, /window\.addEventListener\('hashchange', updateCurrentWorkspaceLink\)/, 'the selected section remains highlighted after an in-page jump');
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

test('Super Admin console styles adapt the hero, section shortcuts and overview cards to mobile', () => {
    const css = read('css/super-admin-console.css');
    assert.match(css, /\.bm-super-admin-hero/);
    assert.match(css, /\.bm-super-admin-stat-grid/);
    assert.match(css, /\.bm-super-admin-panel/);
    assert.match(css, /@media \(max-width: 720px\)/);
    assert.match(css, /@media \(max-width: 420px\)/);
});
