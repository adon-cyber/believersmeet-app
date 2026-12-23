export function mapPesapalSubscriptionStatus(payment) {
    const description = String(payment?.payment_status_description || '').trim().toUpperCase();
    const rawStatusCode = payment?.status_code;
    const statusCodeText = rawStatusCode === null || rawStatusCode === undefined
        ? ''
        : String(rawStatusCode).trim();
    const hasStatusCode = statusCodeText !== '';
    const statusCode = hasStatusCode ? Number(statusCodeText) : null;

    // Pesapal status code 0 means INVALID. Give this explicit review state
    // precedence over empty, pending, or contradictory status descriptions.
    if (
        description === 'INVALID' ||
        (hasStatusCode && Number.isFinite(statusCode) && statusCode === 0)
    ) {
        return 'INVALID';
    }

    if (description === 'COMPLETED') return 'COMPLETED';
    if (description === 'FAILED') return 'FAILED';
    if (description === 'PENDING' || description === 'PROCESSING' || description === '') {
        return 'PENDING';
    }
    if (description === 'REVERSED') return 'REVERSED';

    return null;
}
