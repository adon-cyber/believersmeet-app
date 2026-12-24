/**
 * Persist Pesapal's immutable event-ticket confirmation reference and the
 * verified tender type through a service-role-only RPC. Neither provider
 * value may be logged or returned to a browser response.
 */
export async function persistEventTicketProviderConfirmationCode(
    admin,
    transactionId,
    merchantReference,
    confirmationCode,
    providerPaymentMethod,
    captureSource
) {
    const code = typeof confirmationCode === 'string'
        ? confirmationCode.trim()
        : '';
    const paymentMethod = typeof providerPaymentMethod === 'string'
        ? providerPaymentMethod.trim()
        : '';

    if (!code || !paymentMethod) {
        console.warn('[event-ticket-provider-confirmation] Pesapal did not return all required private refund references for this completed ticket payment.', {
            referenceSuffix: String(merchantReference || '').slice(-8),
            captureSource,
            missingConfirmationCode: !code,
            missingProviderPaymentMethod: !paymentMethod
        });
        return { stored: false, missing: true };
    }

    if (code.length > 128 || /[\\u0000-\\u001f\\u007f]/.test(code)) {
        throw new Error('Pesapal returned an invalid event-ticket confirmation reference. Provider review is required.');
    }

    if (paymentMethod.length > 80 || /[\\u0000-\\u001f\\u007f]/.test(paymentMethod)) {
        throw new Error('Pesapal returned an invalid event-ticket payment method. Provider review is required.');
    }

    const { data, error } = await admin.rpc(
        'event_ticket_store_provider_confirmation_code',
        {
            p_transaction_id: transactionId,
            p_merchant_reference: merchantReference,
            p_confirmation_code: code,
            p_provider_payment_method: paymentMethod,
            p_capture_source: captureSource
        }
    );

    if (error || data?.stored !== true) {
        // Do not include either provider value in logs or error text.
        throw new Error('Verified ticket payment status was saved, but its Pesapal refund references could not be stored securely. Retry verification; do not submit another payment.');
    }

    return {
        stored: true,
        alreadyStored: data.already_stored === true
    };
}
