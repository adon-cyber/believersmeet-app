-- P3.1-B: secure organization-level role lifecycle and Owner handover.
-- Depends on M2.3/M2.4 organization membership, role assignment and audit objects,
-- plus the P3.1-A read-model migration. Candidate only; not applied to Staging or
-- Production. All role changes and audit events commit or roll back together.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '45s';

CREATE OR REPLACE FUNCTION public.manage_my_organization_role_assignment(
    p_organization_id uuid,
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
    v_target_is_eligible boolean := false;
    v_organization_id uuid;
    v_assignment_id uuid;
    v_assignment_status text;
    v_audit_action text;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to manage organization roles.'
            USING ERRCODE = '42501';
    END IF;

    IF p_organization_id IS NULL
       OR p_target_user_id IS NULL
       OR p_role_code IS NULL
       OR p_action IS NULL THEN
        RAISE EXCEPTION 'Choose an organization, person, role and action.'
            USING ERRCODE = '22023';
    END IF;

    IF p_role_code NOT IN ('administrator', 'auditor', 'finance_viewer') THEN
        RAISE EXCEPTION 'Owner assignments use the separate ownership handover process. Branch and financial roles are managed in their own workspaces.'
            USING ERRCODE = '22023';
    END IF;

    IF p_action NOT IN ('grant', 'suspend', 'reactivate', 'revoke') THEN
        RAISE EXCEPTION 'Choose a supported organization role action.'
            USING ERRCODE = '22023';
    END IF;

    IF p_reason IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_reason)) < 10
       OR pg_catalog.char_length(pg_catalog.btrim(p_reason)) > 500 THEN
        RAISE EXCEPTION 'Enter a reason between 10 and 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    IF p_target_user_id = v_actor_id THEN
        RAISE EXCEPTION 'You cannot change your own organization role. Ask another authorized Owner to review the change.'
            USING ERRCODE = '42501';
    END IF;

    -- Serialize all P3.1 governance mutations for this organization.
    SELECT organization.id
      INTO v_organization_id
      FROM public.church_organizations AS organization
     WHERE organization.id = p_organization_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The organization could not be found.'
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
        RAISE EXCEPTION 'You do not have permission to manage organization roles.'
            USING ERRCODE = '42501';
    END IF;

    -- Only an Owner may grant, suspend, reactivate or revoke an Administrator.
    -- The generic lifecycle never changes Owner assignments.
    IF p_role_code = 'administrator' AND NOT v_actor_is_owner THEN
        RAISE EXCEPTION 'Only an Organization Owner can change Administrator assignments.'
            USING ERRCODE = '42501';
    END IF;

    SELECT
        profile.status = 'active'
        AND COALESCE(profile.is_blocked, false) IS FALSE
        AND membership.membership_status = 'active'
        AND membership.profile_status_snapshot = 'active'
        AND membership.profile_is_blocked_snapshot IS FALSE
      INTO v_target_is_eligible
      FROM public.profiles AS profile
      JOIN public.organization_memberships AS membership
        ON membership.user_id = profile.id
       AND membership.organization_id = p_organization_id
     WHERE profile.id = p_target_user_id
     FOR UPDATE OF profile, membership;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The selected person is not a member of this organization.'
            USING ERRCODE = '42501';
    END IF;

    IF p_action IN ('grant', 'reactivate')
       AND v_target_is_eligible IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'The selected account must be active, unblocked and eligible before a role can be granted or reactivated.'
            USING ERRCODE = '42501';
    END IF;

    SELECT assignment.id, assignment.assignment_status
      INTO v_assignment_id, v_assignment_status
      FROM public.organization_role_assignments AS assignment
     WHERE assignment.organization_id = p_organization_id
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
                    'message', 'This organization role is already active.'
                );
            END IF;
            RAISE EXCEPTION 'This role is suspended. Use the reactivate action instead of granting a duplicate.'
                USING ERRCODE = '23505';
        END IF;

        INSERT INTO public.organization_role_assignments (
            organization_id,
            user_id,
            role_code,
            assignment_status,
            assignment_source,
            granted_by,
            grant_reason
        )
        VALUES (
            p_organization_id,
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
            RAISE EXCEPTION 'There is no active organization role assignment to suspend.'
                USING ERRCODE = 'P0002';
        END IF;
        IF v_assignment_status = 'suspended' THEN
            RETURN jsonb_build_object(
                'status', 'already_suspended',
                'message', 'This organization role is already suspended.'
            );
        END IF;

        UPDATE public.organization_role_assignments
           SET assignment_status = 'suspended'
         WHERE id = v_assignment_id;

    ELSIF p_action = 'reactivate' THEN
        IF v_assignment_id IS NULL THEN
            RAISE EXCEPTION 'There is no suspended organization role to reactivate. A revoked role requires a new grant.'
                USING ERRCODE = 'P0002';
        END IF;
        IF v_assignment_status = 'active' THEN
            RETURN jsonb_build_object(
                'status', 'already_active',
                'message', 'This organization role is already active.'
            );
        END IF;

        UPDATE public.organization_role_assignments
           SET assignment_status = 'active'
         WHERE id = v_assignment_id;

    ELSIF p_action = 'revoke' THEN
        IF v_assignment_id IS NULL THEN
            RAISE EXCEPTION 'There is no active or suspended organization role to revoke.'
                USING ERRCODE = 'P0002';
        END IF;

        UPDATE public.organization_role_assignments
           SET assignment_status = 'revoked',
               revoked_at = pg_catalog.statement_timestamp(),
               revoked_by = v_actor_id,
               revocation_reason = pg_catalog.btrim(p_reason)
         WHERE id = v_assignment_id;
    END IF;

    v_audit_action := 'organization_role_' || p_action;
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
        NULL,
        v_actor_id,
        p_target_user_id,
        v_audit_action,
        jsonb_build_object(
            'role_code', p_role_code,
            'reason', pg_catalog.btrim(p_reason),
            'assignment_id', v_assignment_id
        )
    );

    RETURN jsonb_build_object(
        'status', 'success',
        'message', 'The organization role has been updated.',
        'role_code', p_role_code,
        'assignment_status', CASE
            WHEN p_action = 'revoke' THEN 'revoked'
            WHEN p_action = 'suspend' THEN 'suspended'
            ELSE 'active'
        END
    );
END;
$function$;

CREATE OR REPLACE FUNCTION public.transfer_my_organization_ownership(
    p_organization_id uuid,
    p_target_user_id uuid,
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
    v_target_is_eligible boolean := false;
    v_organization_id uuid;
    v_target_owner_assignment_id uuid;
    v_target_owner_status text;
    v_revoked_count integer := 0;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Sign in to transfer organization ownership.'
            USING ERRCODE = '42501';
    END IF;

    IF p_organization_id IS NULL OR p_target_user_id IS NULL THEN
        RAISE EXCEPTION 'Choose an organization and an incoming Owner.'
            USING ERRCODE = '22023';
    END IF;

    IF p_target_user_id = v_actor_id THEN
        RAISE EXCEPTION 'Choose a different person for the ownership handover.'
            USING ERRCODE = '22023';
    END IF;

    IF p_reason IS NULL
       OR pg_catalog.char_length(pg_catalog.btrim(p_reason)) < 10
       OR pg_catalog.char_length(pg_catalog.btrim(p_reason)) > 500 THEN
        RAISE EXCEPTION 'Enter a reason between 10 and 500 characters.'
            USING ERRCODE = '22023';
    END IF;

    SELECT organization.id
      INTO v_organization_id
      FROM public.church_organizations AS organization
     WHERE organization.id = p_organization_id
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The organization could not be found.'
            USING ERRCODE = '42501';
    END IF;

    PERFORM profile.id
      FROM public.profiles AS profile
     WHERE profile.id = v_actor_id
     FOR UPDATE;

    SELECT EXISTS (
        SELECT 1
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
          AND role_assignment.role_code = 'owner'
          AND role_assignment.assignment_status = 'active'
          AND role_assignment.revoked_at IS NULL
    )
      INTO v_actor_is_owner;

    IF NOT v_actor_is_owner THEN
        RAISE EXCEPTION 'Only an active, eligible Organization Owner can transfer ownership.'
            USING ERRCODE = '42501';
    END IF;

    SELECT
        profile.status = 'active'
        AND COALESCE(profile.is_blocked, false) IS FALSE
        AND membership.membership_status = 'active'
        AND membership.profile_status_snapshot = 'active'
        AND membership.profile_is_blocked_snapshot IS FALSE
      INTO v_target_is_eligible
      FROM public.profiles AS profile
      JOIN public.organization_memberships AS membership
        ON membership.user_id = profile.id
       AND membership.organization_id = p_organization_id
     WHERE profile.id = p_target_user_id
     FOR UPDATE OF profile, membership;

    IF NOT FOUND OR v_target_is_eligible IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'The incoming Owner must be an active, unblocked and eligible member of this organization.'
            USING ERRCODE = '42501';
    END IF;

    SELECT assignment.id, assignment.assignment_status
      INTO v_target_owner_assignment_id, v_target_owner_status
      FROM public.organization_role_assignments AS assignment
     WHERE assignment.organization_id = p_organization_id
       AND assignment.user_id = p_target_user_id
       AND assignment.role_code = 'owner'
       AND assignment.assignment_status IN ('active', 'suspended')
       AND assignment.revoked_at IS NULL
     ORDER BY assignment.granted_at DESC, assignment.id DESC
     LIMIT 1
     FOR UPDATE;

    IF v_target_owner_assignment_id IS NULL THEN
        INSERT INTO public.organization_role_assignments (
            organization_id,
            user_id,
            role_code,
            assignment_status,
            assignment_source,
            granted_by,
            grant_reason
        )
        VALUES (
            p_organization_id,
            p_target_user_id,
            'owner',
            'active',
            'administrator_assignment',
            v_actor_id,
            pg_catalog.btrim(p_reason)
        )
        RETURNING id INTO v_target_owner_assignment_id;
    ELSIF v_target_owner_status = 'suspended' THEN
        UPDATE public.organization_role_assignments
           SET assignment_status = 'active'
         WHERE id = v_target_owner_assignment_id;
    END IF;

    UPDATE public.organization_role_assignments
       SET assignment_status = 'revoked',
           revoked_at = pg_catalog.statement_timestamp(),
           revoked_by = v_actor_id,
           revocation_reason = pg_catalog.btrim(p_reason)
     WHERE organization_id = p_organization_id
       AND user_id = v_actor_id
       AND role_code = 'owner'
       AND assignment_status = 'active'
       AND revoked_at IS NULL;

    GET DIAGNOSTICS v_revoked_count = ROW_COUNT;
    IF v_revoked_count <> 1 THEN
        RAISE EXCEPTION 'Your active Owner assignment could not be transferred. No change was saved.'
            USING ERRCODE = '40001';
    END IF;

    -- The incoming Owner is activated before the outgoing Owner is retired,
    -- and this final guard ensures at least one eligible active Owner remains.
    IF NOT EXISTS (
        SELECT 1
        FROM public.profiles AS owner_profile
        JOIN public.organization_memberships AS owner_membership
          ON owner_membership.user_id = owner_profile.id
         AND owner_membership.organization_id = p_organization_id
        JOIN public.organization_role_assignments AS owner_assignment
          ON owner_assignment.user_id = owner_profile.id
         AND owner_assignment.organization_id = p_organization_id
        WHERE owner_profile.status = 'active'
          AND COALESCE(owner_profile.is_blocked, false) IS FALSE
          AND owner_membership.membership_status = 'active'
          AND owner_membership.profile_status_snapshot = 'active'
          AND owner_membership.profile_is_blocked_snapshot IS FALSE
          AND owner_assignment.role_code = 'owner'
          AND owner_assignment.assignment_status = 'active'
          AND owner_assignment.revoked_at IS NULL
    ) THEN
        RAISE EXCEPTION 'The handover would leave the organization without an eligible Owner. No change was saved.'
            USING ERRCODE = '23514';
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
        NULL,
        v_actor_id,
        p_target_user_id,
        'organization_owner_transferred',
        jsonb_build_object(
            'reason', pg_catalog.btrim(p_reason),
            'incoming_owner_assignment_id', v_target_owner_assignment_id
        )
    );

    RETURN jsonb_build_object(
        'status', 'success',
        'message', 'Organization ownership has been transferred.',
        'incoming_owner_user_id', p_target_user_id
    );
END;
$function$;

REVOKE ALL ON FUNCTION public.manage_my_organization_role_assignment(uuid, uuid, text, text, text)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.manage_my_organization_role_assignment(uuid, uuid, text, text, text)
    TO authenticated;

REVOKE ALL ON FUNCTION public.transfer_my_organization_ownership(uuid, uuid, text)
    FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.transfer_my_organization_ownership(uuid, uuid, text)
    TO authenticated;

COMMENT ON FUNCTION public.manage_my_organization_role_assignment(uuid, uuid, text, text, text) IS
    'P3.1-B transactional organization Administrator/Auditor/Finance Viewer role lifecycle. Owner role changes are restricted to the atomic ownership handover RPC. Branch and financial roles are not modified.';
COMMENT ON FUNCTION public.transfer_my_organization_ownership(uuid, uuid, text) IS
    'P3.1-B atomic Owner handover. Activates the incoming eligible Owner before retiring the caller and writes one private organization audit event in the same transaction. Multiple eligible Owners remain supported; no exactly-one-Owner constraint is imposed.';

COMMIT;
