import { getSupabaseAdmin, getSupabaseUserContext } from '../lib/supabase-admin.js';
import {
    getPlatformPesapalCredentials,
    getPlatformPesapalToken,
    ensurePlatformPesapalIpn
} from '../lib/pesapal-platform-payment.js';

function bearer(req) {
    const header = req.headers?.authorization || req.headers?.Authorization || '';
    const match = /^Bearer\s+(.+)$/i.exec(String(header).trim());
    return match ? match[1].trim() : '';
}

export default async function handler(req, res) {
    res.setHeader('Cache-Control', 'no-store');
    if (req.method !== 'POST') {
        res.setHeader('Allow', 'POST');
        return res.status(405).json({ success: false, error: 'Method not allowed.' });
    }
    if (String(process.env.VERCEL_ENV || '').toLowerCase() === 'production') {
        return res.status(403).json({ success: false, error: 'The platform Pesapal IPN setup endpoint is disabled in Production.' });
    }

    try {
        const token = bearer(req);
        if (!token) return res.status(401).json({ success: false, error: 'Sign in as a Platform Super Admin.' });
        const admin = getSupabaseAdmin();
        const { data: authData, error: authError } = await admin.auth.getUser(token);
        if (authError || !authData?.user) return res.status(401).json({ success: false, error: 'Your session is invalid or expired.' });

        const userContext = getSupabaseUserContext(token);
        const { data: isSuperAdmin, error: roleError } = await userContext.rpc('is_super_admin');
        if (roleError || isSuperAdmin !== true) {
            return res.status(403).json({ success: false, error: 'Only an authorized Platform Super Admin may register the platform Pesapal IPN.' });
        }

        const credentials = getPlatformPesapalCredentials({ requireIpnId: false });
        const platformToken = await getPlatformPesapalToken(credentials);
        const registered = await ensurePlatformPesapalIpn(credentials, platformToken);
        return res.status(200).json({
            success: true,
            environment: credentials.environment,
            ipn_id: registered.ipn_id,
            created: registered.created,
            next_step: 'Save this IPN ID as PESAPAL_PLATFORM_IPN_ID in this Vercel Preview environment. Do not place it in a church payment settings record.'
        });
    } catch (error) {
        console.error('[pesapal-platform-ipn-setup] failed:', error?.message || 'Unknown error');
        return res.status(503).json({
            success: false,
            error: error?.message || 'Unable to register the BelieversMeet platform Pesapal IPN.'
        });
    }
}
