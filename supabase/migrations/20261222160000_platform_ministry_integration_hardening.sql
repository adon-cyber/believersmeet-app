-- BelieversMeet platform/ministry integration consistency hardening.
-- Runs after 20261222140000_role_access_ministry_operations.sql and
-- 20261222150000_platform_ux_workflow_upgrade.sql.
-- Candidate only: do not apply to shared Staging or Production without approval.
BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';

DO $preflight$
BEGIN
    IF to_regprocedure('private.can_access_group_chat(uuid)') IS NULL
       OR to_regprocedure('public.can_access_group_chat(uuid)') IS NULL
       OR to_regclass('public.volunteer_roster') IS NULL
       OR to_regclass('public.volunteer_signups') IS NULL
       OR NOT EXISTS (
            SELECT 1
            FROM pg_catalog.pg_attribute
            WHERE attrelid = to_regclass('public.volunteer_roster')
              AND attname = 'is_archived'
              AND attnum > 0
              AND NOT attisdropped
       ) THEN
        RAISE EXCEPTION 'Platform/ministry integration preflight failed: apply the role-access and platform UX migrations first.';
    END IF;
END;
$preflight$;

-- Use one canonical authorization function for group messages and group assets.
CREATE OR REPLACE FUNCTION public.can_access_group_chat(p_group_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT private.can_access_group_chat(p_group_id);
$function$;

ALTER FUNCTION public.can_access_group_chat(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.can_access_group_chat(uuid)
FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_access_group_chat(uuid)
TO authenticated;

COMMENT ON FUNCTION public.can_access_group_chat(uuid) IS
'Delegates to private.can_access_group_chat so message, roster, voice and attachment access use the same church-scoped authorization decision.';

-- Preserve the archive flag after the later UX migration replaces the role
-- migration signup policy. Also reject manually archived future-dated slots.
DROP POLICY IF EXISTS volunteer_signups_own_insert
ON public.volunteer_signups;

CREATE POLICY volunteer_signups_own_insert
ON public.volunteer_signups
FOR INSERT
TO authenticated
WITH CHECK (
    user_id = (SELECT auth.uid())
    AND slot_id IS NOT NULL
    AND (
        user_email IS NULL
        OR user_email = COALESCE((SELECT auth.jwt()) ->> 'email', '')
    )
    AND EXISTS (
        SELECT 1
        FROM public.profiles AS profile
        WHERE profile.id = (SELECT auth.uid())
          AND profile.status = 'active'
          AND profile.is_blocked IS FALSE
    )
    AND EXISTS (
        SELECT 1
        FROM public.volunteer_roster AS roster
        WHERE roster.id = volunteer_signups.slot_id
          AND roster.is_active IS TRUE
          AND roster.is_archived IS FALSE
          AND roster.church_id IS NOT NULL
          AND public.is_approved_public_church(roster.church_id)
          AND (
              roster.event_date IS NULL
              OR roster.event_date >= (
                    pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala'
                 )::date
          )
    )
);

COMMIT;
