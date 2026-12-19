-- BelieversMeet — attendance group-scope hardening.
-- A Church Admin or Super Admin must not be able to attach a session to a
-- group from another church by supplying a mismatched group_id.
-- No attendance data is rewritten by this migration.

BEGIN;

CREATE OR REPLACE FUNCTION private.can_manage_attendance(
    p_church_id uuid,
    p_group_id uuid,
    p_session_type text
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_actor_church_id uuid;
    v_actor_role text;
    v_actor_status text;
    v_actor_blocked boolean;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RETURN false;
    END IF;

    -- Validate the type/group pairing and church ownership BEFORE any
    -- Church Admin or Super Admin shortcut is evaluated.
    IF p_session_type NOT IN ('church_service','small_group')
       OR (p_session_type='church_service' AND p_group_id IS NOT NULL)
       OR (p_session_type='small_group' AND p_group_id IS NULL) THEN
        RETURN false;
    END IF;

    IF p_group_id IS NOT NULL AND NOT EXISTS (
        SELECT 1
          FROM public.groups g
         WHERE g.id=p_group_id
           AND g.church_id=p_church_id
    ) THEN
        RETURN false;
    END IF;

    IF public.is_super_admin() THEN
        RETURN EXISTS (
            SELECT 1 FROM public.churches c
            WHERE c.id=p_church_id AND c.status='approved'
        );
    END IF;

    SELECT p.church_id,p.role,p.status,COALESCE(p.is_blocked,false)
      INTO v_actor_church_id,v_actor_role,v_actor_status,v_actor_blocked
      FROM public.profiles p
     WHERE p.id=v_actor_id;

    IF NOT FOUND
       OR v_actor_church_id IS DISTINCT FROM p_church_id
       OR v_actor_status IS DISTINCT FROM 'active'
       OR v_actor_blocked IS TRUE
       OR NOT EXISTS (
            SELECT 1 FROM public.churches c
            WHERE c.id=p_church_id AND c.status='approved'
       )
       OR NOT private.church_has_subscription_entitlement(
            p_church_id,pg_catalog.statement_timestamp()
       ) THEN
        RETURN false;
    END IF;

    IF public.can_manage_church_content(p_church_id) THEN
        RETURN true;
    END IF;

    IF p_group_id IS NULL
       AND p_session_type='church_service'
       AND v_actor_role='pastor' THEN
        RETURN true;
    END IF;

    IF p_group_id IS NOT NULL AND p_session_type='small_group' THEN
        RETURN EXISTS (
            SELECT 1
              FROM public.groups g
             WHERE g.id=p_group_id
               AND g.church_id=p_church_id
               AND (
                    g.leader_user_id=v_actor_id
                    OR g.group_admin_user_id=v_actor_id
                    OR g.created_by=v_actor_id
               )
        );
    END IF;

    RETURN false;
END;
$function$;

CREATE OR REPLACE FUNCTION private.attendance_profile_in_session(
    p_session_id uuid,
    p_profile_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_session private.church_attendance_sessions%ROWTYPE;
BEGIN
    IF p_session_id IS NULL OR p_profile_id IS NULL THEN
        RETURN false;
    END IF;

    SELECT s.* INTO v_session
      FROM private.church_attendance_sessions s
     WHERE s.id=p_session_id;

    IF NOT FOUND THEN
        RETURN false;
    END IF;

    IF v_session.group_id IS NULL THEN
        RETURN v_session.session_type='church_service'
        AND EXISTS (
            SELECT 1 FROM public.profiles p
            WHERE p.id=p_profile_id
              AND p.church_id=v_session.church_id
              AND p.status='active'
              AND COALESCE(p.is_blocked,false)=false
        );
    END IF;

    -- Also validate existing session rows. A stale or cross-church group
    -- reference must never make a member eligible for attendance.
    IF v_session.session_type IS DISTINCT FROM 'small_group'
       OR NOT EXISTS (
            SELECT 1 FROM public.groups g
             WHERE g.id=v_session.group_id
               AND g.church_id=v_session.church_id
       ) THEN
        RETURN false;
    END IF;

    RETURN EXISTS (
        SELECT 1
          FROM public.profiles p
         WHERE p.id=p_profile_id
           AND p.church_id=v_session.church_id
           AND p.status='active'
           AND COALESCE(p.is_blocked,false)=false
           AND (
               EXISTS (
                   SELECT 1 FROM public.group_members gm
                   WHERE gm.group_id=v_session.group_id
                     AND gm.user_id=p.id
                     AND gm.status='approved'
               )
               OR EXISTS (
                   SELECT 1 FROM public.groups g
                   WHERE g.id=v_session.group_id
                     AND g.church_id=v_session.church_id
                     AND p.id IN (g.created_by,g.leader_user_id,g.group_admin_user_id)
               )
           )
    );
END;
$function$;

ALTER FUNCTION private.can_manage_attendance(uuid,uuid,text) OWNER TO postgres;
ALTER FUNCTION private.attendance_profile_in_session(uuid,uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION private.can_manage_attendance(uuid,uuid,text)
    FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION private.attendance_profile_in_session(uuid,uuid)
    FROM PUBLIC,anon,authenticated,service_role;

COMMENT ON FUNCTION private.can_manage_attendance(uuid,uuid,text) IS
    'Authorizes attendance managers only after verifying that any selected group belongs to the same church as the session.';
COMMENT ON FUNCTION private.attendance_profile_in_session(uuid,uuid) IS
    'Checks active member eligibility and validates the session group belongs to the session church.';

COMMIT;

;
