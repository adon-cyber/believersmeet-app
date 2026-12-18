'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');

const modulePromise = import('../api/platform-finance/review.js');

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

function makeRequest(method = 'GET') {
    return { method, body: { setup_status: 'ready', posting_enabled: true } };
}

function reviewSnapshot() {
    return {
        generated_at: '2026-12-18T17:00:00Z',
        setup: {
            legal_entity_name: null,
            functional_currency_code: 'UGX',
            timezone_name: null,
            fiscal_year_start_month: null,
            fx_rate_max_age_days: null,
            setup_status: 'setup_required',
            posting_enabled: false
        },
        functional_currency: {
            currency_code: 'UGX',
            is_enabled: true,
            is_current_iso_currency: true,
            minor_unit_exponent: 0
        },
        operational_counts: {
            enabled_currency_count: 1,
            provisioned_currency_count: 6,
            account_count: 0,
            active_account_count: 0,
            period_count: 0,
            open_period_count: 0,
            approved_fx_rate_count: 0,
            posted_journal_count: 0
        },
        review_checks: [],
        recent_setup_changes: [],
        approval_controls: {
            approval_action_available: false,
            posting_activation_available: false
        }
    };
}

function authorizedContext(rpcResult = { data: reviewSnapshot(), error: null }) {
    const calls = { count: 0, name: null, args: null };
    const userContext = {
        rpc: async (name, args) => {
            calls.count += 1;
            calls.name = name;
            calls.args = args;
            return rpcResult;
        }
    };
    const authorization = {
        ok: true,
        user: { id: '11111111-1111-4111-8111-111111111111' },
        userContext
    };
    return { calls, authorization };
}

test('review route accepts only GET and disables caching', async () => {
    const { createPlatformFinanceReviewHandler } = await modulePromise;
    let authorizationCalls = 0;
    const handler = createPlatformFinanceReviewHandler(async () => {
        authorizationCalls += 1;
        return { ok: false, status: 403, code: 'DENIED', message: 'Denied.' };
    });
    const res = makeResponse();

    await handler(makeRequest('POST'), res);

    assert.equal(res.statusCode, 405);
    assert.equal(res.headers.Allow, 'GET');
    assert.equal(res.headers['Cache-Control'], 'no-store');
    assert.equal(authorizationCalls, 0);
});

test('review route returns verified authorization failures without calling the RPC', async () => {
    const { createPlatformFinanceReviewHandler } = await modulePromise;
    const handler = createPlatformFinanceReviewHandler(async () => ({
        ok: false,
        status: 403,
        code: 'PLATFORM_FINANCE_FORBIDDEN',
        message: 'Platform Super Admin access is required.'
    }));
    const res = makeResponse();

    await handler(makeRequest(), res);

    assert.equal(res.statusCode, 403);
    assert.equal(res.payload.success, false);
    assert.equal(res.payload.code, 'PLATFORM_FINANCE_FORBIDDEN');
});

test('review route calls only the read-only user-context RPC and returns its snapshot', async () => {
    const { createPlatformFinanceReviewHandler } = await modulePromise;
    const { calls, authorization } = authorizedContext();
    const handler = createPlatformFinanceReviewHandler(async () => authorization);
    const res = makeResponse();

    await handler(makeRequest(), res);

    assert.equal(res.statusCode, 200);
    assert.equal(res.payload.success, true);
    assert.deepEqual(res.payload.review, reviewSnapshot());
    assert.equal(calls.count, 1);
    assert.equal(calls.name, 'platform_finance_get_setup_review');
    assert.equal(calls.args, undefined);
});

test('review route never accepts request-body readiness or posting fields', async () => {
    const { createPlatformFinanceReviewHandler } = await modulePromise;
    const { calls, authorization } = authorizedContext();
    const handler = createPlatformFinanceReviewHandler(async () => authorization);
    const res = makeResponse();

    await handler({
        method: 'GET',
        body: {
            setup_status: 'ready',
            posting_enabled: true,
            user_id: 'ffffffff-ffff-4fff-8fff-ffffffffffff'
        }
    }, res);

    assert.equal(res.statusCode, 200);
    assert.equal(calls.name, 'platform_finance_get_setup_review');
    assert.deepEqual(calls.args, undefined);
    assert.equal(res.payload.review.setup.posting_enabled, false);
});

test('review RPC failures are masked and do not leak private database diagnostics', async () => {
    const { createPlatformFinanceReviewHandler } = await modulePromise;
    const { authorization } = authorizedContext({
        data: null,
        error: {
            code: '42501',
            message: 'private table access diagnostic with sensitive details'
        }
    });
    const handler = createPlatformFinanceReviewHandler(async () => authorization);
    const res = makeResponse();

    await handler(makeRequest(), res);

    assert.equal(res.statusCode, 503);
    assert.doesNotMatch(JSON.stringify(res.payload), /sensitive details|private table access diagnostic/);
});

test('review route rejects malformed RPC payloads and handles transport failures', async () => {
    const { createPlatformFinanceReviewHandler } = await modulePromise;
    for (const rpcResult of [
        { data: null, error: null },
        { data: [], error: null }
    ]) {
        const { authorization } = authorizedContext(rpcResult);
        const handler = createPlatformFinanceReviewHandler(async () => authorization);
        const res = makeResponse();
        await handler(makeRequest(), res);
        assert.equal(res.statusCode, 503);
    }

    const handler = createPlatformFinanceReviewHandler(async () => {
        throw new Error('simulated auth transport failure');
    });
    const res = makeResponse();
    await handler(makeRequest(), res);
    assert.equal(res.statusCode, 503);
});
