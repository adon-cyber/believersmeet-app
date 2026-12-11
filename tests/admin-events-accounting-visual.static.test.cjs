const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('Admin event cards show complete titles and accessible roster selection', () => {
    const admin = read('admin.html');

    assert.match(admin, /bm-admin-event-card-title/);
    assert.match(admin, /bm-admin-event-card-footer/);
    assert.match(admin, /role="button" tabindex="0"/);
    assert.match(admin, /onkeydown="if\(event\.key===\x27Enter\x27\|\|event\.key===\x27 \x27\)/);
    assert.doesNotMatch(admin, /line-clamp-1/);
    assert.match(admin, /bm-admin-section-action/);
    assert.match(admin, /bm-admin-event-status is-upcoming/);
    assert.match(admin, /bm-admin-event-status is-past/);
});

test('Admin event cards and refresh buttons have high-contrast visual states', () => {
    const css = read('css/admin-workspace-ui.css');

    assert.match(css, /\.bm-admin-event-card-title[\s\S]*?overflow-wrap:\s*anywhere/);
    assert.match(css, /\.bm-admin-event-status\.is-upcoming[\s\S]*?color:\s*#1e40af/);
    assert.match(css, /\.bm-admin-event-status\.is-past[\s\S]*?color:\s*#475569/);
    assert.match(css, /\.bm-admin-section-action:disabled[\s\S]*?opacity:\s*1/);
    assert.match(css, /body\.bm-admin-console \.bm-workspace-sidebar-scroll[\s\S]*?padding-left:\s*14px/);
});

test('Invite-only event cards use a dedicated visual hook without changing invite logic', () => {
    const source = read('js/admin-events.js');

    assert.match(source, /bm-admin-invite-event-card/);
    assert.match(source, /loadAdminEvents\(/);
    assert.match(source, /inviteChurchToEvent\(/);
    assert.match(source, /inviteMember\(/);
});

test('Accounting uses the dedicated, final-cascade workspace stylesheet', () => {
    const html = read('accounting.html');

    assert.doesNotMatch(html, /<html[^>]*class="[^"]*\bdark\b/);
    assert.match(html, /css\/accounting-workspace-ui\.css\?v=20261211-accounting-ui-v1/);
    assert.match(html, /aria-label="Financial summary"/);
    assert.match(html, /id="trial-balance-workspace"/);
    assert.match(html, /id="income-expenditure-workspace"/);
    assert.match(html, /id="financial-position-workspace"/);
});

test('Accounting surfaces, filters, report tables and disabled actions are readable', () => {
    const css = read('css/accounting-workspace-ui.css');

    assert.match(css, /body\.bm-accounting-page[\s\S]*?background:\s*#f1f3f8 !important/);
    assert.match(css, /main \.bm-card[\s\S]*?background:\s*var\(--bm-accounting-surface\) !important/);
    assert.match(css, /\.bm-table th[\s\S]*?background:\s*#f1f5f9 !important/);
    assert.match(css, /\.bm-card input[\s\S]*?background:\s*#ffffff !important/);
    assert.match(css, /button:disabled[\s\S]*?opacity:\s*1 !important/);
    assert.match(css, /prefers-reduced-motion/);
});
