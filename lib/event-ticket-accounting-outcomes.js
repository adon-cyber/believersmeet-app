export function classifyEventTicketAccountingOutcome(paymentStatus, result, error) {
    const payment = String(paymentStatus || '').trim().toUpperCase();

    // Non-terminal payments do not require accounting capture.
    if (!['COMPLETED', 'REVERSED'].includes(payment)) {
        return 'not_applicable';
    }

    if (error || !result || typeof result !== 'object' || Array.isArray(result)) {
        return 'retry';
    }

    const accountingStatus = typeof result.status === 'string'
        ? result.status.trim()
        : '';

    if (payment === 'COMPLETED') {
        return ['journal_created', 'journal_posted'].includes(accountingStatus)
            ? 'accepted'
            : 'retry';
    }

    if (payment === 'REVERSED') {
        return accountingStatus === 'requires_review' && result.automatic_reversal === false
            ? 'manual_review'
            : 'retry';
    }

    return 'retry';
}
