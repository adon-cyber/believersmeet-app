import { getSupabaseAdmin } from '../lib/supabase-admin.js';
import {
    createRequestFingerprint,
    createFlutterwavePayloadHash,
    getChurchFlutterwaveCredentials
} from '../lib/flutterwave-payment.js';

function bodyOf(req) {
    if (req.body && typeof req.body === 'object') return req.body;
    if (typeof req.body === 'string') {
        try { return JSON.parse(req.body); } catch { return null; }
    }
    return null;
}

function bearer(req) {
    const header = req.headers?.authorization || req.headers?.Authorization || '';
    const match = /^Bearer\s+(.+)$/i.exec(String(header).trim());
    return match ? match[1].trim() : null;
}

function amountForCurrency(value, currency) {
    const amount = Number(value);
    if (!Number.isFinite(amount) || amount <= 0 || amount > 1000000000) {
        throw new Error('Enter a valid donation amount greater than zero.');
    }
    const places = currency === 'UGX' ? 0 : 2;
    if (Math.round(amount * (10 ** places)) !== amount * (10 ** places)) {
        throw new Error(currency === 'UGX'
            ? 'UGX donations must be whole shillings.'
            : 'The donation amount can have no more than two decimal places.');
    }
    return Number(amount.toFixed(places));
}

const ALLOWED_CATEGORIES = new Set([
    'Tithes', 'Offerings', 'Building Fund', 'Missions & Outreach', 'Special Seed'
]);
const ALLOWED_COUNTRIES = new Set([
    'UG', 'US', 'GB', 'CA', 'AU', 'DE', 'FR', 'NL', 'IE',
    'ZA', 'KE', 'TZ', 'RW', 'NG', 'GH'
]);

export default async function handler(req, res) {
    res.setHeader('Cache-Control', 'no-store');

    if (req.method !== 'POST') {
        res.setHeader('Allow', 'POST');
        return res.status(405).json({ success: false, error: 'Method not allowed.' });
    }

    try {
        const body = bodyOf(req);
        if (!body) return res.status(400).json({ success: false, error: 'A valid JSON body is required.' });

        const requestId = String(body.checkout_request_id || '').trim();
        if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(requestId)) {
            return res.status(400).json({ success: false, error: 'A valid checkout request ID is required.' });
        }

        const currency = String(body.currency || 'UGX').trim().toUpperCase();
        if (!['UGX', 'USD'].includes(currency)) {
            return res.status(400).json({ success: false, error: 'Only UGX and USD donations are currently supported.' });
        }
        const amount = amountForCurrency(body.amount, currency);

        const category = String(body.category || '').trim();
        const payerName = String(body.payer_name || '').trim().replace(/\s+/g, ' ');
        const payerEmail = String(body.payer_email || '').trim().toLowerCase();
        const payerPhone = String(body.payer_phone || '').trim();
        const payerCountry = String(body.payer_country || '').trim().toUpperCase();
        const requestedChurchId = String(body.church_id || '').trim();

        if (!ALLOWED_CATEGORIES.has(category)) {
            return res.status(400).json({ success: false, error: 'Choose a valid giving category.' });
        }
        if (payerName.length < 2 || payerName.length > 100) {
            return res.status(400).json({ success: false, error: 'Enter your name (2–100 characters).' });
        }
        if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(payerEmail) || payerEmail.length > 254) {
            return res.status(400).json({ success: false, error: 'Enter a valid email address.' });
        }
        const phoneDigits = payerPhone.replace(/\D/g, '');
        if (!/^[+\d\s().-]+$/.test(payerPhone) || phoneDigits.length < 7 || phoneDigits.length > 15) {
            return res.status(400).json({ success: false, error: 'Enter a valid phone number.' });
        }
        if (!ALLOWED_COUNTRIES.has(payerCountry)) {
            return res.status(400).json({ success: false, error: 'Choose a supported payer country.' });
        }

        const admin = getSupabaseAdmin();
        const token = bearer(req);
        let user = null;
        let profile = null;

        if (token) {
            const { data, error } = await admin.auth.getUser(token);
            if (error || !data?.user) {
                return res.status(401).json({ success: false, error: 'Your sign-in session has expired. Please sign in again.' });
            }
            user = data.user;
            const { data: profileData, error: profileError } = await admin
                .from('profiles')
                .select('id, church_id, full_name, email, phone')
                .eq('id', user.id)
                .maybeSingle();
            if (profileError) throw new Error('Could not verify your member profile.');
            profile = profileData;
        }

        const churchId = user && profile?.church_id
            ? String(profile.church_id)
            : requestedChurchId;

        if (!/^[0-9a-f-]{36}$/i.test(churchId)) {
            return res.status(400).json({ success: false, error: 'Choose an approved receiving church.' });
        }

        const { data: church, error: churchError } = await admin
            .from('churches')
            .select('id, name, status')
            .eq('id', churchId)
            .maybeSingle();

        if (churchError || !church || String(church.status || '').toLowerCase() !== 'approved') {
            return res.status(400).json({ success: false, error: 'This church is not currently approved to receive online donations.' });
        }

        const credentials = await getChurchFlutterwaveCredentials(admin, church.id);
        const fingerprint = createRequestFingerprint({
            user_id: user?.id || null,
            church_id: church.id,
            amount,
            currency,
            category,
            payer_name: payerName,
            payer_email: payerEmail,
            payer_phone: payerPhone,
            payer_country: payerCountry
        });

        const { data: reservationData, error: reservationError } = await admin.rpc(
            'create_gateway_payment_attempt',
            {
                p_request_id: requestId,
                p_request_fingerprint: fingerprint,
                p_provider: 'flutterwave',
                p_purpose: 'donation',
                p_user_id: user?.id || null,
                p_church_id: church.id,
                p_invoice_id: null,
                p_amount: amount,
                p_currency: currency,
                p_payment_type: category,
                p_payer_name: payerName,
                p_payer_email: payerEmail,
                p_payer_phone: payerPhone,
                p_payer_country: payerCountry
            }
        );

        if (reservationError) {
            const conflict = reservationError.code === '23505' ||
                /already associated with different payment details/i.test(reservationError.message || '');
            return res.status(conflict ? 409 : 503).json({
                success: false,
                error: conflict
                    ? 'This checkout ID belongs to different donation details. Check the earlier attempt before starting another.'
                    : 'BelieversMeet could not safely reserve this donation. No payment was submitted; please retry the same attempt later.'
            });
        }

        const attempt = Array.isArray(reservationData) ? reservationData[0] : reservationData;
        if (!attempt?.merchant_reference || !attempt?.attempt_id) {
            throw new Error('The secure payment reservation returned an unexpected response.');
        }

        const { data: transaction, error: transactionError } = await admin
            .from('transactions')
            .select('amount, currency, payer_email, merchant_reference, payment_method')
            .eq('id', attempt.transaction_id)
            .maybeSingle();

        if (transactionError || !transaction ||
            transaction.merchant_reference !== attempt.merchant_reference ||
            transaction.payment_method !== 'flutterwave' ||
            Number(transaction.amount) !== Number(attempt.amount) ||
            transaction.currency !== attempt.currency) {
            throw new Error('The donation record does not match its reserved Flutterwave checkout.');
        }

        if (String(attempt.attempt_status).toLowerCase() === 'completed') {
            return res.status(200).json({
                success: true, already_completed: true,
                merchant_reference: attempt.merchant_reference,
                amount: Number(attempt.amount), currency: attempt.currency
            });
        }

        const payloadHash = createFlutterwavePayloadHash(
            credentials.secretKey,
            transaction.amount,
            transaction.currency,
            transaction.payer_email,
            transaction.merchant_reference
        );

        return res.status(200).json({
            success: true,
            provider: 'flutterwave',
            public_key: credentials.publicKey,
            payload_hash: payloadHash,
            tx_ref: attempt.merchant_reference,
            merchant_reference: attempt.merchant_reference,
            amount: Number(attempt.amount),
            currency: attempt.currency,
            customer: { name: payerName, email: payerEmail, phone_number: payerPhone },
            payment_options: currency === 'UGX' ? 'card,mobilemoneyuganda' : 'card',
            customizations: {
                title: 'BelieversMeet Giving',
                description: `Donation to ${church.name} — ${category}`
            }
        });
    } catch (error) {
        console.error('[flutterwave-donation-checkout] failed:', error?.message || 'Unknown error');
        return res.status(503).json({
            success: false,
            error: error?.message || 'Unable to initialize Flutterwave checkout.'
        });
    }
}
