import { decryptPaymentCredential } from './payment-credential-crypto.js';
import { createHash, timingSafeEqual } from 'node:crypto';
import { getSupabaseAdmin } from './supabase-admin.js';

const FLUTTERWAVE_API_BASE = 'https://api.flutterwave.com/v3';
const REQUEST_TIMEOUT_MS = 18000;

export function getPaymentGatewaySupabase() {
    return getSupabaseAdmin();
}

export function safeCompareSecret(left, right) {
    const a = Buffer.from(String(left || ''), 'utf8');
    const b = Buffer.from(String(right || ''), 'utf8');
    return a.length > 0 && a.length === b.length && timingSafeEqual(a, b);
}

export function createFlutterwavePayloadHash(secretKey, amount, currency, customerEmail, txRef) {
    const hashedSecretKey = createHash('sha256').update(String(secretKey), 'utf8').digest('hex');
    const input = String(Number(amount)) + String(currency).toUpperCase() + String(customerEmail).trim().toLowerCase() + String(txRef) + hashedSecretKey;
    return createHash('sha256').update(input, 'utf8').digest('hex');
}

export function createRequestFingerprint(value) {
    return createHash('sha256').update(JSON.stringify(value)).digest('hex');
}

export function normalizeCurrency(value) {
    const currency = String(value || '').trim().toUpperCase();
    return ['UGX', 'USD', 'KES', 'TZS'].includes(currency) ? currency : null;
}

function toMinorUnits(value, currency) {
    const exponent = currency === 'UGX' || currency === 'KES' || currency === 'TZS' ? 0 : 2;
    const amount = Number(value);
    if (!Number.isFinite(amount) || amount <= 0) return null;
    const scaled = Math.round(amount * (10 ** exponent));
    if (!Number.isSafeInteger(scaled)) return null;
    return scaled;
}

export function getPlatformFlutterwaveCredentials() {
    const publicKey = String(process.env.FLUTTERWAVE_PLATFORM_PUBLIC_KEY || '').trim();
    const secretKey = String(process.env.FLUTTERWAVE_PLATFORM_SECRET_KEY || '').trim();
    const webhookSecret = String(process.env.FLUTTERWAVE_PLATFORM_WEBHOOK_SECRET || '').trim();
    const deployment = String(process.env.VERCEL_ENV || 'development').toLowerCase();
    const sandboxMode = deployment !== 'production';

    if (!publicKey || !secretKey || !webhookSecret) {
        throw new Error('BelieversMeet platform Flutterwave credentials are not configured in this Vercel environment.');
    }

    if (sandboxMode && (!publicKey.startsWith('FLWPUBK_TEST-') || !secretKey.startsWith('FLWSECK_TEST-'))) {
        throw new Error('Preview deployments only accept Flutterwave test credentials.');
    }

    if (!sandboxMode && (!publicKey.startsWith('FLWPUBK-') || publicKey.startsWith('FLWPUBK_TEST-') || !secretKey.startsWith('FLWSECK-') || secretKey.startsWith('FLWSECK_TEST-'))) {
        throw new Error('Test credentials cannot be used for a live platform subscription payment.');
    }

    return {
        publicKey,
        secretKey,
        webhookSecret,
        environment: sandboxMode ? 'sandbox' : 'live'
    };
}

export async function getChurchFlutterwaveCredentials(supabase, churchId) {
    const { data, error } = await supabase
        .from('payment_gateway_credentials')
        .select('id, church_id, environment, public_key, secret_key_encrypted, webhook_secret_encrypted, is_enabled, verification_status')
        .eq('church_id', churchId)
        .eq('provider', 'flutterwave')
        .maybeSingle();

    if (error) throw new Error('Could not load the church Flutterwave configuration.');
    if (!data || data.is_enabled !== true || data.verification_status !== 'verified') {
        throw new Error('This church has not completed Flutterwave setup. Choose another available payment method or contact church finance.');
    }

    const deployment = String(process.env.VERCEL_ENV || 'development').toLowerCase();
    const sandboxMode = deployment !== 'production';
    const secretKey = decryptPaymentCredential(data.secret_key_encrypted);
    const webhookSecret = decryptPaymentCredential(data.webhook_secret_encrypted);

    if (sandboxMode && (data.environment !== 'sandbox' ||
        !String(data.public_key || '').startsWith('FLWPUBK_TEST-') ||
        !secretKey.startsWith('FLWSECK_TEST-'))) {
        throw new Error('Preview deployments only accept church Flutterwave test credentials.');
    }

    if (!sandboxMode && (data.environment !== 'live' ||
        !String(data.public_key || '').startsWith('FLWPUBK-') ||
        String(data.public_key || '').startsWith('FLWPUBK_TEST-') ||
        !secretKey.startsWith('FLWSECK-') || secretKey.startsWith('FLWSECK_TEST-'))) {
        throw new Error('Live checkout requires a verified live church Flutterwave account.');
    }

    return {
        credentialId: data.id,
        publicKey: data.public_key,
        secretKey,
        webhookSecret,
        environment: data.environment
    };
}

export async function fetchFlutterwaveTransaction(secretKey, transactionId) {
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), REQUEST_TIMEOUT_MS);

    try {
        const response = await fetch(
            `${FLUTTERWAVE_API_BASE}/transactions/${encodeURIComponent(String(transactionId))}/verify`,
            {
                method: 'GET',
                headers: {
                    Accept: 'application/json',
                    'Content-Type': 'application/json',
                    Authorization: `Bearer ${secretKey}`
                },
                signal: controller.signal
            }
        );

        const raw = await response.text();
        let payload;
        try {
            payload = raw ? JSON.parse(raw) : {};
        } catch {
            throw new Error('Flutterwave returned an unreadable verification response.');
        }

        if (!response.ok || payload.status !== 'success' || !payload.data) {
            const message = String(payload.message || 'Flutterwave could not verify this transaction.');
            if (response.status >= 500 || response.status === 429) {
                throw new Error('Flutterwave verification is temporarily unavailable. Retry the same payment status check.');
            }
            throw new Error(message);
        }

        return payload.data;
    } catch (error) {
        if (error?.name === 'AbortError') {
            throw new Error('Flutterwave verification timed out. The payment remains pending; do not pay again.');
        }
        throw error;
    } finally {
        clearTimeout(timeout);
    }
}

async function captureDonationAccounting(supabase, attempt) {
    const { data, error } = await supabase.rpc('accounting_process_gateway_transaction', {
        p_transaction_id: attempt.transaction_id,
        p_exchange_rate: null
    });

    if (error || !data || typeof data.status !== 'string') {
        await supabase
            .from('gateway_payment_attempts')
            .update({
                metadata: {
                    ...(attempt.metadata || {}),
                    accounting_capture_pending: true,
                    accounting_capture_error: String(error?.message || 'Unexpected accounting response.').slice(0, 500)
                },
                updated_at: new Date().toISOString()
            })
            .eq('id', attempt.id);

        return {
            accounting_capture_pending: true,
            accounting_status: null
        };
    }

    await supabase
        .from('gateway_payment_attempts')
        .update({
            metadata: {
                ...(attempt.metadata || {}),
                accounting_capture_pending: false,
                accounting_capture_error: null,
                accounting_event_id: data.event_id || null,
                accounting_journal_id: data.journal_id || null,
                accounting_status: data.status
            },
            updated_at: new Date().toISOString()
        })
        .eq('id', attempt.id);

    return {
        accounting_capture_pending: false,
        accounting_status: data.status
    };
}

async function settleSubscriptionInvoice(supabase, attempt, providerTransaction) {
    const { data: payment, error: paymentReadError } = await supabase
        .from('church_payments')
        .select('id, church_id, invoice_id, provider, provider_order_id, provider_transaction_id, amount, currency, status')
        .eq('id', attempt.payment_id)
        .maybeSingle();

    if (paymentReadError || !payment) {
        throw new Error('The subscription payment record could not be loaded for settlement.');
    }

    if (payment.provider !== 'flutterwave' ||
        payment.provider_order_id !== attempt.merchant_reference ||
        payment.church_id !== attempt.church_id ||
        Number(payment.amount) !== Number(attempt.amount) ||
        payment.currency !== attempt.currency) {
        throw new Error('The subscription payment record does not match the reserved checkout.');
    }

    if (payment.status !== 'completed') {
        const { data: savedPayment, error: paymentSaveError } = await supabase
            .from('church_payments')
            .update({
                status: 'completed',
                provider_transaction_id: String(providerTransaction.id),
                provider_status: String(providerTransaction.status || 'successful'),
                verified_at: new Date().toISOString(),
                updated_at: new Date().toISOString()
            })
            .eq('id', payment.id)
            .eq('status', 'pending')
            .select('id')
            .maybeSingle();

        if (paymentSaveError || !savedPayment) {
            const { data: refreshedPayment, error: refreshError } = await supabase
                .from('church_payments')
                .select('id, status, provider_transaction_id')
                .eq('id', payment.id)
                .maybeSingle();

            if (refreshError || refreshedPayment?.status !== 'completed' ||
                String(refreshedPayment.provider_transaction_id) !== String(providerTransaction.id)) {
                throw new Error('Flutterwave confirmed the charge, but the subscription payment ledger update needs reconciliation.');
            }
        }
    } else if (String(payment.provider_transaction_id) !== String(providerTransaction.id)) {
        throw new Error('A different provider transaction is already attached to this subscription payment.');
    }

    const { data: invoice, error: invoiceReadError } = await supabase
        .from('church_invoices')
        .select('id, church_id, subscription_id, status, billing_interval, billing_period_start, billing_period_end, total_amount, currency')
        .eq('id', attempt.invoice_id)
        .maybeSingle();

    if (invoiceReadError || !invoice || invoice.church_id !== attempt.church_id ||
        invoice.status === 'void' || Number(invoice.total_amount) !== Number(attempt.amount) ||
        invoice.currency !== attempt.currency) {
        throw new Error('The verified payment could not be matched to a payable subscription invoice.');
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
            const { data: refreshedInvoice, error: refreshError } = await supabase
                .from('church_invoices')
                .select('id, status')
                .eq('id', invoice.id)
                .maybeSingle();

            if (refreshError || refreshedInvoice?.status !== 'paid') {
                throw new Error('The verified payment is saved, but the subscription invoice settlement needs reconciliation.');
            }
        }
    }

    if (!invoice.billing_period_end || !Number.isFinite(Date.parse(invoice.billing_period_end))) {
        throw new Error('The paid Flutterwave invoice has an invalid subscription period end date.');
    }

    // Delayed provider callbacks must never move an already renewed church
    // back to an older paid period. The database filter makes the guard
    // atomic with the entitlement update.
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
        throw new Error('The invoice is paid, but subscription entitlement dates need reconciliation.');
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
            throw new Error('The invoice is paid, but subscription entitlement dates need reconciliation.');
        }
        // A later paid invoice already advanced the subscription; retain it.
    }
}

export async function verifyAndApplyFlutterwaveAttempt(supabase, attempt, transactionId) {
    if (!attempt || attempt.provider !== 'flutterwave') {
        throw new Error('The Flutterwave payment reference was not found.');
    }

    if (attempt.status === 'reversed') {
        return {
            success: true, verified: false, pending: false,
            status: 'REVERSED', merchant_reference: attempt.merchant_reference,
            amount: Number(attempt.amount), currency: attempt.currency
        };
    }

    const credentials = attempt.purpose === 'subscription'
        ? getPlatformFlutterwaveCredentials()
        : await getChurchFlutterwaveCredentials(supabase, attempt.church_id);

    const providerTransaction = await fetchFlutterwaveTransaction(
        credentials.secretKey,
        transactionId
    );

    const providerId = String(providerTransaction.id || '');
    const suppliedId = String(transactionId || '');
    if (!providerId || providerId !== suppliedId ||
        String(providerTransaction.tx_ref || '') !== attempt.merchant_reference) {
        throw new Error('Flutterwave returned a transaction reference or ID that does not match this checkout.');
    }

    const returnedCurrency = normalizeCurrency(providerTransaction.currency);
    if (returnedCurrency !== attempt.currency) {
        throw new Error('Flutterwave returned a currency that does not match this payment.');
    }

    const expectedMinor = toMinorUnits(attempt.amount, attempt.currency);
    const returnedMinor = toMinorUnits(providerTransaction.amount, returnedCurrency);
    if (expectedMinor === null || returnedMinor === null || returnedMinor !== expectedMinor) {
        throw new Error('Flutterwave returned an amount that does not exactly match this payment.');
    }

    const providerStatus = String(providerTransaction.status || '').trim().toLowerCase();
    if (providerStatus !== 'successful') {
        if (['failed', 'cancelled'].includes(providerStatus)) {
            if (attempt.purpose === 'donation' && attempt.transaction_id) {
                await supabase.from('transactions')
                    .update({ status: 'FAILED', updated_at: new Date().toISOString() })
                    .eq('id', attempt.transaction_id)
                    .eq('status', 'PENDING');
            }
            if (attempt.purpose === 'subscription' && attempt.payment_id) {
                await supabase.from('church_payments')
                    .update({ status: 'failed', provider_status: providerStatus, updated_at: new Date().toISOString() })
                    .eq('id', attempt.payment_id)
                    .eq('status', 'pending');
            }
            await supabase.from('gateway_payment_attempts')
                .update({ status: 'failed', provider_status: providerStatus, updated_at: new Date().toISOString() })
                .eq('id', attempt.id)
                .eq('status', 'pending');

            return {
                success: true, verified: true, pending: false,
                status: 'FAILED', merchant_reference: attempt.merchant_reference,
                amount: Number(attempt.amount), currency: attempt.currency
            };
        }

        await supabase.from('gateway_payment_attempts')
            .update({ provider_status: providerStatus || 'pending', updated_at: new Date().toISOString() })
            .eq('id', attempt.id)
            .eq('status', 'pending');

        return {
            success: true, verified: false, pending: true,
            status: 'PENDING', merchant_reference: attempt.merchant_reference,
            amount: Number(attempt.amount), currency: attempt.currency,
            message: 'Flutterwave has not confirmed this payment yet. Do not pay again; check this same reference again shortly.'
        };
    }

    if (attempt.status === 'failed' || attempt.status === 'cancelled') {
        throw new Error('This payment attempt was already closed as failed. Start a new donation or subscription attempt.');
    }

    if (attempt.purpose === 'donation') {
        const { data: transaction, error: transactionReadError } = await supabase
            .from('transactions')
            .select('id, church_id, merchant_reference, amount, currency, payment_type, payment_method, status')
            .eq('id', attempt.transaction_id)
            .maybeSingle();

        if (transactionReadError || !transaction ||
            transaction.church_id !== attempt.church_id ||
            transaction.merchant_reference !== attempt.merchant_reference ||
            transaction.payment_method !== 'flutterwave' ||
            Number(transaction.amount) !== Number(attempt.amount) ||
            transaction.currency !== attempt.currency) {
            throw new Error('The donation ledger entry does not match the verified Flutterwave payment.');
        }

        if (transaction.status !== 'COMPLETED') {
            if (['FAILED', 'REVERSED'].includes(transaction.status)) {
                throw new Error('This donation was closed before the provider confirmed success. Finance review is required.');
            }
            const { data: savedTransaction, error: transactionSaveError } = await supabase
                .from('transactions')
                .update({ status: 'COMPLETED', updated_at: new Date().toISOString() })
                .eq('id', transaction.id)
                .eq('status', 'PENDING')
                .select('id')
                .maybeSingle();

            if (transactionSaveError || !savedTransaction) {
                const { data: refreshed, error: refreshError } = await supabase
                    .from('transactions')
                    .select('status')
                    .eq('id', transaction.id)
                    .maybeSingle();
                if (refreshError || refreshed?.status !== 'COMPLETED') {
                    throw new Error('Flutterwave confirmed the donation, but the transaction status needs reconciliation.');
                }
            }
        }

        await supabase.from('gateway_payment_attempts')
            .update({
                status: 'completed',
                provider_transaction_id: providerId,
                provider_status: providerStatus,
                verified_at: new Date().toISOString(),
                updated_at: new Date().toISOString()
            })
            .eq('id', attempt.id);

        const accounting = await captureDonationAccounting(supabase, attempt);
        return {
            success: true, verified: true, pending: false,
            status: 'COMPLETED', merchant_reference: attempt.merchant_reference,
            amount: Number(attempt.amount), currency: attempt.currency,
            ...accounting
        };
    }

    await settleSubscriptionInvoice(supabase, attempt, providerTransaction);

    await supabase.from('gateway_payment_attempts')
        .update({
            status: 'completed',
            provider_transaction_id: providerId,
            provider_status: providerStatus,
            verified_at: new Date().toISOString(),
            updated_at: new Date().toISOString()
        })
        .eq('id', attempt.id);

    return {
        success: true, verified: true, pending: false,
        status: 'COMPLETED', merchant_reference: attempt.merchant_reference,
        amount: Number(attempt.amount), currency: attempt.currency
    };
}
