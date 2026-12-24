import { randomUUID } from 'node:crypto';
import {
    EVIDENCE_BUCKET_ID,
    EVIDENCE_MIME_TYPES,
    MAX_EVIDENCE_FILE_BYTES,
    buildEvidenceObjectKey,
    evidenceError,
    getBearerToken,
    inspectEvidenceBytes,
    isUuid,
    parseEvidenceJson,
    readRequestBytes
} from '../lib/event-ticket-refund-evidence.js';
import {
    getSupabaseAdmin,
    getSupabaseUserContext
} from '../lib/supabase-admin.js';

const EVIDENCE_FEATURE_ENABLED = process.env.EVENT_TICKET_EVIDENCE_STORAGE_ENABLED === 'true';

export const config = {
    api: { bodyParser: false },
    maxDuration: 30
};

function requirePreviewFeature() {
    if (String(process.env.VERCEL_ENV || '').trim().toLowerCase() !== 'preview') {
        throw evidenceError('Event-ticket refund evidence storage is restricted to Preview deployments.', 403, 'PREVIEW_ONLY');
    }
    if (!EVIDENCE_FEATURE_ENABLED) {
        throw evidenceError('Refund evidence storage is not enabled for this Preview deployment.', 503, 'FEATURE_DISABLED');
    }
}

function headerValue(req, name) {
    const value = req.headers?.[name];
    return typeof value === 'string' ? value.trim() : '';
}

function requireSettlementMetadata(req) {
    const refundRequestId = headerValue(req, 'x-refund-request-id');
    const evidenceType = headerValue(req, 'x-evidence-type');
    const evidenceReference = headerValue(req, 'x-evidence-reference');
    const settlementAmount = headerValue(req, 'x-settlement-amount');
    const settlementCurrency = headerValue(req, 'x-settlement-currency').toUpperCase();

    if (!isUuid(refundRequestId)) throw evidenceError('A valid refund request ID is required.');
    if (!['merchant_portal', 'provider_notification', 'settlement_statement'].includes(evidenceType)) {
        throw evidenceError('A supported evidence type is required.');
    }
    if (evidenceReference.length < 1 || evidenceReference.length > 200) {
        throw evidenceError('An evidence reference between 1 and 200 characters is required.');
    }
    if (!/^(?:0|[1-9][0-9]*)(?:\.[0-9]{1,4})?$/.test(settlementAmount)) {
        throw evidenceError('A valid settlement amount with at most four decimal places is required.');
    }
    if (!/^[A-Z]{3}$/.test(settlementCurrency)) {
        throw evidenceError('A valid ISO currency code is required.');
    }

    return {
        refundRequestId,
        evidenceType,
        evidenceReference,
        settlementAmount,
        settlementCurrency
    };
}

async function authenticateRequest(req) {
    const accessToken = getBearerToken(req);
    if (!accessToken) throw evidenceError('Sign in with an authorized church account.', 401, 'AUTH_REQUIRED');

    const admin = getSupabaseAdmin();
    const { data, error } = await admin.auth.getUser(accessToken);
    if (error || !data?.user) throw evidenceError('Your sign-in session has expired. Sign in again.', 401, 'AUTH_INVALID');

    return {
        admin,
        userContext: getSupabaseUserContext(accessToken),
        actorUserId: data.user.id
    };
}

function isBucketMissing(error) {
    const status = String(error?.statusCode || error?.status || '');
    return status === '404' || /bucket.*not found|not found.*bucket/i.test(String(error?.message || ''));
}

async function ensurePrivateEvidenceBucket(admin) {
    let { data: bucket, error } = await admin.storage.getBucket(EVIDENCE_BUCKET_ID);

    if (error && isBucketMissing(error)) {
        const created = await admin.storage.createBucket(EVIDENCE_BUCKET_ID, {
            public: false,
            fileSizeLimit: MAX_EVIDENCE_FILE_BYTES,
            allowedMimeTypes: EVIDENCE_MIME_TYPES
        });
        if (created.error && !/already exists/i.test(String(created.error.message || ''))) {
            throw new Error('Private evidence storage bucket could not be provisioned.');
        }
        ({ data: bucket, error } = await admin.storage.getBucket(EVIDENCE_BUCKET_ID));
    }

    if (error || !bucket) throw new Error('Private evidence storage bucket is unavailable.');

    const configuredMimeTypes = Array.isArray(bucket.allowed_mime_types)
        ? [...bucket.allowed_mime_types].sort()
        : [];
    const expectedMimeTypes = [...EVIDENCE_MIME_TYPES].sort();

    if (
        bucket.public !== false
        || Number(bucket.file_size_limit) !== MAX_EVIDENCE_FILE_BYTES
        || configuredMimeTypes.length !== expectedMimeTypes.length
        || configuredMimeTypes.some((mime, index) => mime !== expectedMimeTypes[index])
    ) {
        throw new Error('Evidence storage bucket configuration is not private or does not match the required file restrictions.');
    }
}

async function readStoredEvidence(admin, objectKey, expected) {
    const { data, error } = await admin.storage
        .from(EVIDENCE_BUCKET_ID)
        .download(objectKey);
    if (error || !data || typeof data.arrayBuffer !== 'function') {
        throw new Error('The retained evidence file could not be downloaded for server-side verification.');
    }

    const inspected = inspectEvidenceBytes(Buffer.from(await data.arrayBuffer()));
    if (
        inspected.sha256 !== expected.sha256
        || inspected.sizeBytes !== Number(expected.sizeBytes)
        || inspected.contentType !== expected.contentType
    ) {
        throw evidenceError('The stored evidence bytes do not match the recorded content hash, size and type.', 409, 'EVIDENCE_INTEGRITY_MISMATCH');
    }
    return inspected;
}

async function createServerAttestation(admin, input) {
    const { data, error } = await admin.rpc('event_ticket_refund_attest_settlement_evidence_file', {
        p_refund_request_id: input.refundRequestId,
        p_evidence_id: input.evidenceId || null,
        p_actor_user_id: input.actorUserId,
        p_storage_object_key: input.objectKey,
        p_evidence_sha256: input.sha256,
        p_storage_content_type: input.contentType,
        p_storage_size_bytes: input.sizeBytes
    });
    if (error || !isUuid(data)) {
        throw new Error('The server could not create a trusted evidence-file attestation.');
    }
    return data;
}

async function recordEvidence(req, res, context) {
    const metadata = requireSettlementMetadata(req);

    const { data: permitted, error: permissionError } = await context.userContext.rpc(
        'event_ticket_refund_assert_settlement_evidence_record_permission',
        { p_refund_request_id: metadata.refundRequestId }
    );
    if (permissionError || permitted !== true) {
        throw evidenceError('This account is not authorized to record evidence for this refund request.', 403, 'EVIDENCE_RECORD_FORBIDDEN');
    }

    const bytes = await readRequestBytes(req, MAX_EVIDENCE_FILE_BYTES);
    const uploaded = inspectEvidenceBytes(bytes);
    await ensurePrivateEvidenceBucket(context.admin);

    const objectId = randomUUID();
    const objectKey = buildEvidenceObjectKey(metadata.refundRequestId, objectId, uploaded.extension);

    const { error: uploadError } = await context.admin.storage
        .from(EVIDENCE_BUCKET_ID)
        .upload(objectKey, uploaded.bytes, {
            contentType: uploaded.contentType,
            cacheControl: '0',
            upsert: false
        });

    if (uploadError) throw new Error('The evidence file could not be saved to private storage.');

    let persisted = false;
    try {
        const stored = await readStoredEvidence(context.admin, objectKey, {
            sha256: uploaded.sha256,
            sizeBytes: uploaded.sizeBytes,
            contentType: uploaded.contentType
        });

        const attestationId = await createServerAttestation(context.admin, {
            refundRequestId: metadata.refundRequestId,
            actorUserId: context.actorUserId,
            objectKey,
            sha256: stored.sha256,
            contentType: stored.contentType,
            sizeBytes: stored.sizeBytes
        });

        const { data: evidenceId, error } = await context.userContext.rpc(
            'event_ticket_refund_record_settlement_evidence',
            {
                p_refund_request_id: metadata.refundRequestId,
                p_evidence_type: metadata.evidenceType,
                p_evidence_reference: metadata.evidenceReference,
                p_upload_attestation_id: attestationId,
                p_settlement_amount: metadata.settlementAmount,
                p_settlement_currency: metadata.settlementCurrency
            }
        );
        if (error || !isUuid(evidenceId)) {
            throw evidenceError(
                'The file was stored, but the authorized evidence record could not be completed. Contact Finance; do not upload it repeatedly.',
                409,
                'EVIDENCE_RECORD_REJECTED'
            );
        }

        persisted = true;
        return res.status(201).json({
            success: true,
            evidence_id: evidenceId,
            storage_status: 'private',
            verification_required: true
        });
    } finally {
        if (!persisted) {
            const { error: cleanupError } = await context.admin.storage
                .from(EVIDENCE_BUCKET_ID)
                .remove([objectKey]);
            if (cleanupError) {
                console.error('[event-ticket-refund-evidence] orphan cleanup failed:', {
                    objectSuffix: objectId.slice(-8),
                    message: cleanupError.message
                });
            }
        }
    }
}

async function verifyEvidence(req, res, context) {
    const bytes = await readRequestBytes(req, 64 * 1024);
    const body = parseEvidenceJson(bytes);
    if (!body) throw evidenceError('A valid JSON verification request is required.');

    const evidenceId = String(body.evidence_id || '').trim();
    const verificationReason = String(body.verification_reason || '').trim();
    if (!isUuid(evidenceId)) throw evidenceError('A valid settlement evidence ID is required.');
    if (verificationReason.length < 10 || verificationReason.length > 1000) {
        throw evidenceError('A verification reason between 10 and 1000 characters is required.');
    }

    const { data: metadata, error: metadataError } = await context.userContext.rpc(
        'event_ticket_refund_get_settlement_evidence_storage_metadata',
        { p_evidence_id: evidenceId }
    );
    if (metadataError || !metadata || metadata.bucket_id !== EVIDENCE_BUCKET_ID) {
        throw evidenceError('The evidence is not available for independent verification.', 404, 'EVIDENCE_NOT_FOUND');
    }
    if (
        typeof metadata.storage_object_key !== 'string'
        || !metadata.storage_object_key.startsWith('refunds/')
        || !/^[0-9a-f]{64}$/.test(metadata.evidence_sha256 || '')
        || !EVIDENCE_MIME_TYPES.includes(metadata.storage_content_type)
        || !Number.isSafeInteger(Number(metadata.storage_size_bytes))
    ) {
        throw new Error('The stored evidence metadata is incomplete or invalid.');
    }

    await ensurePrivateEvidenceBucket(context.admin);
    const inspected = await readStoredEvidence(context.admin, metadata.storage_object_key, {
        sha256: metadata.evidence_sha256,
        sizeBytes: metadata.storage_size_bytes,
        contentType: metadata.storage_content_type
    });

    const attestationId = await createServerAttestation(context.admin, {
        refundRequestId: metadata.refund_request_id,
        evidenceId,
        actorUserId: context.actorUserId,
        objectKey: metadata.storage_object_key,
        sha256: inspected.sha256,
        contentType: inspected.contentType,
        sizeBytes: inspected.sizeBytes
    });

    const { data: verificationId, error } = await context.userContext.rpc(
        'event_ticket_refund_verify_settlement_evidence',
        {
            p_evidence_id: evidenceId,
            p_verification_reason: verificationReason,
            p_hash_attestation_id: attestationId
        }
    );
    if (error || !isUuid(verificationId)) {
        throw evidenceError(
            'The file passed server-side integrity checks, but the independent verification record could not be completed.',
            409,
            'EVIDENCE_VERIFICATION_REJECTED'
        );
    }

    return res.status(201).json({
        success: true,
        evidence_id: evidenceId,
        verification_id: verificationId,
        content_integrity: 'verified'
    });
}

export default async function handler(req, res) {
    res.setHeader('Cache-Control', 'no-store');
    res.setHeader('X-Content-Type-Options', 'nosniff');

    if (req.method !== 'POST') {
        res.setHeader('Allow', 'POST');
        return res.status(405).json({ success: false, error: 'Method not allowed.' });
    }

    let stage = 'request_validation';
    try {
        requirePreviewFeature();
        stage = 'authentication';
        const context = await authenticateRequest(req);

        const contentType = String(req.headers?.['content-type'] || '').split(';')[0].trim().toLowerCase();
        if (contentType === 'application/json') {
            stage = 'verification';
            return await verifyEvidence(req, res, context);
        }

        stage = 'recording';
        return await recordEvidence(req, res, context);
    } catch (error) {
        const statusCode = Number.isInteger(error?.statusCode) ? error.statusCode : 500;
        console.error('[event-ticket-refund-evidence] request failed:', {
            stage,
            code: error?.code || 'EVIDENCE_REQUEST_FAILED',
            message: String(error?.message || 'Unknown error').slice(0, 300)
        });
        return res.status(statusCode).json({
            success: false,
            error: statusCode >= 500
                ? 'Refund evidence could not be processed. Contact BelieversMeet support; do not submit another payment or repeat the upload.'
                : error.message
        });
    }
}
