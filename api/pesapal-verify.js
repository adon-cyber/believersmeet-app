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

async function getPesapalToken(consumerKey, consumerSecret, baseUrl) {
    const response = await fetch(`${baseUrl}/api/Auth/RequestToken`, {
        method: 'POST',
        headers: {
            Accept: 'application/json',
            'Content-Type': 'application/json'
        },
        body: JSON.stringify({
            consumer_key: consumerKey,
            consumer_secret: consumerSecret
        })
    });

    const data = await readPesapalJson(response, 'Pesapal authentication');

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
        const statusResponse = await fetch(statusUrl.toString(), {
            method: 'GET',
            headers: {
                Accept: 'application/json',
                'Content-Type': 'application/json',
                Authorization: `Bearer ${token}`
            }
        });

        diagnosticStage = 'pesapal_status_response';
        const statusData = await readPesapalJson(
            statusResponse,
            'Pesapal transaction status',
            true
        );

        if (statusData.__pesapalPendingPayment === true) {
            // A provider-level Pending Payment response has no transaction
            // identity or amount fields. First match the submitted tracking ID
            // to the one already saved for this exact donation.
            if (
                !transaction.pesapal_tracking_id ||
                transaction.pesapal_tracking_id !== orderTrackingId
            ) {
                return res.status(409).json({
                    success: false,
                    error: 'Pesapal reports a pending payment, but its tracking ID could not be securely matched to this donation. Please contact your church finance team.'
                });
            }

            // An IPN may have arrived while the provider status request was in
            // progress. Re-read the same row so a fresh terminal state is not
            // hidden by the stale transaction object loaded before the request.
            diagnosticStage = 'pending_transaction_refresh';
            const { data: latestTransaction, error: latestTransactionError } =
                await supabaseAdmin
                    .from('transactions')
                    .select(
                        'id, merchant_reference, pesapal_tracking_id, amount, currency, status'
                    )
                    .eq('id', transaction.id)
                    .maybeSingle();

            if (latestTransactionError) {
                console.error(
                    'Pending transaction refresh failed:',
                    latestTransactionError.message
                );
                return res.status(500).json({
                    success: false,
                    error: 'The payment is still being checked. Please try again shortly.'
                });
            }

            if (
                !latestTransaction ||
                latestTransaction.merchant_reference !== merchantReference ||
                latestTransaction.pesapal_tracking_id !== orderTrackingId
            ) {
                return res.status(409).json({
                    success: false,
                    error: 'The latest donation record could not be securely matched to this payment.'
                });
            }

            const latestStatus = String(
                latestTransaction.status || ''
            ).toUpperCase();
            const allowedSavedStatuses = [
                'PENDING', 'COMPLETED', 'FAILED', 'REVERSED'
            ];

            if (!allowedSavedStatuses.includes(latestStatus)) {
                return res.status(409).json({
                    success: false,
                    error: 'This donation has a status that cannot safely be changed based on the pending response. Please contact your church finance team.'
                });
            }

            const latestCurrency = String(
                latestTransaction.currency || 'UGX'
            ).toUpperCase();
            const remainsPending = latestStatus === 'PENDING';

            // Keep HTTP 202 and verified:false for a still-pending payment.
            // A previously saved terminal state is reported without being
            // overwritten by the provider's non-final response.
            return res.status(202).json({
                success: true,
                verified: !remainsPending,
                pending: remainsPending,
                status: latestStatus,
                merchant_reference: latestTransaction.merchant_reference,
                order_tracking_id: orderTrackingId,
                amount: Number(latestTransaction.amount),
                currency: latestCurrency,
                message: remainsPending
                    ? 'Pesapal is still processing this payment. Do not submit another payment for the same donation. Check the status again shortly or contact your church finance team.'
                    : 'Pesapal returned a pending response, so the previously saved payment status has been preserved. Contact your church finance team if the displayed status needs review.'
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
        } else if (transaction.status === 'REVERSED') {
            nextStatus = 'REVERSED';
        }

        diagnosticStage = 'transaction_status_update';
        const { error: updateError } = await supabaseAdmin
            .from('transactions')
            .update({
                status: nextStatus,
                pesapal_tracking_id: orderTrackingId,
                updated_at: new Date().toISOString()
            })
            .eq('id', transaction.id);

        if (updateError) {
            console.error(
                'Verified status could not be saved:',
                updateError.message
            );

            return res.status(500).json({
                success: false,
                error: 'Payment was checked, but its status could not be saved. Please refresh or contact the church.'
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
        console.error('Pesapal verification error:', {
            stage: diagnosticStage,
            name: error?.name || 'Error',
            message: error?.message || 'Unknown error'
        });

        return res.status(500).json({
            success: false,
            error: 'Unable to verify this payment right now. Please try again shortly or contact your church.'
        });
    }
}
