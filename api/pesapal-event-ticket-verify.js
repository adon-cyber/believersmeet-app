import { getSupabaseAdmin } from '../lib/supabase-admin.js';
import { isValidMinorUnitExponent, toMinorUnits } from '../lib/event-ticket-currency.js';
import { classifyEventTicketAccountingOutcome } from '../lib/event-ticket-accounting-outcomes.js';

function getRequestBody(req) {
    if (req.body && typeof req.body === 'object') return req.body;
    if (typeof req.body === 'string') {
        try { return JSON.parse(req.body); } catch { return null; }
    }
    return null;
}

function getBearerToken(req) {
    const header = req.headers?.authorization || req.headers?.Authorization;
    if (!header) return null;
    const match = /^Bearer\s+(.+)$/i.exec(String(header).trim());
    if (!match) throw new Error('Invalid authorization header.');
    return match[1].trim();
}

function requirePreviewAndReleaseFlags() {
    if ((process.env.VERCEL_ENV || '').trim().toLowerCase() !== 'preview') {
        const error = new Error('Event-ticket verification is restricted to Vercel Preview deployments.');
        error.statusCode = 403;
        throw error;
    }
    // Verification remains enabled for recovery after new checkout is paused.
    // Only the accounting release gate is required here.
    if (process.env.EVENT_TICKET_ACCOUNTING_READY !== 'true') {
        const error = new Error('Paid event-ticket verification/fulfillment is awaiting the deferred-revenue accounting release.');
        error.statusCode = 503;
        throw error;
    }
}

function getPesapalBaseUrl(environment) {
    if (environment === 'live') return 'https://pay.pesapal.com/v3';
    if (environment === 'sandbox' || !environment) return 'https://cybqa.pesapal.com/pesapalv3';
    throw new Error('Unsupported Pesapal environment setting.');
}

async function fetchPesapalJsonWithTimeout(url, options, label, allowPending = false, timeoutMs = 15000) {
    const controller = new AbortController();
    const timeoutId = setTimeout(() => controller.abort(), timeoutMs);

    try {
        const response = await fetch(url, {
            ...options,
            signal: controller.signal
        });
        const responseText = await response.text();
        let payload;
        try {
            payload = JSON.parse(responseText);
        } catch {
            throw new Error(`${label} returned an unreadable response.`);
        }

        const status = String(payload?.status ?? '');
        const message = String(payload?.error?.message || payload?.message || '').trim();
        if (response.ok && allowPending && status === '500' && message.toLowerCase() === 'pending payment') {
            return { __pesapalPendingPayment: true };
        }
        if (!response.ok || status !== '200') {
            throw new Error(`${label}: ${(message || 'request failed').slice(0, 180)}`);
        }
        return payload;
    } catch (error) {
        if (controller.signal.aborted || error?.name === 'AbortError' || error?.name === 'TimeoutError') {
            const timeoutError = new Error(
                `${label} timed out. No payment status was changed; check the existing payment again shortly. Do not submit another payment.`
            );
            timeoutError.statusCode = 503;
            timeoutError.code = 'PESAPAL_TIMEOUT';
            throw timeoutError;
        }
        throw error;
    } finally {
        clearTimeout(timeoutId);
    }
}

async function getPesapalToken(key, secret, baseUrl) {
    const data = await fetchPesapalJsonWithTimeout(`${baseUrl}/api/Auth/RequestToken`, {
        method: 'POST',
        headers: { Accept: 'application/json', 'Content-Type': 'application/json' },
        body: JSON.stringify({ consumer_key: key, consumer_secret: secret })
    }, 'Pesapal authentication', false, 12000);
    if (!data.token) throw new Error('Pesapal authentication did not return an access token.');
    return data.token;
}

function mapStatus(value) {
    const status = String(value || '').trim().toUpperCase();
    if (status === 'COMPLETED') return 'COMPLETED';
    if (status === 'FAILED') return 'FAILED';
    if (status === 'REVERSED') return 'REVERSED';
    if (status === 'PENDING' || status === 'PROCESSING') return 'PENDING';
    // Pesapal defines INVALID separately from FAILED. It requires review,
    // not automatic terminal failure or ticket-order cancellation.
    return null;
}

function validReference(value) {
    return /^BM-TICKET-[0-9a-f-]{36}$/i.test(value);
}

async function getOrder(admin, transactionId) {
    const { data, error } = await admin
        .from('event_ticket_orders')
        .select('id, church_id, event_id, buyer_user_id, merchant_reference, transaction_id, amount, currency_code, currency_minor_unit_exponent, payment_status, ticket_status, pesapal_redirect_url')
        .eq('transaction_id', transactionId)
        .maybeSingle();
    if (error || !data) throw new Error('No ticket order is linked to this payment.');
    return data;
}

async function accountAndFulfill(admin, transactionId, providerStatus) {
    let reversalAccountingOutcome = 'not_applicable';

    if (providerStatus === 'COMPLETED' || providerStatus === 'REVERSED') {
        const { data: accounting, error: accountingError } = await admin.rpc('accounting_process_event_ticket_transaction', {
            p_transaction_id: transactionId
        });
        const accountingOutcome = classifyEventTicketAccountingOutcome(
            providerStatus,
            accounting,
            accountingError
        );

        // A completed receipt may already have been posted by an idempotent replay.
        if (providerStatus === 'COMPLETED' && accountingOutcome !== 'accepted') {
            const reason = accountingError?.message || (accounting?.status === 'requires_review' ? 'Deferred-revenue accounting requires review.' : 'Unexpected deferred-revenue accounting response.');
            await admin.rpc('event_ticket_mark_fulfillment_failed', {
                p_transaction_id: transactionId,
                p_error: `Verified payment saved; ticket issuance is held pending accounting: ${reason}`.slice(0, 950)
            });
            throw new Error('Payment is verified, but deferred-revenue accounting is not ready. The ticket has not been issued yet.');
        }

        if (providerStatus === 'REVERSED') {
            reversalAccountingOutcome = accountingOutcome;
        }
    }

    const { data: fulfillment, error: fulfillmentError } = await admin.rpc('event_ticket_process_verified_transaction', {
        p_transaction_id: transactionId
    });
    if (fulfillmentError || !fulfillment || typeof fulfillment.ticket_status !== 'string') {
        if (providerStatus === 'COMPLETED') {
            await admin.rpc('event_ticket_mark_fulfillment_failed', {
                p_transaction_id: transactionId,
                p_error: `Payment is verified; ticket fulfillment failed: ${(fulfillmentError?.message || 'unexpected response').slice(0, 700)}`
            });
        }
        throw new Error('Payment status was saved, but ticket fulfillment needs a retry or manual review.');
    }

    if (providerStatus === 'REVERSED') {
        if (
            fulfillment.payment_status !== 'REVERSED' ||
            fulfillment.ticket_status !== 'REVOKED' ||
            fulfillment.attendee_cleanup_required !== false
        ) {
            throw new Error('The reversal was verified, but ticket revocation or attendee cleanup is incomplete. Retry is required.');
        }
        if (reversalAccountingOutcome !== 'manual_review') {
            throw new Error('The ticket is revoked, but reversal accounting did not return the expected manual-review state. Retry or manual review is required.');
        }
        return {
            ...fulfillment,
            accounting_review_required: true,
            accounting_status: 'requires_review',
            automatic_reversal: false
        };
    }

    return fulfillment;
}

export default async function handler(req, res) {
    if (req.method !== 'POST') {
        res.setHeader('Allow', 'POST');
        return res.status(405).json({ success: false, error: 'Method not allowed.' });
    }

    let stage = 'request_validation';
    try {
        requirePreviewAndReleaseFlags();
        const body = getRequestBody(req);
        if (!body) return res.status(400).json({ success: false, error: 'A valid JSON request body is required.' });
        const accessToken = getBearerToken(req);
        if (!accessToken) return res.status(401).json({ success: false, error: 'Sign in to verify your event-ticket payment.' });
        const admin = getSupabaseAdmin();
        const { data: authData, error: authError } = await admin.auth.getUser(accessToken);
        if (authError || !authData?.user) return res.status(401).json({ success: false, error: 'Your sign-in session has expired. Please sign in again.' });

        const merchantReference = String(body.merchant_reference || '').trim();
        const trackingId = String(body.order_tracking_id || '').trim();
        if (!validReference(merchantReference)) return res.status(400).json({ success: false, error: 'A valid event-ticket merchant reference is required.' });
        if (trackingId.length < 8 || trackingId.length > 120 || !/^[a-zA-Z0-9-]+$/.test(trackingId)) {
            return res.status(400).json({ success: false, error: 'A valid Pesapal tracking ID is required.' });
        }

        stage = 'transaction_lookup';
        const { data: transaction, error: transactionError } = await admin
            .from('transactions')
            .select('id, church_id, user_id, merchant_reference, pesapal_tracking_id, amount, currency, payment_type, payment_method, status')
            .eq('merchant_reference', merchantReference)
            .maybeSingle();
        if (transactionError || !transaction) return res.status(transactionError ? 500 : 404).json({ success: false, error: 'Event-ticket payment reference was not found.' });
        if (transaction.payment_type !== 'event_ticket' || String(transaction.payment_method || '').toLowerCase() !== 'pesapal') {
            return res.status(409).json({ success: false, error: 'This reference does not belong to an event-ticket Pesapal payment.' });
        }
        if (transaction.pesapal_tracking_id && transaction.pesapal_tracking_id !== trackingId) return res.status(409).json({ success: false, error: 'The tracking ID does not match this ticket payment.' });

        stage = 'ticket_order_lookup';
        const order = await getOrder(admin, transaction.id);
        if (order.buyer_user_id !== authData.user.id) return res.status(404).json({ success: false, error: 'Event-ticket payment reference was not found.' });
        const currency = String(order.currency_code || '').trim().toUpperCase();
        const rawExponent = order.currency_minor_unit_exponent;
        const exponentIsValid = isValidMinorUnitExponent(rawExponent);
        const exponent = exponentIsValid ? Number(rawExponent) : null;
        const orderMinorAmount = toMinorUnits(order.amount, exponent);
        const transactionMinorAmount = toMinorUnits(transaction.amount, exponent);
        if (!/^[A-Z]{3}$/.test(currency) || !exponentIsValid ||
            order.merchant_reference !== transaction.merchant_reference ||
            order.church_id !== transaction.church_id ||
            order.buyer_user_id !== transaction.user_id ||
            currency !== String(transaction.currency || '').trim().toUpperCase() ||
            orderMinorAmount === null ||
            transactionMinorAmount === null ||
            orderMinorAmount !== transactionMinorAmount) {
            return res.status(409).json({ success: false, error: 'The ticket order, payment transaction and currency precision snapshot do not match.' });
        }

        stage = 'church_credentials_lookup';
        const { data: church, error: churchError } = await admin
            .from('churches')
            .select('id, pesapal_consumer_key, pesapal_consumer_secret, pesapal_env')
            .eq('id', transaction.church_id)
            .maybeSingle();
        if (churchError || !church?.pesapal_consumer_key || !church?.pesapal_consumer_secret) throw new Error('The church Pesapal credentials are unavailable.');

        const baseUrl = getPesapalBaseUrl((process.env.VERCEL_ENV || '').toLowerCase() === 'preview' ? 'sandbox' : (church.pesapal_env || 'sandbox'));
        stage = 'pesapal_authentication';
        const token = await getPesapalToken(church.pesapal_consumer_key.trim(), church.pesapal_consumer_secret.trim(), baseUrl);
        const statusUrl = new URL(`${baseUrl}/api/Transactions/GetTransactionStatus`);
        statusUrl.searchParams.set('orderTrackingId', trackingId);
        stage = 'pesapal_status_request';
        const statusData = await fetchPesapalJsonWithTimeout(statusUrl.toString(), {
            method: 'GET',
            headers: { Accept: 'application/json', 'Content-Type': 'application/json', Authorization: `Bearer ${token}` }
        }, 'Pesapal transaction status', true, 18000);
        stage = 'pesapal_status_response';

        if (statusData.__pesapalPendingPayment === true) {
            if (!transaction.pesapal_tracking_id || transaction.pesapal_tracking_id !== trackingId) return res.status(409).json({ success: false, error: 'Pesapal reports pending payment, but its tracking ID cannot be securely matched to this ticket order.' });
            const { data: latest, error: latestError } = await admin
                .from('transactions')
                .select('status, merchant_reference, pesapal_tracking_id, amount, currency')
                .eq('id', transaction.id)
                .maybeSingle();
            if (latestError || !latest || latest.merchant_reference !== merchantReference || latest.pesapal_tracking_id !== trackingId) return res.status(409).json({ success: false, error: 'The latest ticket-payment record could not be securely matched.' });
            const latestOrder = await getOrder(admin, transaction.id);
            return res.status(200).json({ success: true, verified: true, status: latest.status, ticket_status: latestOrder.ticket_status, merchant_reference: merchantReference, order_tracking_id: trackingId, amount: Number(latest.amount), currency: String(latestOrder.currency_code || currency).toUpperCase() });
        }

        if (String(statusData.merchant_reference || '') !== transaction.merchant_reference) return res.status(409).json({ success: false, error: 'Pesapal returned a merchant reference that does not match this ticket payment.' });
        if (statusData.order_tracking_id && String(statusData.order_tracking_id) !== trackingId) return res.status(409).json({ success: false, error: 'Pesapal returned a tracking ID that does not match this ticket payment.' });
        if (String(statusData.currency || '').trim().toUpperCase() !== currency) return res.status(409).json({ success: false, error: 'Pesapal currency does not match the ticket order currency.' });
        const storedAmount = toMinorUnits(transaction.amount, exponent);
        const returnedAmount = toMinorUnits(statusData.amount, exponent);
        if (storedAmount === null || returnedAmount === null || storedAmount !== returnedAmount) return res.status(409).json({ success: false, error: 'Pesapal amount does not match the ticket price.' });
        const providerDescription = String(statusData.payment_status_description || '').trim().toUpperCase();
        const hasProviderStatusCode = statusData.status_code !== null
            && statusData.status_code !== undefined
            && String(statusData.status_code).trim() !== '';
        const providerStatusCode = hasProviderStatusCode ? Number(statusData.status_code) : null;
        if (providerDescription === 'INVALID' || (hasProviderStatusCode && providerStatusCode === 0)) {
            const latestOrder = await getOrder(admin, transaction.id);
            console.warn('[event-ticket-verify] Pesapal returned INVALID; local payment state left unchanged for review.', {
                referenceSuffix: String(merchantReference).slice(-8),
                previousStatus: transaction.status,
                providerStatus: 'INVALID',
                providerStatusCode: Number.isFinite(providerStatusCode) ? providerStatusCode : null
            });
            return res.status(200).json({
                success: true,
                verified: true,
                status: transaction.status,
                ticket_status: latestOrder.ticket_status,
                order_id: latestOrder.id,
                merchant_reference: merchantReference,
                order_tracking_id: trackingId,
                amount: Number(transaction.amount),
                currency,
                payment_review_required: true,
                provider_status: 'INVALID',
                message: 'Pesapal returned an INVALID transaction status. BelieversMeet has not treated this as a confirmed card failure or issued a ticket. Do not pay again. The attempt requires review with Pesapal before another payment is started.'
            });
        }

        console.info('[event-ticket-verify] Pesapal transaction status received.', {
            referenceSuffix: String(merchantReference).slice(-8),
            providerStatus: providerDescription.slice(0, 24),
            providerStatusCode: Number.isFinite(providerStatusCode) ? providerStatusCode : null
        });

        const providerStatus = mapStatus(providerDescription);
        if (!providerStatus) return res.status(502).json({ success: false, error: 'Pesapal returned an unrecognized payment status. Do not pay again while the provider response is reviewed.' });

        let nextStatus = providerStatus;
        if (transaction.status === 'COMPLETED' && providerStatus !== 'REVERSED') nextStatus = 'COMPLETED';
        if (transaction.status === 'REVERSED') nextStatus = 'REVERSED';
        if (transaction.status === 'FAILED' && providerStatus === 'PENDING') nextStatus = 'FAILED';

        stage = 'transaction_status_update';
        let transactionUpdate = admin
            .from('transactions')
            .update({ status: nextStatus, pesapal_tracking_id: trackingId, updated_at: new Date().toISOString() })
            .eq('id', transaction.id)
            .eq('status', transaction.status);

        // Compare the tracking-ID snapshot too. If the initial checkout could not
        // persist its provider response, only one concurrent verifier may attach
        // the missing tracking ID to this transaction.
        transactionUpdate = transaction.pesapal_tracking_id
            ? transactionUpdate.eq('pesapal_tracking_id', trackingId)
            : transactionUpdate.is('pesapal_tracking_id', null);

        const { data: updatedTransaction, error: updateError } = await transactionUpdate
            .select('id')
            .maybeSingle();

        if (updateError) {
            console.error('[event-ticket-verify] verified status could not be saved:', updateError.message);
            return res.status(503).json({
                success: false,
                verified: true,
                retryable: true,
                error: 'Pesapal returned a verified status, but BelieversMeet could not save it yet. Check this same ticket payment again; do not submit another payment.'
            });
        }

        if (!updatedTransaction) {
            return res.status(409).json({
                success: false,
                verified: true,
                retryable: true,
                error: 'The ticket-payment status changed while this check was in progress. Check this same payment again; do not submit another payment.'
            });
        }

        let fulfillment = null;
        if (['COMPLETED', 'FAILED', 'REVERSED'].includes(nextStatus)) {
            stage = 'ticket_accounting_and_fulfillment';
            fulfillment = await accountAndFulfill(admin, transaction.id, nextStatus);
        }

        const latestOrder = await getOrder(admin, transaction.id);
        return res.status(200).json({
            success: true,
            verified: true,
            status: nextStatus,
            ticket_status: latestOrder.ticket_status,
            order_id: latestOrder.id,
            merchant_reference: merchantReference,
            order_tracking_id: trackingId,
            amount: Number(transaction.amount),
            currency,
            fulfillment,
            accounting_review_required: nextStatus === 'REVERSED' && fulfillment?.accounting_review_required === true,
            accounting_status: nextStatus === 'REVERSED' ? (fulfillment?.accounting_status || null) : null
        });
    } catch (error) {
        const providerTimedOut = error?.code === 'PESAPAL_TIMEOUT';
        console.error('[event-ticket-verify] failed:', {
            stage,
            code: providerTimedOut ? 'PESAPAL_TIMEOUT' : undefined,
            message: providerTimedOut
                ? 'Pesapal did not respond before the verification timeout.'
                : (error?.message || 'Unknown error')
        });
        return res.status(providerTimedOut ? 503 : (error.statusCode || 500)).json({
            success: false,
            verified: stage !== 'request_validation',
            retryable: providerTimedOut,
            payment_state_unchanged: providerTimedOut,
            error: providerTimedOut
                ? 'Pesapal is taking longer than expected to respond. BelieversMeet has not changed the payment status or issued a ticket. Check this existing payment again shortly. Do not submit another payment.'
                : (error?.message || 'Unable to verify this event-ticket payment. Please retry shortly.')
        });
    }
}
