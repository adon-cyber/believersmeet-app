// Shared bounded HTTP transport for Pesapal API requests.
// A timeout is an ambiguous outcome for order submission: callers must preserve
// the pending attempt and never automatically submit a second charge.
export async function fetchPesapalWithTimeout(
    url,
    options = {},
    label = 'Pesapal request',
    timeoutMs = 15000
) {
    const controller = new AbortController();
    const timeoutId = setTimeout(() => controller.abort(), timeoutMs);

    try {
        return await fetch(url, {
            ...options,
            signal: controller.signal
        });
    } catch (error) {
        if (
            controller.signal.aborted ||
            error?.name === 'AbortError' ||
            error?.name === 'TimeoutError'
        ) {
            const timeoutError = new Error(
                `${label} timed out after ${timeoutMs} ms. The payment state must be checked before another submission.`
            );
            timeoutError.name = 'PesapalTimeoutError';
            timeoutError.code = 'PESAPAL_TIMEOUT';
            timeoutError.statusCode = 503;
            timeoutError.timeoutMs = timeoutMs;
            throw timeoutError;
        }

        throw error;
    } finally {
        clearTimeout(timeoutId);
    }
}
