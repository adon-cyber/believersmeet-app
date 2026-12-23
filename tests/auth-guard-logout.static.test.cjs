'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const source = fs.readFileSync(path.join(root, 'js/auth-guard.js'), 'utf8');
const start = source.indexOf('window.logoutUser = async function(e) {');
const end = source.indexOf('\n};', start) + 3;
assert.ok(start >= 0 && end > start, 'logoutUser helper is present');
const logoutFunction = source.slice(start, end);

function buildContext(signOut) {
    const state = { prevented: false, redirects: [], alerts: [], storageClears: 0, signOutCalls: 0 };
    const context = {
        window: {
            sbClient: {
                auth: {
                    signOut: async () => {
                        state.signOutCalls += 1;
                        return signOut();
                    }
                }
            },
            location: { replace: url => state.redirects.push(url) },
            alert: message => state.alerts.push(message)
        },
        localStorage: { clear: () => { state.storageClears += 1; } },
        sessionStorage: { clear: () => { state.storageClears += 1; } },
        console: { error: () => {} }
    };
    vm.runInNewContext(logoutFunction, context);
    return { state, logout: context.window.logoutUser };
}

test('successful logout redirects only after Supabase confirms sign-out and preserves browser preferences', async () => {
    const { state, logout } = buildContext(() => ({ error: null }));
    let prevented = false;
    await logout({ preventDefault: () => { prevented = true; } });

    assert.equal(prevented, true);
    assert.equal(state.signOutCalls, 1);
    assert.deepEqual(state.redirects, ['login.html']);
    assert.equal(state.alerts.length, 0);
    assert.equal(state.storageClears, 0);
});

test('a Supabase sign-out error does not redirect or clear unrelated application storage', async () => {
    const { state, logout } = buildContext(() => ({ error: new Error('offline') }));
    await logout();

    assert.equal(state.signOutCalls, 1);
    assert.deepEqual(state.redirects, []);
    assert.equal(state.alerts.length, 1);
    assert.equal(state.storageClears, 0);
});

test('a thrown sign-out failure leaves the current session context intact for retry', async () => {
    const { state, logout } = buildContext(() => { throw new Error('network failure'); });
    await logout();

    assert.equal(state.signOutCalls, 1);
    assert.deepEqual(state.redirects, []);
    assert.equal(state.alerts.length, 1);
    assert.equal(state.storageClears, 0);
});
