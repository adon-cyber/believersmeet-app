'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

test('Super Admin retains its dedicated administration navigation instead of the general workspace sidebar', () => {
    const html = read('super-admin.html');
    const nav = read('js/workspace-nav.js');

    assert.ok(html.includes('<nav class="bm-super-admin-nav"'));
    assert.ok(html.includes('aria-label="Super Admin navigation"'));
    assert.ok(html.includes('class="super-admin-nav-dropdown relative"'));
    assert.ok(html.includes('Administration'));
    assert.ok(html.includes('logoutSuperAdmin(event)'));
    assert.ok(!html.includes('id="navbar"'));
    assert.ok(!html.includes('js/workspace-nav.js'));
    assert.ok(!html.includes('css/workspace-nav.css'));

    assert.ok(nav.includes('if (isPlatformAdmin)'));
    assert.ok(nav.includes("label: 'Super Admin'"));
    assert.ok(!nav.includes("label: 'Platform Administration'"));
});

test('Super Admin Administration dropdown links to all governance and reporting destinations', () => {
    const html = read('super-admin.html');
    const nav = read('js/workspace-nav.js');

    for (const target of [
        'href="#super-admin-billing-section"',
        'href="#super-admin-churches-section"',
        'href="#super-admin-users-section"',
        'href="#signup-attribution-section"',
        'href="#super-admin-announcements-section"',
        'href="#terms-violation-reports-section"',
        'href="#super-admin-moderation-section"',
        'href="terms-of-use.html"',
        'href="privacy-notice.html"',
        'href="#super-admin-audit-section"'
    ]) {
        assert.ok(html.includes(target), 'Super Admin Administration dropdown must link to ' + target);
    }

    assert.ok(nav.includes("adminItems.push({ href: 'super-admin.html', label: 'Super Admin'"));
    assert.ok(nav.includes('isPlatformAdmin'));
});

test('Terms and Violation Reports panel links to published legal documents and the full report register', () => {
    const html = read('super-admin.html');
    const js = read('js/super-admin.js');
    assert.ok(html.includes('id="terms-violation-reports-section"'));
    assert.ok(html.includes('class="bm-super-admin-legal-links"'));
    assert.ok(html.includes('href="terms-of-use.html"'));
    assert.ok(html.includes('href="privacy-notice.html"'));
    assert.ok(html.includes('id="violations-list-container"'));
    assert.ok(html.includes('id="super-admin-moderation-section"'));
    assert.match(js, /container\.innerHTML = [\s\S]{0,2500}bm-violation-summary-list/);
});

test('Violation moderation displays the compact queue and every database-supported status', () => {
    const js = read('js/super-admin.js');
    const migration = read('supabase/migrations/20261105180600_super_admin_moderation_v2.sql');
    for (const status of ['pending', 'reviewed', 'actioned', 'dismissed']) {
        assert.ok(js.includes(status), 'client should display ' + status);
        assert.ok(migration.includes("'" + status + "'"), 'server should support ' + status);
    }
    assert.match(js, /rpc\('super_admin_list_violation_reports'\)/);
    assert.match(js, /rpc\(\s*'super_admin_update_violation_status'/);
    assert.match(js, /rpc\(\s*'super_admin_set_profile_blocked'/);
    assert.match(js, /async function loadSuperAdminModerationAudit/);
    assert.match(js, /function getSafeViolationProofUrl/);
    assert.match(js, /rel="noopener noreferrer"/);
});

test('Super Admin access and management calls retain server-side allowlist gates', () => {
    const html = read('super-admin.html');
    const js = read('js/super-admin.js');
    const billing = read('js/super-admin-billing.js');
    assert.match(js, /rpc\('is_super_admin'\)/);
    assert.match(js, /profile\.role !== 'super_admin'/);
    assert.match(js, /rpc\(\s*'approve_church_application'/);
    assert.match(js, /rpc\(\s*'reject_church_application'/);
    assert.match(js, /rpc\(\s*'super_admin_update_user_role'/);
    assert.match(js, /rpc\('super_admin_create_platform_announcement'/);
    assert.match(js, /rpc\('super_admin_list_role_audit_log'/);
    assert.match(billing, /super_admin_extend_church_trial/);
    assert.match(html, /Read-only reporting for church subscriptions, invoices, payments and platform revenue/);
});

test('Platform User Directory describes supported controls and protects platform administrator roles in the UI', () => {
    const html = read('super-admin.html');
    const js = read('js/super-admin.js');

    assert.ok(html.includes('Assign supported church roles and manage account access with audited block/unblock controls.'));
    assert.ok(html.includes('Permanent account deletion is not available in this console yet.'));
    assert.ok(js.includes('const isProtectedAccount ='));
    assert.ok(js.includes('user.id === currentUserProfile?.id'));
    assert.ok(js.includes("user.role === 'super_admin'"));
    assert.ok(js.includes('const roleControlHtml = isProtectedAccount'));
    assert.ok(js.includes('Account deletion is temporarily disabled'));
});
