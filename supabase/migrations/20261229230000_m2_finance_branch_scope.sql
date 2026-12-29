-- BelieversMeet M2.4-E1: branch-scoped Finance authorization and cleanup.
-- Candidate migration only. PostgreSQL 17 runtime acceptance is still required.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
BEGIN
    IF to_regclass('public.branch_memberships') IS NULL
       OR to_regclass('public.branch_role_assignments') IS NULL
       OR to_regclass('public.church_financial_user_roles') IS NULL
       OR to_regclass('public.church_financial_roles') IS NULL
       OR to_regclass('public.church_financial_role_audit') IS NULL THEN
        RAISE EXCEPTION 'M2.4-E1 requires the M2.3 branch membership and Finance role foundations.';
    END IF;
    IF to_regprocedure('private.m2_sync_profile_membership_lifecycle()') IS NULL
       OR to_regprocedure('private.m2_sync_profile_branch_role_mirror()') IS NULL THEN
        RAISE EXCEPTION 'M2.4-E1 requires M2.4-B and M2.4-C lifecycle functions.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='branch_memberships' AND column_name='profile_status_snapshot')
       OR NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema='public' AND table_name='branch_memberships' AND column_name='profile_is_blocked_snapshot') THEN
        RAISE EXCEPTION 'M2.4-E1 requires M2.4-B global account-eligibility snapshots.';
    END IF;
END;
$preflight$;

CREATE OR REPLACE FUNCTION private.m2_finance_branch_member_is_active(p_user_id uuid, p_church_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT p_user_id IS NOT NULL
       AND p_church_id IS NOT NULL
       AND EXISTS (
            SELECT 1
              FROM public.profiles AS p
              JOIN public.churches AS c ON c.id = p_church_id
              JOIN public.branch_memberships AS bm
                ON bm.user_id = p.id AND bm.church_id = c.id
             WHERE p.id = p_user_id
               AND p.status = 'active'
               AND COALESCE(p.is_blocked, false) IS FALSE
               AND c.status = 'approved'
               AND bm.membership_status = 'active'
               AND bm.profile_status_snapshot = 'active'
               AND bm.profile_is_blocked_snapshot IS FALSE
       );
$function$;

CREATE OR REPLACE FUNCTION private.m2_finance_user_has_branch_role(p_user_id uuid, p_church_id uuid, p_role_code text)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT private.m2_finance_branch_member_is_active(p_user_id, p_church_id)
       AND EXISTS (
            SELECT 1
              FROM public.branch_role_assignments AS bra
             WHERE bra.user_id = p_user_id
               AND bra.church_id = p_church_id
               AND bra.role_code = pg_catalog.btrim(COALESCE(p_role_code, ''))
               AND bra.assignment_status = 'active'
               AND bra.revoked_at IS NULL
       );
$function$;

CREATE OR REPLACE FUNCTION private.m2_revoke_financial_roles(
    p_user_id uuid, p_church_id uuid, p_actor_id uuid, p_reason text,
    p_metadata jsonb DEFAULT '{}'::jsonb
)
RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
    v_count integer := 0;
    v_metadata jsonb;
BEGIN
    IF p_user_id IS NULL AND p_church_id IS NULL THEN
        RAISE EXCEPTION 'A user or branch scope is required for Finance role cleanup.' USING ERRCODE = '22023';
    END IF;
    IF pg_catalog.length(pg_catalog.btrim(COALESCE(p_reason, ''))) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Finance role cleanup reason must contain between 10 and 500 characters.' USING ERRCODE = '22023';
    END IF;
    v_metadata := CASE WHEN pg_catalog.jsonb_typeof(p_metadata) = 'object' THEN p_metadata ELSE '{}'::jsonb END;

    WITH revoked AS (
        UPDATE public.church_financial_user_roles AS ur
           SET revoked_at = pg_catalog.clock_timestamp(),
               revoked_by = p_actor_id,
               revocation_reason = p_reason
         WHERE ur.revoked_at IS NULL
           AND (p_user_id IS NULL OR ur.user_id = p_user_id)
           AND (p_church_id IS NULL OR ur.church_id = p_church_id)
        RETURNING ur.church_id, ur.id, ur.role_id, ur.user_id
    ),
    audited AS (
        INSERT INTO public.church_financial_role_audit (
            church_id, assignment_id, role_id, target_user_id,
            actor_user_id, action, reason, metadata
        )
        SELECT r.church_id, r.id, r.role_id,
               CASE WHEN v_metadata ->> 'source_trigger' = 'profile_deleted' THEN NULL ELSE r.user_id END,
               p_actor_id, 'revoked', p_reason, v_metadata
          FROM revoked AS r
        RETURNING id
    )
    SELECT pg_catalog.count(*)::integer INTO v_count FROM audited;
    RETURN COALESCE(v_count, 0);
END;
$function$;

CREATE OR REPLACE FUNCTION public.accounting_revoke_financial_roles_on_eligibility_change()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
    IF TG_TABLE_NAME = 'profiles' AND TG_OP = 'DELETE' THEN
        PERFORM private.m2_revoke_financial_roles(
            OLD.id, NULL, auth.uid(),
            'Automatically revoked because the user profile was deleted.',
            pg_catalog.jsonb_build_object('source_trigger','profile_deleted','deleted_profile_id',OLD.id,'church_id',OLD.church_id)
        );
        RETURN OLD;
    ELSIF TG_TABLE_NAME = 'profiles' AND TG_OP = 'UPDATE' THEN
        IF (OLD.status IS DISTINCT FROM NEW.status OR OLD.is_blocked IS DISTINCT FROM NEW.is_blocked)
           AND (NEW.status IS DISTINCT FROM 'active' OR COALESCE(NEW.is_blocked,false) IS TRUE) THEN
            PERFORM private.m2_revoke_financial_roles(
                NEW.id, NULL, auth.uid(),
                CASE WHEN COALESCE(NEW.is_blocked,false) IS TRUE
                     THEN 'Automatically revoked because the user account is blocked or ineligible.'
                     ELSE 'Automatically revoked because the user account is not active.' END,
                pg_catalog.jsonb_build_object(
                    'source_trigger','global_profile_eligibility_changed',
                    'old_church_id',OLD.church_id,'new_church_id',NEW.church_id,
                    'old_status',OLD.status,'new_status',NEW.status,
                    'old_is_blocked',OLD.is_blocked,'new_is_blocked',NEW.is_blocked
                )
            );
        END IF;
        -- M2.4-B retires the legacy branch membership on a primary-pointer
        -- change; the branch trigger below revokes only that branch's roles.
        RETURN NEW;
    ELSIF TG_TABLE_NAME = 'churches' AND TG_OP = 'UPDATE' THEN
        IF OLD.status IS DISTINCT FROM 'approved' OR NEW.status IS NOT DISTINCT FROM 'approved' THEN
            RETURN NEW;
        END IF;
        PERFORM private.m2_revoke_financial_roles(
            NULL, NEW.id, auth.uid(),
            'Automatically revoked because the church is no longer approved.',
            pg_catalog.jsonb_build_object('source_trigger','church_approval_status_changed','old_status',OLD.status,'new_status',NEW.status)
        );
        RETURN NEW;
    END IF;
    RAISE EXCEPTION 'Unsupported financial eligibility trigger operation.';
END;
$function$;

CREATE OR REPLACE FUNCTION private.m2_revoke_finance_roles_after_branch_membership_change()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
    IF TG_OP = 'DELETE' THEN
        PERFORM private.m2_revoke_financial_roles(
            OLD.user_id, OLD.church_id, auth.uid(),
            'Finance roles revoked because branch membership was removed.',
            pg_catalog.jsonb_build_object('source_trigger','branch_membership_deleted','organization_id',OLD.organization_id,'church_id',OLD.church_id,'user_id',OLD.user_id)
        );
        RETURN OLD;
    END IF;
    IF NEW.membership_status IS DISTINCT FROM 'active'
       AND OLD.membership_status IS DISTINCT FROM NEW.membership_status THEN
        PERFORM private.m2_revoke_financial_roles(
            NEW.user_id, NEW.church_id, auth.uid(),
            'Finance roles revoked because branch membership is no longer active.',
            pg_catalog.jsonb_build_object(
                'source_trigger','branch_membership_became_inactive',
                'organization_id',NEW.organization_id,'church_id',NEW.church_id,
                'user_id',NEW.user_id,'old_membership_status',OLD.membership_status,
                'new_membership_status',NEW.membership_status,'membership_source',NEW.membership_source
            )
        );
    END IF;
    RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS m2_branch_membership_finance_departure_update ON public.branch_memberships;
CREATE TRIGGER m2_branch_membership_finance_departure_update
AFTER UPDATE OF membership_status ON public.branch_memberships
FOR EACH ROW EXECUTE FUNCTION private.m2_revoke_finance_roles_after_branch_membership_change();

DROP TRIGGER IF EXISTS m2_branch_membership_finance_departure_delete ON public.branch_memberships;
CREATE TRIGGER m2_branch_membership_finance_departure_delete
AFTER DELETE ON public.branch_memberships
FOR EACH ROW EXECUTE FUNCTION private.m2_revoke_finance_roles_after_branch_membership_change();


CREATE OR REPLACE FUNCTION public.has_church_financial_permission(p_church_id uuid, p_permission_key text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT p_church_id IS NOT NULL
       AND auth.uid() IS NOT NULL
       AND pg_catalog.length(pg_catalog.btrim(COALESCE(p_permission_key,''))) > 0
       AND private.m2_finance_branch_member_is_active(auth.uid(),p_church_id)
       AND EXISTS (
            SELECT 1
              FROM public.church_financial_user_roles AS ur
              JOIN public.church_financial_roles AS r ON r.id = ur.role_id
              JOIN public.church_financial_role_permissions AS rp ON rp.role_id = r.id
             WHERE ur.church_id = p_church_id
               AND ur.user_id = auth.uid()
               AND ur.revoked_at IS NULL
               AND r.is_active IS TRUE
               AND rp.permission_key = pg_catalog.btrim(p_permission_key)
       );
$function$;

CREATE OR REPLACE FUNCTION public.can_manage_church_financial_roles(p_church_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT p_church_id IS NOT NULL
       AND auth.uid() IS NOT NULL
       AND private.m2_finance_user_has_branch_role(auth.uid(),p_church_id,'branch_admin');
$function$;


CREATE OR REPLACE FUNCTION public.assign_church_financial_role(
    p_church_id UUID,
    p_user_id UUID,
    p_role_code TEXT,
    p_reason TEXT
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id UUID := auth.uid();
    v_role_id UUID;
    v_assignment_id UUID;
    v_reason TEXT := pg_catalog.btrim(COALESCE(p_reason, ''));
    v_can_manage BOOLEAN := FALSE;
    v_can_bootstrap BOOLEAN := FALSE;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
    END IF;

    IF p_church_id IS NULL OR p_user_id IS NULL OR p_role_code IS NULL THEN
        RAISE EXCEPTION 'Church, target user, and role are required' USING ERRCODE = '22023';
    END IF;

    IF pg_catalog.length(v_reason) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Reason must contain between 10 and 500 characters' USING ERRCODE = '22023';
    END IF;

    -- Serialize assignment/bootstrap operations within the church.
    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(p_church_id::TEXT, 0)
    );

    -- Lock the actor's church membership and church row before authorization,
    -- so eligibility cannot change midway through this role-management action.
    PERFORM 1
      FROM public.profiles AS actor_profile
      JOIN public.branch_memberships AS actor_membership
        ON actor_membership.user_id = actor_profile.id
       AND actor_membership.church_id = p_church_id
      JOIN public.churches AS actor_church
        ON actor_church.id = p_church_id
     WHERE actor_profile.id = v_actor_id
       AND actor_profile.status = 'active'
       AND COALESCE(actor_profile.is_blocked, false) IS FALSE
       AND actor_membership.membership_status = 'active'
       AND actor_membership.profile_status_snapshot = 'active'
       AND actor_membership.profile_is_blocked_snapshot IS FALSE
       AND actor_church.status = 'approved'
     FOR UPDATE OF actor_profile, actor_membership, actor_church;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The acting user must be active, unblocked, and belong to this approved church' USING ERRCODE = '42501';
    END IF;

    -- Lock the target membership and church row. A concurrent membership or
    -- church-status change must finish before assignment eligibility is checked.
    PERFORM 1
      FROM public.profiles AS target_profile
      JOIN public.branch_memberships AS target_membership
        ON target_membership.user_id = target_profile.id
       AND target_membership.church_id = p_church_id
      JOIN public.churches AS target_church
        ON target_church.id = p_church_id
     WHERE target_profile.id = p_user_id
       AND target_profile.status = 'active'
       AND COALESCE(target_profile.is_blocked, false) IS FALSE
       AND target_membership.membership_status = 'active'
       AND target_membership.profile_status_snapshot = 'active'
       AND target_membership.profile_is_blocked_snapshot IS FALSE
       AND target_church.status = 'approved'
     FOR UPDATE OF target_profile, target_membership, target_church;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Target user must be active, unblocked, and belong to this approved church' USING ERRCODE = '42501';
    END IF;

    SELECT r.id
      INTO v_role_id
      FROM public.church_financial_roles AS r
     WHERE r.role_code = pg_catalog.btrim(p_role_code)
       AND r.is_active IS TRUE;

    IF v_role_id IS NULL THEN
        RAISE EXCEPTION 'Unknown or inactive church financial role' USING ERRCODE = '22023';
    END IF;

    v_can_manage := public.can_manage_church_financial_roles(p_church_id);

    SELECT
        pg_catalog.btrim(p_role_code) = 'finance_administrator'
        AND private.m2_finance_user_has_branch_role(v_actor_id, p_church_id, 'branch_admin')
        AND NOT EXISTS (
            SELECT 1
              FROM public.church_financial_user_roles AS existing_assignment
              JOIN public.church_financial_roles AS existing_role
                ON existing_role.id = existing_assignment.role_id
              JOIN public.profiles AS existing_admin_profile
                ON existing_admin_profile.id = existing_assignment.user_id
              JOIN public.branch_memberships AS existing_admin_membership
                ON existing_admin_membership.user_id = existing_admin_profile.id
               AND existing_admin_membership.church_id = existing_assignment.church_id
             WHERE existing_assignment.church_id = p_church_id
               AND existing_assignment.revoked_at IS NULL
               AND existing_role.role_code = 'finance_administrator'
               AND existing_role.is_active IS TRUE
               AND existing_admin_profile.status = 'active'
               AND COALESCE(existing_admin_profile.is_blocked, false) IS FALSE
               AND existing_admin_membership.membership_status = 'active'
               AND existing_admin_membership.profile_status_snapshot = 'active'
               AND existing_admin_membership.profile_is_blocked_snapshot IS FALSE
        )
    INTO v_can_bootstrap;

    IF NOT v_can_manage AND NOT COALESCE(v_can_bootstrap, false) THEN
        RAISE EXCEPTION 'You are not authorized to assign financial roles for this branch' USING ERRCODE = '42501';
    END IF;

    -- During initial setup,
    -- a Branch Admin may bootstrap themselves as the first Finance
    -- Administrator only when no other active, unblocked church member is
    -- available to receive the role. This exception is still fully audited.
    IF p_user_id = v_actor_id THEN
        IF NOT v_can_bootstrap THEN
            RAISE EXCEPTION 'You cannot assign a financial role to yourself' USING ERRCODE = '42501';
        END IF;

        IF EXISTS (
            SELECT 1
            FROM public.branch_memberships AS other_membership
            JOIN public.profiles AS other_profile
              ON other_profile.id = other_membership.user_id
            WHERE other_membership.church_id = p_church_id
              AND other_membership.user_id <> v_actor_id
              AND other_membership.membership_status = 'active'
              AND other_membership.profile_status_snapshot = 'active'
              AND other_membership.profile_is_blocked_snapshot IS FALSE
              AND other_profile.status = 'active'
              AND COALESCE(other_profile.is_blocked, false) IS FALSE
        ) THEN
            RAISE EXCEPTION 'Assign the first Finance Administrator to another eligible church member. Self-bootstrap is allowed only when you are the only active, unblocked member.' USING ERRCODE = '42501';
        END IF;
    END IF;

    INSERT INTO public.church_financial_user_roles (
        church_id,
        user_id,
        role_id,
        granted_by,
        grant_reason
    )
    VALUES (
        p_church_id,
        p_user_id,
        v_role_id,
        v_actor_id,
        v_reason
    )
    ON CONFLICT (church_id, user_id, role_id)
        WHERE revoked_at IS NULL
    DO NOTHING
    RETURNING id INTO v_assignment_id;

    IF v_assignment_id IS NULL THEN
        RAISE EXCEPTION 'This user already has this active financial role' USING ERRCODE = '23505';
    END IF;

    INSERT INTO public.church_financial_role_audit (
        church_id,
        assignment_id,
        role_id,
        target_user_id,
        actor_user_id,
        action,
        reason,
        metadata
    )
    VALUES (
        p_church_id,
        v_assignment_id,
        v_role_id,
        p_user_id,
        v_actor_id,
        'assigned',
        v_reason,
        pg_catalog.jsonb_build_object('role_code', pg_catalog.btrim(p_role_code))
    );

    RETURN v_assignment_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.revoke_church_financial_role(
    p_assignment_id UUID,
    p_reason TEXT
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id UUID := auth.uid();
    v_church_id UUID;
    v_locked_church_id UUID;
    v_user_id UUID;
    v_role_id UUID;
    v_role_code TEXT;
    v_reason TEXT := pg_catalog.btrim(COALESCE(p_reason, ''));
    v_active_finance_admins BIGINT;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
    END IF;

    IF p_assignment_id IS NULL THEN
        RAISE EXCEPTION 'Assignment is required' USING ERRCODE = '22023';
    END IF;

    IF pg_catalog.length(v_reason) NOT BETWEEN 10 AND 500 THEN
        RAISE EXCEPTION 'Reason must contain between 10 and 500 characters' USING ERRCODE = '22023';
    END IF;

    -- Read church_id without locking the assignment row, then take the same
    -- per-church advisory lock used by assignment operations.
    SELECT ur.church_id
      INTO v_church_id
      FROM public.church_financial_user_roles AS ur
     WHERE ur.id = p_assignment_id;

    IF v_church_id IS NULL THEN
        RAISE EXCEPTION 'Financial role assignment not found' USING ERRCODE = 'P0002';
    END IF;

    PERFORM pg_catalog.pg_advisory_xact_lock(
        pg_catalog.hashtextextended(v_church_id::TEXT, 0)
    );

    -- Lock actor membership before locking the assignment row. This matches
    -- the profile-trigger ordering and avoids role/profile update deadlocks.
    PERFORM 1
      FROM public.profiles AS actor_profile
      JOIN public.branch_memberships AS actor_membership
        ON actor_membership.user_id = actor_profile.id
       AND actor_membership.church_id = v_church_id
      JOIN public.churches AS actor_church
        ON actor_church.id = v_church_id
     WHERE actor_profile.id = v_actor_id
       AND actor_profile.status = 'active'
       AND COALESCE(actor_profile.is_blocked, false) IS FALSE
       AND actor_membership.membership_status = 'active'
       AND actor_membership.profile_status_snapshot = 'active'
       AND actor_membership.profile_is_blocked_snapshot IS FALSE
       AND actor_church.status = 'approved'
     FOR UPDATE OF actor_profile, actor_membership, actor_church;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'The acting user must be active, unblocked, and belong to this approved church' USING ERRCODE = '42501';
    END IF;

    SELECT
        ur.church_id,
        ur.user_id,
        ur.role_id,
        r.role_code
    INTO
        v_locked_church_id,
        v_user_id,
        v_role_id,
        v_role_code
    FROM public.church_financial_user_roles AS ur
    JOIN public.church_financial_roles AS r
      ON r.id = ur.role_id
    WHERE ur.id = p_assignment_id
      AND ur.revoked_at IS NULL
    FOR UPDATE OF ur;

    IF NOT FOUND OR v_locked_church_id IS NULL THEN
        RAISE EXCEPTION 'Active financial role assignment not found' USING ERRCODE = 'P0002';
    END IF;

    IF v_locked_church_id <> v_church_id THEN
        RAISE EXCEPTION 'Financial role assignment church changed during revocation' USING ERRCODE = '40001';
    END IF;

    IF NOT public.can_manage_church_financial_roles(v_church_id) THEN
        RAISE EXCEPTION 'You are not authorized to revoke financial roles for this branch' USING ERRCODE = '42501';
    END IF;

    -- Keep at least one effective Finance Administrator. If the church's
    -- only administrator becomes ineligible, profile/church triggers revoke
    -- the stale assignment and the church_admin bootstrap path can recover.
    IF v_role_code = 'finance_administrator' THEN
        SELECT pg_catalog.count(*)
          INTO v_active_finance_admins
          FROM public.church_financial_user_roles AS ur
          JOIN public.church_financial_roles AS r
            ON r.id = ur.role_id
          JOIN public.profiles AS p
            ON p.id = ur.user_id
          JOIN public.branch_memberships AS bm
            ON bm.user_id = p.id
           AND bm.church_id = ur.church_id
          JOIN public.churches AS c
            ON c.id = ur.church_id
         WHERE ur.church_id = v_church_id
           AND ur.revoked_at IS NULL
           AND r.role_code = 'finance_administrator'
           AND r.is_active IS TRUE
           AND p.status = 'active'
           AND p.is_blocked IS FALSE
           AND bm.membership_status = 'active'
           AND bm.profile_status_snapshot = 'active'
           AND bm.profile_is_blocked_snapshot IS FALSE
           AND c.status = 'approved';

        IF v_active_finance_admins <= 1 THEN
            RAISE EXCEPTION 'Cannot revoke the last active Finance Administrator. Assign a replacement first.' USING ERRCODE = '23514';
        END IF;
    END IF;

    UPDATE public.church_financial_user_roles
       SET revoked_at = pg_catalog.clock_timestamp(),
           revoked_by = v_actor_id,
           revocation_reason = v_reason
     WHERE id = p_assignment_id
       AND revoked_at IS NULL;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Financial role assignment was already revoked' USING ERRCODE = '40001';
    END IF;

    INSERT INTO public.church_financial_role_audit (
        church_id,
        assignment_id,
        role_id,
        target_user_id,
        actor_user_id,
        action,
        reason,
        metadata
    )
    VALUES (
        v_church_id,
        p_assignment_id,
        v_role_id,
        v_user_id,
        v_actor_id,
        'revoked',
        v_reason,
        pg_catalog.jsonb_build_object('role_code', v_role_code)
    );

    RETURN p_assignment_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_church_financial_role_management_data(
    p_church_id UUID
)
RETURNS TABLE (
    profile_id UUID,
    full_name TEXT,
    profile_role TEXT,
    assignment_id UUID,
    financial_role_code TEXT,
    financial_role_name TEXT,
    financial_role_description TEXT,
    granted_by UUID,
    granted_at TIMESTAMPTZ,
    grant_reason TEXT
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF p_church_id IS NULL OR NOT public.can_manage_church_financial_roles(p_church_id) THEN
        RAISE EXCEPTION 'Only an active Branch Admin of this approved branch may view its financial role roster.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT p.id, p.full_name::text, p.role::text,
           ur.id, r.role_code, r.display_name, r.description,
           ur.granted_by, ur.granted_at, ur.grant_reason
      FROM public.branch_memberships AS bm
      JOIN public.profiles AS p ON p.id = bm.user_id
      JOIN public.churches AS c ON c.id = bm.church_id
      LEFT JOIN public.church_financial_user_roles AS ur
        ON ur.church_id = bm.church_id AND ur.user_id = bm.user_id AND ur.revoked_at IS NULL
      LEFT JOIN public.church_financial_roles AS r
        ON r.id = ur.role_id AND r.is_active IS TRUE
     WHERE bm.church_id = p_church_id
       AND bm.membership_status = 'active'
       AND bm.profile_status_snapshot = 'active'
       AND bm.profile_is_blocked_snapshot IS FALSE
       AND p.status = 'active'
       AND COALESCE(p.is_blocked,false) IS FALSE
       AND c.status = 'approved'
     ORDER BY p.full_name NULLS LAST, r.display_name NULLS LAST;
END;
$function$;

ALTER FUNCTION private.m2_finance_branch_member_is_active(uuid,uuid) OWNER TO postgres;
ALTER FUNCTION private.m2_finance_user_has_branch_role(uuid,uuid,text) OWNER TO postgres;
ALTER FUNCTION private.m2_revoke_financial_roles(uuid,uuid,uuid,text,jsonb) OWNER TO postgres;
ALTER FUNCTION private.m2_revoke_finance_roles_after_branch_membership_change() OWNER TO postgres;
ALTER FUNCTION public.accounting_revoke_financial_roles_on_eligibility_change() OWNER TO postgres;

REVOKE ALL ON FUNCTION private.m2_finance_branch_member_is_active(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION private.m2_finance_user_has_branch_role(uuid,uuid,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION private.m2_revoke_financial_roles(uuid,uuid,uuid,text,jsonb) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION private.m2_revoke_finance_roles_after_branch_membership_change() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.accounting_revoke_financial_roles_on_eligibility_change() FROM PUBLIC,anon,authenticated,service_role;

REVOKE ALL ON FUNCTION public.has_church_financial_permission(uuid,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.can_manage_church_financial_roles(uuid) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.assign_church_financial_role(uuid,uuid,text,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.revoke_church_financial_role(uuid,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.get_church_financial_role_management_data(uuid) FROM PUBLIC,anon,authenticated,service_role;

GRANT EXECUTE ON FUNCTION public.has_church_financial_permission(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.can_manage_church_financial_roles(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.assign_church_financial_role(uuid,uuid,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.revoke_church_financial_role(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_church_financial_role_management_data(uuid) TO authenticated;

DO $initial_cleanup$
DECLARE
    v_scope record;
BEGIN
    FOR v_scope IN
        SELECT DISTINCT ur.user_id, ur.church_id
          FROM public.church_financial_user_roles AS ur
         WHERE ur.user_id IS NOT NULL
           AND ur.revoked_at IS NULL
           AND NOT private.m2_finance_branch_member_is_active(ur.user_id,ur.church_id)
    LOOP
        PERFORM private.m2_revoke_financial_roles(
            v_scope.user_id,v_scope.church_id,NULL,
            'Automatically revoked because branch membership is no longer eligible.',
            pg_catalog.jsonb_build_object('source_trigger','m2_4e_initial_branch_scope_cleanup','church_id',v_scope.church_id,'user_id',v_scope.user_id)
        );
    END LOOP;
END;
$initial_cleanup$;

COMMENT ON FUNCTION public.has_church_financial_permission(uuid,text) IS
    'Finance permissions require active membership and an active Finance role in the exact approved branch; profiles.church_id is not an authorization gate.';
COMMENT ON FUNCTION public.can_manage_church_financial_roles(uuid) IS
    'Only an active Branch Admin assignment in the exact approved branch may manage Finance roles.';
COMMENT ON FUNCTION public.accounting_revoke_financial_roles_on_eligibility_change() IS
    'Global block/deactivation revokes every Finance assignment; church suspension revokes assignments in that church. Primary-branch changes revoke only the old branch through branch membership lifecycle.';
COMMENT ON FUNCTION private.m2_revoke_finance_roles_after_branch_membership_change() IS
    'An inactive or deleted branch membership revokes Finance roles only for that same user and branch.';

COMMIT;
