import { createHash } from 'node:crypto';

export const MAX_EVIDENCE_FILE_BYTES = 4 * 1024 * 1024;
export const EVIDENCE_BUCKET_ID = 'event-ticket-refund-evidence';
export const EVIDENCE_MIME_TYPES = Object.freeze([
    'application/pdf',
    'image/jpeg',
    'image/png'
]);

export function evidenceError(message, statusCode = 400, code = 'INVALID_EVIDENCE') {
    const error = new Error(message);
    error.statusCode = statusCode;
    error.code = code;
    return error;
}

export function isUuid(value) {
    return typeof value === 'string'
        && /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value);
}

export async function readRequestBytes(req, maxBytes = MAX_EVIDENCE_FILE_BYTES) {
    const declaredLength = Number(req?.headers?.['content-length']);
    if (Number.isFinite(declaredLength) && declaredLength > maxBytes) {
        throw evidenceError('The evidence file is larger than the 4 MiB limit.', 413, 'EVIDENCE_TOO_LARGE');
    }

    if (Buffer.isBuffer(req?.body) || req?.body instanceof Uint8Array) {
        const bytes = Buffer.from(req.body);
        if (bytes.length > maxBytes) {
            throw evidenceError('The evidence file is larger than the 4 MiB limit.', 413, 'EVIDENCE_TOO_LARGE');
        }
        return bytes;
    }

    if (typeof req?.body === 'string') {
        const bytes = Buffer.from(req.body, 'utf8');
        if (bytes.length > maxBytes) {
            throw evidenceError('The evidence request is larger than the allowed limit.', 413, 'EVIDENCE_TOO_LARGE');
        }
        return bytes;
    }

    if (typeof req?.[Symbol.asyncIterator] !== 'function') {
        throw evidenceError('A raw evidence request body is required.');
    }

    const chunks = [];
    let total = 0;
    for await (const chunk of req) {
        const bytes = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
        total += bytes.length;
        if (total > maxBytes) {
            throw evidenceError('The evidence file is larger than the 4 MiB limit.', 413, 'EVIDENCE_TOO_LARGE');
        }
        chunks.push(bytes);
    }
    return Buffer.concat(chunks, total);
}

export function inspectEvidenceBytes(value) {
    const bytes = Buffer.isBuffer(value) ? value : Buffer.from(value || []);
    if (!bytes.length) throw evidenceError('The evidence file is empty.');
    if (bytes.length > MAX_EVIDENCE_FILE_BYTES) {
        throw evidenceError('The evidence file is larger than the 4 MiB limit.', 413, 'EVIDENCE_TOO_LARGE');
    }

    let contentType;
    let extension;
    if (bytes.length >= 5 && bytes.subarray(0, 5).toString('ascii') === '%PDF-') {
        contentType = 'application/pdf';
        extension = 'pdf';
    } else if (
        bytes.length >= 8
        && bytes.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))
    ) {
        contentType = 'image/png';
        extension = 'png';
    } else if (
        bytes.length >= 3
        && bytes[0] === 0xff
        && bytes[1] === 0xd8
        && bytes[2] === 0xff
    ) {
        contentType = 'image/jpeg';
        extension = 'jpg';
    } else {
        throw evidenceError('Only genuine PDF, JPEG and PNG evidence files are accepted.');
    }

    return {
        bytes,
        contentType,
        extension,
        sizeBytes: bytes.length,
        sha256: createHash('sha256').update(bytes).digest('hex')
    };
}

export function buildEvidenceObjectKey(refundRequestId, objectId, extension) {
    if (!isUuid(refundRequestId) || !isUuid(objectId) || !['pdf', 'jpg', 'png'].includes(extension)) {
        throw evidenceError('A valid refund request and server-generated object ID are required.');
    }
    return 'refunds/' + refundRequestId + '/' + objectId + '.' + extension;
}

export function parseEvidenceJson(bytes) {
    try {
        const value = JSON.parse(Buffer.from(bytes).toString('utf8'));
        if (!value || typeof value !== 'object' || Array.isArray(value)) return null;
        return value;
    } catch {
        return null;
    }
}

export function getBearerToken(req) {
    const header = req?.headers?.authorization || req?.headers?.Authorization;
    if (!header) return null;
    const match = /^Bearer\\s+(.+)$/i.exec(String(header).trim());
    if (!match) throw evidenceError('Invalid authorization header.', 401, 'INVALID_AUTHORIZATION');
    return match[1].trim();
}
