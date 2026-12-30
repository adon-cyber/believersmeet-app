-- M2.4-G1: server-authorized options for a shared active-branch context.
--
-- This is a context/discovery RPC only. It does not grant branch access,
-- change profiles.church_id, or let Organization Owner/Administrator roles
-- substitute for explicit branch membership. Every feature RPC must continue
-- to enforce its own branch permission.
--
-- Candidate only. Do not apply to Staging or Production before the ordered M2
-- release and browser acceptance gates are reviewed.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';

DO $m24g1_preflight$
BEGIN
    IF to_regclass('public.church_organizations') IS NULL
       OR to_regclass('public.church_organization_branches') IS NULL
       OR to_regclass('public.organization_memberships') IS NULL
       OR to_regclass('public.branch_memberships') IS NULL
       OR to_regclass('public.branch_role_assignments') IS NULL
       OR to_regclass('public.churches') IS NULL
       OR to_regprocedure('private.church_has_subscription_entitlement(uuid,timestamp with time zone)') IS NULL THEN
        RAISE EXCEPTION 'M2.4-G1 requires the M2.3 membership foundation and M2.4-D1 branch entitlement helper.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'organization_memberships'
          AND column_name = 'profile_status_snapshot'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'organization_memberships'
          AND column_name = 'profile_is_blocked_snapshot'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'branch_memberships'
          AND column_name = 'profile_status_snapshot'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'branch_memberships'
          AND column_name = 'profile_is_blocked_snapshot'
    ) OR NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public'
          AND table_name = 'branch_memberships'
          AND column_name = 'is_approved'
    ) THEN
        RAISE EXCEPTION 'M2.4-G1 requires global account-eligibility snapshots and explicit branch approval state.';
    END IF;
END;
$m24g1_preflight$;

CREATE OR REPLACE FUNCTION public.list_my_active_branch_context_options()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT COALESCE(
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'organization_id', eligible.organization_id,
                'organization_name', eligible.organization_name,
                'branch_id', eligible.branch_id,
                'branch_name', eligible.branch_name,
                'is_primary', eligible.is_primary,
                'branch_roles', eligible.branch_roles
            )
            ORDER BY eligible.is_primary DESC, eligible.branch_name, eligible.branch_id
        ),
        '[]'::jsonb
    )
    FROM (
        SELECT
            organization.id AS organization_id,
            organization.name AS organization_name,
            church.id AS branch_id,
            church.name AS branch_name,
            (organization.primary_church_id = church.id) AS is_primary,
            COALESCE(branch_roles.role_codes, '[]'::jsonb) AS branch_roles
        FROM public.profiles AS profile
        JOIN public.organization_memberships AS organization_membership
          ON organization_membership.user_id = profile.id
         AND organization_membership.membership_status = 'active'
         AND organization_membership.profile_status_snapshot = 'active'
         AND organization_membership.profile_is_blocked_snapshot IS FALSE
        JOIN public.church_organizations AS organization
          ON organization.id = organization_membership.organization_id
         AND organization.status = 'active'
        JOIN public.branch_memberships AS branch_membership
          ON branch_membership.organization_id = organization.id
         AND branch_membership.user_id = profile.id
         AND branch_membership.membership_status = 'active'
         AND branch_membership.is_approved IS TRUE
         AND branch_membership.profile_status_snapshot = 'active'
         AND branch_membership.profile_is_blocked_snapshot IS FALSE
        JOIN public.church_organization_branches AS organization_branch
          ON organization_branch.organization_id = branch_membership.organization_id
         AND organization_branch.church_id = branch_membership.church_id
         AND organization_branch.branch_status = 'approved'
        JOIN public.churches AS church
          ON church.id = organization_branch.church_id
         AND church.status = 'approved'
        LEFT JOIN LATERAL (
            SELECT COALESCE(
                pg_catalog.jsonb_agg(
                    assignment.role_code
                    ORDER BY assignment.role_code
                ),
                '[]'::jsonb
            ) AS role_codes
            FROM public.branch_role_assignments AS assignment
            WHERE assignment.organization_id = organization.id
              AND assignment.church_id = church.id
              AND assignment.user_id = profile.id
              AND assignment.assignment_status = 'active'
              AND assignment.revoked_at IS NULL
        ) AS branch_roles ON true
        WHERE profile.id = auth.uid()
          AND profile.status = 'active'
          AND COALESCE(profile.is_blocked, false) IS FALSE
          AND private.church_has_subscription_entitlement(
              church.id,
              pg_catalog.statement_timestamp()
          )
    ) AS eligible;
$function$;

ALTER FUNCTION public.list_my_active_branch_context_options() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.list_my_active_branch_context_options()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.list_my_active_branch_context_options()
    TO authenticated;

COMMENT ON FUNCTION public.list_my_active_branch_context_options() IS
'Returns only the caller''s explicit active, approved and entitled branch memberships for UI context selection. Does not grant branch access or change profiles.church_id; feature RPCs must reauthorize each operation.';

COMMIT;
