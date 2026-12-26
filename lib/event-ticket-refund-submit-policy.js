import { createHash } from 'node:crypto';

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export function isRefundSubmitEnabled(env = process.env) {
    return String(env.VERCEL_ENV || '').trim().toLowerCase() === 'preview'
        && env.EVENT_TICKET_REFUNDS_ENABLED === 'true'
        && env.EVENT_TICKET_ACCOUNTING_READY === 'true'
        && env.EVENT_TICKET_REFUNDS_POLICY_APPROVED === 'true';
}

function decimalToMinorUnits(value, exponent) {
    const digits = Number(exponent);
    if (!Number.isInteger(digits) || digits < 0 || digits > 4) {
        throw refundError('The original ticket currency precision is invalid.', 'INVALID_CURRENCY_PRECISION');
    }

    const raw = String(value ?? '').trim();
    const match = /^(0|[1-9][0-9]*)(?:\.([0-9]+))?$/.exec(raw);
    if (!match) {
        throw refundError('The approved refund amount is not a valid positive decimal.', 'INVALID_REFUND_AMOUNT');
    }

    const fraction = match[2] || '';
    if (fraction.length > digits && /[1-9]/.test(fraction.slice(digits))) {
        throw refundError('The refund amount exceeds the original currency precision.', 'INVALID_REFUND_PRECISION');
    }

    const normalizedFraction = fraction.slice(0, digits).padEnd(digits, '0');
    const scale = 10n ** BigInt(digits);
    const minorUnits = (BigInt(match[1]) * scale)
        + BigInt(normalizedFraction || '0');

    return { minorUnits, digits };
}

function minorUnitsToDecimal(minorUnits, digits) {
    const scale = 10n ** BigInt(digits);
    const whole = minorUnits / scale;
    if (digits === 0) return whole.toString();
    const fraction = (minorUnits % scale).toString().padStart(digits, '0');
    return whole.toString() + '.' + fraction;
}

export function validateRefundAmountRules({
    originalAmount,
    requestedAmount,
    currencyMinorUnitExponent,
    providerRefundAmountRule
}) {
    const original = decimalToMinorUnits(originalAmount, currencyMinorUnitExponent);
    const requested = decimalToMinorUnits(requestedAmount, currencyMinorUnitExponent);

    if (original.minorUnits <= 0n || requested.minorUnits <= 0n) {
        throw refundError('The original and requested refund amounts must be greater than zero.', 'INVALID_REFUND_AMOUNT');
    }
    if (requested.minorUnits > original.minorUnits) {
        throw refundError('The requested refund cannot exceed the original ticket payment.', 'REFUND_EXCEEDS_ORIGINAL');
    }
    if (!['partial_or_full', 'full_only'].includes(providerRefundAmountRule)) {
        throw refundError('The provider payment method requires manual review before refund submission.', 'UNSUPPORTED_REFUND_TENDER');
    }
    if (providerRefundAmountRule === 'full_only' && requested.minorUnits !== original.minorUnits) {
        throw refundError('This Pesapal payment method supports full refunds only.', 'FULL_REFUND_REQUIRED');
    }
    if (requested.minorUnits > BigInt(Number.MAX_SAFE_INTEGER)) {
        throw refundError('The refund amount is too large for the Pesapal API numeric field.', 'REFUND_AMOUNT_TOO_LARGE');
    }

    const formattedDecimal = minorUnitsToDecimal(requested.minorUnits, requested.digits);
    const numericAmount = Number(formattedDecimal);
    if (!Number.isFinite(numericAmount)) {
        throw refundError('The refund amount cannot be represented safely for the Pesapal API.', 'REFUND_AMOUNT_TOO_LARGE');
    }

    // Pesapal receives a JSON number. JSON.stringify uses the number's
    // shortest round-trip decimal representation, so verify that this exact
    // representation maps back to the same saved minor units before sending.
    const serializedAmount = decimalToMinorUnits(numericAmount.toString(), requested.digits);
    if (serializedAmount.minorUnits !== requested.minorUnits) {
        throw refundError('The refund amount cannot be represented without changing its currency minor units.', 'REFUND_AMOUNT_PRECISION_UNSAFE');
    }

    return {
        amount: numericAmount,
        amountDecimal: formattedDecimal,
        originalMinorUnits: original.minorUnits,
        requestedMinorUnits: requested.minorUnits,
        currencyMinorUnitExponent: requested.digits
    };
}

export function createRefundClaimIdempotencyKey(refundRequestId) {
    if (typeof refundRequestId !== 'string' || !UUID_RE.test(refundRequestId)) {
        throw refundError('A valid refund request ID is required.', 'INVALID_REFUND_REQUEST_ID');
    }

    const bytes = createHash('sha256')
        .update('BelieversMeet:event-ticket-refund-v2:' + refundRequestId.toLowerCase())
        .digest()
        .subarray(0, 16);

    // A deterministic UUID makes a same-request retry converge on the same
    // claim while the database's unique transaction constraint remains the
    // authoritative one-attempt guard.
    bytes[6] = (bytes[6] & 0x0f) | 0x80;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    const hex = bytes.toString('hex');
    return [
        hex.slice(0, 8),
        hex.slice(8, 12),
        hex.slice(12, 16),
        hex.slice(16, 20),
        hex.slice(20, 32)
    ].join('-');
}

export function classifyPesapalRefundResponse(response, payload) {
    const status = typeof payload?.status === 'string' ? payload.status.trim() : '';
    if (status === '500') return 'rejected';
    if (status === '200' && response?.ok === true) return 'accepted';
    return 'unknown';
}

export function sanitizePesapalMessage(value) {
    return String(value ?? '')
        .replace(/[\u0000-\u001f\u007f]/g, ' ')
        .replace(/\s+/g, ' ')
        .trim()
        .slice(0, 500);
}

function refundError(message, code) {
    const error = new Error(message);
    error.code = code;
    error.statusCode = 409;
    return error;
}
