import {
    getSupabaseAdmin,
    getSupabaseUserContext
} from './supabase-admin.js';
import {
    fetchPesapalJsonWithTimeout,
    getPesapalApiBaseUrl
} from './pesapal-api-client.js';
import { classifyPesapalTender } from './pesapal-event-ticket-tender.js';
import {
    classifyPesapalRefundResponse,
    createRefundClaimIdempotencyKey,
    isRefundSubmitEnabled,
    sanitizePesapalMessage,
    validateRefundAmountRules
} from './event-ticket-refund-submit-policy.js';

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

function submitError(message, statusCode = 400, code = 'REFUND_SUBMIT_INVALID') {
    const error = new Error(message);
    error.statusCode = statusCode;
    error.code = code;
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

// Vercel's shared handler disables automatic body parsing so it can accept
// raw evidence uploads. Read the small JSON submit request from the stream,
// enforce a strict byte limit, and never trust a client-supplied parsed object
// as a replacement for the server-derived request context.
export async function readRefundRequestBody(req, maxBytes = 64 * 1024) {
    const contentLength = Number(req?.headers?.['content-length']);
    if (Number.isFinite(contentLength) && contentLength > maxBytes) {
        throw submitError('The refund request body is too large.', 413, 'REFUND_REQUEST_TOO_LARGE');
    }

    const body = req?.body;
    if (body && typeof body === 'object' && !Buffer.isBuffer(body) && !ArrayBuffer.isView(body) && !Array.isArray(body)) {
        return body;
    }
    if (Buffer.isBuffer(body) || ArrayBuffer.isView(body)) {
        const bytes = Buffer.from(body);
        if (bytes.length > maxBytes) {
            throw submitError('The refund request body is too large.', 413, 'REFUND_REQUEST_TOO_LARGE');
        }
        return parseRefundJsonBody(bytes);
    }
    if (typeof body === 'string') {
        const bytes = Buffer.from(body, 'utf8');
        if (bytes.length > maxBytes) {
            throw submitError('The refund request body is too large.', 413, 'REFUND_REQUEST_TOO_LARGE');
        }
        return parseRefundJsonBody(bytes);
    }

    if (typeof req?.[Symbol.asyncIterator] !== 'function') return null;

    const chunks = [];
    let total = 0;
    for await (const chunk of req) {
        const bytes = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
        total += bytes.length;
        if (total > maxBytes) {
            throw submitError('The refund request body is too large.', 413, 'REFUND_REQUEST_TOO_LARGE');
        }
        chunks.push(bytes);
    }
    return parseRefundJsonBody(Buffer.concat(chunks, total));
}

function getBearerToken(req) {
    const header = req?.headers?.authorization || req?.headers?.Authorization;
    if (!header) return null;
    const match = /^Bearer\s+(.+)$/i.exec(String(header).trim());
    return match ? match[1].trim() : null;
}

async function persistProviderOutcome(admin, input) {
    const { data, error } = await admin.rpc('event_ticket_refund_record_provider_outcome', {
        p_attempt_id: input.attemptId,
        p_outcome: input.outcome,
        p_provider_status_code: input.providerStatusCode || null,
        p_provider_reference: null,
        p_safe_message: sanitizePesapalMessage(input.safeMessage)
    });

    if (error || !data || typeof data.attempt_status !== 'string') {
        const persistError = new Error('The provider response could not be saved; Finance must reconcile the one-time attempt.');
        persistError.code = 'REFUND_PROVIDER_RESULT_PERSIST_FAILED';
        persistError.statusCode = 503;
        throw persistError;
    }
    return data;
}

function responseForOutcome(res, outcome) {
    if (outcome === 'accepted') {
        return res.status(202).json({
            success: true,
            status: 'provider_accepted',
            accepted_for_processing: true,
            message: 'Pesapal accepted the refund request. The merchant must approve it; this is not confirmation that the money has been returned.'
        });
    }

    if (outcome === 'rejected') {
        return res.status(422).json({
            success: false,
            status: 'provider_rejected',
            accepted_for_processing: false,
            message: 'Pesapal rejected the refund request. Finance must review the provider response; the system will not submit it again automatically.'
        });
    }

    return res.status(202).json({
        success: true,
        status: 'provider_outcome_unknown',
        accepted_for_processing: false,
        message: 'Pesapal did not return a reliably classifiable result. Finance must reconcile this one-time attempt; do not submit another refund request.'
    });
}

export default async function handler(req, res) {
    res.setHeader('Cache-Control', 'no-store');
    res.setHeader('X-Content-Type-Options', 'nosniff');

    if (req.method !== 'POST') {
        res.setHeader('Allow', 'POST');
        return res.status(405).json({ success: false, error: 'Method not allowed.' });
    }

    let stage = 'feature_gate';
    let refundRequestId = null;

    try {
        if (!isRefundSubmitEnabled(process.env)) {
            throw submitError(
                'Refund submission is disabled. Preview, Accounting and explicit refund-policy approval gates must all be enabled.',
                String(process.env.VERCEL_ENV || '').trim().toLowerCase() === 'preview' ? 503 : 403,
                'REFUND_SUBMIT_DISABLED'
            );
        }

        stage = 'request_validation';
        const body = await readRefundRequestBody(req);
        if (!body) throw submitError('A valid refund request body is required.');
        refundRequestId = String(body.refund_request_id || '').trim();
        if (!UUID_RE.test(refundRequestId)) throw submitError('A valid refund request ID is required.');

        const accessToken = getBearerToken(req);
        if (!accessToken) {
            throw submitError('Sign in with an authorized church Finance account.', 401, 'AUTH_REQUIRED');
        }

        stage = 'user_authentication';
        const admin = getSupabaseAdmin();
        const { data: authData, error: authError } = await admin.auth.getUser(accessToken);
        if (authError || !authData?.user?.id) {
            throw submitError('Your sign-in session has expired. Sign in again.', 401, 'AUTH_INVALID');
        }

        const userContext = getSupabaseUserContext(accessToken);
        stage = 'finance_authorization';
        const { data: context, error: contextError } = await userContext.rpc(
            'event_ticket_refund_get_submission_context',
            { p_refund_request_id: refundRequestId }
        );
        if (contextError || !context || !context.transaction_id || !context.church_id) {
            throw submitError(
                'This refund is not approved for submission by your active church Finance account.',
                403,
                'REFUND_SUBMIT_FORBIDDEN'
            );
        }

        const currencyCode = String(context.currency_code || '').trim();
        const username = String(context.username || '').trim();
        const requestReason = sanitizePesapalMessage(context.request_reason);
        if (!/^[A-Z]{3}$/.test(currencyCode)) {
            throw submitError('The original ticket currency is missing or invalid.', 409, 'REFUND_CURRENCY_INVALID');
        }
        if (!username || username.length > 80) {
            throw submitError('The verified Finance username is missing or invalid.', 409, 'REFUND_USERNAME_INVALID');
        }
        if (requestReason.length < 10) {
            throw submitError('The saved refund reason is missing or invalid.', 409, 'REFUND_REASON_INVALID');
        }

        stage = 'private_provider_evidence';
        const exponent = Number(context.currency_minor_unit_exponent);
        const { data: providerDetails, error: providerDetailsError } = await admin.rpc(
            'event_ticket_get_provider_refund_details',
            { p_transaction_id: context.transaction_id }
        );
        if (
            providerDetailsError
            || !providerDetails
            || typeof providerDetails.confirmation_code !== 'string'
            || !providerDetails.confirmation_code.trim()
            || typeof providerDetails.provider_payment_method !== 'string'
        ) {
            throw submitError(
                'The verified Pesapal confirmation and tender record is unavailable. Finance must recover the original provider evidence before submission.',
                409,
                'REFUND_PROVIDER_EVIDENCE_MISSING'
            );
        }

        const tender = classifyPesapalTender(providerDetails.provider_payment_method);
        if (tender.requiresManualReview || !tender.providerRefundAmountRule) {
            throw submitError(
                'The original Pesapal payment method is not on the verified refund allowlist. Finance must review it manually.',
                409,
                'REFUND_TENDER_REQUIRES_REVIEW'
            );
        }

        const validatedAmount = validateRefundAmountRules({
            originalAmount: context.original_amount,
            requestedAmount: context.amount,
            currencyMinorUnitExponent: exponent,
            providerRefundAmountRule: tender.providerRefundAmountRule
        });

        stage = 'merchant_credentials';
        const { data: church, error: churchError } = await admin
            .from('churches')
            .select('id,status,pesapal_consumer_key,pesapal_consumer_secret,pesapal_env')
            .eq('id', context.church_id)
            .eq('status', 'approved')
            .maybeSingle();

        if (
            churchError
            || !church
            || !String(church.pesapal_consumer_key || '').trim()
            || !String(church.pesapal_consumer_secret || '').trim()
        ) {
            throw submitError(
                'The receiving church Pesapal merchant credentials are unavailable. Contact Finance.',
                503,
                'REFUND_MERCHANT_CREDENTIALS_MISSING'
            );
        }

        // This route is Preview-only. Always use Sandbox and the receiving
        // church's own merchant keys; never switch a Preview request to Live.
        const baseUrl = getPesapalApiBaseUrl('sandbox');

        stage = 'pesapal_authentication';
        const tokenResult = await fetchPesapalJsonWithTimeout(
            baseUrl + '/api/Auth/RequestToken',
            {
                method: 'POST',
                headers: {
                    Accept: 'application/json',
                    'Content-Type': 'application/json'
                },
                body: JSON.stringify({
                    consumer_key: String(church.pesapal_consumer_key).trim(),
                    consumer_secret: String(church.pesapal_consumer_secret).trim()
                })
            },
            'Pesapal refund authentication',
            12000
        );

        const token = tokenResult.payload?.token;
        if (!tokenResult.response.ok || String(tokenResult.payload?.status) !== '200' || typeof token !== 'string' || !token.trim()) {
            throw submitError(
                'Pesapal authentication did not succeed. No refund request was submitted.',
                503,
                'PESAPAL_AUTH_FAILED'
            );
        }

        // Re-read role assignment and permission inside the service-role-only
        // claim. The user ID is from the verified auth.getUser() response.
        stage = 'provider_claim';
        const idempotencyKey = createRefundClaimIdempotencyKey(refundRequestId);
        const { data: claim, error: claimError } = await admin.rpc(
            'event_ticket_refund_claim_provider_submission',
            {
                p_refund_request_id: refundRequestId,
                p_idempotency_key: idempotencyKey,
                p_submitter_user_id: authData.user.id
            }
        );

        if (claimError || !claim || typeof claim.attempt_id !== 'string' || !UUID_RE.test(claim.attempt_id)) {
            throw submitError(
                'The refund could not acquire its one-time provider submission claim. Finance must review the current refund state.',
                409,
                'REFUND_PROVIDER_CLAIM_REJECTED'
            );
        }

        if (claim.submit_provider_again !== true) {
            return res.status(202).json({
                success: true,
                status: claim.attempt_status || 'provider_pending',
                accepted_for_processing: false,
                message: 'A provider attempt already exists for this payment. No additional Pesapal request was sent; Finance must reconcile its existing state.'
            });
        }

        stage = 'pesapal_refund_request';
        let providerResult;
        try {
            providerResult = await fetchPesapalJsonWithTimeout(
                baseUrl + '/api/Transactions/RefundRequest',
                {
                    method: 'POST',
                    headers: {
                        Accept: 'application/json',
                        'Content-Type': 'application/json',
                        Authorization: 'Bearer ' + token.trim()
                    },
                    body: JSON.stringify({
                        confirmation_code: providerDetails.confirmation_code.trim(),
                        amount: validatedAmount.amount,
                        username,
                        remarks: 'BelieversMeet event ticket refund: ' + requestReason.slice(0, 230)
                    })
                },
                'Pesapal event-ticket refund request',
                18000
            );
        } catch {
            stage = 'provider_outcome_persistence';
            await persistProviderOutcome(admin, {
                attemptId: claim.attempt_id,
                outcome: 'unknown',
                providerStatusCode: null,
                safeMessage: 'The provider request did not return a reliable response. Finance must reconcile this attempt; do not resubmit.'
            });
            return responseForOutcome(res, 'unknown');
        }

        const outcome = classifyPesapalRefundResponse(providerResult.response, providerResult.payload);
        const providerStatusCode = typeof providerResult.payload?.status === 'string'
            ? providerResult.payload.status.trim().slice(0, 20)
            : null;
        const providerMessage = sanitizePesapalMessage(
            providerResult.payload?.message || providerResult.payload?.error?.message || ''
        );

        stage = 'provider_outcome_persistence';
        await persistProviderOutcome(admin, {
            attemptId: claim.attempt_id,
            outcome,
            providerStatusCode,
            safeMessage: providerMessage
        });

        return responseForOutcome(res, outcome);
    } catch (error) {
        const statusCode = Number.isInteger(error?.statusCode) ? error.statusCode : 500;
        console.error('[event-ticket-refund-submit] request failed:', {
            stage,
            code: error?.code || 'REFUND_SUBMIT_FAILED',
            requestSuffix: refundRequestId ? refundRequestId.slice(-8) : null
        });

        return res.status(statusCode).json({
            success: false,
            status: 'not_submitted_or_requires_review',
            error: statusCode >= 500
                ? 'The refund action could not be completed. Finance must check the refund ledger before retrying.'
                : error.message
        });
    }
}
