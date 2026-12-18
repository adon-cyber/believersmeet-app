-- First controlled platform accounting setup mutation.
-- Saves setup inputs for independent review. It cannot mark setup ready or enable posting.

BEGIN;

DO $preflight$
BEGIN
    IF pg_catalog.to_regclass('private.platform_finance_settings') IS NULL
       OR pg_catalog.to_regclass('private.platform_finance_audit_log') IS NULL THEN
        RAISE EXCEPTION 'Apply the platform finance ledger foundation before this settings RPC migration.';
    END IF;

    IF pg_catalog.to_regprocedure('auth.uid()') IS NULL
       OR pg_catalog.to_regprocedure('public.is_super_admin()') IS NULL THEN
        RAISE EXCEPTION 'Required authenticated identity and canonical Super Admin functions are missing.';
    END IF;

    IF pg_catalog.to_regprocedure(
        'public.platform_finance_update_setup(text,text,integer,integer,text)'
    ) IS NOT NULL THEN
        RAISE EXCEPTION 'The platform finance setup mutation RPC already exists; reconcile before applying this migration.';
    END IF;
END;
$preflight$;

CREATE FUNCTION public.platform_finance_update_setup(
    p_legal_entity_name text,
    p_timezone_name text,
    p_fiscal_year_start_month integer,
    p_fx_rate_max_age_days integer,
    p_change_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor uuid;
    v_legal_entity_name text;
    v_timezone_name text;
    v_change_reason text;
    v_settings private.platform_finance_settings%ROWTYPE;
    v_posted_count bigint;
BEGIN
    -- Actor and authority are derived from the verified caller JWT.
    -- No user ID, role, readiness state or posting flag is accepted as input.
    v_actor := auth.uid();

    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'A signed-in session is required.'
            USING ERRCODE = '28000';
    END IF;

    IF public.is_super_admin() IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Platform Super Admin access is required.'
            USING ERRCODE = '42501';
    END IF;

    v_legal_entity_name := pg_catalog.btrim(p_legal_entity_name);
    IF v_legal_entity_name IS NULL
       OR pg_catalog.length(v_legal_entity_name) NOT BETWEEN 1 AND 200 THEN
        RAISE EXCEPTION 'Legal entity name must contain 1 to 200 characters.'
            USING ERRCODE = '22023';
    END IF;

    v_timezone_name := pg_catalog.btrim(p_timezone_name);
    IF v_timezone_name IS NULL
       OR pg_catalog.length(v_timezone_name) NOT BETWEEN 1 AND 100
       OR NOT EXISTS (
            SELECT 1
              FROM pg_catalog.pg_timezone_names z
             WHERE z.name = v_timezone_name
       ) THEN
        RAISE EXCEPTION 'Select a valid IANA timezone name.'
            USING ERRCODE = '22023';
    END IF;

    IF p_fiscal_year_start_month IS NULL
       OR p_fiscal_year_start_month NOT BETWEEN 1 AND 12 THEN
        RAISE EXCEPTION 'Fiscal-year start month must be between 1 and 12.'
            USING ERRCODE = '22023';
    END IF;

    IF p_fx_rate_max_age_days IS NOT NULL
       AND p_fx_rate_max_age_days NOT BETWEEN 0 AND 365 THEN
        RAISE EXCEPTION 'FX rate maximum age must be between 0 and 365 days, or null until configured.'
            USING ERRCODE = '22023';
    END IF;

    v_change_reason := pg_catalog.btrim(p_change_reason);
    IF v_change_reason IS NULL
       OR pg_catalog.length(v_change_reason) NOT BETWEEN 1 AND 500 THEN
        RAISE EXCEPTION 'A change reason of 1 to 500 characters is required.'
            USING ERRCODE = '22023';
    END IF;

    -- Serialize settings edits against other edits and journal posting. The
    -- journal posting guard takes the same singleton row lock before posting.
    SELECT s.*
      INTO v_settings
      FROM private.platform_finance_settings s
     WHERE s.singleton_id = 1
     FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Platform finance singleton settings have not been initialized.'
            USING ERRCODE = 'P0002';
    END IF;

    IF v_settings.setup_status = 'suspended' THEN
        RAISE EXCEPTION 'Suspended platform finance setup requires a separate recovery approval.'
            USING ERRCODE = 'P0001';
    END IF;

    SELECT count(*)
      INTO v_posted_count
      FROM private.platform_finance_journals j
     WHERE j.status = 'posted';

    IF v_posted_count > 0 THEN
        RAISE EXCEPTION 'Platform setup cannot be changed after posted journals exist; use a separately approved accounting change process.'
            USING ERRCODE = 'P0001';
    END IF;

    -- Idempotent re-submission while already in review creates no audit noise.
    IF v_settings.legal_entity_name IS NOT DISTINCT FROM v_legal_entity_name
       AND v_settings.timezone_name IS NOT DISTINCT FROM v_timezone_name
       AND v_settings.fiscal_year_start_month IS NOT DISTINCT FROM p_fiscal_year_start_month::smallint
       AND v_settings.fx_rate_max_age_days IS NOT DISTINCT FROM p_fx_rate_max_age_days::smallint
       AND v_settings.setup_status = 'configuration_review'
       AND v_settings.posting_enabled IS FALSE THEN
        RETURN pg_catalog.jsonb_build_object(
            'legal_entity_name', v_settings.legal_entity_name,
            'timezone_name', v_settings.timezone_name,
            'fiscal_year_start_month', v_settings.fiscal_year_start_month,
            'fx_rate_max_age_days', v_settings.fx_rate_max_age_days,
            'setup_status', v_settings.setup_status,
            'posting_enabled', false,
            'change_applied', false
        );
    END IF;

    -- The existing audit trigger consumes both values in this transaction.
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

    UPDATE private.platform_finance_settings
       SET legal_entity_name = v_legal_entity_name,
           timezone_name = v_timezone_name,
           fiscal_year_start_month = p_fiscal_year_start_month::smallint,
           fx_rate_max_age_days = p_fx_rate_max_age_days::smallint,
           setup_status = 'configuration_review',
           posting_enabled = false
     WHERE singleton_id = 1
     RETURNING * INTO v_settings;

    RETURN pg_catalog.jsonb_build_object(
        'legal_entity_name', v_settings.legal_entity_name,
        'timezone_name', v_settings.timezone_name,
        'fiscal_year_start_month', v_settings.fiscal_year_start_month,
        'fx_rate_max_age_days', v_settings.fx_rate_max_age_days,
        'setup_status', v_settings.setup_status,
        'posting_enabled', v_settings.posting_enabled,
        'change_applied', true
    );
END;
$function$;

ALTER FUNCTION public.platform_finance_update_setup(text,text,integer,integer,text)
    OWNER TO postgres;

REVOKE ALL ON FUNCTION public.platform_finance_update_setup(text,text,integer,integer,text)
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.platform_finance_update_setup(text,text,integer,integer,text)
    TO authenticated;

COMMENT ON FUNCTION public.platform_finance_update_setup(text,text,integer,integer,text) IS
    'Typed platform accounting setup draft mutation. Requires auth.uid() and public.is_super_admin(), sets actor/reason transaction-locally, refuses suspended or posted books, and always leaves setup in configuration_review with posting disabled.';

COMMIT;
