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

function makeRequest(body = {}, method = 'POST') {
    return { method, body };
}

function authorizedContext(rpcResult = { data: { decision_applied: true }, error: null }) {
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

const setupApprovalId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const validDecision = {
    action: 'approve',
    setup_approval_id: setupApprovalId,
    decision_reason: 'Reviewed the submitted setup values and supporting evidence.'
};

const validSubmission = {
    legal_entity_name: 'BelieversMeet Platform Services Ltd',
    timezone_name: 'Africa/Kampala',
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

    await handler(makeRequest({}, 'GET'), res);

    assert.equal(res.statusCode, 405);
    assert.equal(res.headers.Allow, 'POST');
    assert.equal(res.headers['Cache-Control'], 'no-store');
    assert.equal(authorizationCalls, 0);
});

test('approval action calls only the typed approve RPC and ignores caller-supplied identity or readiness fields', async () => {
    const { createPlatformFinanceSettingsHandler } = await modulePromise;
    const { calls, authorization } = authorizedContext({
        data: { setup_approval_id: setupApprovalId, approval_status: 'approved', posting_enabled: false },
        error: null
    });
    const handler = createPlatformFinanceSettingsHandler(async () => authorization);
    const res = makeResponse();

    await handler(makeRequest({
        ...validDecision,
        user_id: 'ffffffff-ffff-4fff-8fff-ffffffffffff',
        role: 'super_admin',
        approved_by: 'ffffffff-ffff-4fff-8fff-ffffffffffff',
        setup_status: 'ready',
        posting_enabled: true
    }), res);

    assert.equal(res.statusCode, 200);
    assert.equal(res.payload.success, true);
    assert.equal(res.payload.setup_approval.approval_status, 'approved');
    assert.equal(calls.count, 1);
    assert.equal(calls.name, 'platform_finance_approve_setup');
    assert.deepEqual(calls.args, {
        p_setup_approval_id: setupApprovalId,
        p_approval_reason: validDecision.decision_reason
    });
});

test('rejection action calls only the typed reject RPC', async () => {
    const { createPlatformFinanceSettingsHandler } = await modulePromise;
    const { calls, authorization } = authorizedContext({
        data: { setup_approval_id: setupApprovalId, approval_status: 'rejected', posting_enabled: false },
        error: null
    });
    const handler = createPlatformFinanceSettingsHandler(async () => authorization);
    const res = makeResponse();

    await handler(makeRequest({
        action: 'reject',
        setup_approval_id: setupApprovalId,
        decision_reason: 'Please provide the missing legal entity evidence.'
    }), res);

    assert.equal(res.statusCode, 200);
    assert.equal(calls.name, 'platform_finance_reject_setup');
    assert.deepEqual(calls.args, {
        p_setup_approval_id: setupApprovalId,
        p_rejection_reason: 'Please provide the missing legal entity evidence.'
    });
});

test('decision actions reject malformed IDs, empty reasons, oversized reasons and unknown actions before authorization', async () => {
    const { createPlatformFinanceSettingsHandler } = await modulePromise;
    const invalidBodies = [
        { ...validDecision, setup_approval_id: 'not-a-uuid' },
        { ...validDecision, setup_approval_id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaZ' },
        { ...validDecision, decision_reason: ' ' },
        { ...validDecision, decision_reason: 'x'.repeat(501) },
        { action: 'archive', setup_approval_id: setupApprovalId, decision_reason: 'A valid reason.' },
        { action: 'approve', setup_approval_id: setupApprovalId, decision_reason: 'A valid reason.', approved_by: setupApprovalId }
    ];

    for (const body of invalidBodies) {
        let authorizationCalls = 0;
        const handler = createPlatformFinanceSettingsHandler(async () => {
            authorizationCalls += 1;
            return { ok: true, userContext: { rpc: async () => ({ data: {}, error: null }) } };
        });
        const res = makeResponse();

        await handler(makeRequest(body), res);

        assert.equal(res.statusCode, 400);
        assert.equal(authorizationCalls, 0);
    }
});

test('legacy settings body defaults to submit and calls only the typed setup RPC', async () => {
    const { createPlatformFinanceSettingsHandler } = await modulePromise;
    const { calls, authorization } = authorizedContext({
        data: {
            legal_entity_name: 'BelieversMeet Platform Services Ltd',
            timezone_name: 'Africa/Kampala',
            fiscal_year_start_month: 1,
            fx_rate_max_age_days: 3,
            setup_status: 'configuration_review',
            posting_enabled: false,
            setup_approval_id: setupApprovalId,
            approval_status: 'pending',
            change_applied: true
        },
        error: null
    });
    const handler = createPlatformFinanceSettingsHandler(async () => authorization);
    const res = makeResponse();

    await handler(makeRequest(validSubmission), res);

    assert.equal(res.statusCode, 200);
    assert.equal(res.payload.success, true);
    assert.equal(res.payload.setup.approval_status, 'pending');
    assert.equal(calls.name, 'platform_finance_update_setup');
    assert.deepEqual(calls.args, {
        p_legal_entity_name: validSubmission.legal_entity_name,
        p_timezone_name: validSubmission.timezone_name,
        p_fiscal_year_start_month: 1,
        p_fx_rate_max_age_days: 3,
        p_change_reason: validSubmission.change_reason
    });
});

test('submission rejects malformed typed values before authorization', async () => {
    const { createPlatformFinanceSettingsHandler } = await modulePromise;
    const invalidBodies = [
        null,
        [],
        { ...validSubmission, legal_entity_name: '' },
        { ...validSubmission, legal_entity_name: 'x'.repeat(201) },
        { ...validSubmission, timezone_name: '' },
        { ...validSubmission, fiscal_year_start_month: 13 },
        { ...validSubmission, fiscal_year_start_month: '1' },
        { ...validSubmission, fx_rate_max_age_days: -1 },
        { ...validSubmission, fx_rate_max_age_days: 366 },
        { ...validSubmission, fx_rate_max_age_days: '3' },
        { ...validSubmission, change_reason: ' ' },
        { ...validSubmission, change_reason: 'x'.repeat(501) }
    ];

    for (const body of invalidBodies) {
        let authorizationCalls = 0;
        const handler = createPlatformFinanceSettingsHandler(async () => {
            authorizationCalls += 1;
            return { ok: true, userContext: { rpc: async () => ({ data: {}, error: null }) } };
        });
        const res = makeResponse();

        await handler(makeRequest(body), res);

        assert.equal(res.statusCode, 400);
        assert.equal(authorizationCalls, 0);
    }
});

test('authorization failures do not call any setup RPC', async () => {
    const { createPlatformFinanceSettingsHandler } = await modulePromise;
    const handler = createPlatformFinanceSettingsHandler(async () => ({
        ok: false,
        status: 403,
        code: 'PLATFORM_FINANCE_FORBIDDEN',
        message: 'Platform Super Admin access is required.'
    }));
    for (const body of [validDecision, { ...validDecision, action: 'reject' }, validSubmission]) {
        const res = makeResponse();
        await handler(makeRequest(body), res);
        assert.equal(res.statusCode, 403);
        assert.equal(res.payload.success, false);
    }
});

test('decision RPC errors are mapped without leaking private database diagnostics', async () => {
    const { createPlatformFinanceSettingsHandler } = await modulePromise;
    const { authorization } = authorizedContext({
        data: null,
        error: { code: 'P0001', message: 'private self-approval diagnostic' }
    });
    const handler = createPlatformFinanceSettingsHandler(async () => authorization);
    const res = makeResponse();

    await handler(makeRequest(validDecision), res);

    assert.equal(res.statusCode, 409);
    assert.doesNotMatch(JSON.stringify(res.payload), /private self-approval diagnostic/);
});

test('transport exceptions fail closed with no private details', async () => {
    const { createPlatformFinanceSettingsHandler } = await modulePromise;
    const handler = createPlatformFinanceSettingsHandler(async () => ({
        ok: true,
        userContext: {
            rpc: async () => { throw new Error('private transport diagnostic'); }
        }
    }));
    const res = makeResponse();

    await handler(makeRequest(validDecision), res);

    assert.equal(res.statusCode, 503);
    assert.doesNotMatch(JSON.stringify(res.payload), /private transport diagnostic/);
});
