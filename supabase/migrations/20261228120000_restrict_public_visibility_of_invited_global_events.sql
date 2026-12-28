-- Prevent an unowned event from becoming anonymous-public after it is targeted.
-- Preserve public unowned events only while they have no church-wide or individual
-- active invitations. Existing invitees and invited churches keep their access.
-- This function-only repair does not modify event or invitation rows.

BEGIN;

DO $preflight$
BEGIN
    IF to_regclass('public.events') IS NULL
       OR to_regclass('public.event_invitations') IS NULL
       OR to_regclass('public.profiles') IS NULL
       OR to_regclass('public.church_directory') IS NULL
       OR to_regprocedure('public.is_super_admin()') IS NULL THEN
        RAISE EXCEPTION 'Event visibility repair prerequisites are missing.';
    END IF;
END;
$preflight$;

CREATE OR REPLACE FUNCTION public.can_view_event(p_event_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.events AS e
        WHERE e.id = p_event_id
          AND (
              public.is_super_admin()

              OR (
                  e.church_id IS NULL
                  AND e.host_church_id IS NULL
                  AND COALESCE(pg_catalog.cardinality(e.invited_church_ids), 0) = 0
                  -- Any recorded individual invitation keeps this global event
                  -- private, even after the invitation status changes.
                  AND NOT EXISTS (
                      SELECT 1
                      FROM public.event_invitations AS public_invitation
                      WHERE public_invitation.event_id = e.id
                  )
              )

              OR (
                  auth.uid() IS NOT NULL
                  AND EXISTS (
                      SELECT 1
                      FROM public.profiles AS viewer
                      JOIN public.church_directory AS viewer_church
                        ON viewer_church.id = viewer.church_id
                      WHERE viewer.id = auth.uid()
                        AND viewer.status = 'active'
                        AND COALESCE(viewer.is_blocked, false) = false
                        AND (
                            e.church_id = viewer.church_id
                            OR e.host_church_id = viewer.church_id
                            OR e.invited_church_ids @> ARRAY[viewer.church_id]
                        )
                  )
              )

              OR (
                  auth.uid() IS NOT NULL
                  AND EXISTS (
                      SELECT 1
                      FROM public.profiles AS invited_viewer
                      JOIN public.event_invitations AS individual_invitation
                        ON individual_invitation.member_id = invited_viewer.id
                       AND individual_invitation.event_id = e.id
                       AND individual_invitation.status = 'invited'
                      WHERE invited_viewer.id = auth.uid()
                        AND invited_viewer.status = 'active'
                        AND COALESCE(invited_viewer.is_blocked, false) = false
                  )
              )
          )
    );
$function$;

ALTER FUNCTION public.can_view_event(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.can_view_event(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_view_event(uuid)
    TO anon, authenticated;

COMMIT;
