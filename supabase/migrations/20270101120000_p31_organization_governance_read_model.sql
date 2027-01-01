-- P3.1-A: read-only organization governance directory.
-- Depends on the M2.3/M2.4 organization, membership and role-assignment
-- foundation. This migration is a candidate only; do not apply to Staging or
-- Production until the M2 release gates and migration-source manifest pass.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';

CREATE OR REPLACE FUNCTION public.get_my_organization_governance_directory(
    p_organization_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_directory jsonb;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to view organization governance.'
            USING ERRCODE = '42501';
    END IF;

    IF p_organization_id IS NULL THEN
        RAISE EXCEPTION 'Choose an organization to continue.'
            USING ERRCODE = '22023';
    END IF;

    -- Organization Owners and Administrators may view the governance
    -- directory. Organization membership alone, Auditor, Finance Viewer,
    -- and branch roles do not grant this people-management view.
    -- Require both the current profile state and the M2.4 eligibility
    -- snapshots so stale snapshots cannot preserve access after a block.
    IF NOT EXISTS (
        SELECT 1
        FROM public.profiles AS actor
        JOIN public.organization_memberships AS actor_membership
          ON actor_membership.user_id = actor.id
         AND actor_membership.organization_id = p_organization_id
        JOIN public.organization_role_assignments AS actor_role
          ON actor_role.user_id = actor.id
         AND actor_role.organization_id = p_organization_id
        WHERE actor.id = v_actor_id
          AND actor.status = 'active'
          AND COALESCE(actor.is_blocked, false) IS FALSE
          AND actor_membership.membership_status = 'active'
          AND actor_membership.profile_status_snapshot = 'active'
          AND actor_membership.profile_is_blocked_snapshot IS FALSE
          AND actor_role.role_code IN ('owner', 'administrator')
          AND actor_role.assignment_status = 'active'
          AND actor_role.revoked_at IS NULL
    ) THEN
        RAISE EXCEPTION 'You do not have permission to view this organization directory.'
            USING ERRCODE = '42501';
    END IF;

    SELECT jsonb_build_object(
        'organization',
        jsonb_build_object(
            'id', organization.id,
            'name', organization.name,
            'status', organization.status,
            'primary_church_id', organization.primary_church_id,
            'billing_currency', organization.billing_currency
        ),
        'branches',
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'church_id', branch.church_id,
                    'name', church.name,
                    'branch_code', branch.branch_code,
                    'branch_status', branch.branch_status,
                    'is_primary', branch.church_id = organization.primary_church_id
                )
                ORDER BY branch.church_id = organization.primary_church_id DESC,
                         church.name,
                         branch.church_id
            )
            FROM public.church_organization_branches AS branch
            JOIN public.churches AS church
              ON church.id = branch.church_id
            WHERE branch.organization_id = organization.id
        ), '[]'::jsonb),
        'members',
        COALESCE((
            SELECT jsonb_agg(
                jsonb_build_object(
                    'user_id', profile.id,
                    'display_name', COALESCE(
                        NULLIF(pg_catalog.btrim(profile.display_name), ''),
                        NULLIF(pg_catalog.btrim(profile.full_name), ''),
                        NULLIF(pg_catalog.btrim(profile.username), ''),
                        'Member'
                    ),
                    'email', profile.email,
                    'account_status', profile.status,
                    'account_blocked', COALESCE(profile.is_blocked, false),
                    'account_eligible', (
                        profile.status = 'active'
                        AND COALESCE(profile.is_blocked, false) IS FALSE
                        AND membership.membership_status = 'active'
                        AND membership.profile_status_snapshot = 'active'
                        AND membership.profile_is_blocked_snapshot IS FALSE
                    ),
                    'membership_status', membership.membership_status,
                    'membership_source', membership.membership_source,
                    'joined_at', membership.joined_at,
                    'organization_roles',
                    COALESCE((
                        SELECT jsonb_agg(
                            jsonb_build_object(
                                'role_code', organization_role.role_code,
                                'assignment_status', organization_role.assignment_status,
                                'assignment_source', organization_role.assignment_source,
                                'granted_at', organization_role.granted_at
                            )
                            ORDER BY organization_role.role_code
                        )
                        FROM public.organization_role_assignments AS organization_role
                        WHERE organization_role.organization_id = membership.organization_id
                          AND organization_role.user_id = membership.user_id
                          AND organization_role.assignment_status IN ('active', 'suspended')
                          AND organization_role.revoked_at IS NULL
                    ), '[]'::jsonb),
                    'branch_memberships',
                    COALESCE((
                        SELECT jsonb_agg(
                            jsonb_build_object(
                                'church_id', branch_membership.church_id,
                                'branch_name', branch_church.name,
                                'branch_status', organization_branch.branch_status,
                                'membership_status', branch_membership.membership_status,
                                'membership_source', branch_membership.membership_source,
                                'is_approved', branch_membership.is_approved,
                                'roles',
                                COALESCE((
                                    SELECT jsonb_agg(
                                        jsonb_build_object(
                                            'role_code', branch_role.role_code,
                                            'assignment_status', branch_role.assignment_status,
                                            'assignment_source', branch_role.assignment_source,
                                            'granted_at', branch_role.granted_at
                                        )
                                        ORDER BY branch_role.role_code
                                    )
                                    FROM public.branch_role_assignments AS branch_role
                                    WHERE branch_role.organization_id = branch_membership.organization_id
                                      AND branch_role.church_id = branch_membership.church_id
                                      AND branch_role.user_id = branch_membership.user_id
                                      AND branch_role.assignment_status IN ('active', 'suspended')
                                      AND branch_role.revoked_at IS NULL
                                ), '[]'::jsonb)
                            )
                            ORDER BY branch_church.name, branch_membership.church_id
                        )
                        FROM public.branch_memberships AS branch_membership
                        JOIN public.church_organization_branches AS organization_branch
                          ON organization_branch.organization_id = branch_membership.organization_id
                         AND organization_branch.church_id = branch_membership.church_id
                        JOIN public.churches AS branch_church
                          ON branch_church.id = branch_membership.church_id
                        WHERE branch_membership.organization_id = membership.organization_id
                          AND branch_membership.user_id = membership.user_id
                    ), '[]'::jsonb)
                )
                ORDER BY COALESCE(
                    NULLIF(pg_catalog.btrim(profile.display_name), ''),
                    NULLIF(pg_catalog.btrim(profile.full_name), ''),
                    NULLIF(pg_catalog.btrim(profile.username), ''),
                    'Member'
                ), profile.id
            )
            FROM public.organization_memberships AS membership
            JOIN public.profiles AS profile
              ON profile.id = membership.user_id
            WHERE membership.organization_id = organization.id
        ), '[]'::jsonb)
    )
      INTO v_directory
      FROM public.church_organizations AS organization
     WHERE organization.id = p_organization_id;

    IF v_directory IS NULL THEN
        -- Keep the response generic: do not reveal whether an unrelated
        -- organization identifier exists.
        RAISE EXCEPTION 'The organization directory is unavailable.'
            USING ERRCODE = '42501';
    END IF;

    RETURN v_directory;
END;
$function$;

CREATE OR REPLACE FUNCTION public.list_my_organization_governance_options()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    SELECT COALESCE(
        jsonb_agg(
            jsonb_build_object(
                'organization_id', organization.id,
                'organization_name', organization.name,
                'organization_status', organization.status,
                'primary_church_id', organization.primary_church_id,
                'billing_currency', organization.billing_currency,
                'role_codes', (
                    SELECT COALESCE(
                        jsonb_agg(role_assignment.role_code ORDER BY role_assignment.role_code),
                        '[]'::jsonb
                    )
                    FROM public.organization_role_assignments AS role_assignment
                    WHERE role_assignment.organization_id = organization.id
                      AND role_assignment.user_id = actor.id
                      AND role_assignment.role_code IN ('owner', 'administrator')
                      AND role_assignment.assignment_status = 'active'
                      AND role_assignment.revoked_at IS NULL
                )
            )
            ORDER BY organization.name, organization.id
        ),
        '[]'::jsonb
    )
    FROM public.church_organizations AS organization
    JOIN public.organization_memberships AS membership
      ON membership.organization_id = organization.id
    JOIN public.profiles AS actor
      ON actor.id = membership.user_id
    WHERE actor.id = auth.uid()
      AND actor.status = 'active'
      AND COALESCE(actor.is_blocked, false) IS FALSE
      AND membership.membership_status = 'active'
      AND membership.profile_status_snapshot = 'active'
      AND membership.profile_is_blocked_snapshot IS FALSE
      -- Multi-branch organizations and approved parent-organization applicants
      -- may open governance. Independent single-branch churches retain their
      -- familiar church-admin workspace until they have a second approved branch.
      AND (
          (
              SELECT pg_catalog.count(*)
              FROM public.church_organization_branches AS approved_branch
              WHERE approved_branch.organization_id = organization.id
                AND approved_branch.branch_status = 'approved'
          ) >= 2
          OR EXISTS (
              SELECT 1
              FROM private.organization_registration_applications AS parent_application
              WHERE parent_application.organization_id = organization.id
                AND parent_application.application_status = 'approved'
          )
      )
      AND EXISTS (
          SELECT 1
          FROM public.organization_role_assignments AS eligible_role
          WHERE eligible_role.organization_id = organization.id
            AND eligible_role.user_id = actor.id
            AND eligible_role.role_code IN ('owner', 'administrator')
            AND eligible_role.assignment_status = 'active'
            AND eligible_role.revoked_at IS NULL
      );
$function$;

REVOKE ALL ON FUNCTION public.list_my_organization_governance_options()
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.list_my_organization_governance_options()
    TO authenticated;

REVOKE ALL ON FUNCTION public.get_my_organization_governance_directory(uuid)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_my_organization_governance_directory(uuid)
    TO authenticated;

COMMENT ON FUNCTION public.list_my_organization_governance_options() IS
    'P3.1-A returns only organization choices for which the caller has an active, eligible Owner or Administrator assignment. Exposes no member details or direct table access.';

COMMENT ON FUNCTION public.get_my_organization_governance_directory(uuid) IS
    'P3.1-A read-only directory for active, eligible Organization Owners and Administrators. Returns organization membership and explicit branch membership/role assignments only; does not grant direct table access or expose financial, pastoral, audit-detail, donor or private-message records.';

COMMIT;
