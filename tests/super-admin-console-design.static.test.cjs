'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

test('Super Admin uses one shared navigation shell and no competing page navbar', () => {
    const html = read('super-admin.html');
    assert.equal(html.split('id="navbar"').length - 1, 1);
    assert.equal(html.split('js/workspace-nav.js').length - 1, 1);
    assert.ok(!html.includes('aria-label="Super Admin navigation"'));
    assert.ok(!html.includes('<nav class="bg-blue-600 sticky'));
    assert.ok(html.includes('css/super-admin-console.css'));
    assert.ok(html.includes('bm-super-admin-hero'));
    assert.ok(html.includes('bm-super-admin-stat-grid'));
});

test('Platform Administration sidebar links cover every Super Admin workspace section', () => {
    const html = read('super-admin.html');
    const nav = read('js/workspace-nav.js');
    for (const id of [
        'super-admin-billing-section',
        'super-admin-churches-section',
        'super-admin-users-section',
        'signup-attribution-section',
        'super-admin-announcements-section',
        'super-admin-moderation-section',
        'super-admin-audit-section'
    ]) {
        assert.ok(html.includes('id="' + id + '"'), 'page must include ' + id);
        assert.ok(nav.includes('super-admin.html#' + id), 'sidebar must link to ' + id);
    }
    assert.ok(nav.includes("label: 'Platform Administration'"));
    assert.ok(nav.includes("window.addEventListener('hashchange', updateCurrentWorkspaceLink)"));
});

test('Super Admin access status is not shown as verified before the database allowlist check', () => {
    const html = read('super-admin.html');
    const js = read('js/super-admin.js');
    assert.ok(html.includes('data-state="checking"'));
    assert.ok(html.includes('Verifying Super Admin access'));
    const check = js.indexOf("rpc('is_super_admin')");
    const verified = js.indexOf('setSuperAdminAccessState("verified", "Super Admin Verified")');
    assert.ok(check >= 0 && verified > check);
});

test('Super Admin console has responsive enterprise theme and accessible controls', () => {
    const css = read('css/super-admin-console.css');
    assert.ok(css.includes('--bm-admin-canvas: #f3f7f6'));
    assert.ok(css.includes('.bm-super-admin-hero'));
    assert.ok(css.includes('.bm-super-admin-stat-card'));
    assert.ok(css.includes('.bm-super-admin-panel'));
    assert.ok(css.includes('.bm-workspace-sidebar'));
    assert.ok(css.includes('@media (max-width: 720px)'));
    assert.ok(css.includes('prefers-reduced-motion'));
});
