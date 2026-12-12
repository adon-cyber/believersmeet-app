-- Assign Small Group leaders and Group Admins from active church members.
-- Group Admins may review membership requests only for groups assigned to them.
-- Church Admins retain church-wide group management.

BEGIN;

ALTER TABLE public.groups
    ADD COLUMN IF NOT EXISTS leader_user_id uuid,
    ADD COLUMN IF NOT EXISTS group_admin_user_id uuid;

DO $constraints$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM pg_constraint
        WHERE conrelid = 'public.groups'::regclass
          AND conname = 'groups_leader_user_id_fkey'
    ) THEN
        ALTER TABLE public.groups
            ADD CONSTRAINT groups_leader_user_id_fkey
            FOREIGN KEY (leader_user_id)
            REFERENCES public.profiles(id)
            ON DELETE SET NULL;
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM pg_constraint
        WHERE conrelid = 'public.groups'::regclass
          AND conname = 'groups_group_admin_user_id_fkey'
    ) THEN
        ALTER TABLE public.groups
            ADD CONSTRAINT groups_group_admin_user_id_fkey
            FOREIGN KEY (group_admin_user_id)
            REFERENCES public.profiles(id)
            ON DELETE SET NULL;
    END IF;
END;
$constraints$;

CREATE INDEX IF NOT EXISTS groups_leader_user_id_idx
    ON public.groups (leader_user_id)
    WHERE leader_user_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS groups_group_admin_user_id_idx
    ON public.groups (group_admin_user_id)
    WHERE group_admin_user_id IS NOT NULL;

GRANT SELECT (leader_user_id, group_admin_user_id)
    ON public.groups TO authenticated;
GRANT UPDATE (leader_user_id, group_admin_user_id)
    ON public.groups TO authenticated;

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
           AND p.role = 'member'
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
              AND p.role = 'member'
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

REVOKE ALL ON FUNCTION private.validate_group_assignments()
FROM PUBLIC, anon, authenticated, service_role;

DROP TRIGGER IF EXISTS trg_validate_group_assignments
    ON public.groups;

CREATE TRIGGER trg_validate_group_assignments
BEFORE INSERT OR UPDATE OF church_id, leader_user_id, group_admin_user_id, leader_name
ON public.groups
FOR EACH ROW
EXECUTE FUNCTION private.validate_group_assignments();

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
              AND p.role = 'member'
              AND p.status = 'active'
              AND COALESCE(p.is_blocked, false) = false
       );
END;
$function$;

REVOKE ALL ON FUNCTION private.can_manage_group_membership(uuid)
FROM PUBLIC, anon, authenticated, service_role;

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
       AND p.role = 'member'
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) = false
     ORDER BY COALESCE(NULLIF(p.display_name, ''), p.full_name), p.id;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_church_group_members(uuid)
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_church_group_members(uuid)
TO authenticated;

CREATE OR REPLACE FUNCTION public.get_group_member_roster(p_group_id uuid)
RETURNS TABLE(user_id uuid, full_name text, display_name text, avatar_url text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL
       OR (
           NOT public.is_approved_group_member(p_group_id)
           AND NOT private.can_manage_group_membership(p_group_id)
       )
    THEN
        RAISE EXCEPTION 'You are not authorized to view this group roster'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT p.id, p.full_name, p.display_name, p.avatar_url
      FROM public.group_members AS gm
      INNER JOIN public.profiles AS p
        ON p.id = gm.user_id
     WHERE gm.group_id = p_group_id
       AND gm.status = 'approved'
     ORDER BY COALESCE(p.display_name, p.full_name);
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_pending_group_requests(p_group_id uuid)
RETURNS TABLE(
    user_id uuid,
    full_name text,
    display_name text,
    avatar_url text,
    requested_at timestamp with time zone
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL
       OR NOT private.can_manage_group_membership(p_group_id)
    THEN
        RAISE EXCEPTION 'You are not authorized to view pending requests for this group'
            USING ERRCODE = '42501';
    END IF;

    RETURN QUERY
    SELECT p.id, p.full_name, p.display_name, p.avatar_url, gm.created_at
      FROM public.group_members AS gm
      INNER JOIN public.profiles AS p
        ON p.id = gm.user_id
     WHERE gm.group_id = p_group_id
       AND gm.status = 'pending'
     ORDER BY gm.created_at ASC;
END;
$function$;

CREATE OR REPLACE FUNCTION public.review_group_membership(
    p_group_id uuid,
    p_user_id uuid,
    p_decision text
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Authentication required'
            USING ERRCODE = '42501';
    END IF;

    IF p_decision IS NULL OR p_decision NOT IN ('approved', 'rejected') THEN
        RAISE EXCEPTION 'Decision must be approved or rejected'
            USING ERRCODE = '22023';
    END IF;

    IF p_user_id IS NULL OR p_group_id IS NULL THEN
        RAISE EXCEPTION 'A group and member are required'
            USING ERRCODE = '22023';
    END IF;

    IF NOT private.can_manage_group_membership(p_group_id) THEN
        RAISE EXCEPTION 'You are not authorized to manage membership requests for this group'
            USING ERRCODE = '42501';
    END IF;

    UPDATE public.group_members AS gm
       SET status = p_decision
     WHERE gm.group_id = p_group_id
       AND gm.user_id = p_user_id
       AND gm.status = 'pending';

    RETURN FOUND;
END;
$function$;

REVOKE ALL ON FUNCTION public.get_group_member_roster(uuid)
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_group_member_roster(uuid)
TO authenticated;

REVOKE ALL ON FUNCTION public.get_pending_group_requests(uuid)
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_pending_group_requests(uuid)
TO authenticated;

REVOKE ALL ON FUNCTION public.review_group_membership(uuid, uuid, text)
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.review_group_membership(uuid, uuid, text)
TO authenticated;

COMMENT ON COLUMN public.groups.leader_user_id IS
    'Selected active member of the same church who leads this small group.';
COMMENT ON COLUMN public.groups.group_admin_user_id IS
    'Selected active member of the same church authorised to review membership requests for this group only.';

COMMIT;