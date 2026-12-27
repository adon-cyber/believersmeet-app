-- Restore the document-management authorization helper before the publish RPC migration.
-- The canonical V4 replay uses the private subscription-entitlement helper
-- restored later by 20261216185000_restore_subscription_entitlement_helpers.sql.
-- Keep this SQL-language body aligned with that helper; the retired public
-- has_valid_church_subscription(uuid) function is not part of the replay.

CREATE OR REPLACE FUNCTION public.can_manage_important_documents(
    p_church_id uuid
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT
        p_church_id IS NOT NULL
        AND (SELECT auth.uid()) IS NOT NULL
        AND EXISTS (
            SELECT 1
            FROM public.profiles AS p
            JOIN public.churches AS c
              ON c.id = p.church_id
            WHERE p.id = (SELECT auth.uid())
              AND p.church_id = p_church_id
              AND p.role = 'church_admin'
              AND p.status = 'active'
              AND p.is_blocked IS FALSE
              AND c.status = 'approved'
              AND private.church_has_subscription_entitlement(
                  c.id,
                  pg_catalog.statement_timestamp()
              )
        );
$function$;

ALTER FUNCTION public.can_manage_important_documents(uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.can_manage_important_documents(uuid)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.can_manage_important_documents(uuid)
    TO authenticated;
