-- Restore the document-management authorization helper before the publish RPC migration.
-- The canonical V4 replay restores the private subscription-entitlement helper
-- later. A parameterized dynamic call defers resolution until the full replay
-- has installed that helper; the retired public helper is not available.

CREATE OR REPLACE FUNCTION public.can_manage_important_documents(
    p_church_id uuid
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
    IF p_church_id IS NULL OR v_actor_id IS NULL THEN
        RETURN false;
    END IF;

    SELECT p.church_id
      INTO v_church_id
      FROM public.profiles AS p
      JOIN public.churches AS c
        ON c.id = p.church_id
     WHERE p.id = v_actor_id
       AND p.church_id = p_church_id
       AND p.role = 'church_admin'
       AND p.status = 'active'
       AND p.is_blocked IS FALSE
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

ALTER FUNCTION public.can_manage_important_documents(uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.can_manage_important_documents(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_manage_important_documents(uuid)
    TO authenticated;
