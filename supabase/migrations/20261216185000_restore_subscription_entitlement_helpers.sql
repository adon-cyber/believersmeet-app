-- Restore the subscription entitlement helpers before Visitor Management
-- uses them. The canonical subscription checkout migration dated 2026-12-19
-- also defines these same helpers, but Visitor Management is timestamped
-- 2026-12-16 and calls them earlier in a clean ordered replay.
--
-- This migration restores only the exact helper definitions and invoice grace
-- snapshot columns consumed by Visitor Management. It does not seed or alter
-- subscription, invoice, payment, or entitlement data.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
DECLARE
    v_private_exists boolean;
    v_private_helper boolean;
    v_public_helper boolean;
    v_bad_columns text;
    v_bad_helpers integer;
BEGIN
    IF current_user IS DISTINCT FROM 'postgres' THEN
        RAISE EXCEPTION
            'Refusing subscription entitlement recovery: expected postgres owner, current_user=%',
            current_user;
    END IF;

    IF to_regnamespace('private') IS NULL
       OR to_regclass('public.church_subscriptions') IS NULL
       OR to_regclass('public.church_invoices') IS NULL
       OR to_regclass('public.church_payments') IS NULL
       OR to_regclass('public.profiles') IS NULL
       OR to_regclass('public.churches') IS NULL THEN
        RAISE EXCEPTION
            'Subscription entitlement recovery requires private schema and the existing church billing/profile tables.';
    END IF;

    v_private_helper := to_regprocedure(
        'private.church_has_subscription_entitlement(uuid,timestamptz)'
    ) IS NOT NULL;
    v_public_helper := to_regprocedure(
        'public.get_my_subscription_entitlement()'
    ) IS NOT NULL;

    IF v_private_helper IS DISTINCT FROM v_public_helper THEN
        RAISE EXCEPTION
            'Subscription entitlement recovery found only one of the paired helper functions; inspect partial schema state.';
    END IF;

    IF v_private_helper THEN
        SELECT count(*)::integer
          INTO v_bad_helpers
          FROM pg_catalog.pg_proc AS proc
         WHERE proc.oid IN (
                   to_regprocedure('private.church_has_subscription_entitlement(uuid,timestamptz)'),
                   to_regprocedure('public.get_my_subscription_entitlement()')
               )
           AND proc.prosecdef IS TRUE
           AND pg_catalog.pg_get_userbyid(proc.proowner) = 'postgres'
           AND COALESCE(proc.proconfig, ARRAY[]::text[]) @> ARRAY['search_path=""'];

        IF v_bad_helpers <> 2 THEN
            RAISE EXCEPTION
                'Existing subscription entitlement helpers do not match the expected postgres-owned SECURITY DEFINER/empty-search_path contract.';
        END IF;
    END IF;

    SELECT string_agg(required.column_name, ', ' ORDER BY required.column_name)
      INTO v_bad_columns
      FROM (
          VALUES
              ('trial_starts_at', 'timestamp with time zone'),
              ('trial_ends_at', 'timestamp with time zone'),
              ('current_period_start', 'timestamp with time zone'),
              ('current_period_end', 'timestamp with time zone'),
              ('status', 'text')
      ) AS required(column_name, data_type)
      LEFT JOIN information_schema.columns AS c
        ON c.table_schema = 'public'
       AND c.table_name = 'church_subscriptions'
       AND c.column_name = required.column_name
       AND c.data_type = required.data_type
     WHERE c.column_name IS NULL;

    IF v_bad_columns IS NOT NULL THEN
        RAISE EXCEPTION
            'Subscription entitlement recovery found missing/incompatible church_subscriptions columns: %',
            v_bad_columns;
    END IF;
END;
$preflight$;

-- These invoice-level grace snapshots are intentionally nullable. Existing
-- invoices are not backfilled with invented grace dates. Without a verified
-- snapshot, the entitlement helper fails closed for past_due subscriptions.
ALTER TABLE public.church_invoices
    ADD COLUMN IF NOT EXISTS grace_period_days_snapshot integer,
    ADD COLUMN IF NOT EXISTS grace_expires_at timestamptz;

DO $column_check$
BEGIN
    IF NOT EXISTS (
        SELECT 1
          FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'church_invoices'
           AND column_name = 'grace_period_days_snapshot'
           AND data_type = 'integer'
           AND is_nullable = 'YES'
    ) OR NOT EXISTS (
        SELECT 1
          FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name = 'church_invoices'
           AND column_name = 'grace_expires_at'
           AND data_type = 'timestamp with time zone'
           AND is_nullable = 'YES'
    ) THEN
        RAISE EXCEPTION
            'Subscription entitlement recovery stopped: invoice grace snapshot columns must be nullable integer/timestamptz fields.';
    END IF;
END;
$column_check$;

CREATE OR REPLACE FUNCTION private.church_has_subscription_entitlement(
    p_church_id uuid,
    p_as_of timestamptz DEFAULT pg_catalog.statement_timestamp()
)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_subscription public.church_subscriptions%ROWTYPE;
BEGIN
    IF p_church_id IS NULL OR p_as_of IS NULL THEN
        RETURN false;
    END IF;

    SELECT s.* INTO v_subscription
      FROM public.church_subscriptions s
     WHERE s.church_id = p_church_id;
    IF NOT FOUND THEN RETURN false; END IF;

    CASE v_subscription.status
        WHEN 'trial' THEN
            RETURN (
                v_subscription.trial_starts_at IS NOT NULL
                AND v_subscription.trial_ends_at IS NOT NULL
                AND v_subscription.trial_starts_at <= p_as_of
                AND v_subscription.trial_ends_at > p_as_of
            ) OR (
                v_subscription.current_period_start IS NOT NULL
                AND v_subscription.current_period_end IS NOT NULL
                AND v_subscription.current_period_start <= p_as_of
                AND v_subscription.current_period_end > p_as_of
            );
        WHEN 'active' THEN
            RETURN v_subscription.current_period_start IS NOT NULL
               AND v_subscription.current_period_end IS NOT NULL
               AND v_subscription.current_period_start <= p_as_of
               AND v_subscription.current_period_end > p_as_of;
        WHEN 'past_due' THEN
            RETURN EXISTS (
                SELECT 1 FROM public.church_invoices i
                 WHERE i.church_id = p_church_id
                   AND i.subscription_id = v_subscription.id
                   AND i.status IN ('issued','overdue')
                   AND i.paid_at IS NULL
                   AND i.issued_at IS NOT NULL
                   AND i.issued_at <= p_as_of
                   AND i.grace_period_days_snapshot IS NOT NULL
                   AND i.grace_expires_at IS NOT NULL
                   AND i.grace_expires_at > p_as_of
            )
            AND NOT EXISTS (
                SELECT 1 FROM public.church_invoices i
                 WHERE i.church_id = p_church_id
                   AND i.subscription_id = v_subscription.id
                   AND i.status IN ('issued','overdue')
                   AND (
                       i.paid_at IS NOT NULL
                       OR i.issued_at IS NULL
                       OR i.issued_at > p_as_of
                       OR i.grace_period_days_snapshot IS NULL
                       OR i.grace_expires_at IS NULL
                       OR i.grace_expires_at <= p_as_of
                       OR EXISTS (
                           SELECT 1 FROM public.church_payments cp
                            WHERE cp.invoice_id = i.id
                              AND cp.status = 'completed'
                       )
                   )
            );
        WHEN 'exempt' THEN RETURN true;
        WHEN 'suspended' THEN RETURN false;
        WHEN 'cancelled' THEN RETURN false;
        ELSE RETURN false;
    END CASE;
END;
$function$;

ALTER FUNCTION private.church_has_subscription_entitlement(uuid,timestamptz) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.church_has_subscription_entitlement(uuid,timestamptz)
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_my_subscription_entitlement()
RETURNS TABLE (
    has_subscription_entitlement boolean,
    subscription_status text,
    trial_ends_at timestamptz,
    current_period_end timestamptz,
    next_invoice_at timestamptz,
    grace_expires_at timestamptz
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_user_id uuid := auth.uid();
    v_church_id uuid;
    v_church_approved boolean := false;
    v_subscription_id uuid;
    v_status text;
    v_trial_ends_at timestamptz;
    v_current_period_start timestamptz;
    v_current_period_end timestamptz;
    v_next_invoice_at timestamptz;
    v_grace_expires_at timestamptz;
    v_subscription_entitled boolean := false;
    v_now timestamptz := pg_catalog.statement_timestamp();
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication is required.' USING ERRCODE = '42501';
    END IF;

    SELECT p.church_id INTO v_church_id
      FROM public.profiles p WHERE p.id = v_user_id;
    IF NOT FOUND OR v_church_id IS NULL THEN
        RETURN QUERY SELECT false,NULL::text,NULL::timestamptz,NULL::timestamptz,NULL::timestamptz,NULL::timestamptz;
        RETURN;
    END IF;

    SELECT (c.status = 'approved') INTO v_church_approved
      FROM public.churches c WHERE c.id = v_church_id;
    IF NOT FOUND THEN
        RETURN QUERY SELECT false,NULL::text,NULL::timestamptz,NULL::timestamptz,NULL::timestamptz,NULL::timestamptz;
        RETURN;
    END IF;

    SELECT s.id,s.status,s.trial_ends_at,s.current_period_start,s.current_period_end,s.next_invoice_at
      INTO v_subscription_id,v_status,v_trial_ends_at,v_current_period_start,v_current_period_end,v_next_invoice_at
      FROM public.church_subscriptions s WHERE s.church_id = v_church_id;
    IF NOT FOUND THEN
        RETURN QUERY SELECT false,NULL::text,NULL::timestamptz,NULL::timestamptz,NULL::timestamptz,NULL::timestamptz;
        RETURN;
    END IF;

    v_subscription_entitled := COALESCE(v_church_approved,false)
        AND private.church_has_subscription_entitlement(v_church_id,v_now);

    IF v_status = 'trial'
       AND v_trial_ends_at <= v_now
       AND v_current_period_start <= v_now
       AND v_current_period_end > v_now THEN
        v_status := 'active';
    END IF;

    IF v_status = 'past_due' AND v_subscription_entitled THEN
        SELECT min(i.grace_expires_at) INTO v_grace_expires_at
          FROM public.church_invoices i
         WHERE i.church_id = v_church_id
           AND i.subscription_id = v_subscription_id
           AND i.status IN ('issued','overdue')
           AND i.paid_at IS NULL
           AND i.issued_at IS NOT NULL
           AND i.issued_at <= v_now
           AND i.grace_period_days_snapshot IS NOT NULL
           AND i.grace_expires_at IS NOT NULL
           AND i.grace_expires_at > v_now
           AND NOT EXISTS (
               SELECT 1 FROM public.church_payments cp
                WHERE cp.invoice_id = i.id AND cp.status = 'completed'
           );
    END IF;

    RETURN QUERY SELECT v_subscription_entitled,v_status,v_trial_ends_at,
                        v_current_period_end,v_next_invoice_at,v_grace_expires_at;
END;
$function$;

ALTER FUNCTION public.get_my_subscription_entitlement() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_my_subscription_entitlement()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_my_subscription_entitlement() TO authenticated;

COMMENT ON FUNCTION private.church_has_subscription_entitlement(uuid,timestamptz) IS
    'Returns the church subscription entitlement for the supplied timestamp. Past-due access requires a valid invoice-level grace snapshot, no completed payment, and an unexpired grace deadline.';

COMMENT ON FUNCTION public.get_my_subscription_entitlement() IS
    'Authenticated Church Admin summary of subscription entitlement. Does not expose invoices or payment records.';

COMMIT;
