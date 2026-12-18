import { authorizePlatformFinanceRequest } from '../../lib/platform-finance-auth.js';

export default async function handler(req, res) {
    res.setHeader('Cache-Control', 'no-store');

    if (req.method !== 'GET') {
        res.setHeader('Allow', 'GET');
        return res.status(405).json({
            authorized: false,
            error: 'Method not allowed.'
        });
    }

    const authorization = await authorizePlatformFinanceRequest(req);

    if (!authorization.ok) {
        return res.status(authorization.status).json({
            authorized: false,
            code: authorization.code,
            error: authorization.message
        });
    }

    // Do not return profile fields, role claims, tokens or service credentials.
    return res.status(200).json({ authorized: true });
}
