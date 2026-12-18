import { getSupabaseAdmin, getSupabaseUserContext } from '../lib/supabase-admin.js';
import { verifyAndApplyPlatformPesapalSubscription } from '../lib/pesapal-platform-payment.js';

function bodyOf(req) {
    if (req.body && typeof req.body === 'object') return req.body;
    if (typeof req.body === 'string') {
        try { return JSON.parse(req.body); } catch { return null; }
    }
    return null;
}

function bearer(req) {
    const header = req.headers?.authorization || req.headers?.Authorization || '';
    const match = /^Bearer\\s+(.+)$/i.exec(String(header).trim());
    return match ? match[1].trim() : '';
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
        const suppliedTrackingId = String(body?.order_tracking_id || '').trim();
        if (!/^BM-PES-SUB-[0-9a-f-]{36}$/i.test(reference) ||
            (suppliedTrackingId && !/^[a-zA-Z0-9-]{8,120}$/.test(suppliedTrackingId))) {
            return res.status(400).json({ success: false, error: 'A valid BelieversMeet Pesapal subscription reference is required.' });
        }

        const accessToken = bearer(req);
        if (!accessToken) return res.status(401).json({ success: false, error: 'Sign in as the Church Admin to check this subscription payment.' });

        const admin = getSupabaseAdmin();
        const { data: authData, error: authError } = await admin.auth.getUser(accessToken);
        if (authError || !authData?.user) {
            return res.status(401).json({ success: false, error: 'Your sign-in session has expired. Sign in again to check this payment.' });
        }

        const userContext = getSupabaseUserContext(accessToken);
        const { data: profile, error: profileError } = await userContext
            .from('profiles')
            .select('id, church_id, role, status, is_blocked')
            .eq('id', authData.user.id)
            .maybeSingle();
        if (profileError || !profile?.church_id ||
            !['admin', 'church_admin'].includes(String(profile.role || '').toLowerCase()) ||
            String(profile.status || '').toLowerCase() !== 'active' || profile.is_blocked === true) {
            return res.status(403).json({ success: false, error: 'An active Church Admin is required to check this subscription payment.' });
        }

        const { data: attempt, error } = await admin
            .from('gateway_payment_attempts')
            .select('*')
            .eq('provider', 'pesapal')
            .eq('purpose', 'subscription')
            .eq('church_id', profile.church_id)
            .eq('merchant_reference', reference)
            .maybeSingle();
        if (error) throw new Error('Could not load the BelieversMeet Pesapal subscription reference.');
        if (!attempt) return res.status(404).json({ success: false, error: 'This BelieversMeet subscription payment reference was not found for your church.' });

        const trackingId = String(attempt.provider_transaction_id || '').trim();
        if (!trackingId) {
            return res.status(202).json({
                success: true, verified: false, pending: true, status: 'PENDING',
                merchant_reference: reference,
                message: 'BelieversMeet is still reconciling this Pesapal order. Do not pay again; the same reference will be checked again.'
            });
        }
        if (suppliedTrackingId && suppliedTrackingId !== trackingId) {
            return res.status(400).json({ success: false, error: 'The supplied Pesapal tracking ID does not match this church subscription attempt.' });
        }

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
