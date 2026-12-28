-- Keep targeted global events and individually invited church events out of
-- anonymous/public event listings, even after an invitation status changes.
-- Exact active invitees, invited churches and owning-church members keep their
-- existing authorized access paths. No event or invitation rows are modified.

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

-- Keep the direct anonymous table policy aligned with the helper. The
-- anon table SELECT grant is currently absent, but a future grant must not
-- reactivate the old ownership-only rule.
DROP POLICY IF EXISTS events_anon_read_general ON public.events;
CREATE POLICY events_anon_read_general
    ON public.events
    FOR SELECT
    TO anon
    USING (public.can_view_event(id));


-- The public church page labels these cards "Open to All". Invitation history
-- keeps a church-owned event out of that public list even after an invitee
-- accepts or declines; invitation state must not silently broaden visibility.
CREATE OR REPLACE FUNCTION public.get_public_church_events(
    p_church_id uuid,
    p_limit integer DEFAULT 6
)
RETURNS TABLE(
    id uuid,
    title text,
    description text,
    event_date timestamp with time zone,
    location text,
    bible_link text,
    category text,
    image_url text,
    church_id uuid,
    host_church_id uuid,
    coupon_color text
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        e.id,
        e.title,
        e.description,
        e.event_date,
        e.location,
        e.bible_link,
        e.category,
        e.image_url,
        e.church_id,
        e.host_church_id,
        e.coupon_color
    FROM public.events AS e
    WHERE p_church_id IS NOT NULL
      AND EXISTS (
          SELECT 1
            FROM public.church_directory AS cd
           WHERE cd.id = p_church_id
      )
      AND (
          e.church_id = p_church_id
          OR e.host_church_id = p_church_id
      )
      AND (
          e.event_date AT TIME ZONE 'UTC'
      )::date >= (
          pg_catalog.statement_timestamp() AT TIME ZONE 'UTC'
      )::date
      AND COALESCE(pg_catalog.cardinality(e.invited_church_ids), 0) = 0
      AND NOT EXISTS (
          SELECT 1
            FROM public.event_invitations AS individual_invitation
           WHERE individual_invitation.event_id = e.id
      )
    ORDER BY e.event_date ASC, e.id ASC
    LIMIT GREATEST(1, LEAST(COALESCE(p_limit, 6), 12));
$function$;

ALTER FUNCTION public.get_public_church_events(uuid, integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_public_church_events(uuid, integer)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_public_church_events(uuid, integer)
    TO anon, authenticated;

COMMIT;
