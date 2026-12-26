function requestBodyError(message, statusCode = 413) {
    const error = new Error(message);
    error.statusCode = statusCode;
    error.code = 'REFUND_REQUEST_TOO_LARGE';
    return error;
}

function parseRefundJsonBody(value) {
    try {
        const parsed = JSON.parse(Buffer.from(value).toString('utf8'));
        return parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : null;
    } catch {
        return null;
    }
}

/**
 * Read bounded JSON for the shared Vercel API function, whose body parser is
 * disabled so the same route can accept raw evidence-file uploads.
 */
export async function readRefundRequestBody(req, maxBytes = 64 * 1024) {
    const contentLength = Number(req?.headers?.['content-length']);
    if (Number.isFinite(contentLength) && contentLength > maxBytes) {
        throw requestBodyError('The refund request body is too large.');
    }

    const body = req?.body;
    if (body && typeof body === 'object' && !Buffer.isBuffer(body) && !ArrayBuffer.isView(body) && !Array.isArray(body)) {
        let serialized;
        try {
            serialized = JSON.stringify(body);
        } catch {
            return null;
        }
        if (Buffer.byteLength(serialized || '', 'utf8') > maxBytes) {
            throw requestBodyError('The refund request body is too large.');
        }
        return body;
    }
    if (Buffer.isBuffer(body) || ArrayBuffer.isView(body)) {
        const bytes = Buffer.from(body);
        if (bytes.length > maxBytes) throw requestBodyError('The refund request body is too large.');
        return parseRefundJsonBody(bytes);
    }
    if (typeof body === 'string') {
        const bytes = Buffer.from(body, 'utf8');
        if (bytes.length > maxBytes) throw requestBodyError('The refund request body is too large.');
        return parseRefundJsonBody(bytes);
    }

    if (typeof req?.[Symbol.asyncIterator] !== 'function') return null;

    const chunks = [];
    let total = 0;
    for await (const chunk of req) {
        const bytes = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
        total += bytes.length;
        if (total > maxBytes) throw requestBodyError('The refund request body is too large.');
        chunks.push(bytes);
    }
    return parseRefundJsonBody(Buffer.concat(chunks, total));
}
