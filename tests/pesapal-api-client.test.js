import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';

import {
    fetchPesapalJsonWithTimeout,
    getPesapalApiBaseUrl,
    requirePesapalSuccess
} from '../lib/pesapal-api-client.js';
import { getSubscriptionCallbackUrl, getSubscriptionIpnUrl } from '../lib/pesapal-platform.js';

test('Pesapal API base URL selects the official Sandbox endpoint', () => {
    assert.equal(
        getPesapalApiBaseUrl('sandbox'),
        'https://cybqa.pesapal.com/pesapalv3'
    );
    assert.equal(
        getPesapalApiBaseUrl(' SANDBOX '),
        'https://cybqa.pesapal.com/pesapalv3'
    );
});

test('Pesapal API base URL selects the official Live endpoint', () => {
    assert.equal(
        getPesapalApiBaseUrl('live'),
        'https://pay.pesapal.com/v3'
    );
});

test('Pesapal API base URL fails closed for an unsupported environment', () => {
    assert.throws(
        () => getPesapalApiBaseUrl('production'),
        /either sandbox or live/
    );
    assert.throws(() => getPesapalApiBaseUrl('toString'), /either sandbox or live/);
});

test('Pesapal success-envelope validator returns the provider payload', () => {
    const payload = { status: '200', token: 'test-token' };
    assert.equal(requirePesapalSuccess({ ok: true }, payload, 'Pesapal request'), payload);
});

test('Pesapal success-envelope validator rejects HTTP and provider failures', () => {
    assert.throws(
        () => requirePesapalSuccess({ ok: false }, { status: '200' }, 'Pesapal request'),
        /Pesapal request failed/
    );
    assert.throws(
        () => requirePesapalSuccess({ ok: true }, { status: '500', message: 'Rejected' }, 'Pesapal request'),
        /Rejected/
    );
});

test('Pesapal success-envelope validator bounds provider error text', () => {
    const longMessage = 'x'.repeat(500);
    assert.throws(
        () => requirePesapalSuccess({ ok: true }, { status: '500', message: longMessage }, 'Pesapal request'),
        error => error.message.length === 200
    );
});

test('Pesapal JSON transport parses a successful response and returns its Response', async () => {
    const originalFetch = globalThis.fetch;
    const response = {
        ok: true,
        text: async () => JSON.stringify({ status: '200', result: 'accepted' })
    };
    globalThis.fetch = async () => response;
    try {
        const result = await fetchPesapalJsonWithTimeout(
            'https://example.test/provider',
            { method: 'GET' },
            'Pesapal test',
            1000
        );
        assert.equal(result.response, response);
        assert.deepEqual(result.payload, { status: '200', result: 'accepted' });
    } finally {
        globalThis.fetch = originalFetch;
    }
});

test('Pesapal JSON transport rejects unreadable provider responses', async () => {
    const originalFetch = globalThis.fetch;
    globalThis.fetch = async () => ({
        ok: true,
        text: async () => 'not-json'
    });
    try {
        await assert.rejects(
            () => fetchPesapalJsonWithTimeout(
                'https://example.test/provider',
                { method: 'GET' },
                'Pesapal test',
                1000
            ),
            /returned an unreadable response/
        );
    } finally {
        globalThis.fetch = originalFetch;
    }
});

test('Pesapal timeout remains active while the response body is read', async () => {
    const originalFetch = globalThis.fetch;
    globalThis.fetch = async (_url, options) => ({
        ok: true,
        text: () => new Promise((_resolve, reject) => {
            options.signal.addEventListener('abort', () => {
                const error = new Error('Request aborted while reading body');
                error.name = 'AbortError';
                reject(error);
            }, { once: true });
        })
    });
    try {
        await assert.rejects(
            () => fetchPesapalJsonWithTimeout(
                'https://example.test/provider',
                { method: 'GET' },
                'Pesapal body read',
                10
            ),
            error => error.code === 'PESAPAL_TIMEOUT' && error.statusCode === 503
        );
    } finally {
        globalThis.fetch = originalFetch;
    }
});

test('Pesapal JSON transport rejects invalid timeout settings', async () => {
    await assert.rejects(
        () => fetchPesapalJsonWithTimeout('https://example.test/provider', {}, 'Pesapal test', 0),
        /between 1 and 120000/
    );
});

test('all current Pesapal payment routes use the shared API environment resolver', async () => {
    const paymentRoutes = [
        '../api/pesapal-checkout.js',
        '../api/pesapal-verify.js',
        '../api/pesapal-ipn.js',
        '../api/pesapal-event-ticket-checkout.js',
        '../api/pesapal-event-ticket-verify.js',
        '../lib/pesapal-platform.js'
    ];

    for (const route of paymentRoutes) {
        const source = await readFile(new URL(route, import.meta.url), 'utf8');
        assert.match(source, /pesapal-api-client\.js/, route + ' must import the shared Pesapal client');
        assert.match(source, /getPesapalApiBaseUrl/, route + ' must use the canonical environment resolver');
        assert.doesNotMatch(
            source,
            /https:\/\/(?:pay\.pesapal\.com\/v3|cybqa\.pesapal\.com\/pesapalv3)/,
            route + ' must not define a duplicate API base URL'
        );
    }
});


test('subscription IPN URL adds only an opt-in Vercel protection bypass on Preview deployments', () => {
    const keys = [
        'VERCEL_ENV',
        'VERCEL_URL',
        'PESAPAL_SUBSCRIPTION_IPN_URL',
        'PESAPAL_PREVIEW_IPN_PROTECTION_BYPASS'
    ];
    const previous = Object.fromEntries(keys.map(key => [key, process.env[key]]));
    try {
        process.env.VERCEL_ENV = 'preview';
        process.env.VERCEL_URL = 'believersmeet-feature-test.vercel.app';
        delete process.env.PESAPAL_SUBSCRIPTION_IPN_URL;
        delete process.env.PESAPAL_PREVIEW_IPN_PROTECTION_BYPASS;

        assert.equal(
            getSubscriptionIpnUrl(),
            'https://believersmeet-feature-test.vercel.app/api/pesapal-subscription-ipn'
        );

        process.env.PESAPAL_PREVIEW_IPN_PROTECTION_BYPASS = 'A'.repeat(32);
        const url = new URL(getSubscriptionIpnUrl());
        assert.equal(url.origin, 'https://believersmeet-feature-test.vercel.app');
        assert.equal(url.pathname, '/api/pesapal-subscription-ipn');
        assert.equal(url.searchParams.get('x-vercel-protection-bypass'), 'A'.repeat(32));

        process.env.VERCEL_ENV = 'production';
        assert.throws(
            () => getSubscriptionIpnUrl(),
            /may only be used on Vercel Preview deployments/
        );

        process.env.VERCEL_ENV = 'preview';
        process.env.PESAPAL_PREVIEW_IPN_PROTECTION_BYPASS = 'not-a-valid-secret';
        assert.throws(
            () => getSubscriptionIpnUrl(),
            /protection bypass secret is not valid/
        );
    } finally {
        for (const key of keys) {
            if (previous[key] === undefined) delete process.env[key];
            else process.env[key] = previous[key];
        }
    }
});


test('subscription browser callback URL adds the same opt-in bypass on protected Preview deployments', () => {
    const keys = [
        'VERCEL_ENV',
        'VERCEL_URL',
        'PESAPAL_SUBSCRIPTION_PUBLIC_ORIGIN',
        'PESAPAL_PREVIEW_IPN_PROTECTION_BYPASS'
    ];
    const previous = Object.fromEntries(keys.map(key => [key, process.env[key]]));
    const attemptId = '11111111-1111-4111-8111-111111111111';
    try {
        process.env.VERCEL_ENV = 'preview';
        process.env.VERCEL_URL = 'believersmeet-feature-test.vercel.app';
        delete process.env.PESAPAL_SUBSCRIPTION_PUBLIC_ORIGIN;
        delete process.env.PESAPAL_PREVIEW_IPN_PROTECTION_BYPASS;

        const ordinaryCallback = new URL(getSubscriptionCallbackUrl(attemptId));
        assert.equal(ordinaryCallback.origin, 'https://believersmeet-feature-test.vercel.app');
        assert.equal(ordinaryCallback.pathname, '/payment-checkout.html');
        assert.equal(ordinaryCallback.searchParams.get('flow'), 'subscription');
        assert.equal(ordinaryCallback.searchParams.get('attempt_id'), attemptId);
        assert.equal(ordinaryCallback.searchParams.has('x-vercel-protection-bypass'), false);

        process.env.PESAPAL_PREVIEW_IPN_PROTECTION_BYPASS = 'B'.repeat(32);
        const protectedCallback = new URL(getSubscriptionCallbackUrl(attemptId));
        assert.equal(protectedCallback.searchParams.get('x-vercel-protection-bypass'), 'B'.repeat(32));

        process.env.VERCEL_ENV = 'production';
        assert.throws(
            () => getSubscriptionCallbackUrl(attemptId),
            /may only be used on Vercel Preview deployments/
        );

        process.env.VERCEL_ENV = 'preview';
        process.env.PESAPAL_PREVIEW_IPN_PROTECTION_BYPASS = 'invalid-secret';
        assert.throws(
            () => getSubscriptionCallbackUrl(attemptId),
            /protection bypass secret is not valid/
        );

        process.env.PESAPAL_PREVIEW_IPN_PROTECTION_BYPASS = 'B'.repeat(32);
        process.env.PESAPAL_SUBSCRIPTION_PUBLIC_ORIGIN = 'https://checkout.example.org';
        assert.throws(
            () => getSubscriptionCallbackUrl(attemptId),
            /only valid for a Vercel deployment hostname/
        );
    } finally {
        for (const key of keys) {
            if (previous[key] === undefined) delete process.env[key];
            else process.env[key] = previous[key];
        }
    }
});
