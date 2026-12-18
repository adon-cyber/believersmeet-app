import { authorizePlatformFinanceRequest } from '../../lib/platform-finance-auth.js';

function rpcFailure(error) {
    const code = String(error?.code || '');

    if (code === '28000') {
        return {
            status: 401,
            message: 'A valid signed-in session is required.'
        };
    }
    if (code === '42501') {
        return {
            status: 403,
            message: 'Platform Super Admin access is required.'
        };
    }
    if (code === '22023') {
        return {
            status: 400,
            message: 'The currency change request is invalid.'
        };
    }
    if (code === 'P0002') {
        return {
            status: 404,
            message: 'That currency is not provisioned for platform finance.'
        };
    }
    if (code === 'P0001' || code === '23514') {
        return {
            status: 409,
            message: 'The currency change conflicts with current platform accounting rules.'
        };
    }

    return {
        status: 503,
        message: 'The currency change could not be completed. Please retry.'
    };
}

export function createPlatformFinanceCurrencyHandler(
    authorize = authorizePlatformFinanceRequest
) {
    return async function handler(req, res) {
        res.setHeader('Cache-Control', 'no-store');

        if (req.method !== 'POST') {
            res.setHeader('Allow', 'POST');
            return res.status(405).json({
                success: false,
                error: 'Method not allowed.'
            });
        }

        const body = req.body;
        if (!body || typeof body !== 'object' || Array.isArray(body)) {
            return res.status(400).json({
                success: false,
                error: 'A valid JSON request body is required.'
            });
        }

        const currencyCode = typeof body.currency_code === 'string'
            ? body.currency_code.trim().toUpperCase()
            : '';
        const changeReason = typeof body.change_reason === 'string'
            ? body.change_reason.trim()
            : '';

        if (!/^[A-Z]{3}$/.test(currencyCode) ||
            typeof body.is_enabled !== 'boolean' ||
            changeReason.length < 1 ||
            changeReason.length > 500) {
            return res.status(400).json({
                success: false,
                error: 'Provide a three-letter currency code, an enablement state, and a 1–500 character reason.'
            });
        }

        const authorization = await authorize(req);
        if (!authorization.ok) {
            return res.status(authorization.status).json({
                success: false,
                code: authorization.code,
                error: authorization.message
            });
        }

        try {
            // The database RPC independently rechecks auth.uid() and
            // public.is_super_admin(); it does not trust request identity fields.
            const { data, error } = await authorization.userContext.rpc(
                'platform_finance_set_currency_enabled',
                {
                    p_currency_code: currencyCode,
                    p_is_enabled: body.is_enabled,
                    p_change_reason: changeReason
                }
            );

            if (error) {
                console.error('Platform finance currency RPC failed:', {
                    code: String(error.code || 'unknown')
                });
                const failure = rpcFailure(error);
                return res.status(failure.status).json({
                    success: false,
                    error: failure.message
                });
            }

            return res.status(200).json({
                success: true,
                currency: data
            });
        } catch {
            return res.status(503).json({
                success: false,
                error: 'The currency change could not be completed. Please retry.'
            });
        }
    };
}

export default createPlatformFinanceCurrencyHandler();
