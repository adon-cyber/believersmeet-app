import { getSupabaseAdmin } from '../lib/supabase-admin.js';
import { encryptPaymentCredential, decryptPaymentCredential } from '../lib/payment-credential-crypto.js';

function send(res, status, body) {
    return res.status(status).json(body);
}

function bearerToken(req) {
    const value = String(req.headers.authorization || '');
    return value.startsWith('Bearer ') ? value.slice(7).trim() : '';
}

function validKeyPair(publicKey, secretKey, environment) {
    if (environment === 'sandbox') {
        return publicKey.startsWith('FLWPUBK_TEST-') && secretKey.startsWith('FLWSECK_TEST-');
    }
    return publicKey.startsWith('FLWPUBK-') && !publicKey.startsWith('FLWPUBK_TEST-') &&
        secretKey.startsWith('FLWSECK-') && !secretKey.startsWith('FLWSECK_TEST-');
}

async function testFlutterwaveKey(secretKey) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 12000);
    try {
        const response = await fetch('https://api.flutterwave.com/v3/banks/UG', {
            method: 'GET',
            headers: {
                Accept: 'application/json',
                Authorization: `Bearer ${secretKey}`
            },
            signal: controller.signal
        });
        const payload = await response.json().catch(() => ({}));
        if (!response.ok || payload.status !== 'success') {
            return {
                ok: false,
                message: response.status === 401 || response.status === 403
                    ? 'Flutterwave rejected the supplied secret key or its permissions.'
                    : 'Flutterwave could not validate the merchant credentials.'
            };
        }
        return { ok: true };
    } catch (error) {
        return {
            ok: false,
            message: error?.name === 'AbortError'
                ? 'Flutterwave credential validation timed out. Please retry.'
                : 'Could not reach Flutterwave to validate the merchant credentials.'
        };
    } finally {
        clearTimeout(timer);
    }
}

async function authorizeChurchAdmin(admin, token, churchId) {
    const { data: authData, error: authError } = await admin.auth.getUser(token);
    const user = authData?.user;
    if (authError || !user) {
        return { error: 'Your session has expired. Please sign in again.', status: 401 };
    }

    const { data: profile, error: profileError } = await admin
        .from('profiles')
        .select('id, church_id, role, status, is_blocked')
        .eq('id', user.id)
        .maybeSingle();

    const role = String(profile?.role || '').toLowerCase();
    if (profileError || !profile || !profile.church_id ||
        !['admin', 'church_admin'].includes(role) ||
        String(profile.status || '').toLowerCase() !== 'active' ||
        profile.is_blocked === true) {
        return { error: 'Only an active Church Admin can configure this church payment account.', status: 403 };
    }

    if (churchId && String(churchId) !== String(profile.church_id)) {
        return { error: 'You can only configure the payment account for your own church.', status: 403 };
    }

    const { data: church, error: churchError } = await admin
        .from('churches')
        .select('id, status, name')
        .eq('id', profile.church_id)
        .maybeSingle();

    if (churchError || !church || church.status !== 'approved') {
        return { error: 'Only approved churches can configure online payments.', status: 403 };
    }

    return { user, profile, church };
}

export default async function handler(req, res) {
    if (req.method === 'OPTIONS') {
        return res.status(204).end();
    }

    if (!['GET', 'POST'].includes(req.method)) {
        res.setHeader('Allow', 'GET, POST, OPTIONS');
        return send(res, 405, { error: 'Method not allowed.' });
    }

    try {
        const token = bearerToken(req);
        if (!token) return send(res, 401, { error: 'Sign in as a Church Admin to manage payment settings.' });

        const admin = getSupabaseAdmin();
        const requestedChurchId = String(req.query?.church_id || req.body?.church_id || '');
        const auth = await authorizeChurchAdmin(admin, token, requestedChurchId);
        if (auth.error) return send(res, auth.status, { error: auth.error });

        if (req.method === 'GET') {
            const { data, error } = await admin
                .from('payment_gateway_credentials')
                .select('public_key, environment, is_enabled, verification_status, verified_at, updated_at')
                .eq('church_id', auth.church.id)
                .eq('provider', 'flutterwave')
                .maybeSingle();

            if (error) throw error;

            return send(res, 200, {
                success: true,
                provider: 'flutterwave',
                configured: Boolean(data?.public_key),
                public_key: data?.public_key || '',
                environment: data?.environment || 'sandbox',
                is_enabled: data?.is_enabled === true,
                verification_status: data?.verification_status || 'unverified',
                verified_at: data?.verified_at || null,
                updated_at: data?.updated_at || null,
                secret_configured: Boolean(data?.public_key),
                webhook_secret_configured: Boolean(data?.public_key),
                mcashpay: {
                    available: false,
                    status: 'pending_provider_api_and_webhook_verification',
                    message: 'MCashPay remains disabled until its complete verification and webhook contract is validated.'
                }
            });
        }

        const action = String(req.body?.action || 'save_settings');
        if (action !== 'save_settings') {
            return send(res, 400, { error: 'Unsupported payment settings action.' });
        }

        const environment = String(req.body?.environment || 'sandbox').toLowerCase();
        const publicKey = String(req.body?.public_key || '').trim();
        const secretKey = String(req.body?.secret_key || '').trim();
        const webhookSecret = String(req.body?.webhook_secret || '').trim();

        if (!['sandbox', 'live'].includes(environment) ||
            !validKeyPair(publicKey, secretKey, environment) ||
            webhookSecret.length < 24 || webhookSecret.length > 200) {
            return send(res, 400, {
                error: 'Enter a matching Flutterwave public/secret key pair and a webhook signing secret of at least 24 characters.'
            });
        }

        const deployment = String(process.env.VERCEL_ENV || '').toLowerCase();
        if (deployment === 'preview' && environment !== 'sandbox') {
            return send(res, 400, { error: 'Staging and Preview can only save Flutterwave sandbox credentials.' });
        }
        if (deployment === 'production' && environment !== 'live') {
            return send(res, 400, { error: 'Production can only save live Flutterwave credentials.' });
        }

        const validation = await testFlutterwaveKey(secretKey);
        if (!validation.ok) return send(res, 422, { error: validation.message });

        const { count: pendingCount, error: pendingError } = await admin
            .from('gateway_payment_attempts')
            .select('id', { count: 'exact', head: true })
            .eq('church_id', auth.church.id)
            .eq('provider', 'flutterwave')
            .eq('purpose', 'donation')
            .eq('status', 'pending');

        if (pendingError) throw pendingError;
        if (Number(pendingCount || 0) > 0) {
            return send(res, 409, {
                error: 'This church has pending Flutterwave payments. Verify or reconcile them before replacing its payment credentials.'
            });
        }

        const row = {
            church_id: auth.church.id,
            provider: 'flutterwave',
            environment,
            public_key: publicKey,
            secret_key_encrypted: encryptPaymentCredential(secretKey),
            webhook_secret_encrypted: encryptPaymentCredential(webhookSecret),
            is_enabled: true,
            verification_status: 'verified',
            verified_at: new Date().toISOString(),
            created_by: auth.user.id,
            updated_at: new Date().toISOString()
        };

        const { error: saveError } = await admin
            .from('payment_gateway_credentials')
            .upsert(row, { onConflict: 'church_id,provider' });

        if (saveError) throw saveError;

        return send(res, 200, {
            success: true,
            provider: 'flutterwave',
            environment,
            is_enabled: true,
            verification_status: 'verified',
            message: 'Flutterwave credentials were authenticated and saved securely. Secret keys are encrypted and never returned to the browser.'
        });
    } catch (error) {
        console.error('[payment-gateway-settings] failed:', error?.message || 'Unknown error');
        return send(res, 500, { error: 'Unable to process payment gateway settings. Please retry or contact support.' });
    }
}
