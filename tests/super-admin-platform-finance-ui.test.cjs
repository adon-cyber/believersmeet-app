'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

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

test('Platform Finance workspace communicates its read-only and non-posting boundary', () => {
    assert.match(html, /Read-only setup snapshot/i);
    assert.match(html, /cannot approve setup or enable accounting posting/i);
    assert.match(html, /id="platform-finance-review-status"/);
    assert.match(html, /id="platform-finance-review-checks"/);
    assert.match(html, /id="platform-finance-review-history"/);
    assert.doesNotMatch(html, /id="platform-finance-(?:approve|activate-posting|post-journal)[^"]*"/i);
});

test('Super Admin page loads the dedicated Platform Finance controller', () => {
    assert.match(html, /js\/super-admin-platform-finance\.js\?v=/);
});

test('Platform Finance review runs only after the existing Super Admin authorization path', () => {
    const authorize = superAdminController.indexOf("await window.sbClient.rpc('is_super_admin')");
    const reviewLoad = superAdminController.indexOf("window.loadSuperAdminPlatformFinanceReview");
    assert.ok(authorize >= 0);
    assert.ok(reviewLoad > authorize);
});

test('Platform Finance browser controller calls only the no-store same-origin review endpoint', () => {
    assert.match(controller, /client\.auth\.getSession\(\)/);
    assert.match(controller, /window\.fetch\("\/api\/platform-finance\/review"/);
    assert.match(controller, /method: "GET"/);
    assert.match(controller, /credentials: "same-origin"/);
    assert.match(controller, /cache: "no-store"/);
    assert.match(controller, /Authorization: `Bearer \${token}`/);
    assert.doesNotMatch(controller, /\.rpc\(|\.from\(|service_role|SUPABASE_SERVICE_ROLE_KEY/i);
});

test('Platform Finance controller does not create approval or posting mutations', () => {
    assert.doesNotMatch(controller, /method:\\s*["'](?:POST|PUT|PATCH|DELETE)["']|platform_finance_approve|platform_finance_enable_posting/i);
});

test('Platform Finance review uses textContent for server-returned values', () => {
    assert.match(controller, /element\.textContent/);
    assert.match(controller, /reason\.textContent/);
    assert.doesNotMatch(controller, /innerHTML\s*=/);
});

test('Super Admin Platform Finance panel uses the current light workspace styling and mobile layout', () => {
    assert.match(stylesheet, /#super-admin-platform-finance-section/);
    assert.match(stylesheet, /bm-platform-finance-review-check/);
    assert.match(stylesheet, /@media \(max-width: 720px\)/);
});
