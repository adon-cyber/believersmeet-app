import test from 'node:test';
import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import {
    EVIDENCE_BUCKET_ID,
    EVIDENCE_MIME_TYPES,
    MAX_EVIDENCE_FILE_BYTES,
    buildEvidenceObjectKey,
    getBearerToken,
    inspectEvidenceBytes,
    isUuid,
    parseEvidenceJson,
    readRequestBytes
} from '../lib/event-ticket-refund-evidence.js';

const requestId = '60000000-0000-4000-8000-000000000001';
const objectId = '80000000-0000-4000-8000-000000000001';

test('private refund evidence configuration is narrow and bounded', () => {
    assert.equal(EVIDENCE_BUCKET_ID, 'event-ticket-refund-evidence');
    assert.equal(MAX_EVIDENCE_FILE_BYTES, 4 * 1024 * 1024);
    assert.deepEqual(EVIDENCE_MIME_TYPES, ['application/pdf', 'image/jpeg', 'image/png']);
});

test('PDF, PNG and JPEG bytes are classified by their actual signatures and hashed', () => {
    const pdf = Buffer.from('%PDF-1.7\n1 0 obj\n<< /Type /Catalog >>\nendobj\n%%EOF\n');
    const png = Buffer.from([0x89,0x50,0x4e,0x47,0x0d,0x0a,0x1a,0x0a,0x00]);
    const jpeg = Buffer.from([0xff,0xd8,0xff,0xd9]);

    for (const [bytes, contentType, extension] of [
        [pdf, 'application/pdf', 'pdf'],
        [png, 'image/png', 'png'],
        [jpeg, 'image/jpeg', 'jpg']
    ]) {
        const result = inspectEvidenceBytes(bytes);
        assert.equal(result.contentType, contentType);
        assert.equal(result.extension, extension);
        assert.equal(result.sizeBytes, bytes.length);
        assert.equal(result.sha256, createHash('sha256').update(bytes).digest('hex'));
        assert.equal(result.bytes, bytes);
    }
});

test('unsupported or empty evidence bytes are rejected', () => {
    for (const value of [
        Buffer.alloc(0),
        Buffer.from('<svg xmlns="http://www.w3.org/2000/svg"></svg>'),
        Buffer.from('<html>not a PDF</html>'),
        Buffer.from('random binary')
    ]) {
        assert.throws(() => inspectEvidenceBytes(value), /evidence file|Only genuine/i);
    }
});

test('evidence byte inspection enforces the maximum file size', () => {
    const oversized = Buffer.concat([
        Buffer.from('%PDF-1.7\n'),
        Buffer.alloc(MAX_EVIDENCE_FILE_BYTES)
    ]);
    assert.throws(
        () => inspectEvidenceBytes(oversized),
        error => error.statusCode === 413 && error.code === 'EVIDENCE_TOO_LARGE'
    );
});

test('request bytes are bounded for buffered and streamed bodies', async () => {
    const body = Buffer.from('%PDF-1.7\nexample');
    assert.deepEqual(await readRequestBytes({ headers: {}, body }), body);

    async function* chunks() {
        yield body.subarray(0, 4);
        yield body.subarray(4);
    }
    const stream = chunks();
    stream.headers = {};
    assert.deepEqual(await readRequestBytes(stream), body);

    await assert.rejects(
        readRequestBytes({
            headers: {},
            async *[Symbol.asyncIterator]() {
                yield Buffer.alloc(MAX_EVIDENCE_FILE_BYTES);
                yield Buffer.from([1]);
            }
        }),
        error => error.statusCode === 413 && error.code === 'EVIDENCE_TOO_LARGE'
    );

    await assert.rejects(
        readRequestBytes({ headers: { 'content-length': String(MAX_EVIDENCE_FILE_BYTES + 1) }, body }),
        error => error.statusCode === 413 && error.code === 'EVIDENCE_TOO_LARGE'
    );
});

test('object keys are generated only under their refund request namespace', () => {
    assert.equal(isUuid(requestId), true);
    assert.equal(
        buildEvidenceObjectKey(requestId, objectId, 'pdf'),
        'refunds/' + requestId + '/' + objectId + '.pdf'
    );
    assert.throws(() => buildEvidenceObjectKey('../other', objectId, 'pdf'));
    assert.throws(() => buildEvidenceObjectKey(requestId, objectId, 'svg'));
});

test('JSON and bearer token parsing are strict', () => {
    assert.deepEqual(parseEvidenceJson(Buffer.from('{"evidence_id":"e1"}')), { evidence_id: 'e1' });
    assert.equal(parseEvidenceJson(Buffer.from('[]')), null);
    assert.equal(parseEvidenceJson(Buffer.from('not json')), null);
    assert.equal(getBearerToken({ headers: { authorization: 'Bearer abc.def.ghi' } }), 'abc.def.ghi');
    assert.throws(() => getBearerToken({ headers: { authorization: 'Basic abc' } }), /Invalid authorization/);
    assert.equal(getBearerToken({ headers: {} }), null);
});

test('Preview evidence API uploads privately and re-hashes the stored bytes before recording', () => {
    const api = readFileSync(new URL('../lib/event-ticket-refund-evidence-api.js', import.meta.url), 'utf8');
    const router = readFileSync(new URL('../api/pesapal-event-ticket-capabilities.js', import.meta.url), 'utf8');
    const vercel = JSON.parse(readFileSync(new URL('../vercel.json', import.meta.url), 'utf8'));
    assert.match(api, /VERCEL_ENV[^\n]*preview/);
    assert.match(api, /EVENT_TICKET_EVIDENCE_STORAGE_ENABLED/);
    assert.match(router, /bodyParser:\s*false/);
    assert.match(router, /__mode/);
    assert.match(router, /refundEvidenceHandler\(req, res\)/);
    assert.ok(vercel.rewrites.some(rule => rule.source === '/api/event-ticket-refund-evidence' && rule.destination === '/api/pesapal-event-ticket-capabilities?__mode=refund-evidence'));
    assert.match(api, /getBucket\(EVIDENCE_BUCKET_ID\)/);
    assert.match(api, /bucket\.public !== false/);
    assert.match(api, /Number\(bucket\.file_size_limit\) !== MAX_EVIDENCE_FILE_BYTES/);
    assert.doesNotMatch(api, /createBucket\(/);
    assert.match(api, /upsert:\s*false/);
    assert.match(api, /\.download\(objectKey\)/);
    assert.match(api, /inspectEvidenceBytes\(Buffer\.from\(await data\.arrayBuffer\(\)\)\)/);
    assert.match(api, /event_ticket_refund_attest_settlement_evidence_file/);
    assert.match(api, /event_ticket_refund_record_settlement_evidence/);
    assert.match(api, /event_ticket_refund_get_settlement_evidence_storage_metadata/);
    assert.match(api, /event_ticket_refund_verify_settlement_evidence/);
    assert.doesNotMatch(api, /createSignedUrl|getPublicUrl|createSignedUploadUrl/);
    assert.doesNotMatch(api, /p_evidence_sha256\s*:\s*req\./);
    assert.match(api, /isRefundSubmitEnabled\(process\.env\)/);
    assert.match(api, /EVENT_TICKET_EVIDENCE_STORAGE_ENABLED/);
    assert.match(api, /EVIDENCE_BUCKET_UNAVAILABLE/);
});
