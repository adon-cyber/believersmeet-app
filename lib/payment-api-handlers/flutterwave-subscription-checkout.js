import { getSupabaseAdmin, getSupabaseUserContext } from '../supabase-admin.js';
import {
    createRequestFingerprint,
    createFlutterwavePayloadHash,
    getPlatformFlutterwaveCredentials
} from '../flutterwave-payment.js';

function bearer(req) {
    const header = req.headers?.authorization || req.headers?.Authorization || '';
    const match = /^Bearer\s+(.+)$/i.exec(String(header).trim());
    return match ? match[1].trim() : '';
}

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
        const token = bearer(req);
        if (!token) return res.status(401).json({ success: false, error: 'Sign in as a Church Admin to subscribe.' });

        const body = bodyOf(req);
        if (!body) return res.status(400).json({ success: false, error: 'A valid JSON body is required.' });

        const requestId = String(body.checkout_request_id || '').trim();
        if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(requestId)) {
            return res.status(400).json({ success: false, error: 'A valid checkout request ID is required.' });
        }

        const billingInterval = String(body.billing_interval || 'monthly').toLowerCase();
        if (!['monthly', 'annual'].includes(billingInterval)) {
            return res.status(400).json({ success: false, error: 'Choose monthly or annual billing.' });
        }

        const admin = getSupabaseAdmin();
        const { data: authData, error: authError } = await admin.auth.getUser(token);
        if (authError || !authData?.user) {
            return res.status(401).json({ success: false, error: 'Your sign-in session has expired. Please sign in again.' });
        }

        const { data: profile, error: profileError } = await admin
            .from('profiles')
            .select('id, church_id, full_name, email, phone, role, status, is_blocked')
            .eq('id', authData.user.id)
            .maybeSingle();

        if (profileError || !profile || !profile.church_id ||
            !['admin', 'church_admin'].includes(String(profile.role || '').toLowerCase()) ||
            String(profile.status || '').toLowerCase() !== 'active' ||
            profile.is_blocked === true) {
            return res.status(403).json({ success: false, error: 'An active Church Admin is required to subscribe.' });
        }

        const credentials = getPlatformFlutterwaveCredentials();
        const userContext = getSupabaseUserContext(token);
        const { data: invoiceData, error: invoiceError } = await userContext.rpc(
            'create_my_subscription_invoice',
            { p_billing_interval: billingInterval }
        );

        if (invoiceError) {
            console.error('[flutterwave-subscription-checkout] invoice creation failed:', invoiceError.message);
            return res.status(409).json({
                success: false,
                error: 'BelieversMeet could not create or retrieve a payable subscription invoice. Check the subscription status and Staging invoice setup.'
            });
        }

        const invoice = Array.isArray(invoiceData) ? invoiceData[0] : invoiceData;
        if (!invoice?.invoice_id || Number(invoice.total_amount) <= 0) {
            return res.status(409).json({ success: false, error: 'The subscription invoice has no payable balance.' });
        }

        const fingerprint = createRequestFingerprint({
            user_id: authData.user.id,
            church_id: profile.church_id,
            invoice_id: invoice.invoice_id,
            billing_interval: invoice.billing_interval,
            amount: Number(invoice.total_amount),
            currency: invoice.currency
        });

        const { data: attemptData, error: attemptError } = await admin.rpc(
            'create_gateway_payment_attempt',
            {
                p_request_id: requestId,
                p_request_fingerprint: fingerprint,
                p_provider: 'flutterwave',
                p_purpose: 'subscription',
                p_user_id: authData.user.id,
                p_church_id: profile.church_id,
                p_invoice_id: invoice.invoice_id,
                p_amount: null,
                p_currency: null,
                p_payment_type: null,
                p_payer_name: String(profile.full_name || authData.user.user_metadata?.full_name || 'Church Admin'),
                p_payer_email: String(profile.email || authData.user.email || ''),
                p_payer_phone: String(profile.phone || '')
            }
        );

        if (attemptError) {
            const message = String(attemptError.message || '').toLowerCase();
            const pendingInvoice = message.includes('already has a pending payment');
            const conflict = attemptError.code === '23505';
            return res.status(pendingInvoice || conflict ? 409 : 503).json({
                success: false,
                error: pendingInvoice
                    ? 'This invoice already has a pending payment. Do not pay again; check the existing payment status or contact church finance.'
                    : conflict
                        ? 'This checkout request ID belongs to a different subscription payment.'
                        : 'BelieversMeet could not reserve the subscription payment. No charge was submitted.'
            });
        }

        const attempt = Array.isArray(attemptData) ? attemptData[0] : attemptData;
        if (!attempt?.merchant_reference) throw new Error('The subscription payment reservation was incomplete.');

        const { data: paymentRecord, error: paymentReadError } = await admin
            .from('church_payments')
            .select('amount, currency, provider_order_id, provider')
            .eq('id', attempt.payment_id)
            .maybeSingle();

        if (paymentReadError || !paymentRecord ||
            paymentRecord.provider !== 'flutterwave' ||
            paymentRecord.provider_order_id !== attempt.merchant_reference ||
            Number(paymentRecord.amount) !== Number(attempt.amount) ||
            paymentRecord.currency !== attempt.currency) {
            throw new Error('The subscription payment record does not match its reserved checkout.');
        }

        if (String(attempt.attempt_status).toLowerCase() === 'completed') {
            return res.status(200).json({
                success: true,
                already_completed: true,
                merchant_reference: attempt.merchant_reference,
                amount: Number(attempt.amount),
                currency: attempt.currency,
                invoice_number: invoice.invoice_number
            });
        }
        if (['failed', 'cancelled', 'reversed'].includes(String(attempt.attempt_status || '').toLowerCase())) {
            return res.status(409).json({
                success: false,
                terminal: true,
                error: 'This Flutterwave subscription attempt is already closed. Refresh the invoice and start a new payment attempt.'
            });
        }

        const payerEmail = String(profile.email || authData.user.email || '').toLowerCase();
        const payloadHash = createFlutterwavePayloadHash(
            credentials.secretKey,
            paymentRecord.amount,
            paymentRecord.currency,
            payerEmail,
            attempt.merchant_reference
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
            customer: {
                name: String(profile.full_name || authData.user.user_metadata?.full_name || 'Church Admin'),
                email: String(profile.email || authData.user.email || ''),
                phone_number: String(profile.phone || '')
            },
            payment_options: invoice.currency === 'UGX' ? 'card,mobilemoneyuganda' : 'card',
            customizations: {
                title: 'BelieversMeet Subscription',
                description: `Subscription invoice ${invoice.invoice_number}`
            },
            invoice: {
                invoice_id: invoice.invoice_id,
                invoice_number: invoice.invoice_number,
                billing_interval: invoice.billing_interval,
                member_count: invoice.member_count,
                total_amount: Number(invoice.total_amount),
                currency: invoice.currency
            }
        });
    } catch (error) {
        console.error('[flutterwave-subscription-checkout] failed:', error?.message || 'Unknown error');
        return res.status(503).json({
            success: false,
            error: error?.message || 'Unable to initialize the subscription payment.'
        });
    }
}
