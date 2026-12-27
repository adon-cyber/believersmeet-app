-- Restore the scoped feed-access helper required by the prayer-request RLS migration.
-- The private subscription-entitlement function is installed later in the
-- canonical migration chain. A parameterized dynamic call defers resolution
-- until this helper is invoked after the complete migration replay.

CREATE OR REPLACE FUNCTION public.can_access_feed_church(
    p_church_id text
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_church_id uuid;
    v_has_entitlement boolean;
    v_as_of timestamptz := pg_catalog.statement_timestamp();
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RETURN false;
    END IF;

    SELECT p.church_id
      INTO v_church_id
      FROM public.profiles AS p
      JOIN public.churches AS c
        ON c.id = p.church_id
     WHERE p.id = v_actor_id
       AND p.status = 'active'
       AND COALESCE(p.is_blocked, false) = false
       AND p.church_id IS NOT NULL
       AND p.church_id::text = p_church_id
       AND c.status = 'approved';

    IF NOT FOUND THEN
        RETURN false;
    END IF;

    EXECUTE 'SELECT private.church_has_subscription_entitlement($1, $2)'
       INTO v_has_entitlement
       USING v_church_id, v_as_of;

    RETURN COALESCE(v_has_entitlement, false);
END;
$function$;

ALTER FUNCTION public.can_access_feed_church(text) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.can_access_feed_church(text)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_access_feed_church(text)
    TO authenticated;
