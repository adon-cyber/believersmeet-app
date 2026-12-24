import { getSupabaseAdmin, getSupabaseUserContext } from '../lib/supabase-admin.js';
import {
    fetchPesapalJsonWithTimeout,
    getPesapalApiBaseUrl
} from '../lib/pesapal-api-client.js';

function getRequestBody(req) {
    if (req.body && typeof req.body === 'object') return req.body;
    if (typeof req.body === 'string') {
        try { return JSON.parse(req.body); } catch { return null; }
    }
    return null;
}

function getBearerToken(req) {
    const header = req.headers?.authorization || req.headers?.Authorization;
    if (!header) return null;
    const match = /^Bearer\s+(.+)$/i.exec(String(header).trim());
    return match ? match[1].trim() : null;
}

function requirePreviewRefundGate() {
    if (String(process.env.VERCEL_ENV || '').trim().toLowerCase() !== 'preview') {
        const error = new Error('Event-ticket refunds are restricted to Vercel Preview deployments.');
        error.statusCode = 403;
        throw error;
    }
    if (process.env.EVENT_TICKET_REFUNDS_ENABLED !== 'true') {
        const error = new Error('Event-ticket refund submission is not enabled.');
        error.statusCode = 503;
        throw error;
    }
    if (process.env.EVENT_TICKET_ACCOUNTING_READY !== 'true') {
        const error = new Error('Event-ticket refund submission is awaiting the Accounting release gate.');
        error.statusCode = 503;
        throw error;
    }
}

function formatOriginalAmount(value, exponent) {
    const digits = Number(exponent);
    if (!Number.isInteger(digits) || digits < 0 || digits > 4) {
        throw new Error('The original ticket currency precision is invalid.');
    }
    const raw = String(value ?? '').trim();
    const match = /^(0|[1-9][0-9]*)(?:\.([0-9]+))?$/.exec(raw);
    if (!match) throw new Error('The original ticket refund amount is invalid.');
    const fraction = match[2] || '';
    if (fraction.length > digits && /[1-9]/.test(fraction.slice(digits))) {
        throw new Error('The original ticket refund amount does not match its currency precision.');
    }
    const normalized = fraction.slice(0, digits).padEnd(digits, '0');
    const formatted = digits === 0 ? match[1] : match[1] + '.' + normalized;
    const minorUnitInteger = BigInt(digits === 0 ? match[1] : match[1] + normalized);
    if (minorUnitInteger > BigInt(Number.MAX_SAFE_INTEGER)) {
        throw new Error('The original ticket refund amount is too large for the Pesapal API numeric field.');
    }
    // Pesapal API 3.0 defines amount as a JSON number. Format from the saved
    // exact decimal snapshot first, then rely on JSON.stringify's shortest
    // round-trip representation rather than doing floating-point arithmetic.
    return Number(formatted);
}

async function readJsonBody(req, res) {
    const body = getRequestBody(req);
    if (!body || typeof body !== 'object' || Array.isArray(body)) {
        res.status(400).json({ success: false, error: 'A valid refund request body is required.' });
        return null;
    }
    return body;
}

async function recordProviderResult(admin, refundRequestId, status, message) {
    const { data, error } = await admin.rpc('record_event_ticket_refund_provider_result', {
        p_refund_request_id: refundRequestId,
        p_provider_status: status,
        p_provider_message: String(message || '').slice(0, 500)
    });
    if (error || !data || typeof data.status !== 'string') {
        // Never include the payment confirmation code or provider credentials in logs.
        console.error('[event-ticket-refund] provider result persistence failed:', {
            refundRequestSuffix: String(refundRequestId).slice(-8),
            requestedOutcome: status,
            errorCode: error?.code || null
        });
        throw new Error('The provider response was received but could not be saved. Finance must reconcile this refund before any further action.');
    }
    return data;
}

export default async function handler(req, res) {
    if (req.method !== 'POST') {
        res.setHeader('Allow', 'POST');
        return res.status(405).json({ success: false, error: 'Method not allowed.' });
    }

    let stage = 'request_validation';
    try {
        requirePreviewRefundGate();

        const body = await readJsonBody(req, res);
        if (!body) return;
        const refundRequestId = String(body.refund_request_id || '').trim();
        if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(refundRequestId)) {
            return res.status(400).json({ success: false, error: 'A valid refund request ID is required.' });
        }

        const accessToken = getBearerToken(req);
        if (!accessToken) return res.status(401).json({ success: false, error: 'Sign in with an authorized Finance account to submit this refund.' });

        stage = 'user_authentication';
        const admin = getSupabaseAdmin();
        const { data: authData, error: authError } = await admin.auth.getUser(accessToken);
        if (authError || !authData?.user) {
            return res.status(401).json({ success: false, error: 'Your sign-in session has expired. Please sign in again.' });
        }
        const userContext = getSupabaseUserContext(accessToken);

        // The user-context RPC checks the church-scoped submit permission and
        // prevents the requester or reviewer from submitting their own request.
        stage = 'refund_context_lookup';
        const { data: context, error: contextError } = await userContext.rpc(
            'get_event_ticket_refund_submission_context',
            { p_refund_request_id: refundRequestId }
        );
        if (contextError || !context || !context.transaction_id || !context.church_id) {
            return res.status(403).json({ success: false, error: 'This refund is not approved for submission by your Finance account.' });
        }

        const exponent = Number(context.currency_minor_unit_exponent);
        const amount = formatOriginalAmount(context.amount, exponent);
        const username = String(context.username || '').trim().slice(0, 80);
        const remarks = String(context.request_reason || '').trim().slice(0, 250);
        if (!username || !remarks || !/^[A-Z]{3}$/.test(String(context.currency_code || ''))) {
            return res.status(409).json({ success: false, error: 'The approved refund request is missing its original payment details.' });
        }

        // Retrieve the provider confirmation reference only through the private
        // service-role RPC. It is never accepted from the client or returned.
        stage = 'private_confirmation_lookup';
        const { data: confirmationCode, error: confirmationError } = await admin.rpc(
            'event_ticket_get_provider_confirmation_code',
            { p_transaction_id: context.transaction_id }
        );
        if (confirmationError || typeof confirmationCode !== 'string' || !confirmationCode.trim()) {
            return res.status(409).json({ success: false, error: 'The original Pesapal confirmation reference is unavailable. Finance must recover it from the provider before submission.' });
        }

        stage = 'merchant_credentials_lookup';
        const { data: church, error: churchError } = await admin
            .from('churches')
            .select('id,pesapal_consumer_key,pesapal_consumer_secret,pesapal_env')
            .eq('id', context.church_id)
            .maybeSingle();
        if (churchError || !church ||
            !String(church.pesapal_consumer_key || '').trim() ||
            !String(church.pesapal_consumer_secret || '').trim()) {
            return res.status(503).json({ success: false, error: 'The receiving church Pesapal merchant credentials are unavailable. Contact Finance.' });
        }

        // Preview always uses the Pesapal Sandbox base URL. Credentials remain
        // the receiving church's own merchant credentials; no platform pooling.
        const environment = 'sandbox';
        const baseUrl = getPesapalApiBaseUrl(environment);

        stage = 'pesapal_authentication';
        const tokenResponse = await fetchPesapalJsonWithTimeout(
            baseUrl + '/api/Auth/RequestToken',
            {
                method: 'POST',
                headers: { Accept: 'application/json', 'Content-Type': 'application/json' },
                body: JSON.stringify({
                    consumer_key: String(church.pesapal_consumer_key).trim(),
                    consumer_secret: String(church.pesapal_consumer_secret).trim()
                })
            },
            'Pesapal refund authentication',
            12000
        );
        const token = tokenResponse.payload?.token;
        if (!tokenResponse.response.ok || String(tokenResponse.payload?.status) !== '200' || !token) {
            return res.status(503).json({ success: false, error: 'Pesapal authentication failed. No refund request was submitted.' });
        }

        // Claim immediately before the one allowed provider attempt. A timeout
        // after this point becomes provider_outcome_unknown and is never retried.
        stage = 'provider_submission_claim';
        const { data: claim, error: claimError } = await userContext.rpc(
            'claim_event_ticket_refund_provider_submission',
            { p_refund_request_id: refundRequestId }
        );
        if (claimError || !claim || claim.refund_request_id !== refundRequestId) {
            return res.status(409).json({ success: false, error: claimError?.message || 'This refund is no longer eligible for provider submission.' });
        }

        stage = 'pesapal_refund_request';
        let providerPayload;
        let providerHttpOk = false;
        try {
            const result = await fetchPesapalJsonWithTimeout(
                baseUrl + '/api/Transactions/RefundRequest',
                {
                    method: 'POST',
                    headers: {
                        Accept: 'application/json',
                        'Content-Type': 'application/json',
                        Authorization: 'Bearer ' + token
                    },
                    body: JSON.stringify({
                        confirmation_code: confirmationCode.trim(),
                        amount,
                        username,
                        remarks: 'BelieversMeet event ticket refund: ' + remarks
                    })
                },
                'Pesapal event-ticket refund request',
                18000
            );
            providerPayload = result.payload;
            providerHttpOk = result.response.ok;
        } catch (providerError) {
            await recordProviderResult(admin, refundRequestId, 'unknown',
                'The provider call did not return a reliable response. Do not resubmit; reconcile this attempt with the Pesapal merchant account.');
            return res.status(202).json({
                success: true,
                accepted_for_processing: false,
                status: 'provider_outcome_unknown',
                message: 'Pesapal did not return a reliable response. Finance must reconcile this one-time attempt; do not submit another refund request.'
            });
        }

        const providerStatus = String(providerPayload?.status || '');
        const providerMessage = String(providerPayload?.message || providerPayload?.error?.message || '');
        if (providerHttpOk && providerStatus === '200') {
            await recordProviderResult(admin, refundRequestId, 'accepted', providerMessage);
            return res.status(202).json({
                success: true,
                accepted_for_processing: true,
                status: 'provider_accepted',
                message: 'Pesapal accepted the refund request. The merchant must approve it; the money has not yet been confirmed as returned.'
            });
        }

        if (providerStatus === '500') {
            await recordProviderResult(admin, refundRequestId, 'rejected', providerMessage);
            return res.status(422).json({
                success: false,
                accepted_for_processing: false,
                status: 'provider_rejected',
                message: 'Pesapal rejected the refund request. Finance must review the reason; this payment cannot be submitted again automatically.'
            });
        }

        await recordProviderResult(admin, refundRequestId, 'unknown',
            'Pesapal returned an unrecognized response. Finance must reconcile the provider attempt; do not resubmit.');
        return res.status(202).json({
            success: true,
            accepted_for_processing: false,
            status: 'provider_outcome_unknown',
            message: 'Pesapal returned an unrecognized response. Finance must reconcile the one-time attempt; do not submit another refund request.'
        });
    } catch (error) {
        const timedOut = error?.code === 'PESAPAL_TIMEOUT';
        console.error('[event-ticket-refund] failed:', {
            stage,
            code: timedOut ? 'PESAPAL_TIMEOUT' : undefined,
            message: timedOut
                ? 'Pesapal refund authentication timed out before the refund was claimed.'
                : String(error?.message || 'Unknown error').slice(0, 250)
        });
        return res.status(timedOut ? 503 : (error.statusCode || 500)).json({
            success: false,
            retryable: false,
            error: timedOut
                ? 'Pesapal authentication timed out. No refund request was submitted; retry through Finance.'
                : 'The refund request could not be processed. Finance must review the current refund state before trying again.'
        });
    }
}
