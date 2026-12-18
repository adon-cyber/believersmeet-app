'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');

const modulePromise = import('../api/platform-finance/currency.js');

function makeResponse() {
    return {
        headers: {},
        statusCode: null,
        payload: null,
        setHeader(name, value) {
            this.headers[name] = value;
        },
        status(value) {
            this.statusCode = value;
            return this;
        },
        json(value) {
            this.payload = value;
            return this;
        }
    };
}

function makeRequest(method = 'POST', body = {}) {
    return { method, body };
}

function authorizedContext(rpcResult = { data: { currency_code: 'USD', is_enabled: true, change_applied: true }, error: null }) {
    const calls = {
        count: 0,
        name: null,
        args: null
    };
    const authorization = {
        ok: true,
        user: { id: '11111111-1111-4111-8111-111111111111' },
        userContext: {
            rpc: async (name, args) => {
                calls.count += 1;
                calls.name = name;
                calls.args = args;
                return rpcResult;
            }
        }
    };

    return { calls, authorization };
}

test('currency route accepts only POST and disables caching', async () => {
    const { createPlatformFinanceCurrencyHandler } = await modulePromise;
    let authorizationCalls = 0;
    const handler = createPlatformFinanceCurrencyHandler(async () => {
        authorizationCalls += 1;
        return { ok: false, status: 403, code: 'DENIED', message: 'Denied.' };
    });
    const res = makeResponse();

    await handler(makeRequest('GET'), res);

    assert.equal(res.statusCode, 405);
    assert.equal(res.headers.Allow, 'POST');
    assert.equal(res.headers['Cache-Control'], 'no-store');
    assert.equal(authorizationCalls, 0);
});

test('currency route rejects malformed typed input before authorization', async () => {
    const { createPlatformFinanceCurrencyHandler } = await modulePromise;
    const invalidBodies = [
        null,
        [],
        { currency_code: 'US', is_enabled: true, change_reason: 'test' },
        { currency_code: 'USD', is_enabled: 'true', change_reason: 'test' },
        { currency_code: 'USD', is_enabled: true, change_reason: '   ' },
        { currency_code: 'USD', is_enabled: true, change_reason: 'x'.repeat(501) }
    ];

    for (const body of invalidBodies) {
        let authorizationCalls = 0;
        const handler = createPlatformFinanceCurrencyHandler(async () => {
            authorizationCalls += 1;
            return { ok: true, userContext: { rpc: async () => ({ data: {}, error: null }) } };
        });
        const res = makeResponse();

        await handler(makeRequest('POST', body), res);

        assert.equal(res.statusCode, 400);
        assert.equal(authorizationCalls, 0);
    }
});

test('currency mutation rechecks authorization and sends only typed RPC arguments', async () => {
    const { createPlatformFinanceCurrencyHandler } = await modulePromise;
    const { calls, authorization } = authorizedContext();
    const handler = createPlatformFinanceCurrencyHandler(async () => authorization);
    const req = makeRequest('POST', {
        currency_code: ' usd ',
        is_enabled: true,
        change_reason: 'Approved for platform settlement support.',
        user_id: 'ffffffff-ffff-4fff-8fff-ffffffffffff',
        role: 'super_admin'
    });
    const res = makeResponse();

    await handler(req, res);

    assert.equal(res.statusCode, 200);
    assert.equal(res.payload.success, true);
    assert.deepEqual(res.payload.currency, {
        currency_code: 'USD',
        is_enabled: true,
        change_applied: true
    });
    assert.equal(calls.count, 1);
    assert.equal(calls.name, 'platform_finance_set_currency_enabled');
    assert.deepEqual(calls.args, {
        p_currency_code: 'USD',
        p_is_enabled: true,
        p_change_reason: 'Approved for platform settlement support.'
    });
    assert.equal(Object.hasOwn(calls.args, 'user_id'), false);
    assert.equal(Object.hasOwn(calls.args, 'role'), false);
});

test('currency route returns authorization failures without calling the mutation RPC', async () => {
    const { createPlatformFinanceCurrencyHandler } = await modulePromise;
    let rpcCalls = 0;
    const handler = createPlatformFinanceCurrencyHandler(async () => ({
        ok: false,
        status: 403,
        code: 'PLATFORM_FINANCE_FORBIDDEN',
        message: 'Platform Super Admin access is required.'
    }));
    const res = makeResponse();

    await handler(makeRequest('POST', {
        currency_code: 'USD',
        is_enabled: true,
        change_reason: 'test'
    }), res);

    assert.equal(res.statusCode, 403);
    assert.equal(res.payload.success, false);
    assert.equal(rpcCalls, 0);
});

test('database authorization failures are mapped without exposing SQL details', async () => {
    const { createPlatformFinanceCurrencyHandler } = await modulePromise;
    const { authorization } = authorizedContext({
        data: null,
        error: { code: '42501', message: 'internal private schema diagnostic' }
    });
    const handler = createPlatformFinanceCurrencyHandler(async () => authorization);
    const res = makeResponse();

    await handler(makeRequest('POST', {
        currency_code: 'USD',
        is_enabled: true,
        change_reason: 'test'
    }), res);

    assert.equal(res.statusCode, 403);
    assert.match(res.payload.error, /Super Admin access/);
    assert.doesNotMatch(JSON.stringify(res.payload), /internal private schema diagnostic/);
});
