'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const modulePromise = import('../lib/platform-finance-auth.js');
const root = path.resolve(__dirname, '..');
const verifiedUserId = 'a1a1a1a1-1111-4111-8111-111111111111';
const bearerToken = 'verified-user-access-token';

function makeRequest(authorization = `Bearer ${bearerToken}`) {
    return {
        headers: authorization === null ? {} : { authorization },
        body: {
            user_id: 'ffffffff-ffff-4fff-8fff-ffffffffffff',
            role: 'super_admin'
        },
        query: {
            user_id: 'ffffffff-ffff-4fff-8fff-ffffffffffff'
        }
    };
}

function makeDependencies(options = {}) {
    const calls = {
        adminFactory: 0,
        authToken: null,
        contextToken: null,
        rpcName: null,
        rpcCount: 0
    };

    const userContext = {
        rpc: async (name) => {
            calls.rpcName = name;
            calls.rpcCount += 1;

            if (options.throwRpc) throw new Error('simulated RPC transport failure');

            return {
                data: options.rpcData === undefined ? true : options.rpcData,
                error: options.rpcError || null
            };
        }
    };

    return {
        calls,
        userContext,
        dependencies: {
            getSupabaseAdmin: () => {
                calls.adminFactory += 1;
                return {
                    auth: {
                        getUser: async (token) => {
                            calls.authToken = token;
                            if (options.throwAuth) throw new Error('simulated Auth transport failure');
                            return {
                                data: options.authData === undefined
                                    ? { user: { id: verifiedUserId } }
                                    : options.authData,
                                error: options.authError || null
                            };
                        }
                    }
                };
            },
            getSupabaseUserContext: (token) => {
                calls.contextToken = token;
                return userContext;
            }
        }
    };
}

test('bearer parser accepts one token and rejects missing or malformed headers', async () => {
    const { getPlatformFinanceBearerToken } = await modulePromise;

    assert.equal(getPlatformFinanceBearerToken(makeRequest()), bearerToken);
    assert.equal(getPlatformFinanceBearerToken(makeRequest('bearer another-token')), 'another-token');
    assert.equal(getPlatformFinanceBearerToken(makeRequest(null)), null);
    assert.equal(getPlatformFinanceBearerToken(makeRequest('Basic abc123')), null);
    assert.equal(getPlatformFinanceBearerToken(makeRequest('Bearer token with-spaces')), null);
    assert.equal(getPlatformFinanceBearerToken({ headers: { authorization: ['Bearer token'] } }), null);
});

test('missing bearer token is rejected before any Supabase client is created', async () => {
    const { authorizePlatformFinanceRequest } = await modulePromise;
    const { dependencies, calls } = makeDependencies();

    const result = await authorizePlatformFinanceRequest(
        makeRequest(null),
        dependencies
    );

    assert.equal(result.ok, false);
    assert.equal(result.status, 401);
    assert.equal(result.code, 'AUTHENTICATION_REQUIRED');
    assert.equal(calls.adminFactory, 0);
    assert.equal(calls.rpcCount, 0);
});

test('invalid or expired session is rejected without running the admin RPC', async () => {
    const { authorizePlatformFinanceRequest } = await modulePromise;
    const { dependencies, calls } = makeDependencies({
        authError: { status: 401, message: 'invalid JWT' }
    });

    const result = await authorizePlatformFinanceRequest(makeRequest(), dependencies);

    assert.equal(result.ok, false);
    assert.equal(result.status, 401);
    assert.equal(result.code, 'INVALID_SESSION');
    assert.equal(calls.authToken, bearerToken);
    assert.equal(calls.rpcCount, 0);
});

test('Auth service errors fail closed as unavailable rather than granting access', async () => {
    const { authorizePlatformFinanceRequest } = await modulePromise;
    const { dependencies, calls } = makeDependencies({
        authError: { status: 503, message: 'Auth service unavailable' }
    });

    const result = await authorizePlatformFinanceRequest(makeRequest(), dependencies);

    assert.equal(result.ok, false);
    assert.equal(result.status, 503);
    assert.equal(result.code, 'AUTHENTICATION_UNAVAILABLE');
    assert.equal(calls.rpcCount, 0);
});

test('missing verified user identity is rejected', async () => {
    const { authorizePlatformFinanceRequest } = await modulePromise;
    const { dependencies, calls } = makeDependencies({
        authData: { user: null }
    });

    const result = await authorizePlatformFinanceRequest(makeRequest(), dependencies);

    assert.equal(result.ok, false);
    assert.equal(result.status, 401);
    assert.equal(result.code, 'INVALID_SESSION');
    assert.equal(calls.rpcCount, 0);
});

test('canonical Super Admin RPC errors fail closed', async () => {
    const { authorizePlatformFinanceRequest } = await modulePromise;
    const { dependencies, calls } = makeDependencies({
        rpcError: { message: 'permission function unavailable' }
    });

    const result = await authorizePlatformFinanceRequest(makeRequest(), dependencies);

    assert.equal(result.ok, false);
    assert.equal(result.status, 503);
    assert.equal(result.code, 'AUTHORIZATION_UNAVAILABLE');
    assert.equal(calls.rpcName, 'is_super_admin');
    assert.equal(calls.contextToken, bearerToken);
});

test('non-Super-Admin sessions are denied even when request fields claim admin status', async () => {
    const { authorizePlatformFinanceRequest } = await modulePromise;
    const { dependencies, calls } = makeDependencies({ rpcData: false });

    const result = await authorizePlatformFinanceRequest(makeRequest(), dependencies);

    assert.equal(result.ok, false);
    assert.equal(result.status, 403);
    assert.equal(result.code, 'PLATFORM_FINANCE_FORBIDDEN');
    assert.equal(calls.rpcName, 'is_super_admin');
    assert.equal(calls.rpcCount, 1);
});

test('verified Super Admin access returns only the server-verified user ID and user-scoped RPC client', async () => {
    const { authorizePlatformFinanceRequest } = await modulePromise;
    const { dependencies, calls, userContext } = makeDependencies();

    const result = await authorizePlatformFinanceRequest(makeRequest(), dependencies);

    assert.equal(result.ok, true);
    assert.deepEqual(result.user, { id: verifiedUserId });
    assert.equal(result.userContext, userContext);
    assert.equal(calls.authToken, bearerToken);
    assert.equal(calls.contextToken, bearerToken);
    assert.equal(calls.rpcName, 'is_super_admin');
    assert.equal(calls.rpcCount, 1);
    assert.equal(Object.hasOwn(result, 'adminClient'), false);
    assert.equal(Object.hasOwn(result, 'token'), false);
    assert.equal(result.user.id, verifiedUserId);
});

test('unexpected Auth or authorization transport exceptions fail closed', async () => {
    const { authorizePlatformFinanceRequest } = await modulePromise;

    const authTransport = makeDependencies({ throwAuth: true });
    const authResult = await authorizePlatformFinanceRequest(
        makeRequest(),
        authTransport.dependencies
    );
    assert.equal(authResult.ok, false);
    assert.equal(authResult.status, 503);

    const rpcTransport = makeDependencies({ throwRpc: true });
    const rpcResult = await authorizePlatformFinanceRequest(
        makeRequest(),
        rpcTransport.dependencies
    );
    assert.equal(rpcResult.ok, false);
    assert.equal(rpcResult.status, 503);
    assert.equal(rpcResult.code, 'AUTHORIZATION_UNAVAILABLE');
});

test('read-only finance access endpoint requires GET, disables caching and reveals no identity data', () => {
    const endpoint = fs.readFileSync(
        path.join(root, 'api/platform-finance/access.js'),
        'utf8'
    );

    assert.match(endpoint, /authorizePlatformFinanceRequest\(req\)/);
    assert.match(endpoint, /Cache-Control', 'no-store'/);
    assert.match(endpoint, /req\.method !== 'GET'/);
    assert.match(endpoint, /res\.setHeader\('Allow', 'GET'\)/);
    assert.match(endpoint, /json\(\{ authorized: true \}\)/);
    assert.doesNotMatch(endpoint, /service_role|access_token|email|user_id/);
});

test('finance guard documents that mutations require transactional actor attribution', async () => {
    const helper = fs.readFileSync(
        path.join(root, 'lib/platform-finance-auth.js'),
        'utf8'
    );

    assert.match(helper, /Mutating finance[\s\S]+handlers must call narrowly scoped SQL RPCs/i);
    assert.match(helper, /app\.platform_finance_actor_user_id transaction-locally/i);
    assert.match(helper, /userContext\.rpc\('is_super_admin'\)/);
    assert.doesNotMatch(helper, /req\.body\.user_id|req\.query\.user_id/);
});
