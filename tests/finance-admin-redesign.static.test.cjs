'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8');
const themePath = 'css/admin-accounting-design-v2.css?v=20261216-evergreen-v1';

test('Church Admin Console loads the new Evergreen/Ivory/Copper design after its prior visual layers', () => {
    const html = read('admin.html');
    const shared = html.indexOf('css/admin-workspace-ui.css?v=20261211-admin-visual-v3');
    const page = html.indexOf('css/admin-console-visual.css?v=20261211-admin-console-v5');
    const theme = html.indexOf(themePath);

    assert.ok(shared >= 0, 'shared workspace design must remain');
    assert.ok(page > shared, 'Admin page design must remain after shared CSS');
    assert.ok(theme > page, 'new Admin redesign must be the final stylesheet');
    assert.equal((html.match(/admin-accounting-design-v2\.css/g) || []).length, 1);
    assert.match(html, /bm-admin-console/);
});

test('Accounting and Budgets load the same new finance design after their existing visual layers', () => {
    const html = read('accounting.html');
    const prior = html.indexOf('css/accounting-workspace-ui.css?v=20261211-accounting-ui-v3');
    const theme = html.indexOf(themePath);

    assert.ok(prior >= 0, 'existing Accounting layout stylesheet must remain');
    assert.ok(theme > prior, 'new finance redesign must be the final stylesheet');
    assert.equal((html.match(/admin-accounting-design-v2\.css/g) || []).length, 1);
    assert.match(html, /id="budget-workspace"/);
    for (const script of [
        'js/accounting.js',
        'js/accounting-admin-ui.js',
        'js/accounting-journals.js',
        'js/accounting-budgets.js',
        'js/accounting-reconciliation-v2.js',
        'js/accounting-exchange-rates.js',
        'js/accounting-fx-valuation.js'
    ]) assert.ok(html.includes(script), script + ' must remain loaded');
});

test('New design defines a coordinated evergreen, ivory and copper theme scoped to Admin and Accounting', () => {
    const css = read('css/admin-accounting-design-v2.css');

    assert.match(css, /--bm-suite-pine:\s*#174b3d/);
    assert.match(css, /--bm-suite-canvas:\s*#f1f2e9/);
    assert.match(css, /--bm-suite-copper:\s*#b56d43/);
    assert.match(css, /body\.bm-admin-console/);
    assert.match(css, /body\.bm-accounting-page/);
    assert.match(css, /#budget-workspace/);
    assert.match(css, /prefers-reduced-motion/);
    assert.doesNotMatch(css, /^body\s*\{/m, 'the new theme must not recolour every page in the application');
});

test('Redesign includes refreshed workspace navigation, cards, forms, tables, actions and focus states', () => {
    const css = read('css/admin-accounting-design-v2.css');

    for (const selector of [
        '.bm-workspace-topbar',
        '.bm-workspace-sidebar',
        '.bm-page-hero--admin',
        '#admin-tabs',
        'main .bm-page-hero--admin',
        'main .bm-card',
        '#budget-workspace',
        'main table',
        ':focus-visible',
        'button:disabled'
    ]) assert.ok(css.includes(selector), 'missing visual treatment for ' + selector);
});

test('Accounting management and budget logic remain secured and presentation-only', () => {
    const adminUi = read('js/accounting-admin-ui.js');
    const budgets = read('js/accounting-budgets.js');

    assert.match(adminUi, /has_church_financial_permission/);
    assert.match(adminUi, /accounting_close_period/);
    assert.match(adminUi, /accounting_reopen_period/);
    assert.match(budgets, /accounting\.budgets\.approve/);
    assert.match(budgets, /rpc\(/);
    assert.doesNotMatch(budgets, /from\(['"]accounting_[^'"]+['"]\)\s*\.(insert|update|upsert|delete)\s*\(/i);
});
