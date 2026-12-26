import refundSubmitHandler from '../lib/event-ticket-refund-submit-api.js';
import refundEvidenceHandler from '../lib/event-ticket-refund-evidence-api.js';

export const config = { api: { bodyParser: false } };

export default async function handler(req, res) {
    // The public refund-submit URL is rewritten to this existing API function.
    // Keep the deployment at the established 12-function Vercel Hobby limit.
    if (req.query?.__mode === 'refund-submit') {
        return refundSubmitHandler(req, res);
    }
    if (req.query?.__mode === 'refund-evidence') {
        return refundEvidenceHandler(req, res);
    }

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
