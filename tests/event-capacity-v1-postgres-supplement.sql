-- Test-only visibility helper for Event Capacity V1 disposable PostgreSQL 17 contract.
-- Never use this fixture on Staging or Production.

CREATE OR REPLACE FUNCTION public.can_view_event(p_event_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT auth.uid() IS NOT NULL
       AND EXISTS (
            SELECT 1
              FROM public.events AS event_row
              JOIN public.profiles AS actor
                ON actor.id = auth.uid()
               AND actor.status = 'active'
               AND COALESCE(actor.is_blocked,false) IS FALSE
             WHERE event_row.id = p_event_id
               AND (
                    event_row.church_id = actor.church_id
                    OR public.is_super_admin()
               )
       );
$function$;
