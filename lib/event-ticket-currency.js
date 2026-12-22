const MAX_SUPPORTED_MINOR_UNIT_EXPONENT = 4;

/**
 * Validate only the ISO code shape here. The database remains authoritative for
 * current catalogue support, the receiving church's enabled Accounting currency,
 * approved FX and functional-currency posting readiness. Pesapal eligibility is
 * checked separately against the receiving church's verified merchant capability.
 */
export function isValidEventTicketCurrencyCode(value) {
    return /^[A-Z]{3}$/.test(String(value ?? '').trim().toUpperCase());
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
