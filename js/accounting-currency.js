/*
 * BelieversMeet Accounting — shared ISO 4217 currency metadata.
 * Read-only browser helper. Currency eligibility and church enablement are
 * separate sources; monetary precision always comes from the catalogue.
 *
 * Amounts that cross the database boundary stay canonical decimal strings.
 * BigInt minor units are used for exact comparisons and arithmetic; Number is
 * retained only by the explicitly numeric compatibility helper.
 */
(() => {
    'use strict';

    const cache = new Map();

    function normalizeCode(value) {
        const code = String(value || '').trim().toUpperCase();
        return /^[A-Z]{3}$/.test(code) ? code : null;
    }

    function decimalParts(value) {
        const raw = String(value ?? '').trim();
        const match = /^(?:0|[1-9]\d*)(?:\.(\d+))?$/.exec(raw);
        return match ? { raw, whole: raw.split('.')[0], fraction: match[1] || '' } : null;
    }

    function createContext(catalogueRows, enabledRows) {
        const catalogue = new Map((catalogueRows || []).map((row) => [row.currency_code, Object.freeze({
            currencyCode: row.currency_code,
            currencyName: row.currency_name,
            minorUnit: row.minor_unit_exponent == null ? null : Number(row.minor_unit_exponent),
            isoItemType: row.iso_item_type
        })]));
        const enabledCurrencies = new Set((enabledRows || [])
            .filter((row) => row.is_enabled === true)
            .map((row) => row.currency_code));

        function get(code) {
            const normalized = normalizeCode(code);
            return normalized ? catalogue.get(normalized) || null : null;
        }

        function minorUnit(code) {
            const normalized = normalizeCode(code);
            const meta = get(normalized);
            if (!meta || !Number.isInteger(meta.minorUnit) || meta.minorUnit < 0 || meta.minorUnit > 4) {
                throw new Error(`ISO minor-unit precision is unavailable for ${normalized || 'this currency'}.`);
            }
            return meta.minorUnit;
        }

        function step(code) {
            const precision = minorUnit(code);
            return precision === 0 ? '1' : `0.${'0'.repeat(precision - 1)}1`;
        }

        function scaledParts(value, code, label = 'Amount', allowZero = true) {
            const precision = minorUnit(code);
            const parsed = decimalParts(value);
            const excess = parsed ? parsed.fraction.slice(precision) : '';
            if (!parsed || parsed.whole.length > 16 || /[1-9]/.test(excess)) {
                const precisionText = precision === 0 ? 'whole units' : `up to ${precision} decimal place${precision === 1 ? '' : 's'}`;
                const reason = !parsed
                    ? 'must be a valid non-negative decimal amount'
                    : parsed.whole.length > 16
                        ? 'exceeds the supported NUMERIC(20,4) whole-unit limit'
                        : `must use ${precisionText}`;
                throw new Error(`${label} ${reason} for ${normalizeCode(code)}.`);
            }
            const fraction = (parsed.fraction.slice(0, precision) + '0'.repeat(precision)).slice(0, precision);
            const units = BigInt(parsed.whole) * (10n ** BigInt(precision)) + BigInt(fraction || '0');
            if (!allowZero && units === 0n) throw new Error(`${label} must be greater than zero.`);
            return { precision, whole: parsed.whole, fraction, units };
        }

        function parseAmountText(value, code, label = 'Amount', allowZero = true) {
            const parsed = scaledParts(value, code, label, allowZero);
            const fraction = parsed.fraction.replace(/0+$/, '');
            return fraction ? `${parsed.whole}.${fraction}` : parsed.whole;
        }

        // Compatibility helper for display-only calculations. Do not use its
        // result as an RPC argument: binary floating point cannot represent all
        // NUMERIC(20,4) monetary values.
        function parseAmount(value, code, label = 'Amount', allowZero = true) {
            return Number(parseAmountText(value, code, label, allowZero));
        }

        function minorUnits(value, code, label = 'Amount', allowZero = true) {
            return scaledParts(value, code, label, allowZero).units;
        }

        // Signed amounts are used only for calculated balances, variances and
        // report totals. Input fields should continue to use parseAmountText()
        // and minorUnits(), which reject negative values.
        function signedMinorUnits(value, code, label = 'Amount') {
            const raw = String(value ?? '0').trim();
            const negative = raw.startsWith('-');
            const magnitude = negative ? raw.slice(1) : raw;
            const units = scaledParts(magnitude, code, label, true).units;
            return negative ? -units : units;
        }

        function amountFromMinorUnits(value, code) {
            const precision = minorUnit(code);
            const units = typeof value === 'bigint' ? value : BigInt(value);
            const negative = units < 0n;
            const absolute = negative ? -units : units;
            const divisor = 10n ** BigInt(precision);
            const whole = (absolute / divisor).toString();
            if (whole.length > 16) throw new Error('The calculated amount exceeds the supported NUMERIC(20,4) whole-unit limit.');
            const fraction = precision
                ? (absolute % divisor).toString().padStart(precision, '0').replace(/0+$/, '')
                : '';
            return `${negative ? '-' : ''}${whole}${fraction ? `.${fraction}` : ''}`;
        }

        function multiplyAmount(value, multiplier, code, label = 'Amount') {
            if (!Number.isSafeInteger(multiplier) || multiplier < 0) {
                throw new Error('The monetary multiplier must be a whole non-negative safe integer.');
            }
            const units = minorUnits(value, code, label) * BigInt(multiplier);
            return amountFromMinorUnits(units, code);
        }

        function format(value, code) {
            const normalized = normalizeCode(code);
            if (!normalized) {
                const amount = Number(value ?? 0);
                return Number.isFinite(amount) ? `${amount.toLocaleString()} (currency unavailable)` : '—';
            }
            let precision;
            try { precision = minorUnit(normalized); } catch (_) {
                const amount = Number(value ?? 0);
                return Number.isFinite(amount) ? `${amount.toLocaleString()} ${normalized}` : '—';
            }

            const raw = String(value ?? '0').trim();
            const match = /^(-?)(0|[1-9]\d*)(?:\.(\d+))?$/.exec(raw);
            const excess = match ? (match[3] || '').slice(precision) : '';
            if (!match || /[1-9]/.test(excess)) {
                const approximate = Number(value ?? 0);
                return Number.isFinite(approximate)
                    ? new Intl.NumberFormat(undefined, {
                        style: 'currency', currency: normalized,
                        minimumFractionDigits: precision, maximumFractionDigits: precision
                    }).format(approximate)
                    : '—';
            }

            const negative = match[1] === '-';
            const wholeText = match[2];
            const fraction = precision
                ? ((match[3] || '').slice(0, precision) + '0'.repeat(precision)).slice(0, precision)
                : '';
            const whole = BigInt(wholeText);
            const signedWhole = negative ? -whole : whole;

            try {
                const formatter = new Intl.NumberFormat(undefined, {
                    style: 'currency',
                    currency: normalized,
                    minimumFractionDigits: precision,
                    maximumFractionDigits: precision
                });
                // Use -1 as a formatting template for negative sub-unit values
                // (BigInt has no negative zero), then replace its integer part.
                const templateValue = negative && whole === 0n ? -1n : signedWhole;
                const parts = formatter.formatToParts(templateValue);
                let replacedInteger = false;
                return parts.map((part) => {
                    if (part.type === 'integer' && negative && whole === 0n && !replacedInteger) {
                        replacedInteger = true;
                        return '0';
                    }
                    if (part.type === 'fraction') return fraction;
                    return part.value;
                }).join('');
            } catch (_) {
                const amount = Number(raw);
                return Number.isFinite(amount)
                    ? `${amount.toLocaleString(undefined, { minimumFractionDigits: precision, maximumFractionDigits: precision })} ${normalized}`
                    : '—';
            }
        }

        function isEnabled(code) {
            const normalized = normalizeCode(code);
            return Boolean(normalized && catalogue.has(normalized) && enabledCurrencies.has(normalized));
        }

        function options({ enabledOnly = true } = {}) {
            return Array.from(catalogue.values())
                .filter((item) => !enabledOnly || enabledCurrencies.has(item.currencyCode))
                .sort((a, b) => a.currencyCode.localeCompare(b.currencyCode));
        }

        return Object.freeze({
            catalogue,
            enabledCurrencies,
            get,
            minorUnit,
            step,
            parseAmount,
            parseAmountText,
            minorUnits,
            signedMinorUnits,
            amountFromMinorUnits,
            multiplyAmount,
            format,
            isEnabled,
            options
        });
    }

    async function loadForChurch({ client, churchId, force = false }) {
        if (!client || !churchId) throw new Error('A verified Supabase client and church are required to load currency metadata.');
        if (!force && cache.has(churchId)) return cache.get(churchId);
        const [catalogueResult, enabledResult] = await Promise.all([
            client.from('accounting_currency_catalog')
                .select('currency_code,currency_name,minor_unit_exponent,iso_item_type')
                .eq('is_current', true).eq('is_platform_supported', true)
                .order('currency_code', { ascending: true }),
            client.from('accounting_church_currencies')
                .select('currency_code,is_enabled')
                .eq('church_id', churchId)
        ]);
        if (catalogueResult.error) throw new Error(`Currency catalogue could not be loaded: ${catalogueResult.error.message}`);
        if (enabledResult.error) throw new Error(`Church-enabled currencies could not be loaded: ${enabledResult.error.message}`);
        if (!Array.isArray(catalogueResult.data) || !catalogueResult.data.length) {
            throw new Error('The supported ISO currency catalogue returned no current currencies.');
        }
        const context = createContext(catalogueResult.data, enabledResult.data || []);
        cache.set(churchId, context);
        return context;
    }

    window.BelieversMeetAccountingCurrency = Object.freeze({ loadForChurch, createContext, normalizeCode });
})();
