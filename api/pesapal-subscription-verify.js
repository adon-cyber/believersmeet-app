import { getSupabaseAdmin } from '../lib/supabase-admin.js';
import { verifyAndApplyPlatformPesapalSubscription } from '../lib/pesapal-platform-payment.js';

function bodyOf(req) {
    if (req.body && typeof req.body === 'object') return req.body;
    if (typeof req.body === 'string') {
        try { return JSON.parse(req.body); } catch { return null; }
    }
    return null;
}

export default async function handler(req, res) {
    res.setHeader('Cache-Control', 'no-store');
    if (req.method !== 'POST') {
        res.setHeader('Allow', 'POST');
        return res.status(405).json({ success: false, error: 'Method not allowed.' });
    }
    try {
        const body = bodyOf(req);
        const reference = String(body?.merchant_reference || '').trim();
        const trackingId = String(body?.order_tracking_id || '').trim();
        if (!/^BM-PES-SUB-[0-9a-f-]{36}$/i.test(reference) ||
            !/^[a-zA-Z0-9-]{8,120}$/.test(trackingId)) {
            return res.status(400).json({ success: false, error: 'A valid BelieversMeet Pesapal subscription reference and tracking ID are required.' });
        }

        const admin = getSupabaseAdmin();
        const { data: attempt, error } = await admin
            .from('gateway_payment_attempts')
            .select('*')
            .eq('provider', 'pesapal')
            .eq('purpose', 'subscription')
            .eq('merchant_reference', reference)
            .maybeSingle();
        if (error) throw new Error('Could not load the BelieversMeet Pesapal subscription reference.');
        if (!attempt) return res.status(404).json({ success: false, error: 'This BelieversMeet subscription payment reference was not found.' });

        const result = await verifyAndApplyPlatformPesapalSubscription(admin, attempt, trackingId);
        return res.status(result.pending ? 202 : 200).json(result);
    } catch (error) {
        console.error('[pesapal-subscription-verify] failed:', error?.message || 'Unknown error');
        return res.status(503).json({
            success: false, verified: false, pending: true,
            error: error?.message || 'Unable to verify this Pesapal subscription yet. Do not pay again; check the same reference again shortly.'
        });
    }
}
