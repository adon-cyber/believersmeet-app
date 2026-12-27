-- Restore the scoped feed-access helper required by the prayer-request RLS migration.
-- The private subscription-entitlement helper is installed later in the canonical
-- migration chain. This SQL-language body resolves it when invoked after full replay.

CREATE OR REPLACE FUNCTION public.can_access_feed_church(
    p_church_id text
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.profiles AS p
        INNER JOIN public.churches AS c
            ON c.id = p.church_id
        WHERE p.id = (SELECT auth.uid())
          AND p.status = 'active'
          AND COALESCE(p.is_blocked, false) = false
          AND p.church_id IS NOT NULL
          AND p.church_id::text = p_church_id
          AND c.status = 'approved'
          AND private.church_has_subscription_entitlement(
              p.church_id,
              pg_catalog.statement_timestamp()
          )
    );
$function$;

ALTER FUNCTION public.can_access_feed_church(text) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.can_access_feed_church(text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_access_feed_church(text)
    TO authenticated;
