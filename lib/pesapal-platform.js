import { randomUUID } from 'node:crypto';
import {
    fetchPesapalJsonWithTimeout,
    getPesapalApiBaseUrl,
    requirePesapalSuccess
} from './pesapal-api-client.js';

export function getPlatformPesapalConfig() {
    const vercelEnvironment = String(process.env.VERCEL_ENV || 'development').trim().toLowerCase();
    const configuredEnvironment = String(process.env.PESAPAL_ENV || 'sandbox').trim().toLowerCase();
    const environment = vercelEnvironment === 'preview' ? 'sandbox' : configuredEnvironment;
    if (!['sandbox', 'live'].includes(environment)) {
        throw new Error('The platform Pesapal environment is not configured correctly.');
    }
    const consumerKey = String(process.env.PESAPAL_CONSUMER_KEY || '').trim();
    const consumerSecret = String(process.env.PESAPAL_CONSUMER_SECRET || '').trim();
    if (!consumerKey || !consumerSecret) {
        throw new Error('Platform Pesapal credentials are not configured on this deployment.');
    }
    return {
        environment,
        consumerKey,
        consumerSecret,
        baseUrl: getPesapalApiBaseUrl(environment)
    };
}

function getStableDeploymentHost() {
    const environment = String(process.env.VERCEL_ENV || '').trim().toLowerCase();
    const preferred = environment === 'production'
        ? (process.env.VERCEL_PROJECT_PRODUCTION_URL || process.env.VERCEL_URL)
        : (process.env.VERCEL_BRANCH_URL || process.env.VERCEL_URL);
    const host = String(preferred || '').trim();
    if (!host || /[\\s/@?#]/.test(host)) {
        throw new Error('This deployment is missing its stable Vercel public hostname.');
    }
    return host;
}

function requireHttpsUrl(value, label) {
    let url;
    try {
        url = new URL(value);
    } catch {
        throw new Error(label + ' must be a valid HTTPS URL.');
    }
    if (url.protocol !== 'https:' || url.username || url.password || url.hash) {
        throw new Error(label + ' must be a public HTTPS URL.');
    }
    return url;
}

export function getSubscriptionIpnUrl() {
    const explicit = String(process.env.PESAPAL_SUBSCRIPTION_IPN_URL || '').trim();
    let url;
    if (explicit) {
        url = requireHttpsUrl(explicit, 'PESAPAL_SUBSCRIPTION_IPN_URL');
    } else {
        const host = String(process.env.VERCEL_URL || '').trim();
        if (!host || /[\s/@?#]/.test(host)) {
            throw new Error('This deployment is missing VERCEL_URL or PESAPAL_SUBSCRIPTION_IPN_URL.');
        }
        url = new URL('https://' + host + '/api/pesapal-subscription-ipn');
    }
    if (url.pathname.replace(/\/+$/, '') !== '/api/pesapal-subscription-ipn' || url.search) {
        throw new Error('The subscription IPN URL must point to /api/pesapal-subscription-ipn on this deployment.');
    }

    // Pesapal IPNs cannot send custom headers, and the browser callback can
    // load inside Pesapal's iframe. A branch-scoped Preview-only value may add
    // Vercel's query-string bypass to both URLs while testing a protected
    // Preview deployment. Never permit this in Production or on custom hosts.
    return applyPreviewProtectionBypass(url).toString();
}

function applyPreviewProtectionBypass(url) {
    const previewBypass = String(process.env.PESAPAL_PREVIEW_IPN_PROTECTION_BYPASS || '').trim();
    if (!previewBypass) return url;

    const vercelEnvironment = String(process.env.VERCEL_ENV || '').trim().toLowerCase();
    if (vercelEnvironment !== 'preview') {
        throw new Error('The Pesapal Preview IPN protection bypass may only be used on Vercel Preview deployments.');
    }
    if (!/^[A-Za-z0-9]{32}$/.test(previewBypass)) {
        throw new Error('The Pesapal Preview IPN protection bypass secret is not valid.');
    }
    if (!url.hostname.toLowerCase().endsWith('.vercel.app')) {
        throw new Error('The Pesapal Preview IPN protection bypass is only valid for a Vercel deployment hostname.');
    }
    url.searchParams.set('x-vercel-protection-bypass', previewBypass);
    return url;
}

export function getSubscriptionCallbackUrl(attemptId) {
    if (!/^[0-9a-f-]{36}$/i.test(String(attemptId || ''))) {
        throw new Error('Invalid subscription checkout attempt ID.');
    }
    const explicitOrigin = String(process.env.PESAPAL_SUBSCRIPTION_PUBLIC_ORIGIN || '').trim();
    let origin;
    if (explicitOrigin) {
        const url = requireHttpsUrl(explicitOrigin, 'PESAPAL_SUBSCRIPTION_PUBLIC_ORIGIN');
        if (url.pathname !== '/' || url.search) throw new Error('The subscription public origin must not include a path or query.');
        origin = url.origin;
    } else {
        const host = String(process.env.VERCEL_URL || '').trim();
        if (!host || /[\s/@?#]/.test(host)) {
            throw new Error('This deployment is missing VERCEL_URL or PESAPAL_SUBSCRIPTION_PUBLIC_ORIGIN.');
        }
        origin = 'https://' + host;
    }
    const callback = new URL('/payment-checkout.html', origin);
    callback.searchParams.set('flow', 'subscription');
    callback.searchParams.set('attempt_id', attemptId);
    return applyPreviewProtectionBypass(callback).toString();
}

export async function getPlatformPesapalToken(config) {
    const { response, payload } = await fetchPesapalJsonWithTimeout(
        config.baseUrl + '/api/Auth/RequestToken',
        {
            method: 'POST',
            headers: { Accept: 'application/json', 'Content-Type': 'application/json' },
            body: JSON.stringify({
                consumer_key: config.consumerKey,
                consumer_secret: config.consumerSecret
            })
        },
        'Pesapal authentication',
        12000
    );
    const data = requirePesapalSuccess(response, payload, 'Pesapal authentication');
    if (!data.token) throw new Error('Pesapal authentication did not return an access token.');
    return data.token;
}

export async function resolvePlatformIpnId(config, token, ipnUrl) {
    const { response, payload } = await fetchPesapalJsonWithTimeout(
        config.baseUrl + '/api/URLSetup/GetIpnList',
        { method: 'GET', headers: { Accept: 'application/json', Authorization: 'Bearer ' + token } },
        'Pesapal IPN lookup',
        12000
    );
    if (!response.ok || !Array.isArray(payload)) {
        throw new Error('Pesapal registered IPN list could not be verified.');
    }
    const expected = new URL(ipnUrl);
    const matching = payload.filter(entry => {
        if (entry?.error != null || typeof entry?.url !== 'string' ||
            typeof entry?.ipn_id !== 'string' || !entry.ipn_id.trim() ||
            Number(entry.ipn_status) !== 1) return false;
        try {
            const candidate = new URL(entry.url);
            return candidate.origin === expected.origin &&
                candidate.pathname.replace(/\/+$/, '') === expected.pathname.replace(/\/+$/, '') &&
                candidate.search === expected.search;
        } catch {
            return false;
        }
    });
    if (matching.length > 1) {
        throw new Error('Multiple active Pesapal IPN registrations match the subscription endpoint. Reconcile the merchant IPN list before taking payment.');
    }
    if (matching.length === 1) return matching[0].ipn_id.trim();

    const registered = await fetchPesapalJsonWithTimeout(
        config.baseUrl + '/api/URLSetup/RegisterIPN',
        {
            method: 'POST',
            headers: {
                Accept: 'application/json',
                'Content-Type': 'application/json',
                Authorization: 'Bearer ' + token
            },
            body: JSON.stringify({ url: ipnUrl, ipn_notification_type: 'GET' })
        },
        'Pesapal IPN registration',
        15000
    );
    const data = requirePesapalSuccess(registered.response, registered.payload, 'Pesapal IPN registration');
    if (typeof data.ipn_id !== 'string' || !data.ipn_id.trim() ||
        Number(data.ipn_status) !== 1 || data.error != null) {
        throw new Error('Pesapal did not confirm an active subscription IPN registration.');
    }
    const returned = new URL(data.url);
    if (returned.origin !== expected.origin ||
        returned.pathname.replace(/\/+$/, '') !== expected.pathname.replace(/\/+$/, '') ||
        returned.search !== expected.search) {
        throw new Error('Pesapal registered a different subscription IPN URL.');
    }
    return data.ipn_id.trim();
}

export function validatePesapalIframeUrl(value, environment) {
    let url;
    try {
        url = new URL(value);
    } catch {
        throw new Error('Pesapal returned an invalid checkout URL.');
    }
    const expectedHost = environment === 'live' ? 'pay.pesapal.com' : 'cybqa.pesapal.com';
    if (url.protocol !== 'https:' || url.hostname !== expectedHost ||
        url.username || url.password || url.pathname.replace(/\/+$/, '') !== '/pesapaliframe/PesapalIframe3/Index') {
        throw new Error('Pesapal returned a checkout URL outside the approved payment iframe.');
    }
    const tracking = url.searchParams.get('OrderTrackingId');
    if (!tracking || tracking.length < 8 || tracking.length > 120 || !/^[a-zA-Z0-9-]+$/.test(tracking)) {
        throw new Error('Pesapal returned an invalid iframe tracking identifier.');
    }
    return url.toString();
}

export async function submitPlatformPesapalOrder(config, token, payload) {
    const { response, payload: responsePayload } = await fetchPesapalJsonWithTimeout(
        config.baseUrl + '/api/Transactions/SubmitOrderRequest',
        {
            method: 'POST',
            headers: {
                Accept: 'application/json',
                'Content-Type': 'application/json',
                Authorization: 'Bearer ' + token
            },
            body: JSON.stringify(payload)
        },
        'Pesapal subscription order submission',
        18000
    );
    const data = requirePesapalSuccess(response, responsePayload, 'Pesapal subscription order submission');
    if (!data.redirect_url || !data.order_tracking_id) {
        throw new Error('Pesapal did not return a checkout URL and tracking ID.');
    }
    if (data.merchant_reference && data.merchant_reference !== payload.id) {
        throw new Error('Pesapal returned a subscription reference that does not match this invoice.');
    }
    return data;
}

export async function getVerifiedPesapalStatus(config, token, trackingId) {
    if (typeof trackingId !== 'string' || trackingId.length < 8 ||
        trackingId.length > 120 || !/^[a-zA-Z0-9-]+$/.test(trackingId)) {
        throw new Error('Invalid Pesapal tracking ID.');
    }
    const url = new URL(config.baseUrl + '/api/Transactions/GetTransactionStatus');
    url.searchParams.set('orderTrackingId', trackingId);
    const { response, payload } = await fetchPesapalJsonWithTimeout(
        url.toString(),
        {
            method: 'GET',
            headers: { Accept: 'application/json', Authorization: 'Bearer ' + token }
        },
        'Pesapal transaction status',
        18000
    );
    if (response.ok && String(payload?.status) === '500' &&
        String(payload?.message || payload?.error?.message || '').trim().toLowerCase() === 'pending payment') {
        return { payment_status_description: 'PENDING', merchant_reference: payload.merchant_reference || null };
    }
    return requirePesapalSuccess(response, payload, 'Pesapal transaction status');
}

export function safeProviderTransactionId(payment, trackingId) {
    const candidate = String(payment?.confirmation_code || payment?.transaction_id || '').trim();
    return candidate && candidate.length <= 120 && /^[a-zA-Z0-9._-]+$/.test(candidate)
        ? candidate
        : trackingId;
}

export function makePesaPalRequestId() {
    return randomUUID();
}
