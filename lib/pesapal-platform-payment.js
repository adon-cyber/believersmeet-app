import { randomUUID } from 'node:crypto';

const SANDBOX_BASE_URL = 'https://cybqa.pesapal.com/pesapalv3';
const LIVE_BASE_URL = 'https://pay.pesapal.com/v3';
const REQUEST_TIMEOUT_MS = 18000;

function deploymentName() {
    return String(process.env.VERCEL_ENV || 'development').trim().toLowerCase();
}

function publicHttpsUrl(value, variableName, expectedPath) {
    let parsed;
    try {
        parsed = new URL(String(value || '').trim());
    } catch {
        throw new Error(`BelieversMeet platform Pesapal configuration is missing or invalid: ${variableName}.`);
    }
    if (parsed.protocol !== 'https:' || parsed.username || parsed.password || parsed.hash ||
        parsed.pathname.replace(/\/+$/, '') !== expectedPath) {
        throw new Error(`${variableName} must be a public HTTPS URL ending in ${expectedPath}.`);
    }
    return parsed;
}

export function getPlatformPesapalCredentials({ requireIpnId = true } = {}) {
    const deployment = deploymentName();
    const configuredEnvironment = String(process.env.PESAPAL_PLATFORM_ENV || '').trim().toLowerCase();
    const environment = configuredEnvironment || (deployment === 'production' ? 'live' : 'sandbox');
    const isProduction = deployment === 'production';

    if (!['sandbox', 'live'].includes(environment)) {
        throw new Error('BelieversMeet platform Pesapal environment must be sandbox or live.');
    }
    if (!isProduction && environment !== 'sandbox') {
        throw new Error('Development and Preview deployments are restricted to BelieversMeet Pesapal Sandbox.');
    }
    if (isProduction && environment !== 'live') {
        throw new Error('Production platform Pesapal checkout requires the live merchant environment.');
    }

    const consumerKey = String(process.env.PESAPAL_PLATFORM_CONSUMER_KEY || '').trim();
    const consumerSecret = String(process.env.PESAPAL_PLATFORM_CONSUMER_SECRET || '').trim();
    const ipnId = String(process.env.PESAPAL_PLATFORM_IPN_ID || '').trim();

    if (consumerKey.length < 8 || consumerSecret.length < 8) {
        throw new Error('BelieversMeet platform Pesapal credentials are not configured in this Vercel environment.');
    }
    if (requireIpnId && !/^[0-9a-f-]{36}$/i.test(ipnId)) {
        throw new Error('BelieversMeet platform Pesapal IPN is not registered. Run the Preview IPN setup from an authorized Platform Super Admin session.');
    }

    const ipnUrl = publicHttpsUrl(
        process.env.PESAPAL_PLATFORM_IPN_URL,
        'PESAPAL_PLATFORM_IPN_URL',
        '/api/pesapal-subscription-ipn'
    );
    const callbackUrl = publicHttpsUrl(
        process.env.PESAPAL_PLATFORM_CALLBACK_URL,
        'PESAPAL_PLATFORM_CALLBACK_URL',
        '/subscription.html'
    );
    if (ipnUrl.origin !== callbackUrl.origin || ipnUrl.search || callbackUrl.search) {
        throw new Error('BelieversMeet platform Pesapal callback and IPN URLs must share one deployment origin and must not contain query strings.');
    }

    return {
        consumerKey,
        consumerSecret,
        ipnId: ipnId || null,
        ipnUrl: ipnUrl.toString(),
        callbackUrl: callbackUrl.toString(),
        environment,
        baseUrl: environment === 'live' ? LIVE_BASE_URL : SANDBOX_BASE_URL
    };
}

async function fetchPesapal(url, options, label, timeoutMs = REQUEST_TIMEOUT_MS) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    try {
        const response = await fetch(url, { ...options, signal: controller.signal });
        const raw = await response.text();
        let data;
        try {
            data = raw ? JSON.parse(raw) : {};
        } catch {
            throw new Error(`${label} returned an unreadable response.`);
        }
        if (response.ok && String(data?.status || '') === '500' &&
            String(data?.error?.message || data?.message || '').trim().toLowerCase() === 'pending payment') {
            return { pending: true, data };
        }
        if (!response.ok || (data?.status !== undefined && String(data.status) !== '200')) {
            const message = String(data?.error?.message || data?.message || `${label} failed.`).slice(0, 180);
            throw new Error(`${label}: ${message}`);
        }
        return { pending: false, data };
    } catch (error) {
        if (controller.signal.aborted || error?.name === 'AbortError' || error?.name === 'TimeoutError') {
            const timeoutError = new Error(`${label} timed out. Do not start another payment; check the same subscription attempt.`);
            timeoutError.code = 'PESAPAL_TIMEOUT';
            throw timeoutError;
        }
        throw error;
    } finally {
        clearTimeout(timer);
    }
}

export async function getPlatformPesapalToken(credentials) {
    const result = await fetchPesapal(
        `${credentials.baseUrl}/api/Auth/RequestToken`,
        {
            method: 'POST',
            headers: { Accept: 'application/json', 'Content-Type': 'application/json' },
            body: JSON.stringify({
                consumer_key: credentials.consumerKey,
                consumer_secret: credentials.consumerSecret
            })
        },
        'BelieversMeet platform Pesapal authentication',
        12000
    );
    if (!result.data?.token) throw new Error('Pesapal did not return a platform access token.');
    return result.data.token;
}

export async function getPlatformPesapalRegisteredIpns(credentials, token) {
    const result = await fetchPesapal(
        `${credentials.baseUrl}/api/URLSetup/GetIpnList`,
        {
            method: 'GET',
            headers: { Accept: 'application/json', Authorization: `Bearer ${token}` }
        },
        'BelieversMeet platform Pesapal IPN lookup',
        12000
    );
    if (!Array.isArray(result.data)) throw new Error('Pesapal returned an unexpected IPN registration list.');
    return result.data;
}

function isActiveIpn(entry) {
    const status = String(entry?.status ?? '');
    const ipnStatus = entry?.ipn_status;
    const validResponse = status === '200' || (status === '1' && Number(ipnStatus) === 1);
    return validResponse &&
        (ipnStatus === null || ipnStatus === undefined || Number(ipnStatus) === 1) &&
        (entry?.error === null || entry?.error === undefined) &&
        typeof entry?.ipn_id === 'string' &&
        Boolean(entry.ipn_id.trim()) &&
        typeof entry?.url === 'string';
}

export async function ensurePlatformPesapalIpn(credentials, token) {
    const registered = await getPlatformPesapalRegisteredIpns(credentials, token);
    const matches = registered.filter((entry) => isActiveIpn(entry) &&
        (() => {
            try {
                const a = new URL(entry.url);
                const b = new URL(credentials.ipnUrl);
                return a.origin === b.origin &&
                    a.pathname.replace(/\/+$/, '') === b.pathname.replace(/\/+$/, '') &&
                    a.search === b.search;
            } catch { return false; }
        })());

    if (matches.length > 1) {
        throw new Error('Multiple active Pesapal IPN registrations match the BelieversMeet platform endpoint. Manual review is required.');
    }
    if (matches.length === 1) {
        return { ipn_id: matches[0].ipn_id.trim(), created: false };
    }

    const result = await fetchPesapal(
        `${credentials.baseUrl}/api/URLSetup/RegisterIPN`,
        {
            method: 'POST',
            headers: {
                Accept: 'application/json',
                'Content-Type': 'application/json',
                Authorization: `Bearer ${token}`
            },
            body: JSON.stringify({ url: credentials.ipnUrl, ipn_notification_type: 'GET' })
        },
        'BelieversMeet platform Pesapal IPN registration',
        15000
    );
    const data = result.data;
    if (typeof data?.ipn_id !== 'string' || !data.ipn_id.trim() || Number(data.ipn_status) !== 1 ||
        (data.error !== null && data.error !== undefined)) {
        throw new Error('Pesapal did not confirm an active BelieversMeet platform IPN registration.');
    }
    const returned = new URL(data.url);
    const requested = new URL(credentials.ipnUrl);
    if (returned.origin !== requested.origin ||
        returned.pathname.replace(/\/+$/, '') !== requested.pathname.replace(/\/+$/, '') ||
        returned.search !== requested.search) {
        throw new Error('Pesapal registered a different platform IPN URL.');
    }
    return { ipn_id: data.ipn_id.trim(), created: true };
}

export async function submitPlatformPesapalOrder(credentials, token, {
    merchantReference, amount, currency, email, phone, fullName, invoiceNumber
}) {
    const names = String(fullName || 'Church Admin').trim().split(/\s+/);
    const result = await fetchPesapal(
        `${credentials.baseUrl}/api/Transactions/SubmitOrderRequest`,
        {
            method: 'POST',
            headers: {
                Accept: 'application/json',
                'Content-Type': 'application/json',
                Authorization: `Bearer ${token}`
            },
            body: JSON.stringify({
                id: merchantReference,
                currency,
                amount: Number(amount),
                description: `BelieversMeet subscription ${invoiceNumber}`.slice(0, 100),
                callback_url: credentials.callbackUrl,
                redirect_mode: 'PARENT_WINDOW',
                notification_id: credentials.ipnId,
                billing_address: {
                    email_address: email,
                    phone_number: phone || '',
                    country_code: 'UG',
                    first_name: names[0] || 'Church',
                    last_name: names.slice(1).join(' ') || 'Admin'
                }
            })
        },
        'BelieversMeet platform Pesapal subscription order submission'
    );
    const data = result.data;
    if (!data?.redirect_url || !data?.order_tracking_id ||
        (data.merchant_reference && data.merchant_reference !== merchantReference)) {
        throw new Error('Pesapal did not return a matching subscription payment URL and tracking ID.');
    }
    let redirect;
    try { redirect = new URL(data.redirect_url); } catch {
        throw new Error('Pesapal returned an invalid subscription payment URL.');
    }
    if (redirect.protocol !== 'https:' ||
        !(redirect.hostname === 'pesapal.com' || redirect.hostname.endsWith('.pesapal.com'))) {
        throw new Error('Pesapal returned an untrusted subscription payment URL.');
    }
    return { redirectUrl: redirect.toString(), trackingId: String(data.order_tracking_id) };
}

export async function getPlatformPesapalTransactionStatus(credentials, token, trackingId) {
    const url = new URL(`${credentials.baseUrl}/api/Transactions/GetTransactionStatus`);
    url.searchParams.set('orderTrackingId', trackingId);
    return fetchPesapal(url.toString(), {
        method: 'GET',
        headers: {
            Accept: 'application/json',
            'Content-Type': 'application/json',
            Authorization: `Bearer ${token}`
        }
    }, 'BelieversMeet platform Pesapal transaction verification');
}

function toMinorUnits(value, currency) {
    const amount = Number(value);
    if (!Number.isFinite(amount)) return null;
    const decimals = currency === 'UGX' ? 0 : 2;
    const scaled = amount * (10 ** decimals);
    if (!Number.isSafeInteger(Math.round(scaled)) || Math.abs(scaled - Math.round(scaled)) > 0.000001) return null;
    return Math.round(scaled);
}

async function settlePesapalSubscription(supabase, attempt, trackingId) {
    const { data: payment, error: paymentReadError } = await supabase
        .from('church_payments')
        .select('id, church_id, invoice_id, provider, provider_order_id, provider_transaction_id, amount, currency, status')
        .eq('id', attempt.payment_id)
        .maybeSingle();
    if (paymentReadError || !payment || payment.provider !== 'pesapal' ||
        payment.provider_order_id !== attempt.merchant_reference ||
        payment.church_id !== attempt.church_id ||
        Number(payment.amount) !== Number(attempt.amount) || payment.currency !== attempt.currency) {
        throw new Error('The platform Pesapal payment record does not match the reserved subscription invoice.');
    }
    if (payment.provider_transaction_id && String(payment.provider_transaction_id) !== trackingId) {
        throw new Error('A different Pesapal tracking ID is already attached to this subscription payment.');
    }
    if (payment.status === 'completed' && String(payment.provider_transaction_id || '') !== trackingId) {
        throw new Error('The completed subscription payment does not contain this exact Pesapal tracking ID.');
    }
    if (payment.status !== 'completed') {
        const { data: savedPayment, error: saveError } = await supabase
            .from('church_payments')
            .update({
                status: 'completed',
                provider_transaction_id: trackingId,
                provider_status: 'COMPLETED',
                verified_at: new Date().toISOString(),
                updated_at: new Date().toISOString()
            })
            .eq('id', payment.id)
            .eq('status', 'pending')
            .select('id')
            .maybeSingle();
        if (saveError || !savedPayment) {
            const { data: refreshed, error: refreshError } = await supabase
                .from('church_payments')
                .select('status, provider_transaction_id')
                .eq('id', payment.id)
                .maybeSingle();
            if (refreshError || refreshed?.status !== 'completed' ||
                String(refreshed.provider_transaction_id) !== trackingId) {
                throw new Error('Pesapal confirmed the subscription payment, but the payment ledger update needs reconciliation.');
            }
        }
    }

    const { data: invoice, error: invoiceReadError } = await supabase
        .from('church_invoices')
        .select('id, church_id, subscription_id, status, billing_interval, billing_period_start, billing_period_end, total_amount, currency')
        .eq('id', attempt.invoice_id)
        .maybeSingle();
    if (invoiceReadError || !invoice || invoice.church_id !== attempt.church_id ||
        invoice.status === 'void' || Number(invoice.total_amount) !== Number(attempt.amount) ||
        invoice.currency !== attempt.currency) {
        throw new Error('The verified Pesapal payment could not be matched to a valid subscription invoice.');
    }
    if (invoice.status !== 'paid') {
        const { data: savedInvoice, error: invoiceSaveError } = await supabase
            .from('church_invoices')
            .update({ status: 'paid', paid_at: new Date().toISOString() })
            .eq('id', invoice.id)
            .in('status', ['issued', 'overdue'])
            .select('id')
            .maybeSingle();
        if (invoiceSaveError || !savedInvoice) {
            const { data: refreshed, error: refreshError } = await supabase
                .from('church_invoices')
                .select('status')
                .eq('id', invoice.id)
                .maybeSingle();
            if (refreshError || refreshed?.status !== 'paid') {
                throw new Error('The verified Pesapal payment is saved, but the invoice settlement needs reconciliation.');
            }
        }
    }

    if (!invoice.billing_period_end || !Number.isFinite(Date.parse(invoice.billing_period_end))) {
        throw new Error('The paid Pesapal invoice has an invalid subscription period end date.');
    }

    // Provider callbacks can be repeated after a later renewal has already
    // extended the subscription. Apply this invoice only while its end date
    // is not behind the church's current entitlement; the database filter
    // makes this comparison atomic with the update.
    const { data: subscription, error: subscriptionError } = await supabase
        .from('church_subscriptions')
        .update({
            status: 'active',
            billing_interval: invoice.billing_interval,
            current_period_start: invoice.billing_period_start,
            current_period_end: invoice.billing_period_end,
            next_invoice_at: invoice.billing_period_end,
            updated_at: new Date().toISOString()
        })
        .eq('id', invoice.subscription_id)
        .eq('church_id', attempt.church_id)
        .or(`current_period_end.is.null,current_period_end.lte.${invoice.billing_period_end}`)
        .select('id')
        .maybeSingle();
    if (subscriptionError) {
        throw new Error('The Pesapal invoice is paid, but subscription entitlement dates need reconciliation.');
    }
    if (!subscription) {
        const { data: currentSubscription, error: currentSubscriptionError } = await supabase
            .from('church_subscriptions')
            .select('current_period_end')
            .eq('id', invoice.subscription_id)
            .eq('church_id', attempt.church_id)
            .maybeSingle();
        const currentPeriodEnd = Date.parse(String(currentSubscription?.current_period_end || ''));
        const invoicePeriodEnd = Date.parse(invoice.billing_period_end);
        if (currentSubscriptionError || !Number.isFinite(currentPeriodEnd) ||
            !Number.isFinite(invoicePeriodEnd) || currentPeriodEnd < invoicePeriodEnd) {
            throw new Error('The Pesapal invoice is paid, but subscription entitlement dates need reconciliation.');
        }
        // A later paid invoice already advanced the subscription; retain it.
    }
}

export async function verifyAndApplyPlatformPesapalSubscription(supabase, attempt, suppliedTrackingId) {
    if (!attempt || attempt.provider !== 'pesapal' || attempt.purpose !== 'subscription') {
        throw new Error('The BelieversMeet platform Pesapal subscription reference was not found.');
    }
    const trackingId = String(suppliedTrackingId || '').trim();
    if (!trackingId || trackingId.length > 120 ||
        !/^[a-zA-Z0-9-]+$/.test(trackingId) ||
        !attempt.provider_transaction_id ||
        String(attempt.provider_transaction_id) !== trackingId) {
        throw new Error('The Pesapal tracking ID does not match this BelieversMeet subscription order.');
    }
    const previouslyCompleted = String(attempt.status || '').toLowerCase() === 'completed';
    const savedAttemptStatus = String(attempt.status || '').toLowerCase();
    if (['failed', 'cancelled', 'reversed'].includes(savedAttemptStatus)) {
        return {
            success: true,
            verified: savedAttemptStatus === 'failed',
            pending: false,
            payment_review_required: savedAttemptStatus === 'reversed',
            status: savedAttemptStatus.toUpperCase(),
            merchant_reference: attempt.merchant_reference,
            order_tracking_id: trackingId,
            amount: Number(attempt.amount),
            currency: attempt.currency,
            message: savedAttemptStatus === 'reversed'
                ? 'This Pesapal payment is marked as reversed and requires finance reconciliation before another subscription payment can be started.'
                : savedAttemptStatus === 'cancelled'
                    ? 'This Pesapal checkout was cancelled. No subscription was activated; you may start a new payment attempt.'
                    : 'Pesapal confirmed that this subscription payment failed. No subscription was activated; you may start a new payment attempt.'
        };
    }

    const credentials = getPlatformPesapalCredentials();
    const token = await getPlatformPesapalToken(credentials);
    const providerResult = await getPlatformPesapalTransactionStatus(credentials, token, trackingId);
    if (providerResult.pending) {
        if (previouslyCompleted) {
            return {
                success: true, verified: true, pending: false, status: 'COMPLETED',
                provider_status_check_pending: true,
                merchant_reference: attempt.merchant_reference, order_tracking_id: trackingId,
                amount: Number(attempt.amount), currency: attempt.currency,
                message: 'Pesapal returned a pending status during a repeat check. The previously verified subscription payment remains completed; do not pay again.'
            };
        }
        const { error: pendingSaveError } = await supabase.from('gateway_payment_attempts')
            .update({ provider_status: 'PENDING', updated_at: new Date().toISOString() })
            .eq('id', attempt.id).eq('status', 'pending');
        if (pendingSaveError) throw new Error('Pesapal pending status could not be saved for this subscription attempt.');
        return {
            success: true, verified: false, pending: true, status: 'PENDING',
            merchant_reference: attempt.merchant_reference, order_tracking_id: trackingId,
            amount: Number(attempt.amount), currency: attempt.currency,
            message: 'Pesapal is still processing this subscription payment. Do not pay again; check this same invoice again shortly.'
        };
    }

    const data = providerResult.data || {};
    if (String(data.merchant_reference || '') !== attempt.merchant_reference ||
        (data.order_tracking_id && String(data.order_tracking_id) !== trackingId)) {
        throw new Error('Pesapal returned a merchant reference or tracking ID that does not match the BelieversMeet subscription.');
    }
    const returnedCurrency = String(data.currency || '').trim().toUpperCase();
    if (returnedCurrency !== String(attempt.currency || '').toUpperCase()) {
        throw new Error('Pesapal returned a currency that does not match this subscription invoice.');
    }
    const expectedAmount = toMinorUnits(attempt.amount, attempt.currency);
    const returnedAmount = toMinorUnits(data.amount, returnedCurrency);
    if (expectedAmount === null || returnedAmount === null || expectedAmount !== returnedAmount) {
        throw new Error('Pesapal returned an amount that does not exactly match this subscription invoice.');
    }

    const providerStatus = String(data.payment_status_description || '').trim().toUpperCase();
    if (providerStatus === 'PENDING' || providerStatus === 'PROCESSING') {
        if (previouslyCompleted) {
            return {
                success: true, verified: true, pending: false, status: 'COMPLETED',
                provider_status_check_pending: true,
                merchant_reference: attempt.merchant_reference, order_tracking_id: trackingId,
                amount: Number(attempt.amount), currency: attempt.currency,
                message: 'Pesapal returned a pending status during a repeat check. The previously verified subscription payment remains completed; do not pay again.'
            };
        }
        const { error: pendingStatusSaveError } = await supabase.from('gateway_payment_attempts')
            .update({ provider_status: providerStatus, updated_at: new Date().toISOString() })
            .eq('id', attempt.id).eq('status', 'pending');
        if (pendingStatusSaveError) throw new Error('Pesapal pending status could not be saved for this subscription attempt.');
        return {
            success: true, verified: false, pending: true, status: 'PENDING',
            merchant_reference: attempt.merchant_reference, order_tracking_id: trackingId,
            amount: Number(attempt.amount), currency: attempt.currency,
            message: 'Pesapal is still processing this subscription payment. Do not pay again.'
        };
    }
    if (providerStatus === 'INVALID') {
        const reviewStatus = previouslyCompleted
            ? 'INVALID_AFTER_COMPLETION_REVIEW'
            : 'INVALID_REVIEW';
        const { error: attemptReviewError } = await supabase.from('gateway_payment_attempts')
            .update({ provider_status: reviewStatus, updated_at: new Date().toISOString() })
            .eq('id', attempt.id);
        if (attemptReviewError) throw new Error('Pesapal INVALID status could not be saved for finance review.');
        if (previouslyCompleted) {
            const { error: paymentReviewError } = await supabase.from('church_payments')
                .update({ provider_status: reviewStatus, updated_at: new Date().toISOString() })
                .eq('id', attempt.payment_id);
            if (paymentReviewError) throw new Error('Pesapal INVALID status could not be saved to the subscription payment ledger.');
            return {
                success: false, verified: true, pending: false, payment_review_required: true,
                status: 'COMPLETED', merchant_reference: attempt.merchant_reference,
                order_tracking_id: trackingId, amount: Number(attempt.amount), currency: attempt.currency,
                message: 'Pesapal returned INVALID for a subscription previously verified as paid. The original completed state is preserved and finance review is required; do not pay again.'
            };
        }
        return {
            success: false, verified: false, pending: true, payment_review_required: true,
            status: 'PENDING', merchant_reference: attempt.merchant_reference,
            order_tracking_id: trackingId, amount: Number(attempt.amount), currency: attempt.currency,
            message: 'Pesapal returned an INVALID result. Do not pay again; this payment needs provider review.'
        };
    }
    if (providerStatus === 'REVERSED') {
        const now = new Date().toISOString();
        const { error: attemptReviewError } = await supabase.from('gateway_payment_attempts')
            .update({ provider_status: 'REVERSED_REVIEW', updated_at: now })
            .eq('id', attempt.id);
        if (attemptReviewError) throw new Error('Pesapal reversal status could not be saved for finance review.');
        const { error: paymentReviewError } = await supabase.from('church_payments')
            .update({ provider_status: 'REVERSED_REVIEW', updated_at: now })
            .eq('id', attempt.payment_id);
        if (paymentReviewError) throw new Error('Pesapal reversal status could not be saved to the subscription payment ledger.');
        return {
            success: false, verified: false, pending: false, payment_review_required: true,
            status: 'REVERSED', merchant_reference: attempt.merchant_reference,
            order_tracking_id: trackingId, amount: Number(attempt.amount), currency: attempt.currency,
            message: 'Pesapal reports a reversal. BelieversMeet has flagged it for subscription finance reconciliation.'
        };
    }
    if (providerStatus === 'FAILED') {
        if (previouslyCompleted) {
            const now = new Date().toISOString();
            const reviewStatus = 'FAILED_AFTER_COMPLETION_REVIEW';
            const { error: attemptReviewError } = await supabase.from('gateway_payment_attempts')
                .update({ provider_status: reviewStatus, updated_at: now })
                .eq('id', attempt.id);
            if (attemptReviewError) throw new Error('Conflicting Pesapal status could not be saved for finance review.');
            const { error: paymentReviewError } = await supabase.from('church_payments')
                .update({ provider_status: reviewStatus, updated_at: now })
                .eq('id', attempt.payment_id);
            if (paymentReviewError) throw new Error('Conflicting Pesapal status could not be saved to the subscription payment ledger.');
            return {
                success: false, verified: true, pending: false, payment_review_required: true,
                status: 'COMPLETED', merchant_reference: attempt.merchant_reference,
                order_tracking_id: trackingId, amount: Number(attempt.amount), currency: attempt.currency,
                message: 'Pesapal returned FAILED for a subscription previously verified as paid. The original completed state is preserved and finance review is required; do not pay again.'
            };
        }
        const now = new Date().toISOString();
        const { error: paymentError } = await supabase.from('church_payments')
            .update({ status: 'failed', provider_status: 'FAILED', updated_at: now })
            .eq('id', attempt.payment_id).eq('status', 'pending');
        if (paymentError) throw new Error('Pesapal confirmed failure, but the subscription payment status could not be saved.');
        const { error: attemptError } = await supabase.from('gateway_payment_attempts')
            .update({ status: 'failed', provider_status: 'FAILED', verified_at: now, updated_at: now })
            .eq('id', attempt.id).eq('status', 'pending');
        if (attemptError) throw new Error('Pesapal confirmed failure, but the payment attempt status could not be saved.');
        return {
            success: true, verified: true, pending: false, status: 'FAILED',
            merchant_reference: attempt.merchant_reference, order_tracking_id: trackingId,
            amount: Number(attempt.amount), currency: attempt.currency
        };
    }
    if (providerStatus !== 'COMPLETED') {
        throw new Error('Pesapal returned an unrecognized subscription payment status.');
    }

    await settlePesapalSubscription(supabase, attempt, trackingId);
    const now = new Date().toISOString();
    const { error: attemptSaveError } = await supabase.from('gateway_payment_attempts')
        .update({
            status: 'completed', provider_transaction_id: trackingId,
            provider_status: 'COMPLETED', verified_at: now, updated_at: now
        })
        .eq('id', attempt.id)
        .in('status', ['pending', 'completed']);
    if (attemptSaveError) throw new Error('Pesapal payment was verified, but the attempt reconciliation record could not be saved.');

    return {
        success: true, verified: true, pending: false, status: 'COMPLETED',
        merchant_reference: attempt.merchant_reference, order_tracking_id: trackingId,
        amount: Number(attempt.amount), currency: attempt.currency
    };
}
