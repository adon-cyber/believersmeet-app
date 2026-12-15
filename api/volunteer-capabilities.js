export default function handler(req, res) {
    res.setHeader('Cache-Control', 'no-store');
    if (req.method !== 'GET') {
        res.setHeader('Allow', 'GET');
        return res.status(405).json({ atomic_signup_enabled: false, error: 'Method not allowed.' });
    }
    const isPreview = String(process.env.VERCEL_ENV || '').trim().toLowerCase() === 'preview';
    const enabled = isPreview && process.env.VOLUNTEER_ATOMIC_SIGNUP_ENABLED === 'true';
    return res.status(200).json({ atomic_signup_enabled: enabled });
}
