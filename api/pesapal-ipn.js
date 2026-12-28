import { getSupabaseAdmin } from '../lib/supabase-admin.js';
import { isValidMinorUnitExponent, toMinorUnits } from '../lib/event-ticket-currency.js';
import { classifyEventTicketAccountingOutcome } from '../lib/event-ticket-accounting-outcomes.js';
import { getPesapalApiBaseUrl } from '../lib/pesapal-api-client.js';
import { persistEventTicketProviderConfirmationCode } from '../lib/event-ticket-provider-confirmation.js';

function getBaseUrl(environment) {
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
        // Read the body before clearing the timeout: a provider can send headers
        // promptly and then stall while streaming the response body.
        const responseText = await response.text();
        return {
            ok: response.ok,
            text: async () => responseText
        };
    } catch (error) {
        if (controller.signal.aborted || error?.name === 'AbortError' || error?.name === 'TimeoutError') {
            const timeoutError = new Error(`${label} timed out. Pesapal has not been confirmed to have completed this request.`);
            timeoutError.statusCode = 503;
            timeoutError.code = 'PESAPAL_TIMEOUT';
            throw timeoutError;
        }
        throw error;
    } finally {
        clearTimeout(timeoutId);
    }
}

async function readJson(response, label, allowPending = false) {
    const text = await response.text();

    let data;
    try {
        data = JSON.parse(text);
    } catch {
        throw new Error(`${label} returned an invalid response.`);
    }

    const providerStatus = String(data?.status ?? '');
    const providerMessage = String(data?.error?.message || data?.message || '').trim();
    if (response.ok && allowPending && providerStatus === '500' && providerMessage.toLowerCase() === 'pending payment') {
        return { __pesapalPendingPayment: true };
    }
    if (!response.ok || providerStatus !== '200') {
        throw new Error(providerMessage || `${label} request failed.`);
    }

    return data;
}

async function getPesapalToken(key, secret, baseUrl) {
    const response = await fetchPesapalResponseWithTimeout(
        `${baseUrl}/api/Auth/RequestToken`,
        {
            method: 'POST',
            headers: {
                Accept: 'application/json',
                'Content-Type': 'application/json'
            },
            body: JSON.stringify({
                consumer_key: key,
                consumer_secret: secret
            })
        },
        'Pesapal authentication',
        12000
    );

    const data = await readJson(response, 'Pesapal authentication');

    if (!data.token) {
        throw new Error('Pesapal did not return an access token.');
    }

    return data.token;
}

function getValue(value) {
    if (Array.isArray(value)) return value[0];
    return value;
}

function mapPaymentStatus(value) {
    const status = String(value || '').trim().toUpperCase();

    if (status === 'COMPLETED') return 'COMPLETED';
    if (status === 'FAILED') return 'FAILED';
    if (status === 'REVERSED') return 'REVERSED';
    // INVALID is not the same provider outcome as FAILED. Leave it for a
    // later status check / provider review rather than terminalising the order.

    return null;
}

function acknowledgement(type, trackingId, reference, status) {
    return {
        orderNotificationType: type || 'IPNCHANGE',
        orderTrackingId: trackingId || '',
        orderMerchantReference: reference || '',
        status
    };
}

export default async function handler(req, res) {
    if (!['GET', 'POST'].includes(req.method)) {
        res.setHeader('Allow', 'GET, POST');

        return res.status(405).json({
            success: false,
            error: 'Method not allowed.'
        });
    }

    const body = req.body && typeof req.body === 'object'
        ? req.body
        : {};

    const query = req.query || {};

    const notificationType = String(
        getValue(query.OrderNotificationType) ||
        getValue(body.OrderNotificationType) ||
        ''
    ).trim();

    const trackingId = String(
        getValue(query.OrderTrackingId) ||
        getValue(body.OrderTrackingId) ||
        ''
    ).trim();

    const merchantReference = String(
        getValue(query.OrderMerchantReference) ||
        getValue(body.OrderMerchantReference) ||
        ''
    ).trim();

    if (
        notificationType !== 'IPNCHANGE' ||
        !trackingId ||
        !merchantReference ||
        trackingId.length > 120 ||
        merchantReference.length > 120 ||
        !/^[a-zA-Z0-9-]+$/.test(trackingId) ||
        !/^[a-zA-Z0-9._-]+$/.test(merchantReference)
    ) {
        return res.status(400).json({
            ...acknowledgement(
                notificationType,
                trackingId,
                merchantReference,
                400
            ),
            message: 'Invalid Pesapal IPN parameters.'
        });
    }

    try {
        const supabase = getSupabaseAdmin();

        // Find the exact pending transaction using both identifiers.
        const { data: transaction, error: lookupError } =
            await supabase
                .from('transactions')
                .select(
                    'id, church_id, user_id, merchant_reference, pesapal_tracking_id, amount, currency, payment_type, payment_method, status'
                )
                .eq('merchant_reference', merchantReference)
                .maybeSingle();

        if (lookupError) {
            console.error('IPN transaction lookup failed:', lookupError.message);
            throw new Error('Transaction lookup failed.');
        }

        if (!transaction) {
            throw new Error('Transaction reference was not found.');
        }

        // Validate ticket-specific transaction identity before contacting Pesapal
        // or mutating the local transaction status.
        if (transaction.payment_type === 'event_ticket') {
            if (
                String(transaction.payment_method || '').toLowerCase() !== 'pesapal' ||
                !/^BM-TICKET-[0-9a-f-]{36}$/i.test(transaction.merchant_reference)
            ) {
                throw new Error('The event-ticket transaction identity is invalid.');
            }
        }

        // A ticket IPN is retryable until checkout has persisted the exact provider
        // tracking ID. Never acknowledge a Pending Payment response for an unlinked
        // or different tracking ID. Keep the legacy donation comparison unchanged.
        if (transaction.payment_type === 'event_ticket') {
            if (!transaction.pesapal_tracking_id || transaction.pesapal_tracking_id !== trackingId) {
                throw new Error('Event-ticket Pesapal tracking ID has not been securely linked to this transaction.');
            }
        } else if (
            transaction.pesapal_tracking_id &&
            transaction.pesapal_tracking_id !== trackingId
        ) {
            throw new Error('Pesapal tracking ID does not match the transaction.');
        }

        let ticketOrder = null;
        let ticketCurrencyExponent = null;
        if (transaction.payment_type === 'event_ticket') {
            const { data: order, error: orderError } = await supabase
                .from('event_ticket_orders')
                .select('id, church_id, buyer_user_id, merchant_reference, transaction_id, amount, currency_code, currency_minor_unit_exponent')
                .eq('transaction_id', transaction.id)
                .maybeSingle();
            if (orderError || !order) throw new Error('The event-ticket order linked to this payment could not be verified.');

            const orderCurrency = String(order.currency_code || '').trim().toUpperCase();
            const rawTicketCurrencyExponent = order.currency_minor_unit_exponent;
            const ticketExponentIsValid = isValidMinorUnitExponent(rawTicketCurrencyExponent);
            ticketCurrencyExponent = ticketExponentIsValid ? Number(rawTicketCurrencyExponent) : null;
            if (!/^[A-Z]{3}$/.test(orderCurrency) || !ticketExponentIsValid ||
                order.church_id !== transaction.church_id ||
                order.buyer_user_id !== transaction.user_id ||
                order.merchant_reference !== transaction.merchant_reference ||
                order.transaction_id !== transaction.id ||
                orderCurrency !== String(transaction.currency || '').trim().toUpperCase()) {
                throw new Error('The event-ticket order, payment and currency precision snapshot do not match.');
            }

            const orderAmount = toMinorUnits(order.amount, ticketCurrencyExponent);
            const transactionAmount = toMinorUnits(transaction.amount, ticketCurrencyExponent);
            if (orderAmount === null || transactionAmount === null || orderAmount !== transactionAmount) {
                throw new Error('The event-ticket order amount does not match its payment transaction.');
            }
            ticketOrder = order;
        }

        // Obtain payment credentials only from this transaction's church.
        const { data: church, error: churchError } = await supabase
            .from('churches')
            .select(
                'id, pesapal_consumer_key, pesapal_consumer_secret, pesapal_env'
            )
            .eq('id', transaction.church_id)
            .maybeSingle();

        if (churchError) {
            console.error('IPN church lookup failed:', churchError.message);
            throw new Error('Church lookup failed.');
        }

        if (
            !church?.pesapal_consumer_key ||
            !church?.pesapal_consumer_secret
        ) {
            throw new Error('Church Pesapal credentials are not configured.');
        }

        const baseUrl = getBaseUrl((process.env.VERCEL_ENV || '').toLowerCase() === 'preview' ? 'sandbox' : (church.pesapal_env || 'sandbox'));

        const token = await getPesapalToken(
            church.pesapal_consumer_key.trim(),
            church.pesapal_consumer_secret.trim(),
            baseUrl
        );

        // Never trust the IPN itself as proof of payment.
        const statusUrl = new URL(
            `${baseUrl}/api/Transactions/GetTransactionStatus`
        );
        statusUrl.searchParams.set('orderTrackingId', trackingId);

        const statusResponse = await fetchPesapalResponseWithTimeout(statusUrl.toString(), {
            method: 'GET',
            headers: {
                Accept: 'application/json',
                'Content-Type': 'application/json',
                Authorization: `Bearer ${token}`
            }
        }, 'Pesapal transaction verification', 18000);

        const payment = await readJson(
            statusResponse,
            'Pesapal transaction verification',
            true
        );

        // A verified provider Pending Payment response is not a failure for
        // either donations or event tickets. Acknowledge the notification but
        // leave the saved payment status and any fulfillment/accounting state alone.
        if (payment.__pesapalPendingPayment === true) {
            return res.status(200).json(
                acknowledgement(notificationType, trackingId, merchantReference, 200)
            );
        }

        // Verify the reference and tracking ID returned by Pesapal.
        if (
            String(payment.merchant_reference || '') !==
            transaction.merchant_reference
        ) {
            throw new Error('Pesapal merchant reference mismatch.');
        }
        if (
            transaction.payment_type === 'event_ticket' &&
            payment.order_tracking_id &&
            String(payment.order_tracking_id) !== trackingId
        ) {
            throw new Error('Pesapal tracking ID response does not match the notification.');
        }

        // Verify the original amount and currency.
        const storedCurrency = String(
            transaction.currency || 'UGX'
        ).toUpperCase();

        const returnedCurrency = String(
            payment.currency || ''
        ).toUpperCase();

        if (storedCurrency !== returnedCurrency) {
            throw new Error('Pesapal currency does not match the transaction.');
        }

        let amountExponent;
        if (transaction.payment_type === 'event_ticket') {
            if (!ticketOrder || ticketCurrencyExponent === null) {
                throw new Error('The event-ticket currency precision snapshot is unavailable.');
            }
            amountExponent = ticketCurrencyExponent;
        } else {
            if (!['UGX', 'USD'].includes(storedCurrency)) {
                throw new Error('Unsupported non-ticket transaction currency.');
            }
            amountExponent = storedCurrency === 'UGX' ? 0 : 2;
        }

        const storedAmount = toMinorUnits(transaction.amount, amountExponent);
        const returnedAmount = toMinorUnits(payment.amount, amountExponent);

        if (
            storedAmount === null ||
            returnedAmount === null ||
            storedAmount !== returnedAmount
        ) {
            throw new Error('Pesapal amount does not match the transaction.');
        }

        const providerDescription = String(payment.payment_status_description || '').trim().toUpperCase();
        const hasProviderStatusCode = payment.status_code !== null
            && payment.status_code !== undefined
            && String(payment.status_code).trim() !== '';
        const providerStatusCode = hasProviderStatusCode ? Number(payment.status_code) : null;
        if (providerDescription === 'INVALID' || (hasProviderStatusCode && providerStatusCode === 0)) {
            console.warn('Pesapal IPN returned INVALID; transaction state left unchanged for provider review.', {
                referenceSuffix: String(merchantReference).slice(-8),
                previousStatus: transaction.status,
                providerStatus: 'INVALID',
                providerStatusCode: Number.isFinite(providerStatusCode) ? providerStatusCode : null
            });
            throw new Error('Pesapal returned INVALID. No payment failure or ticket decision was recorded; provider review is required.');
        }

        const verifiedStatus = mapPaymentStatus(providerDescription);

        if (!verifiedStatus) {
            throw new Error(
                'Pesapal returned an unrecognized payment status. No payment failure or ticket decision was recorded.'
            );
        }

        // Preserve terminal payment states against delayed provider notifications.
        // A stale Pending IPN must not reopen a payment already verified as Failed.
        let nextStatus = verifiedStatus;

        if (
            transaction.status === 'COMPLETED' &&
            verifiedStatus !== 'REVERSED'
        ) {
            nextStatus = 'COMPLETED';
        } else if (
            transaction.status === 'FAILED' &&
            verifiedStatus === 'PENDING'
        ) {
            nextStatus = 'FAILED';
        } else if (transaction.status === 'REVERSED') {
            nextStatus = 'REVERSED';
        }

        console.info('Pesapal IPN status decision:', {
            referenceSuffix: String(merchantReference).slice(-8),
            previousStatus: transaction.status,
            providerStatus: String(payment.payment_status_description || '').trim().toUpperCase().slice(0, 40),
            mappedStatus: verifiedStatus,
            savedStatus: nextStatus
        });
        const { data: updatedTransaction, error: updateError } =
            await supabase
                .from('transactions')
                .update({
                    status: nextStatus,
                    pesapal_tracking_id: trackingId,
                    updated_at: new Date().toISOString()
                })
                .eq('id', transaction.id)
                .eq('status', transaction.status)
                .select('id')
                .maybeSingle();

        if (updateError || !updatedTransaction) {
            console.error(
                'IPN transaction update failed:',
                updateError?.message || 'Transaction status changed concurrently.'
            );

            throw new Error(
                updateError
                    ? 'Could not save the verified payment status.'
                    : 'Transaction status changed concurrently; notification retry is required.'
            );
        }

        if (transaction.payment_type === 'event_ticket') {
            if (String(transaction.payment_method || '').toLowerCase() !== 'pesapal') {
                throw new Error('Event-ticket transaction has an unexpected payment method.');
            }

            // Persist the confirmation reference returned by the verified status
            // endpoint. It remains in the private schema and is never sent to clients.
            if (nextStatus === 'COMPLETED') {
                await persistEventTicketProviderConfirmationCode(
                    supabase,
                    transaction.id,
                    merchantReference,
                    payment.confirmation_code,
                    payment.payment_method,
                    'ipn'
                );
            }

            let reversalAccountingOutcome = 'not_applicable';
            if (nextStatus === 'COMPLETED' || nextStatus === 'REVERSED') {
                // This RPC is introduced in the deferred-revenue accounting tranche.
                // It must capture completions and reversals idempotently.
                const { data: ticketAccounting, error: ticketAccountingError } =
                    await supabase.rpc('accounting_process_event_ticket_transaction', {
                        p_transaction_id: transaction.id
                    });

                // The reviewed RPC returns journal_created on successful/idempotent capture.
                // Fail closed on requires_review AND every unexpected status.
                const accountingOutcome = classifyEventTicketAccountingOutcome(
                    nextStatus,
                    ticketAccounting,
                    ticketAccountingError
                );
                if (nextStatus === 'COMPLETED' && accountingOutcome !== 'accepted') {
                    const { error: holdError } = await supabase.rpc('event_ticket_mark_fulfillment_failed', {
                        p_transaction_id: transaction.id,
                        p_error: 'Payment verified; ticket issuance is held while deferred-revenue accounting is pending or under review.'
                    });
                    if (holdError) console.error('Could not mark event-ticket fulfillment for review:', holdError.message);
                    console.error('Event-ticket deferred-revenue capture failed:', ticketAccountingError?.message || 'Accounting requires review or returned an unexpected response.');
                    throw new Error('Verified event-ticket payment is saved, but deferred-revenue capture is pending.');
                }
                if (nextStatus === 'REVERSED') {
                    reversalAccountingOutcome = accountingOutcome;
                }
            }

            if (['COMPLETED', 'FAILED', 'REVERSED'].includes(nextStatus)) {
                const { data: ticketResult, error: ticketError } =
                    await supabase.rpc('event_ticket_process_verified_transaction', {
                        p_transaction_id: transaction.id
                    });

                if (ticketError || !ticketResult || typeof ticketResult.ticket_status !== 'string') {
                    if (nextStatus === 'COMPLETED') {
                        await supabase.rpc('event_ticket_mark_fulfillment_failed', {
                            p_transaction_id: transaction.id,
                            p_error: `Verified payment; ticket fulfillment failed: ${(ticketError?.message || 'unexpected RPC response').slice(0, 700)}`
                        });
                    }
                    console.error('Event-ticket fulfillment failed:', ticketError?.message || 'Unexpected RPC response.');
                    throw new Error('Verified event-ticket payment was saved, but ticket fulfillment is pending.');
                }

                // Tranche 2D returns a durable FULFILLMENT_FAILED result (rather
                // than throwing) when attendee synchronization fails. Ask Pesapal
                // to retry the IPN so a later replay can repair the roster.
                if (
                    nextStatus === 'COMPLETED' &&
                    (ticketResult.ticket_status === 'FULFILLMENT_FAILED' || ticketResult.retry_required === true)
                ) {
                    throw new Error('Payment is completed, but attendee registration needs retry.');
                }

                if (nextStatus === 'REVERSED') {
                    if (
                        ticketResult.payment_status !== 'REVERSED' ||
                        ticketResult.ticket_status !== 'REVOKED' ||
                        ticketResult.attendee_cleanup_required !== false
                    ) {
                        throw new Error('The reversal was verified, but ticket revocation or attendee cleanup is incomplete. Retry is required.');
                    }
                    if (reversalAccountingOutcome !== 'manual_review') {
                        throw new Error('The ticket is revoked, but reversal accounting did not return the expected manual-review state. Retry or manual review is required.');
                    }
                }
            }
        } else if (nextStatus === 'COMPLETED' || nextStatus === 'REVERSED') {
            // Existing donation accounting path is deliberately unchanged.
            const { data: accountingResult, error: accountingError } =
                await supabase.rpc(
                    'accounting_process_pesapal_transaction',
                    {
                        p_transaction_id: transaction.id,
                        p_exchange_rate: null
                    }
                );

            if (accountingError || !accountingResult || typeof accountingResult.status !== 'string') {
                console.error(
                    'IPN accounting capture failed:',
                    accountingError?.message || 'Unexpected RPC response.'
                );
                throw new Error('Verified payment status was saved, but accounting capture failed.');
            }

            if (accountingResult.status === 'requires_review') {
                console.warn(
                    'Pesapal payment requires accounting review:',
                    { transactionId: transaction.id, eventId: accountingResult.event_id }
                );
            }
        }

        return res.status(200).json(
            acknowledgement(
                notificationType,
                trackingId,
                merchantReference,
                200
            )
        );

    } catch (error) {
        console.error('Pesapal IPN processing error:', error.message);

        // A 500 acknowledgement allows Pesapal to retry the notification.
        return res.status(500).json(
            acknowledgement(
                notificationType,
                trackingId,
                merchantReference,
                500
            )
        );
    }
}
