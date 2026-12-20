const PESAPAL_API_BASE_URLS = Object.freeze({
    sandbox: 'https://cybqa.pesapal.com/pesapalv3',
    live: 'https://pay.pesapal.com/v3'
});

/**
 * Return the official API 3.0 base URL for a configured merchant environment.
 * The caller chooses the merchant credentials; this module never chooses a
 * settlement owner or reads credentials from the browser.
 */
export function getPesapalApiBaseUrl(environment) {
    const normalized = String(environment || 'sandbox').trim().toLowerCase();
    const baseUrl = Object.hasOwn(PESAPAL_API_BASE_URLS, normalized)
        ? PESAPAL_API_BASE_URLS[normalized]
        : null;
    if (!baseUrl) {
        throw new Error('The Pesapal environment must be either sandbox or live.');
    }
    return baseUrl;
}

/**
 * Make a bounded Pesapal JSON request. The timeout remains active until the
 * complete response body is read, not merely until response headers arrive.
 * A timeout is marked explicitly so callers can preserve payment state and
 * allow safe provider retries/reconciliation.
 */
export async function fetchPesapalJsonWithTimeout(url, options, label, timeoutMs) {
    if (!Number.isInteger(timeoutMs) || timeoutMs < 1 || timeoutMs > 120000) {
        throw new Error('Pesapal request timeout must be between 1 and 120000 milliseconds.');
    }

    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), timeoutMs);
    try {
        const response = await fetch(url, { ...options, signal: controller.signal });
        const responseText = await response.text();
        let payload;
        try {
            payload = JSON.parse(responseText);
        } catch {
            throw new Error(label + ' returned an unreadable response.');
        }
        return { response, payload };
    } catch (error) {
        if (controller.signal.aborted || error?.name === 'AbortError' || error?.name === 'TimeoutError') {
            const timeoutError = new Error(label + ' timed out.');
            timeoutError.statusCode = 503;
            timeoutError.code = 'PESAPAL_TIMEOUT';
            throw timeoutError;
        }
        throw error;
    } finally {
        clearTimeout(timeout);
    }
}

/** Validate the API 3.0 success envelope without assuming product semantics. */
export function requirePesapalSuccess(response, payload, label) {
    if (!response?.ok || String(payload?.status) !== '200') {
        const message = payload?.error?.message || payload?.message || (label + ' failed.');
        throw new Error(String(message).slice(0, 200));
    }
    return payload;
}
