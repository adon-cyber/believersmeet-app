function result(status, code, message) {
    return { ok: false, status, code, message };
}

/**
 * Read a single bearer token from the incoming Vercel request.
 * Never accepts an actor ID or a role from request body/query parameters.
 */
export function getPlatformFinanceBearerToken(req) {
    const authorization = req?.headers?.authorization ??
        req?.headers?.Authorization;

    if (typeof authorization !== 'string') return null;

    const match = /^Bearer\s+([^\s]+)$/i.exec(authorization.trim());
    return match ? match[1] : null;
}

/**
 * Authenticate a request and check the canonical platform-admin allowlist.
 *
 * The Auth API validates the bearer token. The authorization RPC is then
 * executed using a client carrying that same user's JWT, so auth.uid() is
 * derived from the verified session. The service-role client is never
 * returned to the caller.
 *
 * This guard is for authorization-only/read-only handlers. Mutating finance
 * handlers must call narrowly scoped SQL RPCs that re-check authorization and
 * set app.platform_finance_actor_user_id transaction-locally in the same
 * transaction as the mutation.
 */
export async function authorizePlatformFinanceRequest(req, dependencies = {}) {
    const token = getPlatformFinanceBearerToken(req);

    if (!token) {
        return result(401, 'AUTHENTICATION_REQUIRED', 'Authentication is required.');
    }

    try {
        // Load the server SDK only for real requests. This keeps authorization
        // logic independently testable with injected clients and no SDK install.
        const supabaseModule = (
            dependencies.getSupabaseAdmin && dependencies.getSupabaseUserContext
        ) ? null : await import('./supabase-admin.js');

        const createAdminClient = dependencies.getSupabaseAdmin ||
            supabaseModule.getSupabaseAdmin;
        const createUserContext = dependencies.getSupabaseUserContext ||
            supabaseModule.getSupabaseUserContext;

        const supabaseAdmin = await createAdminClient();
        const { data, error } = await supabaseAdmin.auth.getUser(token);

        if (error) {
            const status = Number(error.status ?? error.statusCode);
            if (status === 401 || status === 403) {
                return result(401, 'INVALID_SESSION', 'The session is invalid or has expired.');
            }

            return result(503, 'AUTHENTICATION_UNAVAILABLE', 'Session verification is temporarily unavailable.');
        }

        const userId = data?.user?.id;
        if (typeof userId !== 'string' || !userId.trim()) {
            return result(401, 'INVALID_SESSION', 'The session is invalid or has expired.');
        }

        const userContext = createUserContext(token);
        const { data: isSuperAdmin, error: authorizationError } =
            await userContext.rpc('is_super_admin');

        if (authorizationError) {
            return result(503, 'AUTHORIZATION_UNAVAILABLE', 'Platform access could not be verified.');
        }

        if (isSuperAdmin !== true) {
            return result(403, 'PLATFORM_FINANCE_FORBIDDEN', 'Platform Super Admin access is required.');
        }

        return {
            ok: true,
            user: { id: userId },
            userContext
        };
    } catch {
        return result(503, 'AUTHORIZATION_UNAVAILABLE', 'Platform access could not be verified.');
    }
}
