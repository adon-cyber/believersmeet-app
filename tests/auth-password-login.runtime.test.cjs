'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const loginHtml = fs.readFileSync(path.join(root, 'login.html'), 'utf8');
const inlineScript = [...loginHtml.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi)]
    .map(match => match[1])
    .find(source => source.includes("document.getElementById('login-form').addEventListener"));

assert.ok(inlineScript, 'login.html must contain its password sign-in handler');

async function submitLogin({
    profile = { role: 'finance', status: 'active', is_blocked: false, church_id: 'church-a' },
    profileError = null,
    platformAdmin = false,
    platformAdminError = null,
    entitlement = { has_subscription_entitlement: true, subscription_status: 'active' },
    search = '',
    localDraft = null
} = {}) {
    const redirects = [];
    const rpcCalls = [];
    let signInCalls = 0;
    let signOutCalls = 0;
    let profileQuery = { table: null, selected: null, id: null };

    const errorBox = {
        textContent: '',
        classList: {
            values: new Set(['hidden']),
            add(value) { this.values.add(value); },
            remove(value) { this.values.delete(value); },
            contains(value) { return this.values.has(value); }
        }
    };
    const button = { disabled: false, textContent: 'Log In' };
    const form = {
        handler: null,
        addEventListener(eventName, callback) {
            assert.equal(eventName, 'submit');
            this.handler = callback;
        }
    };
    const elements = {
        'login-form': form,
        'error-message': errorBox,
        'login-email': { value: '  MEMBER@EXAMPLE.COM  ' },
        'login-password': { value: 'test-password' }
    };

    const supabase = {
        auth: {
            signInWithPassword: async credentials => {
                signInCalls++;
                assert.deepEqual(credentials, {
                    email: 'member@example.com',
                    password: 'test-password'
                });
                return { data: { user: { id: 'user-1', email: 'member@example.com' } }, error: null };
            },
            signOut: async () => {
                signOutCalls++;
                return { error: null };
            }
        },
        from(table) {
            profileQuery.table = table;
            return {
                select(columns) {
                    profileQuery.selected = columns;
                    return this;
                },
                eq(column, value) {
                    profileQuery.id = { column, value };
                    return this;
                },
                maybeSingle: async () => ({ data: profile, error: profileError })
            };
        },
        rpc: async name => {
            rpcCalls.push(name);
            if (name === 'is_super_admin') {
                return { data: platformAdmin, error: platformAdminError };
            }
            if (name === 'get_my_subscription_entitlement') {
                return { data: [entitlement], error: null };
            }
            if (name === 'get_my_church_application_status') {
                return { data: null, error: null };
            }
            throw new Error('Unexpected RPC: ' + name);
        }
    };

    const window = {
        sbClient: supabase,
        location: {
            search,
            replace: destination => redirects.push(destination)
        }
    };
    const document = {
        getElementById(id) {
            return elements[id] || null;
        },
        querySelector(selector) {
            assert.equal(selector, '#login-form button[type="submit"]');
            return button;
        }
    };
    const localStorage = {
        getItem(key) {
            return key === 'bm_church_registration_draft_v1' ? localDraft : null;
        }
    };
    const quietConsole = { warn() {}, error() {}, log() {} };

    vm.runInNewContext(inlineScript, {
        window,
        document,
        localStorage,
        URLSearchParams,
        Date,
        console: quietConsole
    });

    assert.equal(typeof form.handler, 'function', 'login form submit handler must be registered');

    await form.handler({ preventDefault() {} });

    return {
        redirects,
        signInCalls,
        signOutCalls,
        rpcCalls,
        profileQuery,
        errorText: errorBox.textContent,
        errorVisible: !errorBox.classList.contains('hidden'),
        buttonDisabled: button.disabled,
        buttonText: button.textContent
    };
}

test('password login signs out when the authenticated profile query fails', async () => {
    const result = await submitLogin({
        profile: null,
        profileError: { message: 'temporary database error' }
    });

    assert.equal(result.signInCalls, 1);
    assert.equal(result.signOutCalls, 1);
    assert.deepEqual(result.redirects, []);
    assert.match(result.errorText, /profile could not be loaded/i);
    assert.equal(result.errorVisible, true);
    assert.equal(result.buttonDisabled, false);
    assert.equal(result.buttonText, 'Log In');
});

test('password login signs out when an authenticated user has no provisioned profile', async () => {
    const result = await submitLogin({ profile: null });

    assert.equal(result.signInCalls, 1);
    assert.equal(result.signOutCalls, 1);
    assert.deepEqual(result.redirects, []);
    assert.match(result.errorText, /profile could not be found/i);
    assert.equal(result.errorVisible, true);
});

test('password login signs out inactive and blocked profiles before role routing', async () => {
    for (const profile of [
        { role: 'church_admin', status: 'inactive', is_blocked: false, church_id: 'church-a' },
        { role: 'finance', status: 'active', is_blocked: true, church_id: 'church-a' }
    ]) {
        const result = await submitLogin({ profile });
        assert.equal(result.signOutCalls, 1);
        assert.deepEqual(result.redirects, []);
        assert.match(result.errorText, /inactive or blocked/i);
        assert.equal(result.errorVisible, true);
    }
});

test('active Finance and leadership profiles retain their sign-in destinations', async () => {
    const finance = await submitLogin({
        profile: { role: 'finance', status: 'active', is_blocked: false, church_id: 'church-a' }
    });
    assert.equal(finance.signOutCalls, 0);
    assert.deepEqual(finance.redirects, ['accounting.html']);

    for (const role of ['pastor', 'deacon']) {
        const result = await submitLogin({
            profile: { role, status: 'active', is_blocked: false, church_id: 'church-a' }
        });
        assert.equal(result.signOutCalls, 0);
        assert.deepEqual(result.redirects, ['leadership-inbox.html']);
    }
});

test('allowlisted Super Admin and active Church Admin retain their intended login routes', async () => {
    const platformAdmin = await submitLogin({
        profile: null,
        platformAdmin: true
    });
    assert.equal(platformAdmin.signOutCalls, 0);
    assert.deepEqual(platformAdmin.redirects, ['super-admin.html']);

    const churchAdmin = await submitLogin({
        profile: { role: 'church_admin', status: 'active', is_blocked: false, church_id: 'church-a' }
    });
    assert.equal(churchAdmin.signOutCalls, 0);
    assert.deepEqual(churchAdmin.redirects, ['admin.html']);
});

test('failed Super Admin allowlist lookup does not grant a privileged redirect', async () => {
    const result = await submitLogin({
        profile: { role: 'super_admin', status: 'active', is_blocked: false, church_id: null },
        platformAdminError: { message: 'RPC unavailable' }
    });
    assert.equal(result.signOutCalls, 0);
    assert.deepEqual(result.redirects, []);
    assert.match(result.errorText, /Unable to verify Super Admin privileges/i);
    assert.equal(result.errorVisible, true);
});
