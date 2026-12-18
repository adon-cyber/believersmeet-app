import { getSupabaseAdmin } from '../lib/supabase-admin.js';
import {
    getPlatformPesapalConfig,
    getPlatformPesapalToken,
    getVerifiedPesapalStatus,
    safeProviderTransactionId
} from '../lib/pesapal-platform.js';

function value(input) {
    return Array.isArray(input) ? input[0] : input;
}
function acknowledgement(type, trackingId, reference, status) {
    return {
        orderNotificationType: type || 'IPNCHANGE',
        orderTrackingId: trackingId || '',
        orderMerchantReference: reference || '',
        status
    };
}
function mapStatus(payment) {
    const description = String(payment?.payment_status_description || '').trim().toUpperCase();
    const code = payment?.status_code;
    if (description === 'COMPLETED') return 'COMPLETED';
    if (description === 'FAILED') return 'FAILED';
    if (description === 'PENDING' || description === 'PROCESSING' || description === '') return 'PENDING';
    if (description === 'INVALID' || (code !== null && code !== undefined && Number(code) === 0)) return 'INVALID';
    if (description === 'REVERSED') return 'REVERSED';
    return null;
}

export default async function handler(req, res) {
    if (!['GET', 'POST'].includes(req.method)) {
        res.setHeader('Allow', 'GET, POST');
        return res.status(405).json({ success: false, error: 'Method not allowed.' });
    }
    const body = req.body && typeof req.body === 'object' ? req.body : {};
    const query = req.query || {};
    const type = String(value(query.OrderNotificationType) || value(body.OrderNotificationType) || '').trim();
    const trackingId = String(value(query.OrderTrackingId) || value(body.OrderTrackingId) || '').trim();
    const reference = String(value(query.OrderMerchantReference) || value(body.OrderMerchantReference) || '').trim();

    if (type !== 'IPNCHANGE' || trackingId.length < 8 || trackingId.length > 120 ||
        !/^[a-zA-Z0-9-]+$/.test(trackingId) || !/^BM-SUB-[A-F0-9]{32}$/i.test(reference)) {
        return res.status(400).json({ ...acknowledgement(type, trackingId, reference, 400), message: 'Invalid subscription IPN parameters.' });
    }

    try {
        const config = getPlatformPesapalConfig();
        const token = await getPlatformPesapalToken(config);
        const payment = await getVerifiedPesapalStatus(config, token, trackingId);
        if (String(payment.merchant_reference || '') !== reference) {
            throw new Error('Pesapal merchant reference does not match the subscription IPN.');
        }
        if (payment.order_tracking_id && String(payment.order_tracking_id) !== trackingId) {
            throw new Error('Pesapal tracking ID does not match the subscription IPN.');
        }

        const status = mapStatus(payment);
        if (!status) throw new Error('Pesapal returned an unrecognized subscription payment state.');
        if (status !== 'PENDING' && (
            !Number.isFinite(Number(payment.amount)) ||
            !String(payment.currency || '').trim()
        )) {
            throw new Error('Pesapal did not return the amount and currency for a terminal status.');
        }

        const admin = getSupabaseAdmin();
        const { data, error } = await admin.rpc('settle_church_subscription_payment', {
            p_merchant_reference: reference,
            p_tracking_id: trackingId,
            p_provider_status: status,
            p_provider_transaction_id: safeProviderTransactionId(payment, trackingId),
            p_amount: status === 'PENDING' ? null : Number(payment.amount),
            p_currency: status === 'PENDING' ? null : String(payment.currency).toUpperCase()
        });
        if (error) throw new Error(error.message || 'Subscription settlement failed.');
        const result = Array.isArray(data) ? data[0] : data;
        if (status === 'PENDING') {
            return res.status(200).json(acknowledgement(type, trackingId, reference, 200));
        }
        if (result?.state === 'review') {
            return res.status(200).json(acknowledgement(type, trackingId, reference, 200));
        }
        return res.status(200).json(acknowledgement(type, trackingId, reference, 200));
    } catch (error) {
        console.error('[pesapal-subscription-ipn] failed:', error?.message || 'Unknown error');
        return res.status(500).json(acknowledgement(type, trackingId, reference, 500));
    }
}
