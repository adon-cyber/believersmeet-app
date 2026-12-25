import {
    getSupabaseAdmin,
    getSupabaseUserContext
} from '../lib/supabase-admin.js';
import {
    isValidEventTicketCurrencyCode,
    isValidMinorUnitExponent,
    toMinorUnits
} from '../lib/event-ticket-currency.js';
import { getPesapalApiBaseUrl } from '../lib/pesapal-api-client.js';
import {
    applyPesapalPreviewProtectionBypass,
    hasOnlyPesapalPreviewProtectionParams
} from '../lib/pesapal-preview-url.js';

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

function requirePreviewAndReleaseFlags() {
    if ((process.env.VERCEL_ENV || '').trim().toLowerCase() !== 'preview') {
        const error = new Error('Event-ticket checkout is restricted to Vercel Preview deployments.');
        error.statusCode = 403;
        throw error;
    }
    if (process.env.EVENT_TICKET_CHECKOUT_ENABLED !== 'true') {
        const error = new Error('Paid event-ticket checkout is not enabled yet.');
        error.statusCode = 503;
        throw error;
    }
    if (process.env.EVENT_TICKET_ACCOUNTING_READY !== 'true') {
        const error = new Error('Paid event-ticket checkout is awaiting the deferred-revenue accounting release.');
        error.statusCode = 503;
        throw error;
    }
}

function requireHttpsUrl(value, variableName) {
    if (!value) throw new Error(`Missing server configuration: ${variableName}.`);
    let parsed;
    try {
        parsed = new URL(value);
    } catch {
        throw new Error(`${variableName} must be a valid HTTPS URL.`);
    }
    if (parsed.protocol !== 'https:' || parsed.username || parsed.password || parsed.hash) {
        throw new Error(`${variableName} must be a public HTTPS URL.`);
    }
    return parsed;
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
        // Keep the timer active until the full response body has been read.
        const responseText = await response.text();
        return {
            ok: response.ok,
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
        throw new Error(String(message).slice(0, 200));
    }
    return payload;
}

async function getPesapalToken(consumerKey, consumerSecret, baseUrl) {
    const response = await fetchPesapalResponseWithTimeout(`${baseUrl}/api/Auth/RequestToken`, {
        method: 'POST',
        headers: { Accept: 'application/json', 'Content-Type': 'application/json' },
        body: JSON.stringify({ consumer_key: consumerKey, consumer_secret: consumerSecret })
    }, 'Pesapal authentication', 12000);
    const data = await readPesapalJson(response, 'Pesapal authentication');
    if (!data.token) throw new Error('Pesapal authentication did not return an access token.');
    return data.token;
}

async function getRegisteredPesapalIpns(token, baseUrl) {
    const response = await fetchPesapalResponseWithTimeout(`${baseUrl}/api/URLSetup/GetIpnList`, {
        method: 'GET',
        headers: { Accept: 'application/json', Authorization: `Bearer ${token}` }
    }, 'Pesapal registered IPN list', 12000);
    const text = await response.text();
    let payload;
    try {
        payload = JSON.parse(text);
    } catch {
        throw new Error('Pesapal registered IPN list returned an unreadable response.');
    }
    if (!response.ok || !Array.isArray(payload)) {
        throw new Error('Pesapal registered IPN list could not be verified.');
    }
    return payload;
}

async function registerPesapalIpn(token, ipnUrl, baseUrl) {
    const response = await fetchPesapalResponseWithTimeout(`${baseUrl}/api/URLSetup/RegisterIPN`, {
        method: 'POST',
        headers: {
            Accept: 'application/json',
            'Content-Type': 'application/json',
            Authorization: `Bearer ${token}`
        },
        body: JSON.stringify({ url: ipnUrl, ipn_notification_type: 'GET' })
    }, 'Pesapal IPN registration', 15000);
    const data = await readPesapalJson(response, 'Pesapal IPN registration');
    if (typeof data.ipn_id !== 'string' || !data.ipn_id.trim() || Number(data.ipn_status) !== 1 || data.error != null) {
        throw new Error('Pesapal did not return an active IPN registration.');
    }
    const returned = new URL(data.url);
    const requested = new URL(ipnUrl);
    if (returned.origin !== requested.origin || returned.pathname.replace(/\/+$/, '') !== requested.pathname.replace(/\/+$/, '') || returned.search !== requested.search) {
        throw new Error('Pesapal returned an IPN registration for a different URL.');
    }
    return data.ipn_id.trim();
}

function matchIpn(entry, expectedUrl) {
    const status = String(entry?.status ?? '');
    const ipnStatus = entry?.ipn_status;
    const responseAccepted = status === '200' || (status === '1' && Number(ipnStatus) === 1);
    const ipnAccepted = ipnStatus == null || Number(ipnStatus) === 1;
    if (!responseAccepted || !ipnAccepted || entry?.error != null || typeof entry?.url !== 'string' || typeof entry?.ipn_id !== 'string' || !entry.ipn_id.trim()) return false;
    try {
        const candidate = new URL(entry.url);
        return candidate.origin === expectedUrl.origin &&
            candidate.pathname.replace(/\/+$/, '') === expectedUrl.pathname.replace(/\/+$/, '') &&
            candidate.search === expectedUrl.search;
    } catch {
        return false;
    }
}

async function resolveIpnId(admin, church, token, ipnUrl, baseUrl) {
    const registrations = await getRegisteredPesapalIpns(token, baseUrl);
    const expectedUrl = new URL(ipnUrl);
    const matching = registrations.filter((entry) => matchIpn(entry, expectedUrl));
    const savedId = String(church.pesapal_ipn_id || '').trim();
    const savedMatch = savedId ? matching.find((entry) => entry.ipn_id.trim() === savedId) : null;

    let ipnId;
    if (savedMatch) ipnId = savedMatch.ipn_id.trim();
    else if (matching.length === 1) ipnId = matching[0].ipn_id.trim();
    else if (matching.length > 1) throw new Error('Multiple active Pesapal IPN registrations match the configured URL. Manual review is required.');
    else ipnId = await registerPesapalIpn(token, ipnUrl, baseUrl);

    if (ipnId !== savedId) {
        const { data, error } = await admin
            .from('churches')
            .update({ pesapal_ipn_id: ipnId })
            .eq('id', church.id)
            .select('id')
            .maybeSingle();
        if (error || !data) throw new Error('Pesapal IPN was resolved, but its ID could not be saved to the church.');
    }
    return ipnId;
}

function validateRedirectUrl(value) {
    let parsed;
    try {
        parsed = new URL(value);
    } catch {
        throw new Error('Pesapal returned an invalid payment URL.');
    }
    if (parsed.protocol !== 'https:' || !(parsed.hostname === 'pesapal.com' || parsed.hostname.endsWith('.pesapal.com')) || parsed.username || parsed.password) {
        throw new Error('Pesapal returned an untrusted payment URL.');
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

function validateEventUrls() {
    const ipn = applyPesapalPreviewProtectionBypass(
        configuredOrDeploymentUrl(process.env.PESAPAL_IPN_URL, '/api/pesapal-ipn', 'PESAPAL_IPN_URL')
    );
    const callback = applyPesapalPreviewProtectionBypass(
        configuredOrDeploymentUrl(process.env.PESAPAL_EVENT_CALLBACK_URL, '/event-payment-success.html', 'PESAPAL_EVENT_CALLBACK_URL')
    );
    if (ipn.pathname.replace(/\/+$/, '') !== '/api/pesapal-ipn' ||
        callback.pathname.replace(/\/+$/, '') !== '/event-payment-success.html' ||
        !hasOnlyPesapalPreviewProtectionParams(ipn) ||
        !hasOnlyPesapalPreviewProtectionParams(callback) ||
        ipn.origin !== callback.origin ||
        ipn.search !== callback.search) {
        throw new Error('Event callback and shared IPN must use the same deployment and approved Preview protection parameters.');
    }
    return { ipnUrl: ipn.toString(), callbackUrl: callback.toString() };
}

function validUuid(value) {
    return typeof value === 'string' && /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value);
}

export default async function handler(req, res) {
    if (req.method !== 'POST') {
        res.setHeader('Allow', 'POST');
        return res.status(405).json({ success: false, error: 'Method not allowed.' });
    }

    let orderId = null;
    let transactionId = null;
    let submissionStarted = false;

    try {
        requirePreviewAndReleaseFlags();
        const body = getRequestBody(req);
        if (!body) return res.status(400).json({ success: false, error: 'A valid JSON request body is required.' });

        const accessToken = getBearerToken(req);
        if (!accessToken) return res.status(401).json({ success: false, error: 'Sign in to purchase an event ticket.' });

        const eventId = String(body.event_id || '').trim();
        if (!validUuid(eventId)) return res.status(400).json({ success: false, error: 'A valid event ID is required.' });

        const { ipnUrl, callbackUrl } = validateEventUrls();
        const admin = getSupabaseAdmin();
        const { data: authData, error: authError } = await admin.auth.getUser(accessToken);
        if (authError || !authData?.user) return res.status(401).json({ success: false, error: 'Your sign-in session has expired. Please sign in again.' });

        // This request-scoped client ensures auth.uid() inside the SECURITY DEFINER
        // order-creation RPC is the verified member, not the service role.
        const userContext = getSupabaseUserContext(accessToken);
        const { data: createdOrder, error: createError } = await userContext.rpc('event_ticket_create_order', { p_event_id: eventId });
        if (createError || !createdOrder?.order_id) {
            const accountingNotReady = String(createError?.message || '').includes('EVENT_TICKET_ACCOUNTING_NOT_READY');
            if (accountingNotReady) {
                return res.status(422).json({
                    success: false,
                    contact_finance: true,
                    retryable: false,
                    error: 'The receiving church has not confirmed the deferred-revenue accounting setup and approved exchange rate for this ticket currency and business date. No Pesapal payment has been submitted. Contact the church Finance Officer before trying again.'
                });
            }
            console.error('[event-ticket-checkout] order creation failed:', createError?.message || 'Unexpected RPC response.');
            return res.status(400).json({ success: false, error: createError?.message || 'Could not create the ticket order.' });
        }
        orderId = createdOrder.order_id;
        const eventTitle = String(createdOrder.event_title || '').trim();
        if (!eventTitle) throw new Error('The validated event title was not returned by ticket-order creation.');

        const { data: order, error: orderError } = await admin
            .from('event_ticket_orders')
            .select('id, church_id, event_id, buyer_user_id, merchant_reference, transaction_id, amount, currency_code, currency_minor_unit_exponent, payment_status, ticket_status, expires_at, pesapal_redirect_url, pesapal_submission_started_at, pesapal_submitted_at')
            .eq('id', orderId)
            .maybeSingle();
        if (orderError || !order) throw new Error('The ticket order could not be reloaded securely.');
        if (order.buyer_user_id !== authData.user.id || order.event_id !== eventId) throw new Error('The ticket order does not belong to this signed-in member and event.');

        if (order.payment_status === 'COMPLETED' && order.ticket_status === 'ISSUED') {
            return res.status(200).json({ success: true, already_issued: true, order_id: order.id, payment_status: order.payment_status, ticket_status: order.ticket_status });
        }
        if (order.payment_status === 'COMPLETED') {
            return res.status(409).json({
                success: false,
                order_id: order.id,
                payment_status: order.payment_status,
                ticket_status: order.ticket_status,
                contact_finance: true,
                retryable: false,
                error: 'Your payment is already confirmed, but ticket issuance is awaiting church finance/accounting review. Do not pay again. Contact the receiving church Finance Officer.'
            });
        }
        if (order.payment_status !== 'PENDING') {
            return res.status(409).json({
                success: false,
                order_id: order.id,
                payment_status: order.payment_status,
                ticket_status: order.ticket_status,
                contact_finance: true,
                retryable: false,
                error: 'This ticket order is no longer payable. Contact the receiving church Finance Officer to review its payment status before taking any further action.'
            });
        }
        if (order.pesapal_submission_started_at && !order.pesapal_redirect_url) {
            return res.status(409).json({
                success: false,
                order_id: order.id,
                merchant_reference: order.merchant_reference,
                payment_status: order.payment_status,
                contact_finance: true,
                retryable: false,
                error: 'A Pesapal submission was already started for this order, but its checkout URL was not saved. BelieversMeet will not submit a duplicate charge. Check the existing payment status or contact the church Finance Officer.'
            });
        }

        const orderCurrency = String(order.currency_code || '').trim().toUpperCase();
        const rawOrderExponent = order.currency_minor_unit_exponent;
        if (!isValidEventTicketCurrencyCode(orderCurrency) || !isValidMinorUnitExponent(rawOrderExponent)) {
            throw new Error('The ticket order is missing a valid ISO currency or immutable precision snapshot. Contact the event organiser before attempting payment.');
        }
        const orderExponent = Number(rawOrderExponent);

        // Each church has its own Pesapal merchant and settlement destination.
        // A global environment allowlist cannot prove this specific merchant's
        // currency capability. Check Super Admin's verified record before
        // authenticating to Pesapal or attaching a payment transaction.
        const { data: merchantCurrencyEnabled, error: merchantCurrencyError } = await admin.rpc(
            'is_event_pesapal_currency_enabled',
            {
                p_church_id: order.church_id,
                p_currency_code: orderCurrency
            }
        );
        if (merchantCurrencyError || merchantCurrencyEnabled !== true) {
            console.warn('[event-ticket-checkout] receiving-church Pesapal currency capability blocked checkout:', {
                orderSuffix: String(order.id).slice(-8),
                currency: orderCurrency,
                lookupFailed: Boolean(merchantCurrencyError)
            });
            return res.status(422).json({
                success: false,
                order_id: order.id,
                currency: orderCurrency,
                contact_finance: true,
                retryable: false,
                error: 'The receiving church Pesapal merchant has not been verified for this ticket currency. No new Pesapal submission was made by this request; any existing attempt remains unchanged. Contact the church Finance Officer.'
            });
        }

        if (order.pesapal_redirect_url) {
            return res.status(200).json({ success: true, existing_checkout: true, order_id: order.id, merchant_reference: order.merchant_reference, redirect_url: validateRedirectUrl(order.pesapal_redirect_url) });
        }

        if (toMinorUnits(order.amount, orderExponent) === null) {
            throw new Error('The ticket order amount does not match its saved currency precision. Contact the event organiser before attempting payment.');
        }

        // Re-check immediately before attaching a transaction or contacting Pesapal.
        // This also protects existing pending orders that were created before an
        // accounting mapping, currency setting or approved FX rate changed.
        const { data: accountingReady, error: accountingReadinessError } = await admin.rpc(
            'accounting_event_ticket_checkout_is_ready',
            {
                p_church_id: order.church_id,
                p_source_currency: orderCurrency,
                p_source_amount: order.amount
            }
        );
        if (accountingReadinessError || accountingReady !== true) {
            console.warn('[event-ticket-checkout] deferred-revenue accounting preflight blocked checkout:', {
                orderSuffix: String(order.id).slice(-8),
                currency: orderCurrency,
                lookupFailed: Boolean(accountingReadinessError)
            });
            return res.status(422).json({
                success: false,
                order_id: order.id,
                currency: orderCurrency,
                contact_finance: true,
                retryable: false,
                error: 'The receiving church deferred-revenue accounting is not ready for this currency and business date. No new Pesapal payment was submitted. Contact the church Finance Officer to confirm the approved exchange rate and ticket-accounting mapping.'
            });
        }

        const [{ data: profile, error: profileError }, { data: church, error: churchError }] = await Promise.all([
            admin.from('profiles').select('full_name, email, phone').eq('id', authData.user.id).maybeSingle(),
            admin.from('churches').select('id, name, status, pesapal_consumer_key, pesapal_consumer_secret, pesapal_ipn_id, pesapal_env').eq('id', order.church_id).maybeSingle()
        ]);

        if (profileError || churchError || !profile || !church) {
            const summarizeLookupError = (lookupError) => lookupError ? {
                code: lookupError.code || null,
                message: String(lookupError.message || 'Unknown Supabase error').slice(0, 240)
            } : null;

            console.error('[event-ticket-checkout] member/church lookup failed:', {
                orderSuffix: String(order.id).slice(-8),
                authenticatedUserMatchesOrder: authData.user.id === order.buyer_user_id,
                eventTitleReceivedFromValidatedRpc: Boolean(eventTitle),
                profileFound: Boolean(profile),
                profileError: summarizeLookupError(profileError),
                churchFound: Boolean(church),
                churchError: summarizeLookupError(churchError)
            });

            throw new Error('Member or receiving-church details could not be verified.');
        }
        if (String(church.status || '').toLowerCase() !== 'approved' || !church.pesapal_consumer_key || !church.pesapal_consumer_secret) throw new Error('The event church is not approved or has not completed Pesapal setup.');

        const payerName = String(profile.full_name || authData.user.user_metadata?.full_name || '').trim().replace(/\s+/g, ' ');
        const payerEmail = String(profile.email || authData.user.email || '').trim().toLowerCase();
        const payerPhone = String(body.payer_phone || profile.phone || '').trim();
        const payerCountry = String(body.payer_country || 'UG').trim().toUpperCase();
        if (payerName.length < 2 || payerName.length > 100) throw new Error('Complete your member profile with your full name before purchasing a ticket.');
        if (payerEmail.length > 254 || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(payerEmail)) throw new Error('A valid member email address is required.');
        const phoneDigits = payerPhone.replace(/\D/g, '');
        if (payerPhone.length > 20 || phoneDigits.length < 7 || phoneDigits.length > 15 || !/^[+\d\s().-]+$/.test(payerPhone)) throw new Error('Enter a valid payer phone number.');
        if (!ALLOWED_COUNTRIES.has(payerCountry)) throw new Error('Choose a supported payer country.');

        const baseUrl = getPesapalBaseUrl((process.env.VERCEL_ENV || '').toLowerCase() === 'preview' ? 'sandbox' : (church.pesapal_env || 'sandbox'));
        const token = await getPesapalToken(church.pesapal_consumer_key.trim(), church.pesapal_consumer_secret.trim(), baseUrl);
        const ipnId = await resolveIpnId(admin, church, token, ipnUrl, baseUrl);

        if (!order.transaction_id) {
            const { data: attached, error: attachError } = await admin.rpc('event_ticket_attach_transaction', {
                p_order_id: order.id,
                p_payer_name: payerName,
                p_payer_email: payerEmail,
                p_payer_phone: payerPhone,
                p_payer_country: payerCountry
            });
            if (attachError || !attached?.transaction_id) throw new Error(attachError?.message || 'Could not create the ticket payment transaction.');
            transactionId = attached.transaction_id;
        } else {
            transactionId = order.transaction_id;
        }

        const { data: transaction, error: transactionError } = await admin
            .from('transactions')
            .select('id, church_id, user_id, merchant_reference, amount, currency, payment_type, payment_method, status, pesapal_tracking_id')
            .eq('id', transactionId)
            .maybeSingle();
        if (transactionError || !transaction) throw new Error('The ticket payment transaction could not be verified.');
        const transactionCurrency = String(transaction.currency || '').trim().toUpperCase();
        const orderMinorAmount = toMinorUnits(order.amount, orderExponent);
        const transactionMinorAmount = toMinorUnits(transaction.amount, orderExponent);
        if (transaction.payment_type !== 'event_ticket' ||
            String(transaction.payment_method || '').toLowerCase() !== 'pesapal' ||
            transaction.merchant_reference !== order.merchant_reference ||
            transaction.church_id !== order.church_id ||
            transaction.user_id !== authData.user.id ||
            transactionCurrency !== orderCurrency ||
            orderMinorAmount === null ||
            transactionMinorAmount === null ||
            orderMinorAmount !== transactionMinorAmount) {
            throw new Error('The payment transaction does not match the ticket order and its currency precision snapshot.');
        }
        if (transaction.status !== 'PENDING') throw new Error('The existing ticket payment is no longer pending; verify its current status instead of starting another checkout.');
        if (transaction.pesapal_tracking_id) throw new Error('This ticket payment already has a Pesapal tracking ID. Verify the existing attempt instead of submitting another order.');

        // Claim the one permitted provider submission before making the network call.
        // If the request outcome is uncertain, this timestamp deliberately blocks resubmission.
        const { data: claimed, error: claimError } = await admin
            .from('event_ticket_orders')
            .update({ pesapal_submission_started_at: new Date().toISOString() })
            .eq('id', order.id)
            .eq('transaction_id', transactionId)
            .eq('payment_status', 'PENDING')
            .is('pesapal_submission_started_at', null)
            .select('id')
            .maybeSingle();
        if (claimError || !claimed) {
            const { data: latest } = await admin.from('event_ticket_orders').select('pesapal_redirect_url, pesapal_submission_started_at').eq('id', order.id).maybeSingle();
            if (latest?.pesapal_redirect_url) return res.status(200).json({ success: true, existing_checkout: true, order_id: order.id, redirect_url: validateRedirectUrl(latest.pesapal_redirect_url) });
            return res.status(409).json({ success: false, error: 'Another checkout request has already claimed this order. Do not retry a new payment submission; verify the existing attempt.' });
        }
        submissionStarted = true;

        const words = payerName.split(/\s+/);
        const orderPayload = {
            id: order.merchant_reference,
            currency: order.currency_code,
            amount: Number(order.amount),
            description: `BelieversMeet Event Ticket - ${eventTitle || 'Event'}`.slice(0, 100),
            callback_url: callbackUrl,
            redirect_mode: 'TOP_WINDOW',
            notification_id: ipnId,
            billing_address: {
                email_address: payerEmail,
                phone_number: payerPhone,
                country_code: payerCountry,
                first_name: words[0] || payerName,
                last_name: words.slice(1).join(' ')
            }
        };

        const response = await fetchPesapalResponseWithTimeout(`${baseUrl}/api/Transactions/SubmitOrderRequest`, {
            method: 'POST',
            headers: { Accept: 'application/json', 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
            body: JSON.stringify(orderPayload)
        }, 'Pesapal event-ticket order submission', 18000);
        const result = await readPesapalJson(response, 'Pesapal event-ticket order submission');
        if (!result.redirect_url || !result.order_tracking_id) throw new Error('Pesapal did not return a payment URL and tracking ID. The attempt is retained for reconciliation.');
        if (result.merchant_reference && result.merchant_reference !== order.merchant_reference) throw new Error('Pesapal returned a merchant reference that did not match this ticket order.');
        const redirectUrl = validateRedirectUrl(result.redirect_url);

        const [{ error: trackingError }, { error: orderSaveError }] = await Promise.all([
            admin.from('transactions').update({ pesapal_tracking_id: String(result.order_tracking_id) }).eq('id', transactionId),
            admin.from('event_ticket_orders').update({ pesapal_redirect_url: redirectUrl, pesapal_submitted_at: new Date().toISOString() }).eq('id', order.id).eq('transaction_id', transactionId)
        ]);
        if (trackingError || orderSaveError) {
            console.error('[event-ticket-checkout] Pesapal order was accepted but local persistence was incomplete:', {
                trackingSaveFailed: Boolean(trackingError),
                orderSaveFailed: Boolean(orderSaveError),
                orderSuffix: order.id.slice(-8)
            });
            // Returning the trusted provider URL still lets the buyer finish the payment.
            // The submission-started marker prevents a second charge attempt.
        }

        return res.status(200).json({
            success: true,
            order_id: order.id,
            merchant_reference: order.merchant_reference,
            redirect_url: redirectUrl,
            amount: Number(order.amount),
            currency: order.currency_code,
            persistence_warning: Boolean(trackingError || orderSaveError)
        });
    } catch (error) {
        const providerTimedOut = error?.code === 'PESAPAL_TIMEOUT';
        console.error('[event-ticket-checkout] failed:', {
            message: providerTimedOut ? 'Pesapal request timed out.' : (error?.message || 'Unknown error'),
            code: providerTimedOut ? 'PESAPAL_TIMEOUT' : undefined,
            orderSuffix: orderId ? String(orderId).slice(-8) : null,
            submissionStarted
        });
        const timeoutMessage = submissionStarted
            ? 'Pesapal did not confirm the checkout submission in time. It may have received the request. Do not submit again or pay again. Check the existing payment status or contact the receiving church Finance Officer.'
            : 'Pesapal setup did not respond in time. No payment order was submitted. You can retry this same checkout shortly.';
        return res.status(providerTimedOut ? 503 : (error.statusCode || 500)).json({
            success: false,
            checkout_submission_started: submissionStarted,
            contact_finance: providerTimedOut && submissionStarted,
            retryable: providerTimedOut && !submissionStarted,
            error: providerTimedOut
                ? timeoutMessage
                : (error?.message || 'Unable to initialize event-ticket checkout. Please contact the event organiser before retrying.')
        });
    }
}
