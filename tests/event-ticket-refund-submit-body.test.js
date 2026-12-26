import test from 'node:test';
import assert from 'node:assert/strict';

import { readRefundRequestBody } from '../lib/event-ticket-refund-request-body.js';

async function* chunks(...values) {
    for (const value of values) yield Buffer.from(value);
}

test('refund-submit parser handles already parsed JSON, Buffer and raw UTF-8 string bodies', async () => {
    const object = { refund_request_id: '60000000-0000-4000-8000-000000000001' };
    assert.deepEqual(await readRefundRequestBody({ body: object }), object);
    assert.deepEqual(await readRefundRequestBody({ body: Buffer.from(JSON.stringify(object)) }), object);
    assert.deepEqual(await readRefundRequestBody({ body: JSON.stringify(object) }), object);
});

test('refund-submit parser enforces the same byte limit on pre-parsed objects', async () => {
    const body = { refund_request_id: 'x'.repeat(20) };
    await assert.rejects(
        readRefundRequestBody({ body }, 10),
        { code: 'REFUND_REQUEST_TOO_LARGE', statusCode: 413 }
    );
});

test('refund-submit parser reads the streamed request used by the shared Vercel handler', async () => {
    const json = JSON.stringify({ refund_request_id: '60000000-0000-4000-8000-000000000001' });
    assert.deepEqual(
        await readRefundRequestBody(chunks(json.slice(0, 12), json.slice(12))),
        { refund_request_id: '60000000-0000-4000-8000-000000000001' }
    );
});

test('refund-submit parser rejects oversized declared and streamed bodies', async () => {
    await assert.rejects(
        readRefundRequestBody({ headers: { 'content-length': '100' }, body: '{}' }, 10),
        { code: 'REFUND_REQUEST_TOO_LARGE', statusCode: 413 }
    );
    await assert.rejects(
        readRefundRequestBody(chunks('123456', '7890'), 8),
        { code: 'REFUND_REQUEST_TOO_LARGE', statusCode: 413 }
    );
});

test('refund-submit parser rejects malformed or non-object JSON', async () => {
    assert.equal(await readRefundRequestBody({ body: '{invalid' }), null);
    assert.equal(await readRefundRequestBody({ body: '[]' }), null);
    assert.equal(await readRefundRequestBody({ body: 'null' }), null);
    assert.equal(await readRefundRequestBody({ body: '' }), null);
});
