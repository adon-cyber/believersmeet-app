const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('Admin page loads the final page-scoped visual layer after the shared workspace CSS', () => {
    const admin = read('admin.html');
    const sharedIndex = admin.indexOf('css/admin-workspace-ui.css?v=20261211-admin-visual-v3');
    const finalIndex = admin.indexOf('css/admin-console-visual.css?v=20261211-admin-console-v1');

    assert.ok(sharedIndex >= 0, 'shared Admin workspace CSS must be loaded');
    assert.ok(finalIndex > sharedIndex, 'Admin-specific visual layer must load after shared workspace CSS');
    assert.equal((admin.match(/css\/admin-console-visual\.css/g) || []).length, 1);
    assert.doesNotMatch(admin, /select#admin-view-switcher/);
});

test('Admin page layout protects the top bar, sidebar and main content from horizontal clipping', () => {
    const css = read('css/admin-console-visual.css');

    assert.match(css, /html:has\(body\.bm-admin-console\)[\s\S]*?overflow-x:\s*clip/);
    assert.match(css, /body\.bm-admin-console\.bm-workspace-shell[\s\S]*?padding-left:\s*var\(--bm-workspace-sidebar-width/);
    assert.match(css, /body\.bm-admin-console \.bm-workspace-topbar[\s\S]*?width:\s*100vw/);
    assert.match(css, /body\.bm-admin-console \.bm-workspace-sidebar-scroll[\s\S]*?padding:\s*14px 12px 18px/);
    assert.match(css, /body\.bm-admin-console \.bm-workspace-link-label[\s\S]*?text-indent:\s*0/);
    assert.match(css, /body\.bm-admin-console\.bm-workspace-sidebar-hidden/);
    assert.match(css, /body\.bm-admin-console\.bm-workspace-mobile-open \.bm-workspace-sidebar/);
});

test('Admin text fields, secondary buttons, disabled controls and tables have clear contrast', () => {
    const css = read('css/admin-console-visual.css');

    assert.match(css, /main :is\(input[\s\S]*?background:\s*#ffffff !important/);
    assert.match(css, /main textarea[\s\S]*?min-height:\s*116px/);
    assert.match(css, /button\.bg-slate-800[\s\S]*?background:\s*#f1f5f9 !important/);
    assert.match(css, /main button:disabled[\s\S]*?opacity:\s*1 !important/);
    assert.match(css, /main th[\s\S]*?background:\s*#f8fafc/);
    assert.match(css, /main tbody tr:hover td/);
});

test('Admin event cards show complete titles and accessible roster selection', () => {
    const admin = read('admin.html');
    const css = read('css/admin-console-visual.css');

    assert.match(admin, /bm-admin-event-card-title/);
    assert.match(admin, /bm-admin-event-card-footer/);
    assert.match(admin, /role="button" tabindex="0"/);
    assert.match(admin, /onkeydown="if\(event\.key===\x27Enter\x27\|\|event\.key===\x27 \x27\)/);
    assert.doesNotMatch(admin, /line-clamp-1/);
    assert.match(admin, /bm-admin-section-action/);
    assert.match(css, /\.bm-admin-event-card-title[\s\S]*?overflow-wrap:\s*anywhere/);
    assert.match(css, /\.bm-admin-event-status\.is-upcoming[\s\S]*?color:\s*#1e40af/);
    assert.match(css, /\.bm-admin-event-status\.is-past[\s\S]*?color:\s*#475569/);
});

test('Invite-only event cards use a dedicated visual hook without changing invite workflows', () => {
    const source = read('js/admin-events.js');
    const css = read('css/admin-console-visual.css');

    assert.match(source, /bm-admin-invite-event-card/);
    assert.match(source, /loadAdminEvents\(/);
    assert.match(source, /inviteChurchToEvent\(/);
    assert.match(source, /inviteMember\(/);
    assert.match(css, /#admin-events-list > \.bm-admin-invite-event-card/);
});

test('Accounting removes competing inline dark styles and loads one authoritative light stylesheet', () => {
    const html = read('accounting.html');
    const adminCss = read('css/admin-workspace-ui.css');

    assert.doesNotMatch(html, /<html[^>]*class="[^"]*\bdark\b/);
    assert.equal((html.match(/<style>/g) || []).length, 0, 'Accounting should not retain competing inline styles');
    assert.match(html, /css\/accounting-workspace-ui\.css\?v=20261211-accounting-ui-v3/);
    assert.equal((html.match(/css\/accounting-workspace-ui\.css/g) || []).length, 1);
    assert.doesNotMatch(adminCss, /body\.bm-accounting-page/, 'Accounting page-specific styling must stay in its own stylesheet');
    assert.match(html, /aria-label="Financial summary"/);
    assert.match(html, /id="trial-balance-workspace"/);
    assert.match(html, /id="income-expenditure-workspace"/);
    assert.match(html, /id="financial-position-workspace"/);
});

test('Accounting KPIs, dynamic workflow states, filters, report tables and disabled actions are readable', () => {
    const css = read('css/accounting-workspace-ui.css');

    assert.match(css, /body\.bm-accounting-page[\s\S]*?background:\s*#f1f3f8 !important/);
    assert.match(css, /main \.bm-card[\s\S]*?background:\s*var\(--bm-accounting-surface\) !important/);
    assert.match(css, /\.bm-table th[\s\S]*?background:\s*#f1f5f9 !important/);
    assert.match(css, /\.bm-card input[\s\S]*?background:\s*#ffffff !important/);
    assert.match(css, /button:disabled[\s\S]*?opacity:\s*1 !important/);
    assert.match(css, /\.text-amber-200 \{ color:\s*#92400e !important/);
    assert.match(css, /\.bg-emerald-950/);
    assert.match(css, /\.bg-violet-950/);
    assert.match(css, /button\.text-blue-200/);
    assert.match(css, /button\.border-amber-800/);
    assert.match(css, /button\.border-rose-800/);
    assert.match(css, /#page-alert:not\(\.hidden\)/);
    assert.match(css, /#access-denied:not\(\.hidden\)/);
    assert.match(css, /\.bm-wide-period/);
    assert.match(css, /prefers-reduced-motion/);
});

test('Accounting calculations and backend scripts remain included without source changes', () => {
    const html = read('accounting.html');

    for (const script of [
        'js/accounting.js',
        'js/accounting-journals.js',
        'js/accounting-budgets.js',
        'js/accounting-reconciliation-v2.js',
        'js/accounting-exchange-rates.js',
        'js/accounting-fx-valuation.js',
        'js/accounting-reports.js',
        'js/accounting-income-expenditure.js',
        'js/accounting-financial-position.js'
    ]) {
        assert.ok(html.includes(script), script + ' must remain loaded');
    }
});
