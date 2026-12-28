const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.resolve(__dirname, '..');
const read = file => fs.readFileSync(path.join(root, file), 'utf8');

test('global auth guard signs out inactive, blocked and unprovisioned profiles', () => {
    const guard = read('js/auth-guard.js');
    const statusGate = guard.indexOf('const profileIsActive');
    const signOutGate = guard.indexOf('if (!profileIsActive && !isPlatformAdmin)');
    const adminRouting = guard.indexOf('const isAdmin = profileIsActive');

    assert.ok(statusGate >= 0 && signOutGate > statusGate && adminRouting > signOutGate);
    assert.match(guard, /profile\.status === 'active'/);
    assert.match(guard, /profile\.is_blocked !== true/);
    assert.match(guard, /await window\.sbClient\.auth\.signOut\(\)/);
    assert.match(guard, /login\.html\?access=inactive/);
});

test('Church Admin, Finance and Leadership routing all require an active unblocked profile', () => {
    const guard = read('js/auth-guard.js');
    assert.match(guard, /const isAdmin = profileIsActive &&/);
    assert.match(guard, /const isFinanceAccount = profileIsActive &&/);
    assert.match(guard, /const isLeadershipAccount = profileIsActive &&/);
});

test('password sign-in rejects inactive or blocked profiles before role-based routing', () => {
    const login = read('login.html');
    const profileStart = login.indexOf('// Load the signed-in user\\'s profile.');
    const statusCheck = login.indexOf("if (profile.status !== 'active' || profile.is_blocked === true)");
    const roleRouting = login.indexOf("const role = String(profile.role || '').toLowerCase()");
    assert.ok(profileStart >= 0 && statusCheck > profileStart && roleRouting > statusCheck);
    assert.match(login, /await sb\.auth\.signOut\(\)/);
});

test('inactive-session redirects show a clear sign-in message', () => {
    const login = read('login.html');
    assert.match(login, /new URLSearchParams\(window\.location\.search\)\.get\('access'\)/);
    assert.match(login, /initialAccessReason === 'inactive'/);
    assert.match(login, /Your account is inactive or blocked/);
});
