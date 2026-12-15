const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const read = file => fs.readFileSync(path.join(__dirname, '..', file), 'utf8');

test('Finance staff see Accounting but not the Admin Panel in shared workspace navigation', () => {
    const nav = read('js/workspace-nav.js');

    assert.match(nav, /const canSeeAdminPanel = isPlatformAdmin \|\| \(active && \[\s*'church_admin', 'admin', 'super_admin', 'super-admin'/);
    assert.match(nav, /const canSeeAccounting = isPlatformAdmin \|\| \(active && \([\s\S]{0,180}'finance'/);
    assert.match(nav, /href: 'accounting\.html', label: 'Accounting'/);
    assert.match(nav, /if \(canSeeAdminPanel\) \{\s*adminItems\.push\([\s\S]{0,120}label: 'Admin Panel'/);
    assert.match(nav, /const canSeeChurchDashboard = isPlatformAdmin \|\| \(active && \[[\s\S]{0,100}'finance'/);
});

test('legacy navigation also offers permission-based Accounting without exposing Admin Panel to Finance', () => {
    const nav = read('js/nav.js');

    assert.match(nav, /\['church_admin', 'admin', 'super_admin', 'super-admin'\]\.includes\(profileRole\)/);
    assert.doesNotMatch(nav, /\['church_admin', 'admin', 'finance', 'super_admin', 'super-admin'\]\.includes\(profileRole\)/);
    assert.match(nav, /has_church_financial_permission/);
    assert.match(nav, /options\.push\(\{ href: 'accounting\.html', label: 'Accounting'/);
});

test('Finance role remains a separate accounting workspace role, not a Church Admin identity', () => {
    const guard = read('js/auth-guard.js');

    assert.match(guard, /profileRole === 'finance'/);
    assert.match(guard, /window\.location\.replace\('accounting\.html'\)/);
    assert.match(guard, /const isAdmin = Boolean\(profile\) && \([\s\S]{0,140}\['admin', 'church_admin'\]/);
});
