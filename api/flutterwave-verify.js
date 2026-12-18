import { getSupabaseAdmin } from '../lib/supabase-admin.js';
import { verifyAndApplyFlutterwaveAttempt } from '../lib/flutterwave-payment.js';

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
        const txRef = String(body?.tx_ref || body?.merchant_reference || '').trim();
        const transactionId = String(body?.transaction_id || '').trim();

        if (!/^BM-FLW-(GIVE|SUB)-[0-9a-f-]{36}$/i.test(txRef) ||
            !/^[0-9]{1,24}$/.test(transactionId)) {
            return res.status(400).json({ success: false, error: 'A valid BelieversMeet payment reference and Flutterwave transaction ID are required.' });
        }

        const admin = getSupabaseAdmin();
        const { data: attempt, error } = await admin
            .from('gateway_payment_attempts')
            .select('*')
            .eq('provider', 'flutterwave')
            .eq('merchant_reference', txRef)
            .maybeSingle();

        if (error) throw new Error('Could not load the BelieversMeet payment reference.');
        if (!attempt) return res.status(404).json({ success: false, error: 'This payment reference was not found.' });

        const result = await verifyAndApplyFlutterwaveAttempt(admin, attempt, transactionId);

        if (result.pending === true) {
            return res.status(202).json(result);
        }

        if (result.accounting_capture_pending === true) {
            return res.status(503).json({
                ...result,
                message: 'Flutterwave confirmed this donation and the payment is saved. Accounting capture is pending; do not pay again.'
            });
        }

        return res.status(200).json(result);
    } catch (error) {
        console.error('[flutterwave-verify] failed:', error?.message || 'Unknown error');
        return res.status(503).json({
            success: false,
            verified: false,
            pending: true,
            error: error?.message || 'Unable to verify this payment yet. Do not pay again; check the same reference again shortly.'
        });
    }
}
