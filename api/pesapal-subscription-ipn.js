import { getSupabaseAdmin } from '../lib/supabase-admin.js';
import { verifyAndApplyPlatformPesapalSubscription } from '../lib/pesapal-platform-payment.js';

function valueOf(value) {
    return Array.isArray(value) ? value[0] : value;
}

function ack(type, trackingId, reference, status) {
    return {
        orderNotificationType: type || 'IPNCHANGE',
        orderTrackingId: trackingId || '',
        orderMerchantReference: reference || '',
        status
    };
}

export default async function handler(req, res) {
    res.setHeader('Cache-Control', 'no-store');
    if (!['GET', 'POST'].includes(req.method)) {
        res.setHeader('Allow', 'GET, POST');
        return res.status(405).json({ success: false, error: 'Method not allowed.' });
    }

    const body = req.body && typeof req.body === 'object' ? req.body : {};
    const query = req.query || {};
    const notificationType = String(
        valueOf(query.OrderNotificationType) || valueOf(body.OrderNotificationType) || ''
    ).trim();
    const trackingId = String(
        valueOf(query.OrderTrackingId) || valueOf(body.OrderTrackingId) || ''
    ).trim();
    const reference = String(
        valueOf(query.OrderMerchantReference) || valueOf(body.OrderMerchantReference) || ''
    ).trim();

    if (notificationType !== 'IPNCHANGE' ||
        !/^BM-PES-SUB-[0-9a-f-]{36}$/i.test(reference) ||
        !/^[a-zA-Z0-9-]{8,120}$/.test(trackingId)) {
        return res.status(400).json({
            ...ack(notificationType, trackingId, reference, 400),
            message: 'Invalid BelieversMeet platform Pesapal subscription notification.'
        });
    }

    try {
        const admin = getSupabaseAdmin();
        const { data: attempt, error } = await admin
            .from('gateway_payment_attempts')
            .select('*')
            .eq('provider', 'pesapal')
            .eq('purpose', 'subscription')
            .eq('merchant_reference', reference)
            .maybeSingle();
        if (error) throw new Error('Could not load the platform subscription payment.');
        if (!attempt) {
            // A syntactically valid Pesapal notification may arrive before the
            // checkout request has persisted its tracking ID. Ask Pesapal to retry.
            return res.status(500).json({
                ...ack(notificationType, trackingId, reference, 500),
                message: 'BelieversMeet platform subscription reference is not ready for verification. Retry is required.'
            });
        }

        const result = await verifyAndApplyPlatformPesapalSubscription(admin, attempt, trackingId);
        if (result.pending === true) {
            return res.status(200).json(ack(notificationType, trackingId, reference, 200));
        }
        if (result.payment_review_required === true || result.status === 'REVERSED') {
            console.warn('[pesapal-subscription-ipn] payment needs finance review:', reference.slice(-8), result.status);
        }
        return res.status(200).json(ack(notificationType, trackingId, reference, 200));
    } catch (error) {
        console.error('[pesapal-subscription-ipn] reconciliation failed:', error?.message || 'Unknown error');
        // A non-2xx response asks Pesapal to retry the notification.
        return res.status(500).json({
            ...ack(notificationType, trackingId, reference, 500),
            message: 'BelieversMeet could not verify the subscription payment. Retry is required.'
        });
    }
}
