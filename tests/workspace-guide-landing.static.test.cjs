'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = relative => fs.readFileSync(path.join(root, relative), 'utf8').replace(/\r\n/g, '\n');
const login = read('login.html');
const guard = read('js/auth-guard.js');
const guide = read('workspace-guide.html');
const guideJs = read('js/workspace-guide.js');
const nav = read('js/workspace-nav.js');

test('successful sign-in routes eligible roles to the in-app guide', () => {
    assert.ok(login.includes("window.location.replace('workspace-guide.html');"));
    assert.ok(login.includes("'workspace-guide.html?access=expired'"));
    assert.ok(login.includes("window.location.replace(\n        billingRequired"));
    for (const roleRoute of [
        "const role = String(profile.role || '').toLowerCase();",
        "if (role === 'finance')",
        "if (role === 'pastor' || role === 'deacon')",
        "if (role === 'member' && churchId)"
    ]) assert.ok(login.includes(roleRoute), 'missing sign-in role route ' + roleRoute);
    assert.match(login, /join-church\.html/);
    assert.match(login, /church-status\.html/);
    assert.match(login, /resumeChurchRegistration/);
});

test('auth guard uses the guide for existing sessions and keeps subscription protection on other pages', () => {
    assert.match(guard, /isWorkspaceGuidePage = currentPath\.endsWith\('workspace-guide\.html'\)/);
    assert.match(guard, /window\.location\.replace\('workspace-guide\.html'\)/);
    assert.match(guard, /profile\?\.church_id && !isSubscriptionPage && !isWorkspaceGuidePage/);
    assert.match(guard, /subscriptions\.html\?access=expired/);
});

test('the signed-in guide uses the shared authenticated workspace shell and brand typography', () => {
    assert.match(guide, /js\/auth-guard\.js/);
    assert.match(guide, /js\/workspace-nav\.js/);
    assert.match(guide, /css\/workspace-nav\.css/);
    assert.match(guide, /css\/believersmeet-brand\.css/);
    assert.match(guide, /fonts\.googleapis\.com\/css2\?family=Inter/);
    assert.match(guide, /id="guide-continue"/);
    assert.match(guide, /id="guide-workspace-cards"/);
});

test('guide cards are role-aware and keep each role in its own workspace', () => {
    for (const role of ["role === 'church_admin'", "role === 'finance'", "role === 'pastor'", "role === 'deacon'", "role === 'member'"]) {
        assert.ok(guideJs.includes(role), 'missing role-specific guide for ' + role);
    }
    for (const destination of [
        'admin.html', 'subscriptions.html?access=expired', 'accounting.html',
        'leadership-inbox.html', 'pastoral-care.html', 'feed.html', 'super-admin.html',
        'system-flow.html'
    ]) assert.ok(guideJs.includes(destination), 'missing guide destination ' + destination);
    assert.match(guideJs, /get_my_subscription_entitlement/);
    assert.match(guideJs, /is_super_admin/);
    assert.match(guideJs, /profile\.status !== 'active'/);
    assert.match(guideJs, /profile\.is_blocked === true/);
});

test('workspace sidebar exposes My Guide as a persistent navigation destination', () => {
    assert.match(nav, /href: 'workspace-guide\.html', label: 'My Guide'/);
});
