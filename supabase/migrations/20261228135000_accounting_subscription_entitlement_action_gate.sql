-- Enforce the existing church subscription entitlement for Accounting actions.
-- Historical read-only Accounting permissions remain available after expiry.
-- The canonical church_has_subscription_entitlement() function remains the
-- single source of truth for active trials, paid periods, invoice grace, and exemptions.

BEGIN;

DO $preflight$
BEGIN
    IF to_regprocedure('public.assert_church_accounting_permission(uuid,text)') IS NULL
       OR to_regprocedure('public.has_church_financial_permission(uuid,text)') IS NULL
       OR to_regprocedure('private.church_has_subscription_entitlement(uuid,timestamp with time zone)') IS NULL
       OR to_regclass('public.church_subscriptions') IS NULL THEN
        RAISE EXCEPTION 'Accounting subscription entitlement prerequisites are missing.';
    END IF;
END;
$preflight$;

CREATE OR REPLACE FUNCTION public.assert_church_accounting_permission(
    p_church_id uuid,
    p_permission_key text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_actor_id uuid := auth.uid();
    v_permission_key text := pg_catalog.btrim(COALESCE(p_permission_key, ''));
    v_requires_subscription boolean;
BEGIN
    IF v_actor_id IS NULL OR p_church_id IS NULL THEN
        RAISE EXCEPTION 'Authentication and church are required.'
            USING ERRCODE = '42501';
    END IF;

    IF pg_catalog.length(v_permission_key) = 0
       OR NOT public.has_church_financial_permission(p_church_id, v_permission_key) THEN
        RAISE EXCEPTION 'Required church financial permission is not active.'
            USING ERRCODE = '42501';
    END IF;

    -- Keep historical reports and read-only review available after expiry.
    -- Every other permission is an action permission and requires the church's
    -- canonical trial/paid/grace/exempt entitlement at action time.
    v_requires_subscription :=
        pg_catalog.right(v_permission_key, 5) <> '.read';

    IF v_requires_subscription
       AND NOT private.church_has_subscription_entitlement(
            p_church_id, pg_catalog.statement_timestamp()
       ) THEN
        RAISE EXCEPTION
            'This church subscription does not currently permit new financial actions. Existing read-only financial access remains available; contact your Church Admin about billing.'
            USING ERRCODE = '42501';
    END IF;

    PERFORM 1
      FROM public.profiles AS p
      JOIN public.churches AS c
        ON c.id = p.church_id
     WHERE p.id = v_actor_id
       AND p.church_id = p_church_id
       AND p.status = 'active'
       AND p.is_blocked IS FALSE
       AND c.status = 'approved'
     FOR SHARE OF p, c;

    IF NOT FOUND
       OR NOT public.has_church_financial_permission(p_church_id, v_permission_key) THEN
        RAISE EXCEPTION
            'Church membership or financial authorization changed during the operation.'
            USING ERRCODE = '42501';
    END IF;

    -- Recheck subscription after acquiring the membership/church row locks so
    -- a profile or church status change cannot race the protected action.
    IF v_requires_subscription
       AND NOT private.church_has_subscription_entitlement(
            p_church_id, pg_catalog.statement_timestamp()
       ) THEN
        RAISE EXCEPTION
            'This church subscription does not currently permit new financial actions. Existing read-only financial access remains available; contact your Church Admin about billing.'
            USING ERRCODE = '42501';
    END IF;
END;
$function$;

ALTER FUNCTION public.assert_church_accounting_permission(uuid,text)
    OWNER TO postgres;
REVOKE ALL ON FUNCTION public.assert_church_accounting_permission(uuid,text)
    FROM PUBLIC, anon, authenticated, service_role;

COMMIT;
