-- Read-only, Super Admin-only platform accounting setup review snapshot.
-- This RPC exposes a deliberately narrow summary from the private platform ledger.
-- It cannot approve setup, modify audit history, or enable posting.

BEGIN;

DO $preflight$
BEGIN
    IF pg_catalog.to_regclass('private.platform_finance_settings') IS NULL
       OR pg_catalog.to_regclass('private.platform_finance_currencies') IS NULL
       OR pg_catalog.to_regclass('private.platform_finance_periods') IS NULL
       OR pg_catalog.to_regclass('private.platform_finance_accounts') IS NULL
       OR pg_catalog.to_regclass('private.platform_finance_exchange_rates') IS NULL
       OR pg_catalog.to_regclass('private.platform_finance_journals') IS NULL
       OR pg_catalog.to_regclass('private.platform_finance_audit_log') IS NULL THEN
        RAISE EXCEPTION 'Apply the platform finance ledger foundation before the setup review RPC migration.';
    END IF;

    IF pg_catalog.to_regprocedure('auth.uid()') IS NULL
       OR pg_catalog.to_regprocedure('public.is_super_admin()') IS NULL THEN
        RAISE EXCEPTION 'Required authenticated identity and canonical Super Admin functions are missing.';
    END IF;

    IF pg_catalog.to_regprocedure('public.platform_finance_get_setup_review()') IS NOT NULL THEN
        RAISE EXCEPTION 'The platform finance setup review RPC already exists; reconcile before applying this migration.';
    END IF;
END;
$preflight$;

CREATE FUNCTION public.platform_finance_get_setup_review()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
    v_actor uuid;
    v_snapshot jsonb;
BEGIN
    v_actor := auth.uid();

    IF v_actor IS NULL THEN
        RAISE EXCEPTION 'A signed-in session is required.'
            USING ERRCODE = '28000';
    END IF;

    IF public.is_super_admin() IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Platform Super Admin access is required.'
            USING ERRCODE = '42501';
    END IF;

    -- Build the review from one SQL statement so settings, operational counts
    -- and the audit preview share one MVCC snapshot.
    WITH settings_snapshot AS (
        SELECT
            s.singleton_id,
            s.legal_entity_name,
            s.functional_currency_code,
            s.timezone_name,
            s.fiscal_year_start_month,
            s.fx_rate_max_age_days,
            s.setup_status,
            s.posting_enabled,
            s.functional_currency_locked_at,
            s.created_at,
            s.updated_at,
            fc.is_enabled AS functional_currency_enabled,
            c.is_current AS currency_is_current,
            c.is_platform_supported AS currency_is_platform_supported,
            c.iso_item_type AS currency_iso_item_type,
            c.minor_unit_exponent AS currency_minor_unit_exponent,
            EXISTS (
                SELECT 1
                  FROM pg_catalog.pg_timezone_names z
                 WHERE z.name = s.timezone_name
            ) AS timezone_is_valid
        FROM private.platform_finance_settings s
        JOIN private.platform_finance_currencies fc
          ON fc.currency_code = s.functional_currency_code
        LEFT JOIN public.accounting_currency_catalog c
          ON c.currency_code = s.functional_currency_code
        WHERE s.singleton_id = 1
    ),
    operational_counts AS (
        SELECT
            (SELECT pg_catalog.count(*)
               FROM private.platform_finance_currencies c
              WHERE c.is_enabled IS TRUE) AS enabled_currency_count,
            (SELECT pg_catalog.count(*)
               FROM private.platform_finance_currencies c) AS provisioned_currency_count,
            (SELECT pg_catalog.count(*)
               FROM private.platform_finance_accounts a) AS account_count,
            (SELECT pg_catalog.count(*)
               FROM private.platform_finance_accounts a
              WHERE a.is_active IS TRUE) AS active_account_count,
            (SELECT pg_catalog.count(*)
               FROM private.platform_finance_periods p) AS period_count,
            (SELECT pg_catalog.count(*)
               FROM private.platform_finance_periods p
              WHERE p.status = 'open') AS open_period_count,
            (SELECT pg_catalog.count(*)
               FROM private.platform_finance_exchange_rates r
              WHERE r.status = 'approved') AS approved_fx_rate_count,
            (SELECT pg_catalog.count(*)
               FROM private.platform_finance_journals j
              WHERE j.status = 'posted') AS posted_journal_count
    ),
    recent_changes AS (
        SELECT COALESCE(
            pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'occurred_at', h.occurred_at,
                    'actor_user_id', h.actor_user_id,
                    'action', h.action,
                    'reason', h.reason
                )
                ORDER BY h.audit_id DESC
            ),
            '[]'::jsonb
        ) AS items
        FROM (
            SELECT a.audit_id, a.occurred_at, a.actor_user_id, a.action, a.reason
              FROM private.platform_finance_audit_log a
             WHERE a.entity_type = 'platform_finance_settings'
               AND a.entity_id = '1'
             ORDER BY a.audit_id DESC
             LIMIT 10
        ) h
    )
    SELECT pg_catalog.jsonb_build_object(
        'generated_at', pg_catalog.clock_timestamp(),
        'setup', pg_catalog.jsonb_build_object(
            'legal_entity_name', s.legal_entity_name,
            'functional_currency_code', s.functional_currency_code,
            'timezone_name', s.timezone_name,
            'fiscal_year_start_month', s.fiscal_year_start_month,
            'fx_rate_max_age_days', s.fx_rate_max_age_days,
            'setup_status', s.setup_status,
            'posting_enabled', s.posting_enabled,
            'functional_currency_locked_at', s.functional_currency_locked_at,
            'created_at', s.created_at,
            'updated_at', s.updated_at
        ),
        'functional_currency', pg_catalog.jsonb_build_object(
            'currency_code', s.functional_currency_code,
            'is_enabled', s.functional_currency_enabled,
            'is_current_iso_currency', COALESCE(s.currency_is_current, false)
                AND COALESCE(s.currency_is_platform_supported, false)
                AND s.currency_iso_item_type = 'currency',
            'minor_unit_exponent', s.currency_minor_unit_exponent
        ),
        'operational_counts', pg_catalog.jsonb_build_object(
            'enabled_currency_count', c.enabled_currency_count,
            'provisioned_currency_count', c.provisioned_currency_count,
            'account_count', c.account_count,
            'active_account_count', c.active_account_count,
            'period_count', c.period_count,
            'open_period_count', c.open_period_count,
            'approved_fx_rate_count', c.approved_fx_rate_count,
            'posted_journal_count', c.posted_journal_count
        ),
        'review_checks', pg_catalog.jsonb_build_array(
            pg_catalog.jsonb_build_object(
                'key', 'legal_entity',
                'status', CASE
                    WHEN NULLIF(pg_catalog.btrim(s.legal_entity_name), '') IS NOT NULL
                    THEN 'complete' ELSE 'action_required' END,
                'detail', CASE
                    WHEN NULLIF(pg_catalog.btrim(s.legal_entity_name), '') IS NOT NULL
                    THEN 'A legal entity name is configured.'
                    ELSE 'Configure the legal entity name before setup approval.' END
            ),
            pg_catalog.jsonb_build_object(
                'key', 'timezone',
                'status', CASE WHEN s.timezone_is_valid THEN 'complete' ELSE 'action_required' END,
                'detail', CASE
                    WHEN s.timezone_is_valid THEN 'The configured timezone is recognized by PostgreSQL.'
                    ELSE 'Configure a valid IANA timezone.' END
            ),
            pg_catalog.jsonb_build_object(
                'key', 'fiscal_calendar',
                'status', CASE
                    WHEN s.fiscal_year_start_month BETWEEN 1 AND 12
                    THEN 'complete' ELSE 'action_required' END,
                'detail', CASE
                    WHEN s.fiscal_year_start_month BETWEEN 1 AND 12
                    THEN 'A fiscal-year start month is configured.'
                    ELSE 'Configure the fiscal-year start month.' END
            ),
            pg_catalog.jsonb_build_object(
                'key', 'functional_currency',
                'status', CASE
                    WHEN s.functional_currency_enabled IS TRUE
                     AND COALESCE(s.currency_is_current, false) IS TRUE
                     AND COALESCE(s.currency_is_platform_supported, false) IS TRUE
                     AND s.currency_iso_item_type = 'currency'
                    THEN 'complete' ELSE 'action_required' END,
                'detail', CASE
                    WHEN s.functional_currency_enabled IS TRUE
                     AND COALESCE(s.currency_is_current, false) IS TRUE
                     AND COALESCE(s.currency_is_platform_supported, false) IS TRUE
                     AND s.currency_iso_item_type = 'currency'
                    THEN 'The functional currency is enabled and supported by the canonical ISO catalogue.'
                    ELSE 'The functional currency must be enabled and supported by the canonical ISO catalogue.' END
            ),
            pg_catalog.jsonb_build_object(
                'key', 'fx_freshness_policy',
                'status', CASE
                    WHEN s.fx_rate_max_age_days IS NOT NULL THEN 'configured'
                    ELSE 'not_configured' END,
                'detail', CASE
                    WHEN s.fx_rate_max_age_days IS NOT NULL
                    THEN 'An FX-rate maximum age is configured.'
                    ELSE 'Foreign-currency journal lines remain blocked until an FX freshness policy is configured.' END
            ),
            pg_catalog.jsonb_build_object(
                'key', 'chart_of_accounts',
                'status', CASE WHEN c.active_account_count > 0 THEN 'present' ELSE 'not_configured' END,
                'detail', pg_catalog.format('%s active platform accounts are configured.', c.active_account_count)
            ),
            pg_catalog.jsonb_build_object(
                'key', 'accounting_period',
                'status', CASE WHEN c.open_period_count > 0 THEN 'open_period_available' ELSE 'not_configured' END,
                'detail', pg_catalog.format('%s open platform accounting periods are available.', c.open_period_count)
            )
        ),
        'recent_setup_changes', h.items,
        'approval_controls', pg_catalog.jsonb_build_object(
            'approval_action_available', false,
            'posting_activation_available', false,
            'detail', 'This endpoint is read-only. Setup approval and posting activation require separate independently authorized controls.'
        )
    )
    INTO v_snapshot
    FROM settings_snapshot s
    CROSS JOIN operational_counts c
    CROSS JOIN recent_changes h;

    IF v_snapshot IS NULL THEN
        RAISE EXCEPTION 'Platform finance singleton settings have not been initialized.'
            USING ERRCODE = 'P0002';
    END IF;

    RETURN v_snapshot;
END;
$function$;

ALTER FUNCTION public.platform_finance_get_setup_review()
    OWNER TO postgres;

REVOKE ALL ON FUNCTION public.platform_finance_get_setup_review()
    FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.platform_finance_get_setup_review()
    TO authenticated;

COMMENT ON FUNCTION public.platform_finance_get_setup_review() IS
    'Read-only Super Admin platform accounting setup review snapshot. Returns setup fields, safe operational counts and limited setup audit metadata; never returns raw before/after audit payloads and cannot approve setup or enable posting.';

COMMIT;
