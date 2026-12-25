const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('Admin page loads the final page-scoped visual layer after the shared workspace CSS', () => {
    const admin = read('admin.html');
    const sharedIndex = admin.indexOf('css/admin-workspace-ui.css?v=20261211-admin-visual-v3');
    const finalIndex = admin.indexOf('css/admin-console-visual.css?v=20261211-admin-console-v5');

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

test('Admin event registrations use a searchable table and accessible roster management', () => {
    const admin = read('admin.html');
    const css = read('css/admin-events-listing.css');

    assert.match(admin, /id="admin-event-registration-search"/);
    assert.match(admin, /id="admin-event-registration-status"/);
    assert.match(admin, /id="admin-events-selector-tbody"/);
    assert.match(admin, /data-admin-roster-event/);
    assert.match(admin, /type="button" class="bm-admin-event-manage-button"/);
    assert.match(admin, /bm-admin-section-action/);
    assert.match(css, /\.bm-admin-event-table/);
    assert.match(css, /\.bm-admin-event-status-pill\.upcoming/);
    assert.match(css, /\.bm-admin-event-status-pill\.past/);
});

test('Invite-only event access uses a searchable listing and expandable management controls', () => {
    const source = read('js/admin-events.js');
    const css = read('css/admin-events-listing.css');

    assert.match(source, /admin-invite-events-tbody/);
    assert.match(source, /data-admin-invite-toggle/);
    assert.match(source, /data-admin-invite-attendees/);
    assert.match(source, /loadAdminEvents\(/);
    assert.match(source, /inviteChurchToEvent\(/);
    assert.match(source, /inviteMember\(/);
    assert.match(css, /\.bm-admin-invite-table/);
    assert.match(css, /\.bm-admin-invite-detail-grid/);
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

test('Giving receipt sits above the workspace shell and remains fully accessible', () => {
    const admin = read('admin.html');
    const css = read('css/admin-console-visual.css');

    assert.match(admin, /id="receipt-modal" class="bm-receipt-modal fixed inset-0 hidden"/);
    assert.match(admin, /aria-hidden="true" role="dialog"/);
    assert.match(admin, /onclick="if \(event\.target === this\) closeGivingReceipt\(\)"/);
    assert.match(admin, /id="receipt-close-button"/);
    assert.match(admin, /aria-describedby="receipt-note receipt-footer-message"/);
    assert.match(admin, /images\/BELIEVERS\.LOGO\.png/);
    assert.match(admin, /receiptReturnFocus/);
    assert.match(admin, /event\.key === 'Escape'/);

    assert.match(css, /#receipt-modal\.bm-receipt-modal[\s\S]*?z-index:\s*1600 !important/);
    assert.match(css, /#receipt-modal\.bm-receipt-modal:not\(\.hidden\)[\s\S]*?display:\s*flex !important/);
    assert.match(css, /align-items:\s*flex-start !important/);
    assert.match(css, /overflow-y:\s*auto !important/);
    assert.match(css, /max-height:\s*calc\(100dvh - 32px\)/);
});

test('Giving receipt details wrap long references and adapt to small screens and print', () => {
    const css = read('css/admin-console-visual.css');

    assert.match(css, /#receipt-modal \.receipt-detail-row[\s\S]*?grid-template-columns:\s*minmax\(0, \.85fr\) minmax\(0, 1\.15fr\)/);
    assert.match(css, /#receipt-modal #receipt-ref-id[\s\S]*?overflow-wrap:\s*anywhere !important/);
    assert.match(css, /#receipt-modal #receipt-ref-id[\s\S]*?word-break:\s*break-word !important/);
    assert.match(css, /#receipt-modal \.receipt-brand-logo[\s\S]*?object-fit:\s*contain/);
    assert.match(css, /#receipt-modal #receipt-status-text\.text-emerald-700/);
    assert.match(css, /#receipt-modal #receipt-status-text\.text-amber-800/);
    assert.match(css, /@media \(max-width:\s*520px\)/);
    assert.match(css, /@media print[\s\S]*?break-inside:\s*avoid/);
});

