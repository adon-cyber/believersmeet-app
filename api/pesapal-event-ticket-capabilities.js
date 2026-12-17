export default function handler(req, res) {
    res.setHeader('Cache-Control', 'no-store');
    if (req.method !== 'GET') {
        res.setHeader('Allow', 'GET');
        return res.status(405).json({ enabled: false, error: 'Method not allowed.' });
    }

    const isPreview = String(process.env.VERCEL_ENV || '').trim().toLowerCase() === 'preview';
    const checkoutEnabled = isPreview
        && process.env.EVENT_TICKET_CHECKOUT_ENABLED === 'true'
        && process.env.EVENT_TICKET_ACCOUNTING_READY === 'true';

    return res.status(200).json({
        enabled: checkoutEnabled,
        environment: isPreview ? 'preview' : 'restricted'
    });
}
