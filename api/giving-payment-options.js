import { getSupabaseAdmin } from '../lib/supabase-admin.js';

export default async function handler(req, res) {
    if (req.method !== 'GET') {
        res.setHeader('Allow', 'GET');
        return res.status(405).json({ error: 'Method not allowed.' });
    }

    const churchId = String(req.query?.church_id || '').trim();
    if (!/^[0-9a-f-]{36}$/i.test(churchId)) {
        return res.status(400).json({ error: 'A valid church ID is required.' });
    }

    try {
        const admin = getSupabaseAdmin();
        const { data: church, error: churchError } = await admin
            .from('churches')
            .select('id, status, pesapal_consumer_key, pesapal_consumer_secret')
            .eq('id', churchId)
            .maybeSingle();

        if (churchError || !church || church.status !== 'approved') {
            return res.status(404).json({ error: 'The selected church is not available for giving.' });
        }

        const providers = [];
        if (church.pesapal_consumer_key && church.pesapal_consumer_secret) {
            providers.push('pesapal');
        }

        const { data: flutterwave, error: flutterwaveError } = await admin
            .from('payment_gateway_credentials')
            .select('environment, is_enabled, verification_status')
            .eq('church_id', churchId)
            .eq('provider', 'flutterwave')
            .maybeSingle();

        if (flutterwaveError) throw flutterwaveError;

        const isPreview = String(process.env.VERCEL_ENV || '').toLowerCase() === 'preview';
        const flwReady = flutterwave?.is_enabled === true &&
            flutterwave?.verification_status === 'verified' &&
            (!isPreview || flutterwave.environment === 'sandbox') &&
            (isPreview || flutterwave.environment === 'live');

        if (flwReady) providers.push('flutterwave');

        return res.status(200).json({
            success: true,
            church_id: churchId,
            providers,
            default_provider: providers.includes('flutterwave') ? 'flutterwave' : (providers[0] || null),
            qr_supported: true
        });
    } catch (error) {
        console.error('[giving-payment-options] failed:', error?.message || 'Unknown error');
        return res.status(500).json({ error: 'Unable to load payment methods for this church.' });
    }
}
