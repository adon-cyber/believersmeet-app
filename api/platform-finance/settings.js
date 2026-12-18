import { authorizePlatformFinanceRequest } from '../../lib/platform-finance-auth.js';

const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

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
        return { status: 503, message: 'The platform setup request is unavailable or not initialized.' };
    }
    if (code === 'P0001' || code === '23514') {
        return { status: 409, message: 'The platform accounting setup cannot be changed or decided in its current state.' };
    }

    return { status: 503, message: 'Platform accounting setup could not be processed. Please retry.' };
}

function invalidRequest(res, message) {
    return res.status(400).json({ success: false, error: message });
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
            return invalidRequest(res, 'A valid JSON request body is required.');
        }

        // The existing settings function endpoint is reused to stay within the
        // project's current Vercel function count. Each operation maps to one
        // separate typed database RPC; no generic SQL or arbitrary payload path exists.
        const action = body.action === undefined ? 'submit' : body.action;

        let rpcName;
        let rpcArgs;

        if (action === 'confirm' || action === 'cancel') {
            const setupApprovalId = typeof body.setup_approval_id === 'string'
                ? body.setup_approval_id.trim()
                : '';
            const decisionReason = typeof body.decision_reason === 'string'
                ? body.decision_reason.trim()
                : '';

            if (!UUID_PATTERN.test(setupApprovalId) ||
                decisionReason.length < 1 ||
                decisionReason.length > 500) {
                return invalidRequest(
                    res,
                    'Provide a valid setup request ID and a 1–500 character decision reason.'
                );
            }

            rpcName = action === 'confirm'
                ? 'platform_finance_approve_setup'
                : 'platform_finance_reject_setup';
            rpcArgs = action === 'confirm'
                ? {
                    p_setup_approval_id: setupApprovalId,
                    p_approval_reason: decisionReason
                }
                : {
                    p_setup_approval_id: setupApprovalId,
                    p_rejection_reason: decisionReason
                };
        } else if (action === 'submit') {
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
                return invalidRequest(
                    res,
                    'Provide a legal entity name, timezone, fiscal-year start month, optional FX age from 0 to 365 days, and a 1–500 character reason.'
                );
            }

            rpcName = 'platform_finance_update_setup';
            rpcArgs = {
                p_legal_entity_name: legalEntityName,
                p_timezone_name: timezoneName,
                p_fiscal_year_start_month: fiscalYearStartMonth,
                p_fx_rate_max_age_days: fxRateMaxAgeDays,
                p_change_reason: changeReason
            };
        } else {
            return invalidRequest(res, 'Choose a supported platform setup action.');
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
            const { data, error } = await authorization.userContext.rpc(rpcName, rpcArgs);

            if (error) {
                console.error('Platform finance setup mutation failed:', {
                    operation: action,
                    code: String(error.code || 'unknown')
                });
                const failure = rpcFailure(error);
                return res.status(failure.status).json({
                    success: false,
                    error: failure.message
                });
            }

            return res.status(200).json(action === 'submit'
                ? { success: true, setup: data }
                : { success: true, setup_approval: data });
        } catch {
            return res.status(503).json({
                success: false,
                error: 'Platform accounting setup could not be processed. Please retry.'
            });
        }
    };
}

export default createPlatformFinanceSettingsHandler();
