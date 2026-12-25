import { getSupabaseAdmin } from '../lib/supabase-admin.js';
import { getPesapalApiBaseUrl } from '../lib/pesapal-api-client.js';
import { createHash, randomUUID } from 'node:crypto';
import {
    applyPesapalPreviewProtectionBypass,
    hasOnlyPesapalPreviewProtectionParams
} from '../lib/pesapal-preview-url.js';

const ALLOWED_CURRENCIES = new Set(['UGX', 'USD']);
const ALLOWED_CATEGORIES = new Set([
    'Tithes',
    'Offerings',
    'Building Fund',
    'Missions & Outreach',
    'Special Seed'
]);
const ALLOWED_COUNTRIES = new Set([
    'UG', 'US', 'GB', 'CA', 'AU', 'DE', 'FR', 'NL', 'IE',
    'ZA', 'KE', 'TZ', 'RW', 'NG', 'GH'
]);

function getRequestBody(req) {
    if (req.body && typeof req.body === 'object') return req.body;
    if (typeof req.body === 'string') {
        try {
            return JSON.parse(req.body);
        } catch {
            return null;
        }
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

function requireHttpsUrl(value, variableName) {
    if (!value) {
        throw new Error(`Missing server configuration: ${variableName}.`);
    }

    let parsed;
    try {
        parsed = new URL(value);
    } catch {
        throw new Error(`${variableName} must be a valid HTTPS URL.`);
    }

    if (parsed.protocol !== 'https:' || parsed.username || parsed.password) {
        throw new Error(`${variableName} must be a public HTTPS URL.`);
    }

    return parsed.toString();
}

function getDeploymentOrigin() {
    const environment = String(process.env.VERCEL_ENV || '').trim().toLowerCase();
    const configuredHost = environment === 'production'
        ? (process.env.VERCEL_PROJECT_PRODUCTION_URL || process.env.VERCEL_URL)
        : (process.env.VERCEL_BRANCH_URL || process.env.VERCEL_URL);
    const host = String(configuredHost || '').trim();
    if (!host || /[\\s/@?#]/.test(host)) {
        throw new Error('This deployment is missing its stable Vercel public hostname.');
    }
    return new URL('https://' + host).origin;
}

function configuredOrDeploymentUrl(value, fallbackPath, variableName) {
    const raw = String(value || '').trim();
    return requireHttpsUrl(raw || new URL(fallbackPath, getDeploymentOrigin()).toString(), variableName);
}

async function readPesapalJson(response, label) {
    const responseText = await response.text();
    let payload;

    try {
        payload = JSON.parse(responseText);
    } catch {
        throw new Error(`${label} returned an unreadable response.`);
    }

    if (!response.ok || String(payload?.status) !== '200') {
        const message = payload?.error?.message || payload?.message || `${label} request failed.`;
        throw new Error(message);
    }

    return payload;
}

function getPesapalBaseUrl(environment) {
    return getPesapalApiBaseUrl(environment);
}

async function fetchPesapalResponseWithTimeout(url, options, label, timeoutMs) {
    const controller = new AbortController();
    const timeoutId = setTimeout(() => controller.abort(), timeoutMs);

    try {
        const response = await fetch(url, {
            ...options,
            signal: controller.signal
        });
        // Keep the timer active until the complete provider response body is read.
        const responseText = await response.text();
        return {
            ok: response.ok,
            status: response.status,
            headers: response.headers,
            text: async () => responseText
        };
    } catch (error) {
        if (controller.signal.aborted || error?.name === 'AbortError' || error?.name === 'TimeoutError') {
            const timeoutError = new Error(`${label} timed out.`);
            timeoutError.statusCode = 503;
            timeoutError.code = 'PESAPAL_TIMEOUT';
            throw timeoutError;
        }
        throw error;
    } finally {
        clearTimeout(timeoutId);
    }
}

async function getPesapalToken(consumerKey, consumerSecret, baseUrl) {
    const response = await fetchPesapalResponseWithTimeout(`${baseUrl}/api/Auth/RequestToken`, {
        method: 'POST',
        headers: {
            Accept: 'application/json',
            'Content-Type': 'application/json'
        },
        body: JSON.stringify({
            consumer_key: consumerKey,
            consumer_secret: consumerSecret
        })
    }, 'Pesapal authentication', 12000);

    const data = await readPesapalJson(response, 'Pesapal authentication');
    if (!data.token) throw new Error('Pesapal authentication did not return an access token.');
    return data.token;
}

async function registerPesapalIpn(token, ipnUrl, baseUrl) {
    const response = await fetchPesapalResponseWithTimeout(`${baseUrl}/api/URLSetup/RegisterIPN`, {
        method: 'POST',
        headers: {
            Accept: 'application/json',
            'Content-Type': 'application/json',
            Authorization: `Bearer ${token}`
        },
        body: JSON.stringify({
            url: ipnUrl,
            ipn_notification_type: 'GET'
        })
    }, 'Pesapal IPN registration', 15000);

    const data = await readPesapalJson(response, 'Pesapal IPN registration');
    if (typeof data.ipn_id !== 'string' || !data.ipn_id.trim()) {
        throw new Error('Pesapal IPN registration did not return an IPN ID.');
    }
    if (Number(data.ipn_status) !== 1 || (data.error !== null && data.error !== undefined)) {
        throw new Error('Pesapal returned an IPN registration that is not active.');
    }

    let returnedUrl;
    let requestedUrl;
    try {
        returnedUrl = new URL(data.url);
        requestedUrl = new URL(ipnUrl);
    } catch {
        throw new Error('Pesapal returned an invalid IPN registration URL.');
    }
    if (
        returnedUrl.origin !== requestedUrl.origin ||
        returnedUrl.pathname.replace(/\/+$/, '') !== requestedUrl.pathname.replace(/\/+$/, '') ||
        returnedUrl.search !== requestedUrl.search
    ) {
        throw new Error('Pesapal returned an IPN registration for a different notification URL.');
    }

    return data.ipn_id.trim();
}

async function getRegisteredPesapalIpns(token, baseUrl) {
    const response = await fetchPesapalResponseWithTimeout(`${baseUrl}/api/URLSetup/GetIpnList`, {
        method: 'GET',
        headers: {
            Accept: 'application/json',
            Authorization: `Bearer ${token}`
        }
    }, 'Pesapal registered IPN list', 12000);

    const responseText = await response.text();
    let payload;

    try {
        payload = JSON.parse(responseText);
    } catch {
        throw new Error('Pesapal registered IPN list returned an unreadable response.');
    }

    if (!response.ok) {
        const message =
            payload?.error?.message ||
            payload?.message ||
            `Pesapal registered IPN lookup failed (${response.status}).`;

        throw new Error(message);
    }

    if (!Array.isArray(payload)) {
        throw new Error('Pesapal registered IPN list returned an unexpected response.');
    }

    return payload;
}

function normalizeAmount(value, currency) {
    const amount = Number(value);
    if (!Number.isFinite(amount) || amount <= 0 || amount > 1000000000) {
        throw new Error('Enter a valid donation amount greater than zero.');
    }

    const decimalPlaces = currency === 'UGX' ? 0 : 2;
    const multiplier = 10 ** decimalPlaces;
    if (Math.round(amount * multiplier) !== amount * multiplier) {
        throw new Error(currency === 'UGX'
            ? 'UGX donations must be whole shillings.'
            : 'USD donations can have no more than two decimal places.');
    }

    return Number(amount.toFixed(decimalPlaces));
}

function splitDonorName(fullName) {
    const parts = fullName.trim().split(/\s+/);
    return {
        first_name: parts[0] || '',
        last_name: parts.slice(1).join(' ')
    };
}

export default async function handler(req, res) {
    if (req.method !== 'POST') {
        res.setHeader('Allow', 'POST');
        return res.status(405).json({ success: false, error: 'Method not allowed.' });
    }

    let supabaseAdmin;
    let checkoutRequestId = null;
    let checkoutLeaseId = null;
    let merchantReference = null;
    let checkoutAttemptReserved = false;
    let reservationCallStarted = false;
    let orderSubmissionMayHaveReachedPesapal = false;

    const preReservationError = (status, payload) =>
        res.status(status).json({
            ...payload,
            retryable_before_submission: true
        });

    try {
        const body = getRequestBody(req);
        if (!body) {
            return preReservationError(400, { success: false, error: 'A valid JSON request body is required.' });
        }

        checkoutRequestId = String(body.checkout_request_id || '').trim();

        if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(checkoutRequestId)) {
            return preReservationError(400, {
                success: false,
                error: 'A valid donation checkout request ID is required.'
            });
        }

        const currency = String(body.currency || 'UGX').trim().toUpperCase();
        if (!ALLOWED_CURRENCIES.has(currency)) {
            return preReservationError(400, { success: false, error: 'Only UGX and USD donations are currently supported.' });
        }

        const amount = normalizeAmount(body.amount, currency);
        const category = String(body.category || '').trim();
        if (!ALLOWED_CATEGORIES.has(category)) {
            return preReservationError(400, { success: false, error: 'Choose a valid giving category.' });
        }

        const payerName = String(body.payer_name || '').trim().replace(/\s+/g, ' ');
        const payerEmail = String(body.payer_email || '').trim().toLowerCase();
        const payerPhone = String(body.payer_phone || '').trim();
        const payerCountry = String(body.payer_country || '').trim().toUpperCase();

        if (payerName.length < 2 || payerName.length > 100) {
            return preReservationError(400, { success: false, error: 'Enter your name (2–100 characters).' });
        }
        if (payerEmail.length > 254 || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(payerEmail)) {
            return preReservationError(400, { success: false, error: 'Enter a valid email address.' });
        }
        const phoneDigits = payerPhone.replace(/\D/g, '');
        if (payerPhone.length > 20 || phoneDigits.length < 7 || phoneDigits.length > 15 || !/^[+\d\s().-]+$/.test(payerPhone)) {
            return preReservationError(400, { success: false, error: 'Enter a valid phone number.' });
        }
        if (!ALLOWED_COUNTRIES.has(payerCountry)) {
            return preReservationError(400, { success: false, error: 'Choose a country from the country list.' });
        }

        const parsedIpnUrl = applyPesapalPreviewProtectionBypass(
            configuredOrDeploymentUrl(process.env.PESAPAL_IPN_URL, '/api/pesapal-ipn', 'PESAPAL_IPN_URL')
        );
        const parsedCallbackUrl = applyPesapalPreviewProtectionBypass(
            configuredOrDeploymentUrl(process.env.PESAPAL_CALLBACK_URL, '/giving.html', 'PESAPAL_CALLBACK_URL')
        );
        const ipnUrl = parsedIpnUrl.toString();
        const callbackUrl = parsedCallbackUrl.toString();

        if (
            parsedIpnUrl.pathname.replace(/\/+$/, '') !== '/api/pesapal-ipn' ||
            parsedCallbackUrl.pathname.replace(/\/+$/, '') !== '/giving.html' ||
            !hasOnlyPesapalPreviewProtectionParams(parsedIpnUrl) ||
            !hasOnlyPesapalPreviewProtectionParams(parsedCallbackUrl) ||
            parsedIpnUrl.origin !== parsedCallbackUrl.origin ||
            parsedIpnUrl.search !== parsedCallbackUrl.search
        ) {
            throw new Error('Pesapal callback/IPN URLs must use this same deployment and approved Preview protection parameters.');
        }

        supabaseAdmin = getSupabaseAdmin();

        // If a bearer token is supplied, verify it with Supabase Auth. Never trust a user ID from the browser.
        const accessToken = getBearerToken(req);
        let authenticatedUser = null;
        let profile = null;

        if (accessToken) {
            const { data: authData, error: authError } = await supabaseAdmin.auth.getUser(accessToken);
            if (authError || !authData?.user) {
                return preReservationError(401, { success: false, error: 'Your sign-in session has expired. Please sign in again.' });
            }
            authenticatedUser = authData.user;

            const { data: profileData, error: profileError } = await supabaseAdmin
                .from('profiles')
                .select('id, church_id, full_name, email, phone')
                .eq('id', authenticatedUser.id)
                .maybeSingle();

            if (profileError) {
                const diagnostic = {
                    code: profileError.code || null,
                    message: profileError.message || 'Unknown Supabase profile lookup error'
                };

                console.error('[pesapal-checkout] donor profile lookup failed:', diagnostic);

                const responseBody = {
                    success: false,
                    error: 'Could not verify your member profile. Please try again.'
                };

                // Temporary diagnostics are returned only to Preview callers.
                if ((process.env.VERCEL_ENV || '').toLowerCase() === 'preview') {
                    responseBody.diagnostic = {
                        stage: 'profile_lookup',
                        code: diagnostic.code,
                        message: diagnostic.message
                    };
                }

                return preReservationError(500, responseBody);
            }
            profile = profileData;
        }

        const requestedChurchId = String(body.church_id || '').trim();

let churchId;

if (authenticatedUser && profile?.church_id) {
    // Members with a church affiliation always give to their own church.
    // Ignore any church_id supplied by the browser for an affiliated account.
    churchId = String(profile.church_id).trim();
} else {
    // Guests and authenticated users without a church affiliation may choose
    // an approved receiving church from the public directory.
    churchId = requestedChurchId;
    if (!churchId) {
        return preReservationError(400, {
            success: false,
            error: 'Choose an approved church before proceeding with your donation.'
        });
    }
}

        // Attached members are always charged to their own church, regardless of browser input.
        const { data: church, error: churchError } = await supabaseAdmin
            .from('churches')
            .select('id, name, status, pesapal_consumer_key, pesapal_consumer_secret, pesapal_ipn_id, pesapal_env')
            .eq('id', churchId)
            .maybeSingle();

        if (churchError) {
            console.error('Church lookup failed:', churchError.message);
            return preReservationError(500, { success: false, error: 'Unable to verify the selected church.' });
        }
        if (!church || String(church.status || '').toLowerCase() !== 'approved') {
            return preReservationError(400, { success: false, error: 'This church is not currently approved to receive online donations.' });
        }
        if (!church.pesapal_consumer_key || !church.pesapal_consumer_secret) {
            return preReservationError(400, { success: false, error: 'This church has not completed its Pesapal payment setup.' });
        }

        const description = `BelieversMeet Giving - ${category}`.slice(0, 100);
        const { first_name: firstName, last_name: lastName } = splitDonorName(payerName);

        const requestFingerprint = createHash('sha256')
            .update(JSON.stringify({
                user_id: authenticatedUser?.id || null,
                church_id: church.id,
                amount,
                currency,
                category,
                payer_name: payerName,
                payer_email: payerEmail,
                payer_phone: payerPhone,
                payer_country: payerCountry
            }))
            .digest('hex');

        const candidateMerchantReference = `BM-GIVE-${randomUUID()}`;
        checkoutLeaseId = randomUUID();
        reservationCallStarted = true;

        const { data: reservationData, error: reservationError } =
            await supabaseAdmin.rpc('begin_donation_checkout_attempt', {
                p_request_id: checkoutRequestId,
                p_lease_id: checkoutLeaseId,
                p_request_fingerprint: requestFingerprint,
                p_merchant_reference: candidateMerchantReference,
                p_user_id: authenticatedUser?.id || null,
                p_church_id: church.id,
                p_amount: amount,
                p_currency: currency,
                p_payment_type: category,
                p_payer_name: payerName,
                p_payer_email: payerEmail,
                p_payer_phone: payerPhone,
                p_payer_country: payerCountry,
                p_description: description
            });

        if (reservationError) {
            const missingReservationRpc =
                reservationError.code === 'PGRST202' ||
                /begin_donation_checkout_attempt[\s\S]*(?:could not find|not found|schema cache)|could not find the function[\s\S]*begin_donation_checkout_attempt/i
                    .test(String(reservationError.message || ''));

            console.error('[pesapal-checkout] Donation reservation failed:', {
                code: reservationError.code || null,
                message: reservationError.message || 'Unknown reservation error'
            });

            return res.status(missingReservationRpc ? 503 : 500).json({
                success: false,
                error: missingReservationRpc
                    ? 'Online donations are not ready in this Preview environment because its secure reservation database migration has not been installed. No Pesapal order was submitted. Please do not retry until this Preview environment is prepared.'
                    : 'We could not safely reserve this donation attempt, so no Pesapal order was submitted. Please try again on this same page after the issue is resolved.'
            });
        }

        const reservation = Array.isArray(reservationData)
            ? reservationData[0]
            : reservationData;

        if (!reservation || typeof reservation.state !== 'string') {
            throw new Error('The donation reservation service returned an unexpected response.');
        }

        if (reservation.state === 'CONFLICT') {
            return res.status(409).json({
                success: false,
                error: 'This checkout request ID is already associated with different donation details. Check the earlier attempt before starting another.'
            });
        }

        if (reservation.state === 'TERMINAL') {
            return res.status(200).json({
                success: true,
                state: 'TERMINAL',
                status: String(reservation.status || '').toUpperCase(),
                merchant_reference: reservation.merchant_reference,
                order_tracking_id: reservation.order_tracking_id || null,
                amount,
                currency,
                do_not_redirect: true
            });
        }

        if (reservation.state === 'VERIFY') {
            return res.status(200).json({
                success: true,
                state: 'VERIFY',
                status: String(reservation.status || 'PENDING').toUpperCase(),
                merchant_reference: reservation.merchant_reference,
                order_tracking_id: reservation.order_tracking_id,
                amount,
                currency
            });
        }

        if (reservation.state === 'SUBMITTED') {
            const savedRedirect = new URL(reservation.redirect_url);

            if (
                savedRedirect.protocol !== 'https:' ||
                !(savedRedirect.hostname === 'pesapal.com' || savedRedirect.hostname.endsWith('.pesapal.com'))
            ) {
                throw new Error('The saved Pesapal checkout URL failed its security check. Contact church finance.');
            }

            return res.status(200).json({
                success: true,
                redirect_url: savedRedirect.toString(),
                order_tracking_id: reservation.order_tracking_id,
                merchant_reference: reservation.merchant_reference,
                amount,
                currency,
                reused_attempt: true
            });
        }

        if (reservation.state === 'RESERVED') {
            return res.status(202).json({
                success: false,
                reserved: true,
                merchant_reference: reservation.merchant_reference || null,
                error: 'This donation is still being prepared. No payment page has been created yet. Check this same attempt again shortly; do not start another payment.'
            });
        }

        if (reservation.state === 'PENDING') {
            return res.status(202).json({
                success: false,
                pending: true,
                merchant_reference: reservation.merchant_reference || null,
                error: 'This donation attempt may already have reached Pesapal. Do not pay again. Its status must be checked or reconciled first.'
            });
        }

        if (reservation.state !== 'SUBMIT') {
            throw new Error('The donation reservation returned an unsupported state.');
        }

        merchantReference = String(reservation.merchant_reference || '').trim();
        checkoutLeaseId = String(reservation.lease_id || checkoutLeaseId || '').trim();
        checkoutAttemptReserved = Boolean(merchantReference);

        if (
            !/^BM-GIVE-[0-9a-f-]{36}$/i.test(merchantReference) ||
            !reservation.transaction_id ||
            !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(checkoutLeaseId)
        ) {
            throw new Error('The reserved donation transaction details are incomplete.');
        }

        const baseUrl = getPesapalBaseUrl((process.env.VERCEL_ENV || '').toLowerCase() === 'preview' ? 'sandbox' : (church.pesapal_env || 'sandbox'));
        const token = await getPesapalToken(
            church.pesapal_consumer_key.trim(),
            church.pesapal_consumer_secret.trim(),
            baseUrl
        );

        // Validate the saved notification ID against the current merchant and exact server URL.
        // This prevents an ID from an old Consumer Key/Secret or environment being reused.
        const registeredIpns = await getRegisteredPesapalIpns(token, baseUrl);
        const expectedUrl = new URL(ipnUrl);

        const matchingIpns = registeredIpns.filter((entry) => {
            const responseStatus = String(entry?.status ?? '');
            const ipnStatus = entry?.ipn_status;
            const acceptedResponseStatus = responseStatus === '200' ||
                (responseStatus === '1' && Number(ipnStatus) === 1);
            const acceptedIpnStatus = ipnStatus === null ||
                ipnStatus === undefined || Number(ipnStatus) === 1;

            if (
                !acceptedResponseStatus ||
                !acceptedIpnStatus ||
                (entry?.error !== null && entry?.error !== undefined) ||
                typeof entry?.url !== 'string' ||
                typeof entry?.ipn_id !== 'string' ||
                !entry.ipn_id.trim()
            ) {
                return false;
            }

            try {
                const candidateUrl = new URL(entry.url);
                return candidateUrl.origin === expectedUrl.origin &&
                    candidateUrl.pathname.replace(/\/+$/, '') === expectedUrl.pathname.replace(/\/+$/, '') &&
                    candidateUrl.search === expectedUrl.search;
            } catch {
                return false;
            }
        });

        const savedIpnId = String(church.pesapal_ipn_id || '').trim();
        const savedIpnMatch = savedIpnId
            ? matchingIpns.find((entry) => entry.ipn_id.trim() === savedIpnId)
            : null;

        let ipnId;
        let createdIpn = false;

        if (savedIpnMatch) {
            ipnId = savedIpnMatch.ipn_id.trim();
        } else if (matchingIpns.length === 1) {
            ipnId = matchingIpns[0].ipn_id.trim();
        } else if (matchingIpns.length > 1) {
            const diagnosticError = new Error(
                'Multiple active Pesapal IPN registrations match this URL. Manual review is required.'
            );
            if ((process.env.VERCEL_ENV || '').toLowerCase() === 'preview') {
                diagnosticError.previewDiagnostic = {
                    stage: 'ipn_list',
                    returned_count: registeredIpns.length,
                    matching_count: matchingIpns.length,
                    has_saved_ipn_id: Boolean(savedIpnId),
                    saved_ipn_id_matches: false
                };
            }
            throw diagnosticError;
        } else {
            // Initial setup and stale/deleted registrations are repaired automatically.
            ipnId = await registerPesapalIpn(token, ipnUrl, baseUrl);
            createdIpn = true;
            console.log('[pesapal-checkout] Registered a new Pesapal IPN endpoint for this merchant.');
        }

        if (ipnId !== savedIpnId) {
            const { data: savedIpnRow, error: ipnSaveError } = await supabaseAdmin
                .from('churches')
                .update({ pesapal_ipn_id: ipnId })
                .eq('id', church.id)
                .select('id')
                .maybeSingle();

            if (ipnSaveError || !savedIpnRow) {
                console.error('Failed to save church Pesapal IPN ID:', {
                    code: ipnSaveError?.code || null,
                    message: ipnSaveError?.message || 'Church row was not updated.'
                });
                throw new Error(
                    createdIpn
                        ? 'Pesapal registered the notification endpoint, but BelieversMeet could not save its ID. Retry checkout; the existing registration will be recovered.'
                        : 'Pesapal IPN recovery succeeded, but saving its ID failed. Please retry.'
                );
            }
        }

        const orderPayload = {
            id: merchantReference,
            currency,
            amount,
            description,
            callback_url: callbackUrl,
            redirect_mode: 'TOP_WINDOW',
            notification_id: ipnId,
            billing_address: {
                email_address: payerEmail,
                phone_number: payerPhone,
                country_code: payerCountry,
                first_name: firstName,
                last_name: lastName
            }
        };

        const { data: submissionClaim, error: submissionClaimError } =
            await supabaseAdmin.rpc('mark_donation_checkout_submitting', {
                p_request_id: checkoutRequestId,
                p_merchant_reference: merchantReference,
                p_lease_id: checkoutLeaseId
            });

        const normalizedSubmissionClaim = Array.isArray(submissionClaim)
            ? submissionClaim[0]
            : submissionClaim;

        if (
            submissionClaimError ||
            normalizedSubmissionClaim?.state !== 'SUBMITTING'
        ) {
            throw new Error(
                submissionClaimError?.message ||
                'This donation reservation was claimed by another request. Retry the same donation later; do not create another payment.'
            );
        }

        // From this point onward, a network failure can be ambiguous: Pesapal
        // may have accepted the order even if this server never receives JSON.
        orderSubmissionMayHaveReachedPesapal = true;
        const orderResponse = await fetchPesapalResponseWithTimeout(`${baseUrl}/api/Transactions/SubmitOrderRequest`, {
            method: 'POST',
            headers: {
                Accept: 'application/json',
                'Content-Type': 'application/json',
                Authorization: `Bearer ${token}`
            },
            body: JSON.stringify(orderPayload)
        }, 'Pesapal donation order submission', 18000);

        const orderData = await readPesapalJson(orderResponse, 'Pesapal order submission');
        if (!orderData.redirect_url || !orderData.order_tracking_id) {
            throw new Error('Pesapal did not return a payment URL and tracking ID. The transaction remains pending for reconciliation.');
        }
        if (orderData.merchant_reference && orderData.merchant_reference !== merchantReference) {
            throw new Error('Pesapal returned a merchant reference that did not match this donation. The transaction remains pending for reconciliation.');
        }

        let redirectUrl;
        try {
            redirectUrl = new URL(orderData.redirect_url);
        } catch {
            throw new Error('Pesapal returned an invalid payment URL. The transaction remains pending for reconciliation.');
        }

        if (
            redirectUrl.protocol !== 'https:' ||
            !(redirectUrl.hostname === 'pesapal.com' || redirectUrl.hostname.endsWith('.pesapal.com'))
        ) {
            throw new Error('Pesapal returned an untrusted payment URL. The transaction remains pending for reconciliation.');
        }

        const { data: finalizedAttempt, error: finalizationError } =
            await supabaseAdmin.rpc('finalize_donation_checkout_attempt', {
                p_request_id: checkoutRequestId,
                p_merchant_reference: merchantReference,
                p_lease_id: checkoutLeaseId,
                p_tracking_id: orderData.order_tracking_id,
                p_redirect_url: redirectUrl.toString(),
                p_ambiguous: false,
                p_error: null
            });

        if (finalizationError || finalizedAttempt?.state !== 'SUBMITTED') {
            console.error('[pesapal-checkout] Could not finalize submitted donation:', finalizationError?.message || finalizedAttempt?.state);
            throw new Error('Pesapal may have received this donation, but BelieversMeet could not confirm the saved checkout details. Do not pay again; reconciliation is required.');
        }

        return res.status(200).json({
            success: true,
            redirect_url: redirectUrl.toString(),
            order_tracking_id: orderData.order_tracking_id,
            merchant_reference: merchantReference,
            amount,
            currency
        });
    } catch (error) {
        console.error('Pesapal checkout error:', error.message);

        // Finalize every reserved attempt. A request that may have reached
        // Pesapal is permanently blocked from automatic resubmission.
        let retryableBeforeSubmission = !reservationCallStarted;

        if (checkoutAttemptReserved && checkoutRequestId && merchantReference && checkoutLeaseId && supabaseAdmin) {
            try {
                const { data: finalizationData, error: finalizationError } =
                    await supabaseAdmin.rpc('finalize_donation_checkout_attempt', {
                        p_request_id: checkoutRequestId,
                        p_merchant_reference: merchantReference,
                        p_lease_id: checkoutLeaseId,
                        p_tracking_id: null,
                        p_redirect_url: null,
                        p_ambiguous: orderSubmissionMayHaveReachedPesapal,
                        p_error: String(error?.message || 'Donation checkout failed.').slice(0, 500)
                    });

                const normalizedFinalization = Array.isArray(finalizationData)
                    ? finalizationData[0]
                    : finalizationData;

                if (finalizationError) {
                    console.error('[pesapal-checkout] Could not finalize failed attempt:', finalizationError.message);
                } else if (
                    !orderSubmissionMayHaveReachedPesapal &&
                    normalizedFinalization?.state === 'FAILED_BEFORE_SUBMISSION'
                ) {
                    retryableBeforeSubmission = true;
                }
            } catch (finalizationError) {
                console.error('[pesapal-checkout] Attempt finalization threw:', finalizationError?.message || 'Unknown error');
            }
        }

        return res.status(orderSubmissionMayHaveReachedPesapal ? 202 : 500).json({
            success: false,
            ...(orderSubmissionMayHaveReachedPesapal ? { pending: true } : {}),
            retryable_before_submission: retryableBeforeSubmission,
            error: error.message || 'Unable to initialize the payment. Please try again.',
            ...( (process.env.VERCEL_ENV || '').toLowerCase() === 'preview' && error?.previewDiagnostic
                ? { diagnostic: error.previewDiagnostic }
                : {})
        });
    }
}
