const MAX_SUPPORTED_MINOR_UNIT_EXPONENT = 4;

// The currently reviewed deferred-revenue RPC explicitly accepts only UGX/USD.
// Keep this separate from ISO catalogue and Pesapal-provider support. Expand only
// after the database accounting routine is upgraded and re-reviewed.
const EVENT_TICKET_ACCOUNTING_SUPPORTED_CURRENCIES = new Set(['UGX', 'USD']);

export function isEventTicketAccountingCurrencySupported(value) {
    return EVENT_TICKET_ACCOUNTING_SUPPORTED_CURRENCIES.has(String(value ?? '').trim().toUpperCase());
}

export function isValidMinorUnitExponent(value) {
    // Do not coerce null/undefined/boolean/blank values to zero. A missing
    // immutable precision snapshot must fail closed, not become a UGX-like 0dp.
    if (typeof value === 'number') {
        return Number.isInteger(value) && value >= 0 && value <= MAX_SUPPORTED_MINOR_UNIT_EXPONENT;
    }
    if (typeof value !== 'string' || !/^\d+$/.test(value.trim())) return false;
    const exponent = Number(value);
    return Number.isInteger(exponent) && exponent >= 0 && exponent <= MAX_SUPPORTED_MINOR_UNIT_EXPONENT;
}

/**
 * Convert a decimal currency amount to an exact integer minor-unit value.
 * Accepts trailing zeroes beyond the currency exponent (for example, a NUMERIC(20,4)
 * database value of "12.3450" for a 3-decimal currency), but rejects any non-zero
 * precision beyond that exponent. BigInt prevents IEEE-754 rounding comparisons.
 */
export function toMinorUnits(value, exponent) {
    if (!isValidMinorUnitExponent(exponent)) return null;

    const precision = Number(exponent);
    const raw = (typeof value === 'number' && Number.isFinite(value))
        ? value.toString()
        : String(value ?? '').trim();

    if (!/^\d+(?:\.\d+)?$/.test(raw)) return null;

    const [whole, fraction = ''] = raw.split('.');
    if (fraction.length > precision && /[^0]/.test(fraction.slice(precision))) return null;

    const retainedFraction = fraction.slice(0, precision).padEnd(precision, '0');
    const wholeDigits = whole.replace(/^0+(?=\d)/, '');
    const digits = `${wholeDigits}${retainedFraction}`.replace(/^0+(?=\d)/, '');

    try {
        const units = BigInt(digits || '0');
        return units > 0n ? units : null;
    } catch {
        return null;
    }
}

/**
 * Parse the merchant-approved Pesapal event-payment currency allowlist.
 * Uganda's published Pesapal online-payment offering currently advertises UGX and
 * USD. Any extension must be explicitly configured after the relevant merchant
 * account has been confirmed for that currency; ISO catalogue support alone is
 * not sufficient evidence of gateway acceptance.
 */
export function getPesapalEventSupportedCurrencies(rawValue) {
    const raw = String(rawValue ?? '').trim() || 'UGX,USD';
    const items = raw.split(/[;,\s]+/).map(value => value.trim().toUpperCase()).filter(Boolean);
    if (!items.length || items.some(code => !/^[A-Z]{3}$/.test(code))) {
        throw new Error('PESAPAL_EVENT_SUPPORTED_CURRENCIES must be a comma-separated list of three-letter ISO currency codes.');
    }
    return new Set(items);
}
