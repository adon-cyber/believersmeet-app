/**
 * Persist Pesapal's immutable event-ticket confirmation reference through a
 * service-role-only RPC. The raw code must never be logged or returned to a
 * browser response.
 */
export async function persistEventTicketProviderConfirmationCode(
    admin,
    transactionId,
    merchantReference,
    confirmationCode,
    captureSource
) {
    const code = typeof confirmationCode === 'string'
        ? confirmationCode.trim()
        : '';

    if (!code) {
        console.warn('[event-ticket-provider-confirmation] Pesapal did not return a confirmation code for this completed ticket payment.', {
            referenceSuffix: String(merchantReference || '').slice(-8),
            captureSource
        });
        return { stored: false, missing: true };
    }

    if (code.length > 128 || /[\u0000-\u001f\u007f]/.test(code)) {
        throw new Error('Pesapal returned an invalid event-ticket confirmation reference. Provider review is required.');
    }

    const { data, error } = await admin.rpc(
        'event_ticket_store_provider_confirmation_code',
        {
            p_transaction_id: transactionId,
            p_merchant_reference: merchantReference,
            p_confirmation_code: code,
            p_capture_source: captureSource
        }
    );

    if (error || data?.stored !== true) {
        // Do not include the confirmation code in logs or error text.
        throw new Error('Verified ticket payment status was saved, but its Pesapal confirmation reference could not be stored securely. Retry verification; do not submit another payment.');
    }

    return {
        stored: true,
        alreadyStored: data.already_stored === true
    };
}
