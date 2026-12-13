'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

test('Super Admin uses one shared navigation shell and no competing page navbar', () => {
    const html = read('super-admin.html');
    assert.equal((html.match(/id="navbar"/g) || []).length, 1);
    assert.equal((html.match(/js\\/workspace-nav\\.js/g) || []).length, 1);
    assert.doesNotMatch(html, /aria-label="Super Admin navigation"/);
    assert.doesNotMatch(html, /<nav class="bg-blue-600 sticky/);
    assert.match(html, /css\\/super-admin-console\\.css/);
    assert.match(html, /bm-super-admin-hero/);
    assert.match(html, /bm-super-admin-stat-grid/);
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
    assert.match(nav, /label: 'Platform Administration'/);
    assert.match(nav, /window\\.addEventListener\\('hashchange', updateCurrentWorkspaceLink\\)/);
});

test('Super Admin access status is not shown as verified before the database allowlist check', () => {
    const html = read('super-admin.html');
    const js = read('js/super-admin.js');
    assert.match(html, /data-state="checking"/);
    assert.match(html, /Verifying Super Admin access/);
    const check = js.indexOf("rpc('is_super_admin')");
    const verified = js.indexOf('setSuperAdminAccessState("verified", "Super Admin Verified")');
    assert.ok(check >= 0 && verified > check);
});

test('Super Admin console has responsive enterprise theme and accessible controls', () => {
    const css = read('css/super-admin-console.css');
    assert.match(css, /--bm-admin-canvas: #f3f7f6/);
    assert.match(css, /\.bm-super-admin-hero/);
    assert.match(css, /\.bm-super-admin-stat-card/);
    assert.match(css, /\.bm-super-admin-panel/);
    assert.match(css, /\.bm-workspace-sidebar/);
    assert.match(css, /@media \(max-width: 720px\)/);
    assert.match(css, /prefers-reduced-motion/);
});
