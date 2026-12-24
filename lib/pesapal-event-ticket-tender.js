/**
 * Fail-closed classification of Pesapal's verified payment_method value.
 *
 * The input must come from the server-verified GetTransactionStatus response
 * persisted in the private confirmation record. Never call this with a value
 * supplied by a browser.
 *
 * This classifies tender family only. It does not approve a refund, decide
 * product policy, or prove refund settlement.
 */
export const PESAPAL_TENDER_CLASSIFIER_VERSION = 1;

// Exact aliases only. Add a new provider value only after confirming it in
// the merchant's verified API 3.0 response payloads; unknown values go to review.
const CARD_METHODS = new Set([
    'VISA',
    'MASTERCARD',
    'MASTER CARD',
    'AMEX',
    'AMERICAN EXPRESS'
]);

const MOBILE_MONEY_METHODS = new Set([
    'MPESA',
    'M-PESA',
    'M PESA',
    'AIRTEL MONEY',
    'MTN MOMO',
    'MTN MOBILE MONEY',
    'TIGO PESA',
    'HALOPESA'
]);

function normalizeProviderMethod(value) {
    if (typeof value !== 'string') {
        return { value: null, reason: 'missing_provider_method' };
    }

    const trimmed = value.normalize('NFKC').trim().replace(/\\s+/g, ' ');
    if (!trimmed) {
        return { value: null, reason: 'missing_provider_method' };
    }

    if (trimmed.length > 80 || /[\\u0000-\\u001f\\u007f]/.test(trimmed)) {
        return { value: null, reason: 'invalid_provider_method' };
    }

    return { value: trimmed.toUpperCase(), reason: null };
}

/**
 * @returns {{
 *   classifierVersion: number,
 *   tenderType: 'card'|'mobile_money'|null,
 *   providerRefundAmountRule: 'partial_or_full'|'full_only'|null,
 *   requiresManualReview: boolean,
 *   reason: string
 * }}
 */
export function classifyPesapalTender(providerPaymentMethod) {
    const normalized = normalizeProviderMethod(providerPaymentMethod);
    if (normalized.reason) {
        return {
            classifierVersion: PESAPAL_TENDER_CLASSIFIER_VERSION,
            tenderType: null,
            providerRefundAmountRule: null,
            requiresManualReview: true,
            reason: normalized.reason
        };
    }

    if (CARD_METHODS.has(normalized.value)) {
        return {
            classifierVersion: PESAPAL_TENDER_CLASSIFIER_VERSION,
            tenderType: 'card',
            providerRefundAmountRule: 'partial_or_full',
            requiresManualReview: false,
            reason: 'recognized_card_method'
        };
    }

    if (MOBILE_MONEY_METHODS.has(normalized.value)) {
        return {
            classifierVersion: PESAPAL_TENDER_CLASSIFIER_VERSION,
            tenderType: 'mobile_money',
            providerRefundAmountRule: 'full_only',
            requiresManualReview: false,
            reason: 'recognized_mobile_money_method'
        };
    }

    return {
        classifierVersion: PESAPAL_TENDER_CLASSIFIER_VERSION,
        tenderType: null,
        providerRefundAmountRule: null,
        requiresManualReview: true,
        reason: 'unrecognized_provider_method'
    };
}
