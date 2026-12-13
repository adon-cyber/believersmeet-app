'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');

test('Super Admin uses its own horizontal navigation, not the shared workspace shell', () => {
    const html = read('super-admin.html');
    const css = read('css/super-admin-console.css');
    const js = read('js/super-admin.js');

    assert.equal((html.match(/aria-label="Super Admin navigation"/g) || []).length, 1);
    assert.ok(html.includes('class="bm-super-admin-nav"'));
    assert.ok(html.includes('id="super-admin-nav-dashboard"'));
    assert.ok(html.includes('onclick="logoutSuperAdmin(event)"'));
    assert.ok(!html.includes('id="navbar"'));
    assert.ok(!html.includes('js/workspace-nav.js'));
    assert.ok(css.includes('body.bm-super-admin-console > nav.bm-super-admin-nav[aria-label="Super Admin navigation"]'));
    assert.match(js, /async function logoutSuperAdmin\(event\)/);
    assert.match(js, /client\.auth\.signOut\(\)/);
});

test('Super Admin Administration menu links to every real management surface and legal page', () => {
    const html = read('super-admin.html');
    for (const target of [
        '#super-admin-billing-section',
        '#super-admin-churches-section',
        '#super-admin-users-section',
        '#signup-attribution-section',
        '#super-admin-announcements-section',
        '#terms-violation-reports-section',
        'terms-of-use.html',
        'privacy-notice.html',
        '#super-admin-audit-section'
    ]) {
        assert.ok(html.includes('href="' + target + '"'), 'Administration menu must link to ' + target);
    }
    assert.ok(html.includes('aria-label="Super Admin sections"'));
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
    assert.match(js, /const isProtectedAccount =[\\s\\S]{0,180}user\\.role === 'super_admin'/);
    assert.match(js, /user\\.id === currentUserProfile\\?\\.id/);
    assert.match(js, /roleControlHtml = isProtectedAccount/);
    assert.match(js, /public\\.is_platform_admin/);
    assert.match(js, /Account deletion is temporarily disabled/);
});
