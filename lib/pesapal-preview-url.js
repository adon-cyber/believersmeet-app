const BYPASS_PARAMETER = 'x-vercel-protection-bypass';
const COOKIE_PARAMETER = 'x-vercel-set-bypass-cookie';

function getPreviewBypassSecret(environment = process.env) {
    return String(
        environment.VERCEL_AUTOMATION_BYPASS_SECRET ||
        environment.PESAPAL_PREVIEW_IPN_PROTECTION_BYPASS ||
        ''
    ).trim();
}

/**
 * Add Vercel's automation bypass only to same-project Preview deployment
 * URLs. Pesapal cannot set request headers, so callback and IPN URLs must
 * carry the bypass query parameter. The cookie query parameter lets the
 * browser load same-deployment assets and verification APIs after returning.
 *
 * Production URLs are deliberately never modified.
 */
export function applyPesapalPreviewProtectionBypass(value, environment = process.env) {
    const url = value instanceof URL ? new URL(value.toString()) : new URL(String(value));
    const vercelEnvironment = String(environment.VERCEL_ENV || '').trim().toLowerCase();
    const secret = getPreviewBypassSecret(environment);
    if (vercelEnvironment !== 'preview') {
        if (secret) {
            throw new Error('Vercel Preview protection bypass may only be used on Vercel Preview deployments.');
        }
        if (url.searchParams.has(BYPASS_PARAMETER) || url.searchParams.has(COOKIE_PARAMETER)) {
            throw new Error('Vercel Preview protection-bypass parameters are not permitted outside Preview deployments.');
        }
        return url;
    }

    if (!secret) return url;

    if (!/^[A-Za-z0-9]{32}$/.test(secret)) {
        throw new Error('The Vercel Preview protection-bypass secret is not valid.');
    }
    if (!url.hostname.toLowerCase().endsWith('.vercel.app')) {
        throw new Error('The Preview protection bypass is only valid for a Vercel deployment hostname.');
    }

    const existingSecret = url.searchParams.get(BYPASS_PARAMETER);
    if (existingSecret && existingSecret !== secret) {
        throw new Error('The configured Pesapal callback uses a different Preview protection-bypass secret.');
    }

    url.searchParams.set(BYPASS_PARAMETER, secret);
    url.searchParams.set(COOKIE_PARAMETER, 'true');
    return url;
}

/**
 * Validate the only query parameters permitted on Pesapal callback/IPN URLs.
 * The secret itself is never returned or logged by this helper.
 */
export function hasOnlyPesapalPreviewProtectionParams(value) {
    const url = value instanceof URL ? value : new URL(String(value));
    const entries = Array.from(url.searchParams.entries());
    if (entries.length === 0) return true;
    if (entries.length !== 2) return false;

    const params = new Map(entries);
    return params.size === 2 &&
        /^[A-Za-z0-9]{32}$/.test(params.get(BYPASS_PARAMETER) || '') &&
        params.get(COOKIE_PARAMETER) === 'true';
}
