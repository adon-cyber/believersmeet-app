-- BelieversMeet: expose a minimal church member roster to the owning Church Admin.
-- This replaces the Dashboard's direct profiles SELECT, which is intentionally
-- limited to the caller's own profile by profiles_select_own.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Run this migration as postgres.';
    END IF;

    IF to_regclass('public.profiles') IS NULL
       OR to_regclass('public.churches') IS NULL
       OR to_regprocedure('auth.uid()') IS NULL
       OR to_regnamespace('private') IS NULL
       OR to_regclass('private.platform_admins') IS NULL THEN
        RAISE EXCEPTION
            'Church Dashboard roster preflight failed: required profiles, churches, Auth or private platform-admin allowlist is missing.';
    END IF;
END;
$preflight$;

CREATE OR REPLACE FUNCTION public.get_church_members_for_admin()
RETURNS TABLE (
    profile_id uuid,
    full_name text,
    role text
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_actor_role text;
    v_actor_church_id uuid;
    v_actor_status text;
    v_actor_is_blocked boolean;
    v_actor_church_status text;
BEGIN
    IF v_actor_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.'
            USING ERRCODE = '42501';
    END IF;

    SELECT
        p.role,
        p.church_id,
        p.status,
        p.is_blocked
    INTO
        v_actor_role,
        v_actor_church_id,
        v_actor_status,
        v_actor_is_blocked
    FROM public.profiles AS p
    WHERE p.id = v_actor_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Actor profile not found.'
            USING ERRCODE = '42501';
    END IF;

    IF v_actor_role IS DISTINCT FROM 'church_admin'
       OR v_actor_status IS DISTINCT FROM 'active'
       OR v_actor_is_blocked IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'An active, unblocked Church Admin account is required.'
            USING ERRCODE = '42501';
    END IF;

    SELECT c.status
      INTO v_actor_church_status
      FROM public.churches AS c
     WHERE c.id = v_actor_church_id;

    IF v_actor_church_id IS NULL
       OR v_actor_church_status IS DISTINCT FROM 'approved' THEN
        RAISE EXCEPTION 'An approved assigned church is required.'
            USING ERRCODE = '42501';
    END IF;

    -- Return only the fields required by the Dashboard roster. Never expose
    -- email, phone, address, verification, blocking or other profile metadata.
    RETURN QUERY
    SELECT
        p.id,
        COALESCE(
            NULLIF(pg_catalog.btrim(p.full_name), ''),
            'Church member'
        )::text,
        p.role::text
    FROM public.profiles AS p
    WHERE p.church_id = v_actor_church_id
      AND p.status = 'active'
      AND p.is_blocked IS FALSE
      AND p.role NOT IN ('super_admin', 'super-admin')
      AND NOT EXISTS (
          SELECT 1
            FROM private.platform_admins AS pa
           WHERE pa.user_id = p.id
      )
    ORDER BY p.full_name NULLS LAST, p.id;
END;
$function$;

ALTER FUNCTION public.get_church_members_for_admin() OWNER TO postgres;

REVOKE ALL ON FUNCTION public.get_church_members_for_admin()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_church_members_for_admin()
    TO authenticated;

COMMENT ON FUNCTION public.get_church_members_for_admin() IS
'Returns only profile ID, full name and role for active, unblocked members of the authenticated active Church Admin assigned to an approved church. Does not expose private profile columns.';

DO $postflight$
BEGIN
    IF NOT (
        SELECT p.prosecdef
           AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
           AND p.proconfig @> ARRAY['search_path=""']
        FROM pg_catalog.pg_proc AS p
        WHERE p.oid = 'public.get_church_members_for_admin()'::regprocedure
    ) THEN
        RAISE EXCEPTION
            'Church Dashboard roster postflight failed: function owner, SECURITY DEFINER or search_path is incorrect.';
    END IF;

    IF pg_catalog.has_function_privilege(
           'authenticated',
           'public.get_church_members_for_admin()',
           'EXECUTE'
       ) IS NOT TRUE
       OR pg_catalog.has_function_privilege(
           'anon',
           'public.get_church_members_for_admin()',
           'EXECUTE'
       ) IS TRUE
       OR pg_catalog.has_function_privilege(
           'service_role',
           'public.get_church_members_for_admin()',
           'EXECUTE'
       ) IS TRUE THEN
        RAISE EXCEPTION
            'Church Dashboard roster postflight failed: function execute grants are not restricted to authenticated.';
    END IF;
END;
$postflight$;

COMMIT;
