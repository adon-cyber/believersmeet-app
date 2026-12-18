-- First typed, authenticated mutation boundary for the platform finance ledger.
-- This RPC changes only the enablement state of an existing canonical ISO currency.
-- It does not create accounts, configure posting, change functional currency, or post journals.

BEGIN;

DO $preflight$
BEGIN
    IF pg_catalog.to_regclass('private.platform_finance_currencies') IS NULL
       OR pg_catalog.to_regclass('private.platform_finance_audit_log') IS NULL THEN
        RAISE EXCEPTION 'Apply the platform finance ledger foundation before this mutation RPC migration.';
    END IF;

    IF pg_catalog.to_regprocedure('auth.uid()') IS NULL THEN
        RAISE EXCEPTION 'Required authenticated identity function auth.uid() is missing.';
    END IF;

    IF pg_catalog.to_regprocedure('public.is_super_admin()') IS NULL THEN
        RAISE EXCEPTION 'Required canonical authorization function public.is_super_admin() is missing.';
    END IF;

    IF pg_catalog.to_regprocedure(
        'public.platform_finance_set_currency_enabled(text,boolean,text)'
    ) IS NOT NULL THEN
        RAISE EXCEPTION 'The platform finance currency mutation RPC already exists; reconcile before applying this migration.';
    END IF;
END;
$preflight$;

CREATE FUNCTION public.platform_finance_set_currency_enabled(
    p_currency_code text,
    p_is_enabled boolean,
    p_change_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor uuid;
    v_currency_code text;
    v_change_reason text;
    v_current_enabled boolean;
BEGIN
    -- Identity and authority come only from the signed-in JWT and canonical
    -- platform-admin allowlist. No actor ID or role is accepted as an argument.
    v_actor := auth.uid();

    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'A signed-in session is required.'
            USING ERRCODE = '28000';
    END IF;

    IF public.is_super_admin() IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Platform Super Admin access is required.'
            USING ERRCODE = '42501';
    END IF;

    v_currency_code := pg_catalog.upper(pg_catalog.btrim(p_currency_code));
    IF v_currency_code IS NULL OR v_currency_code !~ '^[A-Z]{3}$' THEN
        RAISE EXCEPTION 'Provide a valid three-letter ISO currency code.'
            USING ERRCODE = '22023';
    END IF;

    IF p_is_enabled IS NULL THEN
        RAISE EXCEPTION 'A currency enablement state is required.'
            USING ERRCODE = '22023';
    END IF;

    v_change_reason := pg_catalog.btrim(p_change_reason);
    IF v_change_reason IS NULL OR pg_catalog.length(v_change_reason) NOT BETWEEN 1 AND 500 THEN
        RAISE EXCEPTION 'A change reason of 1 to 500 characters is required.'
            USING ERRCODE = '22023';
    END IF;

    -- Serialize changes to one provisioned currency and avoid audit noise for
    -- an idempotent request that does not change state.
    SELECT c.is_enabled
      INTO v_current_enabled
      FROM private.platform_finance_currencies c
     WHERE c.currency_code = v_currency_code
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Platform currency % is not provisioned.', v_currency_code
            USING ERRCODE = 'P0002';
    END IF;

    IF v_current_enabled IS p_is_enabled THEN
        RETURN pg_catalog.jsonb_build_object(
            'currency_code', v_currency_code,
            'is_enabled', v_current_enabled,
            'change_applied', false
        );
    END IF;

    -- These values are transaction-local and are consumed by the existing
    -- AFTER trigger in this same transaction. The actor is always auth.uid().
    PERFORM pg_catalog.set_config(
        'app.platform_finance_actor_user_id',
        v_actor::text,
        true
    );
    PERFORM pg_catalog.set_config(
        'app.platform_finance_reason',
        v_change_reason,
        true
    );

    IF p_is_enabled IS TRUE THEN
        UPDATE private.platform_finance_currencies
           SET is_enabled = true,
               enabled_by = v_actor,
               enabled_at = pg_catalog.clock_timestamp(),
               disabled_by = NULL,
               disabled_at = NULL,
               change_reason = v_change_reason
         WHERE currency_code = v_currency_code
         RETURNING is_enabled INTO v_current_enabled;
    ELSE
        UPDATE private.platform_finance_currencies
           SET is_enabled = false,
               disabled_by = v_actor,
               disabled_at = pg_catalog.clock_timestamp(),
               change_reason = v_change_reason
         WHERE currency_code = v_currency_code
         RETURNING is_enabled INTO v_current_enabled;
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'currency_code', v_currency_code,
        'is_enabled', v_current_enabled,
        'change_applied', true
    );
END;
$function$;

-- Pin the definer to the trusted migration owner; never expose direct private
-- table grants to the caller through this function.
ALTER FUNCTION public.platform_finance_set_currency_enabled(text,boolean,text)
    OWNER TO postgres;

REVOKE ALL ON FUNCTION public.platform_finance_set_currency_enabled(text,boolean,text)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.platform_finance_set_currency_enabled(text,boolean,text)
    TO authenticated;

COMMENT ON FUNCTION public.platform_finance_set_currency_enabled(text,boolean,text) IS
    'Typed platform Super Admin currency enablement mutation. Requires auth.uid() and public.is_super_admin(), uses transaction-local audit actor/reason, and writes only an already-provisioned private platform currency row.';

COMMIT;
