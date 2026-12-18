'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');

const modulePromise = import('../api/platform-finance/settings.js');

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

function setupResult() {
    return {
        legal_entity_name: 'BelieversMeet Platform Services Ltd',
        timezone_name: 'Africa/Kampala',
        fiscal_year_start_month: 1,
        fx_rate_max_age_days: 3,
        setup_status: 'configuration_review',
        posting_enabled: false,
        change_applied: true
    };
}

function authorizedContext(rpcResult = { data: setupResult(), error: null }) {
    const calls = { count: 0, name: null, args: null };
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

const validBody = {
    legal_entity_name: ' BelieversMeet Platform Services Ltd ',
    timezone_name: ' Africa/Kampala ',
    fiscal_year_start_month: 1,
    fx_rate_max_age_days: 3,
    change_reason: 'Preparing platform accounting setup for independent review.'
};

test('settings route accepts only POST and disables caching', async () => {
    const { createPlatformFinanceSettingsHandler } = await modulePromise;
    let authorizationCalls = 0;
    const handler = createPlatformFinanceSettingsHandler(async () => {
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

test('settings route rejects malformed typed input before authorization', async () => {
    const { createPlatformFinanceSettingsHandler } = await modulePromise;
    const invalidBodies = [
        null,
        [],
        { ...validBody, legal_entity_name: '' },
        { ...validBody, legal_entity_name: 'x'.repeat(201) },
        { ...validBody, timezone_name: '' },
        { ...validBody, fiscal_year_start_month: 13 },
        { ...validBody, fiscal_year_start_month: '1' },
        { ...validBody, fx_rate_max_age_days: -1 },
        { ...validBody, fx_rate_max_age_days: 366 },
        { ...validBody, fx_rate_max_age_days: '3' },
        { ...validBody, change_reason: ' ' },
        { ...validBody, change_reason: 'x'.repeat(501) }
    ];

    for (const body of invalidBodies) {
        let authorizationCalls = 0;
        const handler = createPlatformFinanceSettingsHandler(async () => {
            authorizationCalls += 1;
            return { ok: true, userContext: { rpc: async () => ({ data: {}, error: null }) } };
        });
        const res = makeResponse();

        await handler(makeRequest('POST', body), res);

        assert.equal(res.statusCode, 400);
        assert.equal(authorizationCalls, 0);
    }
});

test('settings mutation sends only narrow typed values to the database RPC', async () => {
    const { createPlatformFinanceSettingsHandler } = await modulePromise;
    const { calls, authorization } = authorizedContext();
    const handler = createPlatformFinanceSettingsHandler(async () => authorization);
    const res = makeResponse();

    await handler(makeRequest('POST', {
        ...validBody,
        legal_entity_name: validBody.legal_entity_name.trim(),
        timezone_name: 'Africa/Kampala',
        user_id: 'ffffffff-ffff-4fff-8fff-ffffffffffff',
        role: 'super_admin',
        posting_enabled: true,
        functional_currency_code: 'USD',
        setup_status: 'ready'
    }), res);

    assert.equal(res.statusCode, 200);
    assert.equal(res.payload.success, true);
    assert.deepEqual(res.payload.setup, setupResult());
    assert.equal(calls.count, 1);
    assert.equal(calls.name, 'platform_finance_update_setup');
    assert.deepEqual(calls.args, {
        p_legal_entity_name: 'BelieversMeet Platform Services Ltd',
        p_timezone_name: 'Africa/Kampala',
        p_fiscal_year_start_month: 1,
        p_fx_rate_max_age_days: 3,
        p_change_reason: validBody.change_reason
    });
    for (const forbidden of ['user_id', 'role', 'posting_enabled', 'setup_status', 'functional_currency_code']) {
        assert.equal(Object.hasOwn(calls.args, forbidden), false);
    }
});

test('settings route returns authorization failures without calling the RPC', async () => {
    const { createPlatformFinanceSettingsHandler } = await modulePromise;
    const handler = createPlatformFinanceSettingsHandler(async () => ({
        ok: false,
        status: 403,
        code: 'PLATFORM_FINANCE_FORBIDDEN',
        message: 'Platform Super Admin access is required.'
    }));
    const res = makeResponse();

    await handler(makeRequest('POST', validBody), res);

    assert.equal(res.statusCode, 403);
    assert.equal(res.payload.success, false);
});

test('database failures are mapped without leaking SQL details', async () => {
    const { createPlatformFinanceSettingsHandler } = await modulePromise;
    const { authorization } = authorizedContext({
        data: null,
        error: { code: 'P0001', message: 'internal private setup diagnostic' }
    });
    const handler = createPlatformFinanceSettingsHandler(async () => authorization);
    const res = makeResponse();

    await handler(makeRequest('POST', validBody), res);

    assert.equal(res.statusCode, 409);
    assert.match(res.payload.error, /current state/);
    assert.doesNotMatch(JSON.stringify(res.payload), /internal private setup diagnostic/);
});

test('FX rate age can intentionally remain unset until policy is configured', async () => {
    const { createPlatformFinanceSettingsHandler } = await modulePromise;
    const { calls, authorization } = authorizedContext({
        data: { ...setupResult(), fx_rate_max_age_days: null },
        error: null
    });
    const handler = createPlatformFinanceSettingsHandler(async () => authorization);
    const res = makeResponse();

    await handler(makeRequest('POST', {
        ...validBody,
        fx_rate_max_age_days: null
    }), res);

    assert.equal(res.statusCode, 200);
    assert.equal(calls.args.p_fx_rate_max_age_days, null);
});
