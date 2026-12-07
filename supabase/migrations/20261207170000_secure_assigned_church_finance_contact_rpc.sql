-- Resolve a member's own church finance contact through the assigned financial-role model.
-- The function returns only one authorised contact and accepts no caller-supplied church or user ID.

BEGIN;

CREATE OR REPLACE FUNCTION public.get_assigned_church_finance_contact()
RETURNS TABLE (
    id UUID,
    full_name TEXT
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    WITH actor AS (
        SELECT p.id, p.church_id
          FROM public.profiles AS p
          INNER JOIN public.churches AS c
            ON c.id = p.church_id
         WHERE p.id = auth.uid()
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) = false
           AND c.status = 'approved'
    ),
    candidates AS (
        SELECT
            contact.id,
            contact.full_name,
            CASE r.role_code
                WHEN 'finance_administrator' THEN 1
                WHEN 'treasurer' THEN 2
                WHEN 'accountant' THEN 3
                ELSE 99
            END AS contact_priority,
            ur.granted_at
          FROM actor
          INNER JOIN public.church_financial_user_roles AS ur
            ON ur.church_id = actor.church_id
           AND ur.revoked_at IS NULL
          INNER JOIN public.church_financial_roles AS r
            ON r.id = ur.role_id
           AND r.is_active IS TRUE
          INNER JOIN public.profiles AS contact
            ON contact.id = ur.user_id
           AND contact.church_id = actor.church_id
         WHERE r.role_code IN ('finance_administrator', 'treasurer', 'accountant')
           AND contact.role IN ('finance', 'church_admin')
           AND contact.status = 'active'
           AND COALESCE(contact.is_blocked, false) = false
           AND public.can_access_direct_message(actor.id, contact.id)
    )
    SELECT candidates.id, candidates.full_name
      FROM candidates
     ORDER BY candidates.contact_priority, candidates.granted_at, candidates.id
     LIMIT 1;
$function$;

CREATE OR REPLACE FUNCTION public.get_event_ticket_finance_contact(
    p_merchant_reference TEXT
)
RETURNS TABLE (
    id UUID,
    full_name TEXT
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
    WITH actor AS (
        SELECT p.id, p.church_id, o.church_id AS order_church_id
          FROM public.profiles AS p
          INNER JOIN public.event_ticket_orders AS o
            ON o.buyer_user_id = p.id
         WHERE p.id = auth.uid()
           AND o.merchant_reference = NULLIF(pg_catalog.btrim(p_merchant_reference), '')
           AND o.merchant_reference ~* '^BM-TICKET-[0-9a-f-]{36}

           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) = false
           AND p.church_id = o.church_id
           AND EXISTS (
               SELECT 1
                 FROM public.churches AS buyer_church
                WHERE buyer_church.id = p.church_id
                  AND buyer_church.status = 'approved'
           )
    ),
    candidates AS (
        SELECT
            contact.id,
            contact.full_name,
            CASE r.role_code
                WHEN 'finance_administrator' THEN 1
                WHEN 'treasurer' THEN 2
                WHEN 'accountant' THEN 3
                ELSE 99
            END AS contact_priority,
            ur.granted_at
          FROM actor
          INNER JOIN public.church_financial_user_roles AS ur
            ON ur.church_id = actor.order_church_id
           AND ur.revoked_at IS NULL
          INNER JOIN public.church_financial_roles AS r
            ON r.id = ur.role_id
           AND r.is_active IS TRUE
          INNER JOIN public.profiles AS contact
            ON contact.id = ur.user_id
           AND contact.church_id = actor.order_church_id
          INNER JOIN public.churches AS contact_church
            ON contact_church.id = contact.church_id
           AND contact_church.status = 'approved'
         WHERE r.role_code IN ('finance_administrator', 'treasurer', 'accountant')
           AND contact.role IN ('finance', 'church_admin')
           AND contact.status = 'active'
           AND COALESCE(contact.is_blocked, false) = false
           AND public.can_access_direct_message(actor.id, contact.id)
    )
    SELECT candidates.id, candidates.full_name
      FROM candidates
     ORDER BY candidates.contact_priority, candidates.granted_at, candidates.id
     LIMIT 1;
$function$;

REVOKE ALL ON FUNCTION public.get_assigned_church_finance_contact() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_assigned_church_finance_contact() TO authenticated;
REVOKE ALL ON FUNCTION public.get_event_ticket_finance_contact(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_event_ticket_finance_contact(TEXT) TO authenticated;

COMMIT;
