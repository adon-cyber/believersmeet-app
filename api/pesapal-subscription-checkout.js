import { createHash } from 'node:crypto';
import { getSupabaseAdmin, getSupabaseUserContext } from '../lib/supabase-admin.js';
import {
    getPlatformPesapalCredentials,
    getPlatformPesapalToken,
    submitPlatformPesapalOrder
} from '../lib/pesapal-platform-payment.js';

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

function safePesapalUrl(value) {
    try {
        const url = new URL(String(value || ''));
        return url.protocol === 'https:' &&
            (url.hostname === 'pesapal.com' || url.hostname.endsWith('.pesapal.com'));
    } catch { return false; }
}

export default async function handler(req, res) {
    res.setHeader('Cache-Control', 'no-store');
    if (req.method !== 'POST') {
        res.setHeader('Allow', 'POST');
        return res.status(405).json({ success: false, error: 'Method not allowed.' });
    }

    let admin;
    let attemptId = null;
    let merchantReference = null;
    let submissionWasClaimed = false;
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

        admin = getSupabaseAdmin();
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
            String(profile.status || '').toLowerCase() !== 'active' || profile.is_blocked === true) {
            return res.status(403).json({ success: false, error: 'An active Church Admin is required to subscribe.' });
        }

        // Load and authenticate with the platform merchant only after the
        // caller has been authenticated and authorized as a Church Admin.
        const credentials = getPlatformPesapalCredentials();
        const platformToken = await getPlatformPesapalToken(credentials);

        const payerEmail = String(profile.email || authData.user.email || '').trim().toLowerCase();
        if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(payerEmail)) {
            return res.status(400).json({ success: false, error: 'A valid email address is required for the Pesapal subscription receipt.' });
        }

        const userContext = getSupabaseUserContext(token);
        const { data: invoiceData, error: invoiceError } = await userContext.rpc(
            'create_my_subscription_invoice',
            { p_billing_interval: billingInterval }
        );
        if (invoiceError) {
            console.error('[pesapal-subscription-checkout] invoice creation failed:', invoiceError.message);
            return res.status(409).json({
                success: false,
                error: 'BelieversMeet could not create or retrieve a payable subscription invoice. Check the subscription status and Staging invoice setup.'
            });
        }
        const invoice = Array.isArray(invoiceData) ? invoiceData[0] : invoiceData;
        if (!invoice?.invoice_id || Number(invoice.total_amount) <= 0) {
            return res.status(409).json({ success: false, error: 'The subscription invoice has no payable balance.' });
        }

        const fingerprint = createHash('sha256').update(JSON.stringify({
            user_id: authData.user.id,
            church_id: profile.church_id,
            invoice_id: invoice.invoice_id,
            billing_interval: invoice.billing_interval,
            amount: Number(invoice.total_amount),
            currency: invoice.currency
        })).digest('hex');

        const { data: reserved, error: reservationError } = await admin.rpc(
            'create_gateway_payment_attempt',
            {
                p_request_id: requestId,
                p_request_fingerprint: fingerprint,
                p_provider: 'pesapal',
                p_purpose: 'subscription',
                p_user_id: authData.user.id,
                p_church_id: profile.church_id,
                p_invoice_id: invoice.invoice_id,
                p_amount: null,
                p_currency: null,
                p_payment_type: null,
                p_payer_name: String(profile.full_name || authData.user.user_metadata?.full_name || 'Church Admin'),
                p_payer_email: payerEmail,
                p_payer_phone: String(profile.phone || ''),
                p_payer_country: 'UG'
            }
        );
        if (reservationError) {
            const message = String(reservationError.message || '').toLowerCase();
            const pendingInvoice = message.includes('already has a pending payment');
            const conflict = reservationError.code === '23505';
            return res.status(pendingInvoice || conflict ? 409 : 503).json({
                success: false,
                error: pendingInvoice
                    ? 'This invoice already has a pending payment. Do not pay again; check that same payment status first.'
                    : conflict
                        ? 'This checkout request ID belongs to a different subscription payment.'
                        : 'BelieversMeet could not reserve this subscription payment. No Pesapal order was submitted.'
            });
        }

        const reservation = Array.isArray(reserved) ? reserved[0] : reserved;
        if (!reservation?.attempt_id || !reservation?.merchant_reference) {
            throw new Error('The secure subscription payment reservation was incomplete.');
        }
        attemptId = reservation.attempt_id;
        merchantReference = reservation.merchant_reference;

        const { data: attempt, error: attemptReadError } = await admin
            .from('gateway_payment_attempts')
            .select('*')
            .eq('id', attemptId)
            .maybeSingle();
        if (attemptReadError || !attempt ||
            attempt.provider !== 'pesapal' || attempt.purpose !== 'subscription' ||
            attempt.church_id !== profile.church_id ||
            attempt.invoice_id !== invoice.invoice_id ||
            Number(attempt.amount) !== Number(invoice.total_amount) ||
            attempt.currency !== invoice.currency) {
            throw new Error('The saved Pesapal subscription attempt does not match its invoice.');
        }

        const invoiceSummary = {
            invoice_id: invoice.invoice_id,
            invoice_number: invoice.invoice_number,
            billing_interval: invoice.billing_interval,
            member_count: invoice.member_count,
            total_amount: Number(invoice.total_amount),
            currency: invoice.currency
        };

        if (attempt.status === 'completed') {
            return res.status(200).json({
                success: true, already_completed: true,
                merchant_reference: merchantReference, invoice: invoiceSummary
            });
        }
        if (['failed', 'cancelled', 'reversed'].includes(String(attempt.status || '').toLowerCase())) {
            return res.status(409).json({
                success: false,
                terminal: true,
                error: 'This Pesapal subscription attempt is already closed. Refresh the invoice and start a new payment attempt.'
            });
        }

        const existingRedirect = attempt.metadata?.redirect_url;
        if (attempt.provider_transaction_id && safePesapalUrl(existingRedirect)) {
            return res.status(200).json({
                success: true, provider: 'pesapal',
                redirect_url: existingRedirect,
                order_tracking_id: attempt.provider_transaction_id,
                merchant_reference: merchantReference,
                amount: Number(attempt.amount), currency: attempt.currency,
                invoice: invoiceSummary, reused_attempt: true
            });
        }

        if (['submitting', 'ambiguous'].includes(String(attempt.metadata?.pesapal_submission_state || '').toLowerCase())) {
            return res.status(202).json({
                success: false, pending: true,
                merchant_reference: merchantReference,
                error: 'This same Pesapal order is still being prepared or needs reconciliation. Do not pay again and do not start another checkout.'
            });
        }

        // Compare-and-set on updated_at ensures only one request can submit an
        // order to Pesapal for this reserved merchant reference.
        const now = new Date().toISOString();
        const { data: claim, error: claimError } = await admin
            .from('gateway_payment_attempts')
            .update({
                metadata: {
                    ...(attempt.metadata || {}),
                    pesapal_submission_state: 'submitting',
                    pesapal_submission_started_at: now
                },
                updated_at: now
            })
            .eq('id', attempt.id)
            .eq('status', 'pending')
            .eq('updated_at', attempt.updated_at)
            .is('provider_transaction_id', null)
            .select('id')
            .maybeSingle();

        if (claimError || !claim) {
            const { data: latest } = await admin
                .from('gateway_payment_attempts')
                .select('provider_transaction_id, metadata, status')
                .eq('id', attempt.id)
                .maybeSingle();
            if (latest?.provider_transaction_id && safePesapalUrl(latest.metadata?.redirect_url)) {
                return res.status(200).json({
                    success: true, provider: 'pesapal',
                    redirect_url: latest.metadata.redirect_url,
                    order_tracking_id: latest.provider_transaction_id,
                    merchant_reference: merchantReference,
                    amount: Number(attempt.amount), currency: attempt.currency,
                    invoice: invoiceSummary, reused_attempt: true
                });
            }
            return res.status(202).json({
                success: false, pending: true, merchant_reference: merchantReference,
                error: 'This same subscription order is already being prepared. Do not pay again; check the same invoice shortly.'
            });
        }
        submissionWasClaimed = true;

        const order = await submitPlatformPesapalOrder(credentials, platformToken, {
            merchantReference,
            amount: attempt.amount,
            currency: attempt.currency,
            email: payerEmail,
            phone: String(profile.phone || ''),
            fullName: String(profile.full_name || authData.user.user_metadata?.full_name || 'Church Admin'),
            invoiceNumber: invoice.invoice_number
        });

        const savedAt = new Date().toISOString();
        const { data: savedAttempt, error: saveError } = await admin
            .from('gateway_payment_attempts')
            .update({
                provider_transaction_id: order.trackingId,
                provider_status: 'AWAITING_CUSTOMER',
                metadata: {
                    ...(attempt.metadata || {}),
                    pesapal_submission_state: 'submitted',
                    redirect_url: order.redirectUrl,
                    ipn_id: credentials.ipnId,
                    environment: credentials.environment
                },
                updated_at: savedAt
            })
            .eq('id', attempt.id)
            .eq('status', 'pending')
            .is('provider_transaction_id', null)
            .select('id')
            .maybeSingle();
        if (saveError || !savedAttempt) {
            console.error('[pesapal-subscription-checkout] Pesapal order was created but the tracking details were not saved:', saveError?.message || 'Concurrent update');
            return res.status(202).json({
                success: false, pending: true, merchant_reference: merchantReference,
                error: 'Pesapal may have created the subscription order, but BelieversMeet could not save its tracking details. Do not pay again; finance reconciliation is required.'
            });
        }

        return res.status(200).json({
            success: true, provider: 'pesapal',
            redirect_url: order.redirectUrl,
            order_tracking_id: order.trackingId,
            merchant_reference: merchantReference,
            amount: Number(attempt.amount), currency: attempt.currency,
            invoice: invoiceSummary
        });
    } catch (error) {
        console.error('[pesapal-subscription-checkout] failed:', error?.message || 'Unknown error');
        if (submissionWasClaimed && admin && attemptId) {
            try {
                const { data: attempt } = await admin.from('gateway_payment_attempts')
                    .select('metadata')
                    .eq('id', attemptId)
                    .maybeSingle();
                await admin.from('gateway_payment_attempts')
                    .update({
                        metadata: {
                            ...(attempt?.metadata || {}),
                            pesapal_submission_state: 'ambiguous',
                            pesapal_last_error_at: new Date().toISOString()
                        },
                        updated_at: new Date().toISOString()
                    })
                    .eq('id', attemptId)
                    .eq('status', 'pending')
                    .is('provider_transaction_id', null);
            } catch (saveError) {
                console.error('[pesapal-subscription-checkout] ambiguous state could not be saved:', saveError?.message || 'Unknown error');
            }
            return res.status(202).json({
                success: false, pending: true,
                merchant_reference: merchantReference,
                error: 'Pesapal may have received this order. Do not pay again or create another attempt; the same reference needs reconciliation.'
            });
        }
        return res.status(503).json({
            success: false,
            error: error?.message || 'Unable to initialize the platform subscription payment.'
        });
    }
}
