-- Restore the privacy-aware event visibility predicate before the
-- individual-invitation access migration.
CREATE OR REPLACE FUNCTION public.can_view_event(
    p_event_id uuid
)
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
              )
              OR (
                  (SELECT auth.uid()) IS NOT NULL
                  AND EXISTS (
                      SELECT 1
                      FROM public.profiles AS viewer
                      JOIN public.church_directory AS viewer_church
                        ON viewer_church.id = viewer.church_id
                      WHERE viewer.id = (SELECT auth.uid())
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
                  (SELECT auth.uid()) IS NOT NULL
                  AND EXISTS (
                      SELECT 1
                      FROM public.profiles AS invited_viewer
                      JOIN public.event_invitations AS ei
                        ON ei.member_id = invited_viewer.id
                       AND ei.event_id = e.id
                       AND ei.status = 'invited'
                      WHERE invited_viewer.id = (SELECT auth.uid())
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
