-- Keep the public church activity feed aligned with the event visibility contract.
-- Public church profiles may show upcoming church-owned/hosted activities, but
-- must not disclose targeted church/member invitations as "Open to All".

BEGIN;

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Run this migration as postgres.';
    END IF;

    IF to_regclass('public.events') IS NULL
       OR to_regclass('public.church_directory') IS NULL
       OR to_regclass('public.event_invitations') IS NULL THEN
        RAISE EXCEPTION 'Public church event feed prerequisites are missing.';
    END IF;

    IF to_regprocedure('public.get_public_church_events(uuid,integer)') IS NULL THEN
        RAISE EXCEPTION 'Expected public.get_public_church_events(uuid,integer) to exist before hardening.';
    END IF;
END;
$preflight$;

CREATE OR REPLACE FUNCTION public.get_public_church_events(
    p_church_id uuid,
    p_limit integer DEFAULT 6
)
RETURNS TABLE (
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
      -- Show activities belonging to, or hosted by, this public church.
      -- A merely invited church must not turn a targeted event into a public card.
      AND (
          e.church_id = p_church_id
          OR e.host_church_id = p_church_id
      )
      -- The Events page treats an event as active through the end of its UTC
      -- calendar date. Use that same boundary so a church page does not surface
      -- already-ended events or let old events consume the six-card limit.
      AND (
          e.event_date AT TIME ZONE 'UTC'
      )::date >= (
          pg_catalog.statement_timestamp() AT TIME ZONE 'UTC'
      )::date
      -- The public church page labels these cards "Open to All". Exclude events
      -- targeted to other churches or specific members.
      AND COALESCE(pg_catalog.cardinality(e.invited_church_ids), 0) = 0
      AND NOT EXISTS (
          SELECT 1
            FROM public.event_invitations AS ei
           WHERE ei.event_id = e.id
             AND ei.status = 'invited'
      )
    ORDER BY e.event_date ASC, e.id ASC
    LIMIT GREATEST(1, LEAST(COALESCE(p_limit, 6), 12));
$function$;

ALTER FUNCTION public.get_public_church_events(uuid,integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_public_church_events(uuid,integer)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_public_church_events(uuid,integer)
    TO anon, authenticated;

COMMENT ON FUNCTION public.get_public_church_events(uuid,integer) IS
'Returns only upcoming/current-date activities owned or hosted by an approved public church. Excludes church-targeted and individual-member invitations because the public profile labels returned activities Open to All.';

DO $postflight$
BEGIN
    IF NOT (
        SELECT p.prosecdef
           AND pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
           AND p.proconfig @> ARRAY['search_path=""']
        FROM pg_catalog.pg_proc AS p
        WHERE p.oid = 'public.get_public_church_events(uuid,integer)'::regprocedure
    ) THEN
        RAISE EXCEPTION 'Public church event feed security-definer owner/search_path postflight failed.';
    END IF;

    IF pg_catalog.has_function_privilege('anon', 'public.get_public_church_events(uuid,integer)', 'EXECUTE') IS NOT TRUE
       OR pg_catalog.has_function_privilege('authenticated', 'public.get_public_church_events(uuid,integer)', 'EXECUTE') IS NOT TRUE
       OR pg_catalog.has_function_privilege('service_role', 'public.get_public_church_events(uuid,integer)', 'EXECUTE') IS TRUE THEN
        RAISE EXCEPTION 'Public church event feed grants do not match the intended public-read boundary.';
    END IF;
END;
$postflight$;

COMMIT;
