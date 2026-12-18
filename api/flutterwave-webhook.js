import { getSupabaseAdmin } from '../lib/supabase-admin.js';
import {
    getChurchFlutterwaveCredentials,
    getPlatformFlutterwaveCredentials,
    safeCompareSecret,
    verifyAndApplyFlutterwaveAttempt
} from '../lib/flutterwave-payment.js';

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
        const event = String(body?.event || '').toLowerCase();
        const data = body?.data || {};
        const txRef = String(data.tx_ref || '').trim();
        const transactionId = String(data.id || '').trim();
        const suppliedHash = String(req.headers['verif-hash'] || req.headers['Verif-Hash'] || '').trim();

        if (!suppliedHash || !/^BM-FLW-(GIVE|SUB)-[0-9a-f-]{36}$/i.test(txRef) ||
            !/^[0-9]{1,24}$/.test(transactionId)) {
            return res.status(400).json({ success: false, error: 'Invalid Flutterwave notification.' });
        }

        if (event && !['charge.completed', 'charge.completed.v2'].includes(event)) {
            return res.status(200).json({ success: true, ignored: true });
        }

        const admin = getSupabaseAdmin();
        const { data: attempt, error } = await admin
            .from('gateway_payment_attempts')
            .select('*')
            .eq('provider', 'flutterwave')
            .eq('merchant_reference', txRef)
            .maybeSingle();

        if (error) throw new Error('Could not load the Flutterwave payment context.');
        if (!attempt) {
            // Ignore other platform charges; only BelieversMeet-owned references are processed here.
            return res.status(200).json({ success: true, ignored: true });
        }

        const credentials = attempt.purpose === 'subscription'
            ? getPlatformFlutterwaveCredentials()
            : await getChurchFlutterwaveCredentials(admin, attempt.church_id);

        if (!safeCompareSecret(suppliedHash, credentials.webhookSecret)) {
            return res.status(401).json({ success: false, error: 'Invalid Flutterwave webhook signature.' });
        }

        // Never trust a webhook's status or amount. Re-query Flutterwave's
        // transaction verification API before touching a local ledger.
        const result = await verifyAndApplyFlutterwaveAttempt(admin, attempt, transactionId);
        if (result.pending === true || result.accounting_capture_pending === true) {
            return res.status(503).json({
                success: false,
                retry: true,
                message: 'Payment verification or accounting capture is still pending.'
            });
        }

        return res.status(200).json({ success: true, verified: result.verified === true });
    } catch (error) {
        console.error('[flutterwave-webhook] failed:', error?.message || 'Unknown error');
        return res.status(503).json({
            success: false,
            retry: true,
            error: 'The payment notification could not be reconciled. Retry is required.'
        });
    }
}
