-- Include all active church-linked roles when assigning group leaders/Admins.
-- BelieversMeet represents Pastors, Deacons and Finance users as church profiles
-- with their own roles, not necessarily profiles.role = 'member'.

CREATE OR REPLACE FUNCTION private.validate_group_assignments()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_leader_name text;
BEGIN
    IF NEW.leader_user_id IS NULL THEN
        IF NULLIF(pg_catalog.btrim(COALESCE(NEW.leader_name, '')), '') IS NOT NULL THEN
            RAISE EXCEPTION 'Choose the group leader from the active members of this church.'
                USING ERRCODE = '23514';
        END IF;
        NEW.leader_name := NULL;
    ELSE
        SELECT COALESCE(
                   NULLIF(pg_catalog.btrim(p.display_name), ''),
                   NULLIF(pg_catalog.btrim(p.full_name), '')
               )
          INTO v_leader_name
          FROM public.profiles AS p
         WHERE p.id = NEW.leader_user_id
           AND p.church_id = NEW.church_id
           AND p.role IS DISTINCT FROM 'super_admin'
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) = false;

        IF NOT FOUND OR v_leader_name IS NULL THEN
            RAISE EXCEPTION 'The group leader must be an active member of the same church.'
                USING ERRCODE = '23514';
        END IF;

        NEW.leader_name := v_leader_name;
    END IF;

    IF NEW.group_admin_user_id IS NOT NULL
       AND NOT EXISTS (
           SELECT 1
             FROM public.profiles AS p
            WHERE p.id = NEW.group_admin_user_id
              AND p.church_id = NEW.church_id
              AND p.role IS DISTINCT FROM 'super_admin'
              AND p.status = 'active'
              AND COALESCE(p.is_blocked, false) = false
       )
    THEN
        RAISE EXCEPTION 'The Group Admin must be an active member of the same church.'
            USING ERRCODE = '23514';
    END IF;

    RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.can_manage_group_membership(p_group_id uuid)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
    v_group_admin_id uuid;
BEGIN
    IF v_actor_id IS NULL OR p_group_id IS NULL THEN
        RETURN false;
    END IF;

    SELECT g.church_id, g.group_admin_user_id
      INTO v_church_id, v_group_admin_id
      FROM public.groups AS g
     WHERE g.id = p_group_id;

    IF NOT FOUND THEN
        RETURN false;
    END IF;

    IF public.can_manage_church_content(v_church_id) THEN
        RETURN true;
    END IF;

    RETURN v_group_admin_id = v_actor_id
       AND EXISTS (
           SELECT 1
             FROM public.profiles AS p
            WHERE p.id = v_actor_id
              AND p.church_id = v_church_id
              AND p.role IS DISTINCT FROM 'super_admin'
              AND p.status = 'active'
              AND COALESCE(p.is_blocked, false) = false
       );
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_church_group_members(p_church_id uuid)
RETURNS TABLE(user_id uuid, full_name text, display_name text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL
       OR NOT public.can_manage_church_content(p_church_id)
    THEN
        RAISE EXCEPTION 'Only an authorised Church Admin can select group leaders and Group Admins.'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT p.id, p.full_name, p.display_name
      FROM public.profiles AS p
     WHERE p.church_id = p_church_id
       AND p.role IS DISTINCT FROM 'super_admin'
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) = false
     ORDER BY COALESCE(NULLIF(p.display_name, ''), p.full_name), p.id;
END;
$function$;

COMMENT ON FUNCTION private.can_manage_group_membership(uuid)
IS 'True for the active assigned Group Admin of this group or a Church Admin with church-wide group management permission.';
