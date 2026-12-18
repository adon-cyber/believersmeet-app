import { authorizePlatformFinanceRequest } from '../../lib/platform-finance-auth.js';

function rpcFailure(error) {
    const code = String(error?.code || '');

    if (code === '28000') {
        return { status: 401, message: 'A valid signed-in session is required.' };
    }
    if (code === '42501') {
        return { status: 403, message: 'Platform Super Admin access is required.' };
    }
    if (code === '22023') {
        return { status: 400, message: 'The platform accounting setup request is invalid.' };
    }
    if (code === 'P0002') {
        return { status: 503, message: 'Platform accounting setup is not initialized.' };
    }
    if (code === 'P0001' || code === '23514') {
        return { status: 409, message: 'The platform accounting setup cannot be changed in its current state.' };
    }

    return { status: 503, message: 'Platform accounting setup could not be saved. Please retry.' };
}

export function createPlatformFinanceSettingsHandler(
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

        const legalEntityName = typeof body.legal_entity_name === 'string'
            ? body.legal_entity_name.trim()
            : '';
        const timezoneName = typeof body.timezone_name === 'string'
            ? body.timezone_name.trim()
            : '';
        const fiscalYearStartMonth = body.fiscal_year_start_month;
        const fxRateMaxAgeDays = body.fx_rate_max_age_days;
        const changeReason = typeof body.change_reason === 'string'
            ? body.change_reason.trim()
            : '';

        const validFxAge = fxRateMaxAgeDays === null ||
            (Number.isInteger(fxRateMaxAgeDays) &&
             fxRateMaxAgeDays >= 0 &&
             fxRateMaxAgeDays <= 365);

        if (legalEntityName.length < 1 ||
            legalEntityName.length > 200 ||
            timezoneName.length < 1 ||
            timezoneName.length > 100 ||
            !Number.isInteger(fiscalYearStartMonth) ||
            fiscalYearStartMonth < 1 ||
            fiscalYearStartMonth > 12 ||
            !validFxAge ||
            changeReason.length < 1 ||
            changeReason.length > 500) {
            return res.status(400).json({
                success: false,
                error: 'Provide a legal entity name, timezone, fiscal-year start month, optional FX age from 0 to 365 days, and a 1–500 character reason.'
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
            // This RPC independently rechecks auth.uid() and is_super_admin()
            // and always saves to configuration_review with posting disabled.
            const { data, error } = await authorization.userContext.rpc(
                'platform_finance_update_setup',
                {
                    p_legal_entity_name: legalEntityName,
                    p_timezone_name: timezoneName,
                    p_fiscal_year_start_month: fiscalYearStartMonth,
                    p_fx_rate_max_age_days: fxRateMaxAgeDays,
                    p_change_reason: changeReason
                }
            );

            if (error) {
                console.error('Platform finance setup RPC failed:', {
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
                setup: data
            });
        } catch {
            return res.status(503).json({
                success: false,
                error: 'Platform accounting setup could not be saved. Please retry.'
            });
        }
    };
}

export default createPlatformFinanceSettingsHandler();
