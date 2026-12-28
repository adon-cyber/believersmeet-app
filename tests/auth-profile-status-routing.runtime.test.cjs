'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const guardSource = fs.readFileSync(
    path.join(__dirname, '..', 'js', 'auth-guard.js'),
    'utf8'
);

async function executeGuard({
    profile,
    platformAdmin = false,
    pathname = '/admin.html',
    hasSession = true,
    hasEntitlement = true
}) {
    const redirects = [];
    const rpcCalls = [];
    let signOutCalls = 0;

    const profileQuery = {
        select() { return this; },
        eq() { return this; },
        maybeSingle: async () => ({ data: profile, error: null })
    };

    const sbClient = {
        auth: {
            getSession: async () => ({
                data: {
                    session: hasSession
                        ? { user: { id: 'runtime-test-user' } }
                        : null
                }
            }),
            signOut: async () => {
                signOutCalls++;
                return { error: null };
            }
        },
        from(table) {
            assert.equal(table, 'profiles');
            return profileQuery;
        },
        rpc: async name => {
            rpcCalls.push(name);
            if (name === 'is_super_admin') {
                return { data: platformAdmin, error: null };
            }
            if (name === 'get_my_subscription_entitlement') {
                return {
                    data: [{
                        has_subscription_entitlement: hasEntitlement,
                        subscription_status: 'active'
                    }],
                    error: null
                };
            }
            throw new Error('Unexpected RPC in auth guard test: ' + name);
        }
    };

    const window = {
        sbClient,
        location: {
            pathname,
            hash: '',
            replace: destination => redirects.push(destination)
        },
        addEventListener() {}
    };
    const document = {
        body: { style: { display: 'none' } }
    };
    const quietConsole = {
        warn() {},
        error() {},
        log() {}
    };

    vm.runInNewContext(guardSource, {
        window,
        document,
        console: quietConsole
    });

    // Let the async guard complete its awaited Supabase mocks.
    await new Promise(resolve => setImmediate(resolve));

    return {
        redirects,
        rpcCalls,
        signOutCalls,
        bodyDisplay: document.body.style.display
    };
}

test('inactive, blocked and unprovisioned profiles are signed out before workspace access', async () => {
    const scenarios = [
        {
            label: 'inactive Church Admin',
            profile: {
                role: 'church_admin',
                status: 'inactive',
                is_blocked: false,
                church_id: 'church-a'
            }
        },
        {
            label: 'blocked Finance user',
            profile: {
                role: 'finance',
                status: 'active',
                is_blocked: true,
                church_id: 'church-a'
            }
        },
        {
            label: 'missing profile',
            profile: null
        },
        {
            label: 'inactive platform administrator rejected by the database allowlist RPC',
            profile: {
                role: 'super_admin',
                status: 'inactive',
                is_blocked: false,
                church_id: null
            },
            platformAdmin: false
        }
    ];

    for (const scenario of scenarios) {
        const result = await executeGuard(scenario);
        assert.equal(result.signOutCalls, 1, scenario.label + ' must be signed out');
        assert.deepEqual(result.redirects, ['login.html?access=inactive'],
            scenario.label + ' must return to the sign-in page');
    }
});

test('active Finance and leadership accounts use their dedicated workspaces', async () => {
    const finance = await executeGuard({
        pathname: '/login.html',
        profile: {
            role: 'finance',
            status: 'active',
            is_blocked: false,
            church_id: 'church-a'
        }
    });
    assert.equal(finance.signOutCalls, 0);
    assert.deepEqual(finance.redirects, ['accounting.html']);

    for (const role of ['pastor', 'deacon']) {
        const leadership = await executeGuard({
            pathname: '/login.html',
            profile: {
                role,
                status: 'active',
                is_blocked: false,
                church_id: 'church-a'
            }
        });
        assert.equal(leadership.signOutCalls, 0, role + ' must remain signed in');
        assert.deepEqual(leadership.redirects, ['leadership-inbox.html']);
    }
});

test('active Church Admin and allowlisted active Super Admin retain their intended routes', async () => {
    const churchAdmin = await executeGuard({
        pathname: '/login.html',
        profile: {
            role: 'church_admin',
            status: 'active',
            is_blocked: false,
            church_id: 'church-a'
        },
        hasEntitlement: true
    });
    assert.equal(churchAdmin.signOutCalls, 0);
    assert.deepEqual(churchAdmin.redirects, ['admin.html']);
    assert.ok(churchAdmin.rpcCalls.includes('get_my_subscription_entitlement'));

    const platformAdmin = await executeGuard({
        pathname: '/login.html',
        profile: {
            role: 'super_admin',
            status: 'active',
            is_blocked: false,
            church_id: null
        },
        platformAdmin: true
    });
    assert.equal(platformAdmin.signOutCalls, 0);
    assert.deepEqual(platformAdmin.redirects, ['super-admin.html']);
    assert.ok(platformAdmin.rpcCalls.includes('is_super_admin'));
});

test('a signed-out user cannot remain on a protected workspace route', async () => {
    const result = await executeGuard({
        pathname: '/admin.html',
        hasSession: false,
        profile: null
    });
    assert.equal(result.signOutCalls, 0);
    assert.deepEqual(result.redirects, ['index.html']);
});
