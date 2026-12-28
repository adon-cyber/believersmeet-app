import { getSupabaseAdmin, getSupabaseUserContext } from '../lib/supabase-admin.js';
import {
    getPlatformPesapalConfig,
    getPlatformPesapalToken,
    getVerifiedPesapalStatus,
    safeProviderTransactionId
} from '../lib/pesapal-platform.js';

function getBody(req) {
    if (req.body && typeof req.body === 'object') return req.body;
    if (typeof req.body === 'string') {
        try { return JSON.parse(req.body); } catch { return null; }
    }
    return null;
}
function bearer(req) {
    const header = req.headers?.authorization || req.headers?.Authorization || '';
    const match = /^Bearer\s+(.+)$/i.exec(String(header).trim());
    return match?.[1]?.trim() || null;
}
function first(data) { return Array.isArray(data) ? data[0] : data; }
function mapStatus(payment) {
    const description = String(payment?.payment_status_description || '').trim().toUpperCase();
    const statusCode = payment?.status_code;
    if (description === 'COMPLETED') return 'COMPLETED';
    if (description === 'FAILED') return 'FAILED';
    if (description === 'PENDING' || description === 'PROCESSING' || description === '') return 'PENDING';
    if (description === 'INVALID' || (statusCode !== null && statusCode !== undefined && Number(statusCode) === 0)) return 'INVALID';
    if (description === 'REVERSED') return 'REVERSED';
    return null;
}

export default async function handler(req, res) {
    if (req.method !== 'POST') {
        res.setHeader('Allow', 'POST');
        return res.status(405).json({ success: false, error: 'Method not allowed.' });
    }
    try {
        const body = getBody(req);
        const accessToken = bearer(req);
        const attemptId = String(body?.attempt_id || '').trim();
        const merchantReference = String(body?.merchant_reference || '').trim();
        const trackingId = String(body?.order_tracking_id || '').trim();
        if (!body || !accessToken || !/^[0-9a-f-]{36}$/i.test(attemptId) ||
            !/^BM-SUB-[A-F0-9]{32}$/i.test(merchantReference) ||
            trackingId.length < 8 || trackingId.length > 120 || !/^[a-zA-Z0-9-]+$/.test(trackingId)) {
            return res.status(400).json({ success: false, error: 'A valid signed-in checkout attempt and Pesapal callback are required.' });
        }

        const admin = getSupabaseAdmin();
        const { data: authData, error: authError } = await admin.auth.getUser(accessToken);
        if (authError || !authData?.user) return res.status(401).json({ success: false, error: 'Sign in again to check this subscription payment.' });

        const userClient = getSupabaseUserContext(accessToken);
        const { data: attemptData, error: attemptError } = await userClient.rpc('get_my_subscription_checkout_attempt', {
            p_attempt_id: attemptId
        });
        if (attemptError) return res.status(403).json({ success: false, error: 'This checkout does not belong to your Church Admin account.' });
        const attempt = first(attemptData);
        if (!attempt || attempt.merchant_reference !== merchantReference) {
            return res.status(409).json({ success: false, error: 'The Pesapal callback does not match this subscription checkout.' });
        }
        // Even a locally completed payment must be rechecked with Pesapal.
        // A later provider reversal must reach the settlement RPC and be flagged
        // for manual review rather than being hidden by this early response.

        const config = getPlatformPesapalConfig();
        const token = await getPlatformPesapalToken(config);
        const payment = await getVerifiedPesapalStatus(config, token, trackingId);
        if (String(payment.merchant_reference || '') !== merchantReference) {
            return res.status(409).json({ success: false, error: 'Pesapal returned a different merchant reference.' });
        }
        if (payment.order_tracking_id && String(payment.order_tracking_id) !== trackingId) {
            return res.status(409).json({ success: false, error: 'Pesapal returned a different tracking ID.' });
        }

        const status = mapStatus(payment);
        if (!status) return res.status(503).json({ success: false, error: 'Pesapal returned an unrecognized payment state. The invoice was not changed.' });
        if (status !== 'PENDING') {
            const returnedAmount = Number(payment.amount);
            const returnedCurrency = String(payment.currency || '').trim().toUpperCase();
            if (!Number.isFinite(returnedAmount) || returnedCurrency !== String(attempt.currency || '').toUpperCase() ||
                Math.abs(returnedAmount - Number(attempt.amount)) > 0.000001) {
                return res.status(409).json({ success: false, error: 'The provider amount or currency does not match this invoice. No subscription change was made.' });
            }
        }

        const { data: settlementData, error: settlementError } = await admin.rpc('settle_church_subscription_payment', {
            p_merchant_reference: merchantReference,
            p_tracking_id: trackingId,
            p_provider_status: status,
            p_provider_transaction_id: safeProviderTransactionId(payment, trackingId),
            p_amount: status === 'PENDING' ? null : Number(payment.amount),
            p_currency: status === 'PENDING' ? null : String(payment.currency || '').toUpperCase()
        });
        if (settlementError) throw new Error(settlementError.message || 'Subscription payment settlement failed.');
        const settlement = first(settlementData);
        return res.status(200).json({
            success: true,
            verified: status === 'COMPLETED',
            status: settlement?.state || status.toLowerCase(),
            payment_status: settlement?.payment_status || status.toLowerCase(),
            message: settlement?.message || (status === 'PENDING' ? 'Pesapal is still processing this payment.' : 'Subscription payment status checked.')
        });
    } catch (error) {
        console.error('[subscription-verify] failed:', error?.message || 'Unknown error');
        return res.status(503).json({ success: false, error: 'BelieversMeet could not verify the payment yet. Do not pay again; check the subscription page again shortly.' });
    }
}
