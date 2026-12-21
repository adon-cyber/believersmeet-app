import { randomUUID } from 'node:crypto';
import { getSupabaseAdmin, getSupabaseUserContext } from '../lib/supabase-admin.js';
import {
    getPlatformPesapalConfig,
    getPlatformPesapalToken,
    getSubscriptionIpnUrl,
    getSubscriptionCallbackUrl,
    resolvePlatformIpnId,
    validatePesapalIframeUrl,
    submitPlatformPesapalOrder
} from '../lib/pesapal-platform.js';

function getBody(req) {
    if (req.body && typeof req.body === 'object') return req.body;
    if (typeof req.body === 'string') {
        try { return JSON.parse(req.body); } catch { return null; }
    }
    return null;
}

function getBearerToken(req) {
    const value = req.headers?.authorization || req.headers?.Authorization;
    const match = /^Bearer\s+(.+)$/i.exec(String(value || '').trim());
    return match?.[1]?.trim() || null;
}

function normalizeRpcData(data) {
    return Array.isArray(data) ? data[0] : data;
}

function splitName(value) {
    const parts = String(value || '').trim().replace(/\s+/g, ' ').split(' ').filter(Boolean);
    return { first_name: parts[0] || 'Church', last_name: parts.slice(1).join(' ') };
}

function countryCode(value) {
    const normalized = String(value || '').trim().toUpperCase();
    return /^[A-Z]{2}$/.test(normalized) ? normalized : 'UG';
}

export default async function handler(req, res) {
    if (req.method !== 'POST') {
        res.setHeader('Allow', 'POST');
        return res.status(405).json({ success: false, error: 'Method not allowed.' });
    }

    let admin;
    let attemptId = null;
    let leaseId = null;
    let submissionMayHaveReachedPesapal = false;
    try {
        const body = getBody(req);
        const accessToken = getBearerToken(req);
        if (!body || !accessToken) {
            return res.status(400).json({ success: false, error: 'A signed-in Church Admin session and valid checkout request are required.' });
        }

        const requestId = String(body.request_id || '').trim();
        const billingInterval = String(body.billing_interval || '').trim().toLowerCase();
        const invoiceId = body.invoice_id ? String(body.invoice_id).trim() : null;
        if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(requestId)) {
            return res.status(400).json({ success: false, error: 'A valid checkout request ID is required.' });
        }
        if (!['monthly', 'two_months', 'quarterly', 'six_months', 'annual'].includes(billingInterval)) {
            return res.status(400).json({ success: false, error: 'Choose a billing term of 1, 2, 3, 6 or 12 months.' });
        }
        if (invoiceId && !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(invoiceId)) {
            return res.status(400).json({ success: false, error: 'The selected invoice ID is invalid.' });
        }

        admin = getSupabaseAdmin();
        const { data: authData, error: authError } = await admin.auth.getUser(accessToken);
        if (authError || !authData?.user) {
            return res.status(401).json({ success: false, error: 'Your sign-in session has expired. Sign in again.' });
        }

        const userClient = getSupabaseUserContext(accessToken);
        const { data: beginData, error: beginError } = await userClient.rpc('begin_church_subscription_checkout', {
            p_request_id: requestId,
            p_billing_interval: billingInterval,
            p_invoice_id: invoiceId
        });
        if (beginError) {
            return res.status(409).json({ success: false, error: beginError.message || 'Subscription checkout could not be prepared.' });
        }

        const begin = normalizeRpcData(beginData);
        attemptId = begin?.attempt_id || null;
        if (!begin || !attemptId) {
            throw new Error('The subscription checkout reservation did not return an attempt ID.');
        }

        if (begin.state === 'ready' && begin.redirect_url) {
            return res.status(200).json({
                success: true,
                existing_checkout: true,
                attempt_id: attemptId,
                redirect_url: begin.redirect_url,
                merchant_reference: begin.merchant_reference,
                amount: begin.amount,
                currency: begin.currency
            });
        }
        if (begin.state === 'completed') {
            return res.status(200).json({ success: true, already_paid: true, attempt_id: attemptId, message: 'This subscription invoice is already paid.' });
        }
        if (['submitting', 'review'].includes(begin.state)) {
            return res.status(202).json({
                success: false,
                pending: true,
                review_required: begin.state === 'review',
                attempt_id: attemptId,
                error: begin.message || 'An existing payment attempt is being processed. Do not submit another payment.'
            });
        }
        if (begin.state === 'failed') {
            return res.status(409).json({
                success: false,
                attempt_failed: true,
                attempt_id: attemptId,
                error: begin.message || 'This payment attempt failed. Start a fresh checkout.'
            });
        }
        if (begin.state !== 'reserved') {
            throw new Error('The subscription checkout attempt is in an unexpected state.');
        }

        leaseId = randomUUID();
        const { data: claimData, error: claimError } = await admin.rpc('claim_church_subscription_checkout', {
            p_attempt_id: attemptId,
            p_lease_id: leaseId
        });
        if (claimError) throw new Error(claimError.message || 'Could not securely claim this checkout.');
        const claim = normalizeRpcData(claimData);
        if (claim?.state === 'ready' && claim.redirect_url) {
            return res.status(200).json({ success: true, existing_checkout: true, attempt_id: attemptId, redirect_url: claim.redirect_url, merchant_reference: begin.merchant_reference });
        }
        if (claim?.state !== 'submitting') {
            return res.status(202).json({ success: false, pending: true, attempt_id: attemptId, error: 'This checkout is already being processed. Do not pay again.' });
        }

        const { data: profile, error: profileError } = await admin
            .from('profiles')
            .select('church_id, full_name, email, phone')
            .eq('id', authData.user.id)
            .maybeSingle();
        if (profileError || !profile?.church_id || profile.church_id !== claim.church_id) {
            throw new Error('The signed-in Church Admin profile could not be matched to this checkout.');
        }
        const church = {
            name: String(claim.church_name || '').trim(),
            country_code: claim.country_code || 'UG'
        };
        if (!church.name) {
            throw new Error('The secure checkout reservation did not include the church billing identity.');
        }

        const email = String(profile.email || authData.user.email || '').trim().toLowerCase();
        if (!email || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
            throw new Error('A verified email address is required for subscription checkout. Update the Church Admin account first.');
        }
        const phone = String(profile.phone || authData.user.phone || '').trim();
        const name = splitName(profile.full_name || church.name);
        const config = getPlatformPesapalConfig();
        const token = await getPlatformPesapalToken(config);
        const ipnUrl = getSubscriptionIpnUrl();
        const notificationId = await resolvePlatformIpnId(config, token, ipnUrl);
        const callbackUrl = getSubscriptionCallbackUrl(attemptId);
        const cancellationUrl = new URL('/subscriptions.html', callbackUrl).toString();

        const payload = {
            id: claim.merchant_reference,
            currency: claim.currency,
            amount: Number(claim.amount),
            description: ('BelieversMeet Church Subscription - ' + String(claim.invoice_number || '')).slice(0, 100),
            callback_url: callbackUrl,
            cancellation_url: cancellationUrl,
            redirect_mode: 'PARENT_WINDOW',
            notification_id: notificationId,
            account_number: String(claim.invoice_number || claim.merchant_reference).slice(0, 50),
            billing_address: {
                email_address: email,
                phone_number: phone || undefined,
                country_code: countryCode(church.country_code),
                first_name: name.first_name,
                last_name: name.last_name
            }
        };

        // From this point, a network failure can be ambiguous: Pesapal may have
        // accepted the order even if the server did not receive its response.
        submissionMayHaveReachedPesapal = true;
        const order = await submitPlatformPesapalOrder(config, token, payload);
        const iframeUrl = validatePesapalIframeUrl(order.redirect_url, config.environment);
        const urlTrackingId = new URL(iframeUrl).searchParams.get('OrderTrackingId');
        if (urlTrackingId !== String(order.order_tracking_id)) {
            throw new Error('Pesapal iframe URL tracking ID does not match its order response.');
        }

        const { data: finalizedData, error: finalizeError } = await admin.rpc('finalize_church_subscription_checkout', {
            p_attempt_id: attemptId,
            p_lease_id: leaseId,
            p_tracking_id: String(order.order_tracking_id),
            p_redirect_url: iframeUrl
        });
        if (finalizeError) throw new Error(finalizeError.message || 'Pesapal accepted the order but its checkout record could not be finalized.');
        const finalized = normalizeRpcData(finalizedData);
        if (finalized?.state === 'completed') {
            return res.status(200).json({
                success: true,
                already_paid: true,
                attempt_id: attemptId,
                message: 'Pesapal already confirmed this subscription payment.'
            });
        }
        if (finalized?.state !== 'ready') {
            throw new Error('Pesapal accepted the order but BelieversMeet could not confirm the saved checkout. Do not pay again.');
        }

        return res.status(200).json({
            success: true,
            attempt_id: attemptId,
            merchant_reference: claim.merchant_reference,
            redirect_url: iframeUrl,
            amount: Number(claim.amount),
            currency: claim.currency,
            invoice_number: claim.invoice_number,
            billing_period_start: claim.billing_period_start,
            billing_period_end: claim.billing_period_end
        });
    } catch (error) {
        console.error('[subscription-checkout] failed:', {
            stage: submissionMayHaveReachedPesapal ? 'provider_submission_or_finalize' : 'pre_provider_submission',
            message: error?.message || 'Unknown error'
        });
        if (admin && attemptId && leaseId) {
            try {
                await admin.rpc('fail_church_subscription_checkout', {
                    p_attempt_id: attemptId,
                    p_lease_id: leaseId,
                    p_error: String(error?.message || 'Checkout failed').slice(0, 450),
                    p_ambiguous: submissionMayHaveReachedPesapal
                });
            } catch (finalizeError) {
                console.error('[subscription-checkout] attempt finalization failed:', finalizeError?.message || 'Unknown error');
            }
        }
        return res.status(error?.statusCode || 500).json({
            success: false,
            checkout_submission_started: submissionMayHaveReachedPesapal,
            attempt_id: attemptId,
            error: submissionMayHaveReachedPesapal
                ? 'Pesapal may have received this order. Do not retry or pay again. Check subscription payment history or contact BelieversMeet support.'
                : (error?.message || 'Subscription checkout could not be started.')
        });
    }
}
