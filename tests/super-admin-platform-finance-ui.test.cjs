'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const html = fs.readFileSync(path.join(root, 'super-admin.html'), 'utf8');
const controller = fs.readFileSync(path.join(root, 'js/super-admin-platform-finance.js'), 'utf8');
const superAdminController = fs.readFileSync(path.join(root, 'js/super-admin.js'), 'utf8');
const stylesheet = fs.readFileSync(path.join(root, 'css/super-admin-console.css'), 'utf8');

test('dedicated Super Admin Administration menu exposes Platform Finance separately from billing', () => {
    assert.match(html, /href="#super-admin-platform-finance-section"[^>]*>[\s\S]*?Platform Finance/i);
    assert.match(html, /id="super-admin-platform-finance-section"/);
    assert.match(html, /Platform Finance Review/i);
});

test('Platform Finance workspace explains sole-Super-Admin control and the non-posting boundary', () => {
    assert.match(html, /Single-Super-Admin setup control/i);
    assert.match(html, /Two-step confirmation; posting remains disabled/i);
    assert.match(html, /sole Super Admin/i);
    assert.match(html, /not independent maker\/checker/i);
    assert.match(html, /id="platform-finance-setup-form"/);
    assert.match(html, /id="platform-finance-approval-summary"/);
    assert.match(html, /id="platform-finance-approval-decision-reason"/);
    assert.match(html, /id="platform-finance-approval-approve"/);
    assert.match(html, /id="platform-finance-approval-reject"/);
    assert.match(html, /id="platform-finance-review-status"/);
    assert.match(html, /id="platform-finance-review-checks"/);
    assert.match(html, /id="platform-finance-review-history"/);
    assert.match(html, /Journal posting remains disabled|posting remains disabled/i);
    assert.doesNotMatch(html, /id="platform-finance-(?:activate-posting|post-journal)[^"]*"/i);
});

test('setup form captures typed accounting configuration and a mandatory maker reason', () => {
    for (const id of [
        'platform-finance-setup-entity-input',
        'platform-finance-setup-timezone-input',
        'platform-finance-setup-fiscal-month',
        'platform-finance-setup-fx-age',
        'platform-finance-setup-change-reason',
        'platform-finance-setup-submit'
    ]) {
        assert.match(html, new RegExp(`id="${id}"`));
    }
    assert.match(html, /name="change_reason"[^>]*required/i);
    assert.match(html, /Maximum FX rate age in days/i);
    assert.match(html, /UGX remains the functional currency in this tranche/i);
});

test('Super Admin page loads the dedicated Platform Finance controller after the authorization controller', () => {
    assert.match(html, /js\/super-admin-platform-finance\.js\?v=/);
    const superAdminScript = html.indexOf('js/super-admin.js');
    const financeScript = html.indexOf('js/super-admin-platform-finance.js');
    assert.ok(superAdminScript >= 0);
    assert.ok(financeScript > superAdminScript);
});

test('Platform Finance controller parses and does not fetch before the authorized Super Admin caller', () => {
    assert.doesNotThrow(() => new vm.Script(controller));
    const initialize = controller.match(/const initialize = \(\) => \{([\s\S]*?)\n    \};/)?.[1] || '';
    assert.ok(initialize.length > 0);
    assert.doesNotMatch(initialize, /loadReview\(/);
    assert.match(controller, /window\.loadSuperAdminPlatformFinanceReview = loadReview/);
});

test('Platform Finance review runs only after the existing Super Admin authorization path', () => {
    const authorize = superAdminController.indexOf("await window.sbClient.rpc('is_super_admin')");
    const reviewLoad = superAdminController.indexOf("window.loadSuperAdminPlatformFinanceReview");
    assert.ok(authorize >= 0);
    assert.ok(reviewLoad > authorize);
});

test('browser review and mutation requests use same-origin no-store endpoints and a verified bearer session', () => {
    assert.match(controller, /client\?\.auth\?\.getSession/);
    assert.match(controller, /window\.fetch\(url/);
    assert.match(controller, /credentials: "same-origin"/);
    assert.match(controller, /cache: "no-store"/);
    assert.ok(controller.includes("Authorization:"));
    assert.ok(controller.includes("Bearer"));
    assert.match(controller, /requestJson\("\/api\/platform-finance\/review",\s*\{\s*method: "GET"/);
    assert.match(controller, /requestJson\("\/api\/platform-finance\/settings",\s*\{\s*method: "POST"/);
    assert.match(controller, /action: "submit"/);
    assert.match(controller, /decideSetup\("confirm"\)/);
    assert.match(controller, /decideSetup\("cancel"\)/);
    assert.doesNotMatch(controller, /\b(?:client|supabase|sbClient)\.(?:rpc|from)\s*\(|service_role|SUPABASE_SERVICE_ROLE_KEY/i);
});

test('only the original sole Super Admin can confirm or cancel their own pending setup', () => {
    assert.match(controller, /pendingFromAnotherIdentity = confirmation\.status === "pending"[\s\S]*?submitted_by_is_viewer !== true/);
    assert.match(controller, /Only the sole Super Admin who saved this setup can confirm or cancel it/);
    assert.match(controller, /if \(isSetupFormBlocked\(\)[\s\S]*?return;/);
    assert.match(controller, /confirmation\.submitted_by_is_viewer === true/);
});

test('confirmation and cancellation buttons require the same submitter, a reason and an unchanged saved snapshot', () => {
    assert.match(controller, /confirmation\.approval_action_available === true/);
    assert.match(controller, /confirmation\.rejection_action_available === true/);
    assert.match(controller, /ownsPendingSnapshot = confirmation\.submitted_by_is_viewer === true/);
    assert.match(controller, /savedSnapshotIsCurrent/);
    assert.match(controller, /hasReason && savedSnapshotIsCurrent && !mutating/);
    assert.match(controller, /setup_approval_id: requestId/);
});

test('setup approval UI cannot activate posting and uses reasoned, typed actions', () => {
    assert.match(controller, /decision_reason: decisionReason/);
    assert.match(controller, /change_reason: changeReason/);
    assert.match(controller, /posting remains disabled/i);
    assert.doesNotMatch(controller, /posting_enabled\s*:\s*true|setup_status\s*:\s*["']ready["']/i);
});

test('server-returned review and audit values are rendered with textContent, never HTML interpolation', () => {
    assert.match(controller, /element\.textContent/);
    assert.match(controller, /line\.textContent/);
    assert.match(controller, /reason\.textContent/);
    assert.doesNotMatch(controller, /innerHTML\s*=/);
});

test('Super Admin Platform Finance panel retains light workspace styling and responsive controls', () => {
    assert.match(stylesheet, /#super-admin-platform-finance-section/);
    assert.match(stylesheet, /bm-platform-finance-review-check/);
    assert.match(stylesheet, /bm-platform-finance-setup-form/);
    assert.match(stylesheet, /#platform-finance-approval-summary/);
    assert.match(stylesheet, /@media \(max-width: 720px\)/);
});
