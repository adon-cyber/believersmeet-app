import { authorizePlatformFinanceRequest } from '../../lib/platform-finance-auth.js';

export function createPlatformFinanceReviewHandler(
    authorize = authorizePlatformFinanceRequest
) {
    return async function handler(req, res) {
        res.setHeader('Cache-Control', 'no-store');

        if (req.method !== 'GET') {
            res.setHeader('Allow', 'GET');
            return res.status(405).json({
                success: false,
                error: 'Method not allowed.'
            });
        }

        try {
            const authorization = await authorize(req);
            if (!authorization.ok) {
                return res.status(authorization.status).json({
                    success: false,
                    code: authorization.code,
                    error: authorization.message
                });
            }

            // The read-only RPC independently checks auth.uid() and
            // public.is_super_admin() before reading the private finance schema.
            const { data, error } = await authorization.userContext.rpc(
                'platform_finance_get_setup_review'
            );

            if (error) {
                console.error('Platform finance setup review RPC failed:', {
                    code: String(error.code || 'unknown')
                });

                return res.status(error.code === 'P0002' ? 503 : 503).json({
                    success: false,
                    error: 'Platform accounting setup review is temporarily unavailable.'
                });
            }

            if (!data || typeof data !== 'object' || Array.isArray(data)) {
                return res.status(503).json({
                    success: false,
                    error: 'Platform accounting setup review returned an invalid response.'
                });
            }

            return res.status(200).json({
                success: true,
                review: data
            });
        } catch {
            return res.status(503).json({
                success: false,
                error: 'Platform accounting setup review is temporarily unavailable.'
            });
        }
    };
}

export default createPlatformFinanceReviewHandler();
