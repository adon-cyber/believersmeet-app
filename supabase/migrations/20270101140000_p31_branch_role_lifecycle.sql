-- P3.1-D: branch-scoped role delegation.
-- Reuses M2.3/M2.4 branch_memberships and branch_role_assignments.
-- Organization Owners may manage eligible roles for mapped approved branches.
-- Organization Administrators may manage ministry roles only where they hold an
-- explicit active Branch Admin assignment. Only Owners may change Branch Admin.
-- Candidate only; not applied to Staging or Production.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '45s';

CREATE OR REPLACE FUNCTION public.manage_my_branch_role_assignment(
    p_organization_id uuid,
    p_church_id uuid,
    p_target_user_id uuid,
    p_role_code text,
    p_action text,
    p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_actor_is_owner boolean := false;
    v_actor_is_admin boolean := false;
    v_actor_has_branch_delegation boolean := false;
    v_target_is_eligible boolean := false;
    v_branch_status text;
    v_assignment_id uuid;
    v_assignment_status text;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to manage branch responsibilities.'
            USING ERRCODE = '42501';
    END IF;

    IF p_organization_id IS NULL
       OR p_church_id IS NULL
       OR p_target_user_id IS NULL
       OR p_role_code IS NULL
       OR p_action IS NULL THEN
        RAISE EXCEPTION 'Choose an organization, branch, person, role and action.'
            USING ERRCODE = '22023';
    END IF;

    IF p_role_code NOT IN ('branch_admin', 'pastor', 'deacon', 'group_leader', 'event_manager') THEN
        RAISE EXCEPTION 'Choose a supported branch responsibility.'
            USING ERRCODE = '22023';
    END IF;

    IF p_action NOT IN ('grant', 'suspend', 'reactivate', 'revoke') THEN
        RAISE EXCEPTION 'Choose a supported branch role action.'
            USING ERRCODE = '22023';
    END IF;

    IF p_reason IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_reason)) < 10
       OR pg_catalog.char_length(pg_catalog.btrim(p_reason)) > 500 THEN
        RAISE EXCEPTION 'Enter a reason between 10 and 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    IF p_target_user_id = v_actor_id THEN
        RAISE EXCEPTION 'You cannot change your own branch responsibility.'
            USING ERRCODE = '42501';
    END IF;

    -- Lock the organization and the exact branch mapping. A branch from another
    -- organization is never accepted, even when the actor is an Organization Owner.
    PERFORM organization.id
      FROM public.church_organizations AS organization
     WHERE organization.id = p_organization_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The organization could not be found.'
            USING ERRCODE = '42501';
    END IF;

    SELECT branch.branch_status
      INTO v_branch_status
      FROM public.church_organization_branches AS branch
     WHERE branch.organization_id = p_organization_id
       AND branch.church_id = p_church_id
     FOR UPDATE;

    IF NOT FOUND OR v_branch_status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'The selected branch is not an approved branch of this organization.'
            USING ERRCODE = '42501';
    END IF;

    PERFORM profile.id
      FROM public.profiles AS profile
     WHERE profile.id = v_actor_id
     FOR UPDATE;

    SELECT
        COALESCE(pg_catalog.bool_or(role_assignment.role_code = 'owner'), false),
        COALESCE(pg_catalog.bool_or(role_assignment.role_code = 'administrator'), false)
      INTO v_actor_is_owner, v_actor_is_admin
      FROM public.profiles AS actor
      JOIN public.organization_memberships AS membership
        ON membership.user_id = actor.id
       AND membership.organization_id = p_organization_id
      JOIN public.organization_role_assignments AS role_assignment
        ON role_assignment.user_id = actor.id
       AND role_assignment.organization_id = p_organization_id
     WHERE actor.id = v_actor_id
       AND actor.status = 'active'
       AND COALESCE(actor.is_blocked, false) IS FALSE
       AND membership.membership_status = 'active'
       AND membership.profile_status_snapshot = 'active'
       AND membership.profile_is_blocked_snapshot IS FALSE
       AND role_assignment.role_code IN ('owner', 'administrator')
       AND role_assignment.assignment_status = 'active'
       AND role_assignment.revoked_at IS NULL;

    IF NOT v_actor_is_owner AND NOT v_actor_is_admin THEN
        RAISE EXCEPTION 'You do not have permission to manage branch responsibilities in this organization.'
            USING ERRCODE = '42501';
    END IF;

    -- Branch Admin is the explicit branch-level delegation record for an
    -- Organization Administrator. It must be active and attached to this
    -- exact branch; no role on a different branch grants access here.
    IF NOT v_actor_is_owner THEN
        IF p_role_code = 'branch_admin' THEN
            RAISE EXCEPTION 'Only an Organization Owner can grant, suspend, reactivate or revoke a Branch Admin assignment.'
                USING ERRCODE = '42501';
        END IF;

        SELECT EXISTS (
            SELECT 1
            FROM public.profiles AS actor
            JOIN public.organization_memberships AS organization_membership
              ON organization_membership.user_id = actor.id
             AND organization_membership.organization_id = p_organization_id
            JOIN public.branch_memberships AS branch_membership
              ON branch_membership.organization_id = p_organization_id
             AND branch_membership.church_id = p_church_id
             AND branch_membership.user_id = actor.id
            JOIN public.branch_role_assignments AS branch_role
              ON branch_role.organization_id = p_organization_id
             AND branch_role.church_id = p_church_id
             AND branch_role.user_id = actor.id
             AND branch_role.role_code = 'branch_admin'
            WHERE actor.id = v_actor_id
              AND actor.status = 'active'
              AND COALESCE(actor.is_blocked, false) IS FALSE
              AND organization_membership.membership_status = 'active'
              AND organization_membership.profile_status_snapshot = 'active'
              AND organization_membership.profile_is_blocked_snapshot IS FALSE
              AND branch_membership.membership_status = 'active'
              AND branch_membership.is_approved IS TRUE
              AND branch_membership.profile_status_snapshot = 'active'
              AND branch_membership.profile_is_blocked_snapshot IS FALSE
              AND branch_role.assignment_status = 'active'
              AND branch_role.revoked_at IS NULL
        )
          INTO v_actor_has_branch_delegation;

        IF NOT v_actor_has_branch_delegation THEN
            RAISE EXCEPTION 'Your Administrator role has not been delegated to manage this branch.'
                USING ERRCODE = '42501';
        END IF;
    END IF;

    SELECT
        profile.status = 'active'
        AND COALESCE(profile.is_blocked, false) IS FALSE
        AND organization_membership.membership_status = 'active'
        AND organization_membership.profile_status_snapshot = 'active'
        AND organization_membership.profile_is_blocked_snapshot IS FALSE
        AND branch_membership.membership_status = 'active'
        AND branch_membership.is_approved IS TRUE
        AND branch_membership.profile_status_snapshot = 'active'
        AND branch_membership.profile_is_blocked_snapshot IS FALSE
      INTO v_target_is_eligible
      FROM public.profiles AS profile
      JOIN public.organization_memberships AS organization_membership
        ON organization_membership.user_id = profile.id
       AND organization_membership.organization_id = p_organization_id
      JOIN public.branch_memberships AS branch_membership
        ON branch_membership.organization_id = p_organization_id
       AND branch_membership.church_id = p_church_id
       AND branch_membership.user_id = profile.id
     WHERE profile.id = p_target_user_id
     FOR UPDATE OF profile, organization_membership, branch_membership;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The selected person is not an explicit member of this branch and organization.'
            USING ERRCODE = '42501';
    END IF;

    IF p_action IN ('grant', 'reactivate')
       AND v_target_is_eligible IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'The selected person must have an active, approved and eligible membership in this branch.'
            USING ERRCODE = '42501';
    END IF;

    SELECT assignment.id, assignment.assignment_status
      INTO v_assignment_id, v_assignment_status
      FROM public.branch_role_assignments AS assignment
     WHERE assignment.organization_id = p_organization_id
       AND assignment.church_id = p_church_id
       AND assignment.user_id = p_target_user_id
       AND assignment.role_code = p_role_code
       AND assignment.assignment_status IN ('active', 'suspended')
       AND assignment.revoked_at IS NULL
     ORDER BY assignment.granted_at DESC, assignment.id DESC
     LIMIT 1
     FOR UPDATE;

    IF p_action = 'grant' THEN
        IF v_assignment_id IS NOT NULL THEN
            IF v_assignment_status = 'active' THEN
                RETURN jsonb_build_object(
                    'status', 'already_assigned',
                    'message', 'This branch responsibility is already active.'
                );
            END IF;
            RAISE EXCEPTION 'This branch responsibility is suspended. Use the reactivate action instead of granting a duplicate.'
                USING ERRCODE = '23505';
        END IF;

        INSERT INTO public.branch_role_assignments (
            organization_id,
            church_id,
            user_id,
            role_code,
            assignment_status,
            assignment_source,
            granted_by,
            grant_reason
        )
        VALUES (
            p_organization_id,
            p_church_id,
            p_target_user_id,
            p_role_code,
            'active',
            'administrator_assignment',
            v_actor_id,
            pg_catalog.btrim(p_reason)
        )
        RETURNING id INTO v_assignment_id;

    ELSIF p_action = 'suspend' THEN
        IF v_assignment_id IS NULL THEN
            RAISE EXCEPTION 'There is no active branch responsibility to suspend.'
                USING ERRCODE = 'P0002';
        END IF;
        IF v_assignment_status = 'suspended' THEN
            RETURN jsonb_build_object(
                'status', 'already_suspended',
                'message', 'This branch responsibility is already suspended.'
            );
        END IF;

        UPDATE public.branch_role_assignments
           SET assignment_status = 'suspended'
         WHERE id = v_assignment_id;

    ELSIF p_action = 'reactivate' THEN
        IF v_assignment_id IS NULL THEN
            RAISE EXCEPTION 'There is no suspended branch responsibility to reactivate. A revoked role requires a new grant.'
                USING ERRCODE = 'P0002';
        END IF;
        IF v_assignment_status = 'active' THEN
            RETURN jsonb_build_object(
                'status', 'already_active',
                'message', 'This branch responsibility is already active.'
            );
        END IF;

        UPDATE public.branch_role_assignments
           SET assignment_status = 'active'
         WHERE id = v_assignment_id;

    ELSIF p_action = 'revoke' THEN
        IF v_assignment_id IS NULL THEN
            RAISE EXCEPTION 'There is no active or suspended branch responsibility to revoke.'
                USING ERRCODE = 'P0002';
        END IF;

        UPDATE public.branch_role_assignments
           SET assignment_status = 'revoked',
               revoked_at = pg_catalog.statement_timestamp(),
               revoked_by = v_actor_id,
               revocation_reason = pg_catalog.btrim(p_reason)
         WHERE id = v_assignment_id;
    END IF;

    INSERT INTO private.organization_audit_log (
        organization_id,
        branch_church_id,
        actor_user_id,
        target_user_id,
        action,
        details
    )
    VALUES (
        p_organization_id,
        p_church_id,
        v_actor_id,
        p_target_user_id,
        'branch_role_' || p_action,
        jsonb_build_object(
            'role_code', p_role_code,
            'reason', pg_catalog.btrim(p_reason),
            'assignment_id', v_assignment_id
        )
    );

    RETURN jsonb_build_object(
        'status', 'success',
        'message', 'The branch responsibility has been updated.',
        'role_code', p_role_code,
        'assignment_status', CASE
            WHEN p_action = 'revoke' THEN 'revoked'
            WHEN p_action = 'suspend' THEN 'suspended'
            ELSE 'active'
        END,
        'church_id', p_church_id
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.manage_my_branch_role_assignment(uuid, uuid, uuid, text, text, text)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.manage_my_branch_role_assignment(uuid, uuid, uuid, text, text, text)
    TO authenticated;

COMMENT ON FUNCTION public.manage_my_branch_role_assignment(uuid, uuid, uuid, text, text, text) IS
    'P3.1-D branch-scoped role lifecycle. Organization Owners can manage roles in their approved organization branches; Organization Administrators require an active Branch Admin assignment in the exact branch and cannot change Branch Admin assignments. Target users require current organization and explicit active approved branch membership.';

COMMIT;
