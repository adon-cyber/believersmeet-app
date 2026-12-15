import { getSupabaseAdmin } from '../lib/supabase-admin.js';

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

function getPesapalBaseUrl(environment) {
    if (environment === 'live') return 'https://pay.pesapal.com/v3';

    if (environment === 'sandbox' || !environment) {
        return 'https://cybqa.pesapal.com/pesapalv3';
    }

    throw new Error('Unsupported Pesapal environment setting.');
}

async function readPesapalJson(response, label, allowPending = false) {
    const responseText = await response.text();
    let payload;

    try {
        payload = JSON.parse(responseText);
    } catch {
        console.error('Pesapal upstream returned non-JSON:', {
            label,
            httpStatus: response.status,
            contentType: response.headers.get('content-type') || null
        });

        throw new Error(`${label} returned an unreadable response.`);
    }

    const providerStatus = String(payload?.status ?? '');
    const providerMessage = String(payload?.error?.message || payload?.message || '').trim();

    // Pesapal can return HTTP 200 with status 500 / "Pending Payment".
    // This is a processing state, not a failed or invalid payment.
    if (
        response.ok &&
        allowPending &&
        providerStatus === '500' &&
        providerMessage.toLowerCase() === 'pending payment'
    ) {
        return { __pesapalPendingPayment: true };
    }

    if (!response.ok || providerStatus !== '200') {
        const message =
            payload?.error?.message ||
            payload?.message ||
            `${label} request failed.`;

        const safeMessage = String(message)
            .replace(
                /(consumer[_ ]?(?:key|secret)|access[_ ]?token|authorization)\s*[:=]\s*[^,\s}]+/gi,
                '$1=[REDACTED]'
            )
            .slice(0, 180);

        console.error('Pesapal upstream rejected request:', {
            label,
            httpStatus: response.status,
            pesapalStatus: payload?.status ?? null,
            message: safeMessage
        });

        throw new Error(`${label}: ${safeMessage}`);
    }

    return payload;
}

async function fetchPesapalJsonWithTimeout(url, options, label, allowPending = false, timeoutMs = 18000) {
    const controller = new AbortController();
    const timeoutId = setTimeout(() => controller.abort(), timeoutMs);

    try {
        const response = await fetch(url, {
            ...options,
            signal: controller.signal
        });
        return await readPesapalJson(response, label, allowPending);
    } catch (error) {
        if (controller.signal.aborted || error?.name === 'AbortError' || error?.name === 'TimeoutError') {
            const timeoutError = new Error(
                `${label} timed out. No donation payment status was changed; check this same payment again shortly. Do not submit another payment.`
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

async function getPesapalToken(consumerKey, consumerSecret, baseUrl) {
    const data = await fetchPesapalJsonWithTimeout(
        `${baseUrl}/api/Auth/RequestToken`,
        {
            method: 'POST',
            headers: {
                Accept: 'application/json',
                'Content-Type': 'application/json'
            },
            body: JSON.stringify({
                consumer_key: consumerKey,
                consumer_secret: consumerSecret
            })
        },
        'Pesapal authentication',
        false,
        12000
    );

    if (!data.token) {
        throw new Error('Pesapal authentication did not return an access token.');
    }

    return data.token;
}

function toMinorUnits(value, currency) {
    const amount = Number(value);

    if (!Number.isFinite(amount)) return null;

    const decimals = currency === 'UGX' ? 0 : 2;
    const factor = 10 ** decimals;
    const scaled = amount * factor;

    if (!Number.isSafeInteger(Math.round(scaled))) return null;
    if (Math.abs(scaled - Math.round(scaled)) > 0.000001) return null;

    return Math.round(scaled);
}

function mapPesapalStatus(value) {
    const status = String(value || '').trim().toUpperCase();

    if (status === 'COMPLETED') return 'COMPLETED';
    if (status === 'FAILED') return 'FAILED';
    if (status === 'REVERSED') return 'REVERSED';
    if (status === 'PENDING' || status === 'PROCESSING') return 'PENDING';

    return null;
}

export default async function handler(req, res) {
    let diagnosticStage = 'request_validation';
    if (req.method !== 'POST') {
        res.setHeader('Allow', 'POST');

        return res.status(405).json({
            success: false,
            error: 'Method not allowed.'
        });
    }

    try {
        const body = getRequestBody(req);

        if (!body) {
            return res.status(400).json({
                success: false,
                error: 'A valid JSON request body is required.'
            });
        }

        const merchantReference = String(body.merchant_reference || '').trim();
        const orderTrackingId = String(body.order_tracking_id || '').trim();

        if (!/^BM-GIVE-[0-9a-f-]{36}$/i.test(merchantReference)) {
            return res.status(400).json({
                success: false,
                error: 'A valid merchant reference is required.'
            });
        }

        if (
            orderTrackingId.length < 8 ||
            orderTrackingId.length > 120 ||
            !/^[a-zA-Z0-9-]+$/.test(orderTrackingId)
        ) {
            return res.status(400).json({
                success: false,
                error: 'A valid Pesapal tracking ID is required.'
            });
        }

        diagnosticStage = 'supabase_admin_initialization';
        const supabaseAdmin = getSupabaseAdmin();

        diagnosticStage = 'transaction_lookup';
        const { data: transaction, error: transactionError } =
            await supabaseAdmin
                .from('transactions')
                .select(
                    'id, church_id, merchant_reference, pesapal_tracking_id, amount, currency, status'
                )
                .eq('merchant_reference', merchantReference)
                .maybeSingle();

        if (transactionError) {
            console.error('Transaction lookup failed:', transactionError.message);

            return res.status(500).json({
                success: false,
                error: 'Could not look up this donation.'
            });
        }

        if (!transaction) {
            return res.status(404).json({
                success: false,
                error: 'Donation reference was not found.'
            });
        }

        if (
            transaction.pesapal_tracking_id &&
            transaction.pesapal_tracking_id !== orderTrackingId
        ) {
            return res.status(409).json({
                success: false,
                error: 'The tracking ID does not match this donation.'
            });
        }

        diagnosticStage = 'church_credentials_lookup';
        const { data: church, error: churchError } = await supabaseAdmin
            .from('churches')
            .select(
                'id, pesapal_consumer_key, pesapal_consumer_secret, pesapal_env'
            )
            .eq('id', transaction.church_id)
            .maybeSingle();

        if (churchError) {
            console.error('Church lookup failed:', churchError.message);

            return res.status(500).json({
                success: false,
                error: 'Could not verify the payment account for this donation.'
            });
        }

        if (
            !church?.pesapal_consumer_key ||
            !church?.pesapal_consumer_secret
        ) {
            return res.status(400).json({
                success: false,
                error: 'The church payment account is not configured.'
            });
        }

        const baseUrl = getPesapalBaseUrl((process.env.VERCEL_ENV || '').toLowerCase() === 'preview' ? 'sandbox' : (church.pesapal_env || 'sandbox'));

        diagnosticStage = 'pesapal_authentication';
        const token = await getPesapalToken(
            church.pesapal_consumer_key.trim(),
            church.pesapal_consumer_secret.trim(),
            baseUrl
        );

        const statusUrl = new URL(
            `${baseUrl}/api/Transactions/GetTransactionStatus`
        );

        statusUrl.searchParams.set('orderTrackingId', orderTrackingId);

        diagnosticStage = 'pesapal_status_request';
        diagnosticStage = 'pesapal_status_request';
        const statusData = await fetchPesapalJsonWithTimeout(
            statusUrl.toString(),
            {
                method: 'GET',
                headers: {
                    Accept: 'application/json',
                    'Content-Type': 'application/json',
                    Authorization: `Bearer ${token}`
                }
            },
            'Pesapal transaction status',
            true,
            18000
        );

        diagnosticStage = 'pesapal_status_response';

        if (statusData.__pesapalPendingPayment === true) {
            // The original transaction snapshot may be stale because an IPN can
            // complete or reverse the donation while this Pesapal request is in flight.
            const { data: latestTransaction, error: latestTransactionError } = await supabaseAdmin
                .from('transactions')
                .select('status, merchant_reference, pesapal_tracking_id, amount, currency')
                .eq('id', transaction.id)
                .maybeSingle();

            if (
                latestTransactionError ||
                !latestTransaction ||
                latestTransaction.merchant_reference !== merchantReference ||
                (latestTransaction.pesapal_tracking_id &&
                    latestTransaction.pesapal_tracking_id !== orderTrackingId)
            ) {
                return res.status(409).json({
                    success: false,
                    error: 'The latest donation payment record could not be matched safely. Do not pay again; contact your church finance team.'
                });
            }

            const savedStatus = String(latestTransaction.status || 'PENDING').toUpperCase();
            const safeSavedStatus = ['COMPLETED', 'FAILED', 'REVERSED'].includes(savedStatus)
                ? savedStatus
                : 'PENDING';
            const transactionCurrency = String(latestTransaction.currency || 'UGX').toUpperCase();

            // Do not change the transaction when Pesapal has not confirmed a
            // final status. Return the latest database state, not the snapshot
            // read before the provider request.
            return res.status(202).json({
                success: true,
                verified: safeSavedStatus !== 'PENDING',
                pending: safeSavedStatus === 'PENDING',
                status: safeSavedStatus,
                merchant_reference: latestTransaction.merchant_reference,
                order_tracking_id: orderTrackingId,
                amount: Number(latestTransaction.amount),
                currency: transactionCurrency,
                message: safeSavedStatus === 'PENDING'
                    ? 'Pesapal is still processing this payment. Do not submit another payment for the same donation. Check the status again shortly or contact your church finance team.'
                    : 'Pesapal returned a pending response, but the latest saved payment status has been preserved. Contact your church finance team if the displayed status needs review.'
            });
        }

        // Verify the returned merchant reference.
        if (
            String(statusData.merchant_reference || '') !==
            transaction.merchant_reference
        ) {
            return res.status(409).json({
                success: false,
                error: 'Pesapal returned a merchant reference that does not match this donation.'
            });
        }

        // Verify the returned tracking ID when Pesapal supplies it.
        if (
            statusData.order_tracking_id &&
            String(statusData.order_tracking_id) !== orderTrackingId
        ) {
            return res.status(409).json({
                success: false,
                error: 'Pesapal returned a tracking ID that does not match this donation.'
            });
        }

        // Verify currency.
        const transactionCurrency = String(
            transaction.currency || 'UGX'
        ).toUpperCase();

        const returnedCurrency = String(
            statusData.currency || ''
        ).toUpperCase();

        if (returnedCurrency !== transactionCurrency) {
            return res.status(409).json({
                success: false,
                error: 'The currency returned by Pesapal does not match this donation.'
            });
        }

        // Verify amount.
        const storedAmountMinor = toMinorUnits(
            transaction.amount,
            transactionCurrency
        );

        const returnedAmountMinor = toMinorUnits(
            statusData.amount,
            transactionCurrency
        );

        if (
            storedAmountMinor === null ||
            returnedAmountMinor === null ||
            storedAmountMinor !== returnedAmountMinor
        ) {
            return res.status(409).json({
                success: false,
                error: 'The amount returned by Pesapal does not match this donation.'
            });
        }

        const providerDescription = String(
            statusData.payment_status_description || ''
        ).trim().toUpperCase();
        const hasProviderStatusCode = statusData.status_code !== null &&
            statusData.status_code !== undefined &&
            String(statusData.status_code).trim() !== '';
        const providerStatusCode = hasProviderStatusCode
            ? Number(statusData.status_code)
            : null;

        if (
            providerDescription === 'INVALID' ||
            (hasProviderStatusCode && providerStatusCode === 0)
        ) {
            console.warn('Pesapal donation verification returned INVALID; transaction state left unchanged for provider review.', {
                referenceSuffix: String(merchantReference).slice(-8),
                previousStatus: transaction.status,
                providerStatusCode: Number.isFinite(providerStatusCode) ? providerStatusCode : null
            });

            return res.status(202).json({
                success: false,
                verified: false,
                payment_review_required: true,
                provider_status: 'INVALID',
                provider_status_code: Number.isFinite(providerStatusCode) ? providerStatusCode : null,
                status: transaction.status,
                merchant_reference: transaction.merchant_reference,
                order_tracking_id: orderTrackingId,
                amount: Number(transaction.amount),
                currency: transactionCurrency,
                error: 'Pesapal returned an INVALID result. This payment needs provider review. Do not pay again for this transaction; contact your church finance team.'
            });
        }

        const verifiedStatus = mapPesapalStatus(providerDescription);

        if (!verifiedStatus) {
            console.warn(
                'Unrecognized Pesapal payment status:',
                statusData.payment_status_description
            );

            return res.status(502).json({
                success: false,
                error: 'Pesapal returned an unrecognized payment status. Please contact the church finance team.'
            });
        }

        // Do not let a stale pending response overwrite COMPLETED.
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
            // A late provider Pending response must not reopen a failed payment.
            nextStatus = 'FAILED';
        } else if (transaction.status === 'REVERSED') {
            nextStatus = 'REVERSED';
        }

        diagnosticStage = 'transaction_status_update';
        let transactionUpdate = supabaseAdmin
            .from('transactions')
            .update({
                status: nextStatus,
                pesapal_tracking_id: orderTrackingId,
                updated_at: new Date().toISOString()
            })
            .eq('id', transaction.id)
            .eq('status', transaction.status);

        // Preserve the original tracking-ID snapshot as part of the compare-and-set.
        // This prevents two concurrent verifiers from attaching different provider IDs
        // when checkout could not persist the first response.
        transactionUpdate = transaction.pesapal_tracking_id
            ? transactionUpdate.eq('pesapal_tracking_id', orderTrackingId)
            : transactionUpdate.is('pesapal_tracking_id', null);

        const { data: updatedTransaction, error: updateError } = await transactionUpdate
            .select('id')
            .maybeSingle();

        if (updateError || !updatedTransaction) {
            console.error(
                'Verified status could not be saved:',
                updateError?.message || 'Transaction status changed concurrently.'
            );

            return res.status(updateError ? 500 : 409).json({
                success: false,
                error: updateError
                    ? 'Payment was checked, but its status could not be saved. Please refresh or contact the church.'
                    : 'The payment status changed during verification. Check the same donation again; do not submit another payment.'
            });
        }

        if (nextStatus === 'COMPLETED' || nextStatus === 'REVERSED') {
            let accountingResult;

            try {
                diagnosticStage = 'accounting_capture';
                const { data, error } = await supabaseAdmin.rpc(
                    'accounting_process_pesapal_transaction',
                    {
                        p_transaction_id: transaction.id,
                        p_exchange_rate: null
                    }
                );

                if (error) throw error;

                if (!data || typeof data.status !== 'string') {
                    throw new Error('Unexpected accounting processor response.');
                }

                accountingResult = data;
            } catch (captureError) {
                console.error(
                    'Verified payment accounting capture failed:',
                    captureError?.message || 'Unknown accounting capture error.'
                );

                return res.status(503).json({
                    success: false,
                    verified: true,
                    payment_status_saved: true,
                    accounting_capture_pending: true,
                    status: nextStatus,
                    error: 'The payment status was saved, but its accounting capture is pending. Please retry verification or contact the church finance team.'
                });
            }

            if (accountingResult.status === 'requires_review') {
                console.warn(
                    'Verified Pesapal payment requires accounting review:',
                    { transactionId: transaction.id, eventId: accountingResult.event_id }
                );
            }
        }

        return res.status(200).json({
            success: true,
            verified: true,
            status: nextStatus,
            merchant_reference: transaction.merchant_reference,
            order_tracking_id: orderTrackingId,
            amount: Number(transaction.amount),
            currency: transactionCurrency
        });

    } catch (error) {
        const providerTimedOut = error?.code === 'PESAPAL_TIMEOUT';
        console.error('Pesapal verification error:', {
            stage: diagnosticStage,
            code: providerTimedOut ? 'PESAPAL_TIMEOUT' : undefined,
            name: error?.name || 'Error',
            message: providerTimedOut
                ? 'Pesapal did not respond before the verification timeout.'
                : (error?.message || 'Unknown error')
        });

        return res.status(providerTimedOut ? 503 : 500).json({
            success: false,
            verified: false,
            retryable: providerTimedOut,
            payment_state_unchanged: providerTimedOut,
            error: providerTimedOut
                ? 'Pesapal is taking longer than expected to respond. BelieversMeet has not changed this donation payment status. Check this same payment again shortly. Do not submit another payment.'
                : 'Unable to verify this payment right now. Please try again shortly or contact your church.'
        });
    }
}
