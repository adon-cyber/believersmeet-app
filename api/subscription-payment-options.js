import { getPlatformFlutterwaveCredentials } from '../lib/flutterwave-payment.js';
import { getPlatformPesapalCredentials } from '../lib/pesapal-platform-payment.js';

export default async function handler(req, res) {
    res.setHeader('Cache-Control', 'no-store');
    if (req.method !== 'GET') {
        res.setHeader('Allow', 'GET');
        return res.status(405).json({ success: false, error: 'Method not allowed.' });
    }
    let flutterwave = false;
    let pesapal = false;
    try { getPlatformFlutterwaveCredentials(); flutterwave = true; } catch { /* credentials are intentionally not exposed */ }
    try { getPlatformPesapalCredentials(); pesapal = true; } catch { /* credentials are intentionally not exposed */ }
    return res.status(200).json({
        success: true,
        providers: [
            { id: 'flutterwave', enabled: flutterwave },
            { id: 'pesapal', enabled: pesapal }
        ]
    });
}
