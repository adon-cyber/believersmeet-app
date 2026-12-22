-- Restore the event ownership/management predicate before the secure
-- event creation and invitation RPC migrations.
CREATE OR REPLACE FUNCTION public.can_manage_event(
    p_event_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        public.is_super_admin()
        OR EXISTS (
            SELECT 1
            FROM public.events AS e
            JOIN public.profiles AS actor
              ON actor.id = (SELECT auth.uid())
            WHERE e.id = p_event_id
              AND actor.role IN ('admin', 'church_admin')
              AND actor.status = 'active'
              AND COALESCE(actor.is_blocked, false) = false
              AND actor.church_id IS NOT NULL
              AND (
                  (
                      actor.role = 'admin'
                      AND actor.is_approved IS TRUE
                  )
                  OR
                  (
                      actor.role = 'church_admin'
                      AND public.can_manage_church_content(actor.church_id)
                  )
              )
              AND (
                  e.church_id = actor.church_id
                  OR e.host_church_id = actor.church_id
              )
        );
$function$;

ALTER FUNCTION public.can_manage_event(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.can_manage_event(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_manage_event(uuid)
    TO authenticated;
