-- Live Staging multicurrency-aware trial balance RPC.
-- Captured 2026-12-14. REFERENCE ONLY; not an executable migration.
-- owner=postgres; SECURITY DEFINER=true; settings=search_path=""
-- anon=false; authenticated=true; service_role=false

CREATE OR REPLACE FUNCTION public.accounting_trial_balance(p_church_id uuid, p_start_date date, p_end_date date, p_fund_id uuid DEFAULT NULL::uuid)
 RETURNS TABLE(row_kind text, account_id uuid, account_code text, account_name text, account_type text, normal_balance text, is_active boolean, functional_currency text, opening_debit numeric, opening_credit numeric, period_debits numeric, period_credits numeric, closing_debit numeric, closing_credit numeric, is_balanced boolean)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
    v_functional_currency TEXT;
BEGIN
    IF p_church_id IS NULL OR p_start_date IS NULL OR p_end_date IS NULL THEN
        RAISE EXCEPTION 'Church and reporting start/end dates are required.'
            USING ERRCODE = '22023';
    END IF;

    IF p_start_date > p_end_date THEN
        RAISE EXCEPTION 'Reporting start date cannot be after reporting end date.'
            USING ERRCODE = '22023';
    END IF;

    -- Reuse the existing church-scoped authorization check. This verifies the
    -- authenticated actor, active church membership, approved church status,
    -- and accounting.reports.read permission.
    PERFORM public.assert_church_accounting_permission(
        p_church_id,
        'accounting.reports.read'
    );

    SELECT s.functional_currency
      INTO v_functional_currency
      FROM public.accounting_settings AS s
     WHERE s.church_id = p_church_id;

    IF NOT FOUND OR v_functional_currency IS NULL THEN
        RAISE EXCEPTION 'Initialized accounting settings and functional currency were not found.'
            USING ERRCODE = '55000';
    END IF;

    -- Validate the functional currency against the current, platform-supported
    -- ISO currency catalogue. Amounts below are already functional-currency
    -- snapshots; native and transaction currency amounts are never added here.
    PERFORM public.accounting_currency_minor_unit(v_functional_currency);

    IF p_fund_id IS NOT NULL AND NOT EXISTS (
        SELECT 1
          FROM public.accounting_funds AS f
         WHERE f.church_id = p_church_id
           AND f.id = p_fund_id
    ) THEN
        RAISE EXCEPTION 'Selected fund does not belong to this church.'
            USING ERRCODE = '22023';
    END IF;

    -- Never combine functional amounts from different functional currencies.
    -- If the church has historical posted ledger entries in another functional
    -- currency, stop and require a formally designed conversion/restatement path.
    IF EXISTS (
        SELECT 1
          FROM public.accounting_journals AS j
         WHERE j.church_id = p_church_id
           AND j.status IN ('posted', 'reversed')
           AND j.journal_date <= p_end_date
           AND j.functional_currency IS DISTINCT FROM v_functional_currency
    ) THEN
        RAISE EXCEPTION 'Posted journal history contains a different functional currency. A Trial Balance cannot safely combine those amounts.'
            USING ERRCODE = '55000';
    END IF;

    RETURN QUERY
    WITH ledger_activity AS (
        SELECT
            jl.account_id,
            COALESCE(
                pg_catalog.sum(
                    CASE
                        WHEN j.journal_date < p_start_date
                        THEN jl.debit_amount - jl.credit_amount
                        ELSE 0::NUMERIC
                    END
                ),
                0::NUMERIC
            ) AS opening_net,
            COALESCE(
                pg_catalog.sum(
                    CASE
                        WHEN j.journal_date >= p_start_date
                         AND j.journal_date <= p_end_date
                        THEN jl.debit_amount
                        ELSE 0::NUMERIC
                    END
                ),
                0::NUMERIC
            ) AS period_debits,
            COALESCE(
                pg_catalog.sum(
                    CASE
                        WHEN j.journal_date >= p_start_date
                         AND j.journal_date <= p_end_date
                        THEN jl.credit_amount
                        ELSE 0::NUMERIC
                    END
                ),
                0::NUMERIC
            ) AS period_credits
        FROM public.accounting_journals AS j
        JOIN public.accounting_journal_lines AS jl
          ON jl.church_id = j.church_id
         AND jl.journal_id = j.id
        WHERE j.church_id = p_church_id
          AND j.status IN ('posted', 'reversed')
          AND j.journal_date <= p_end_date
          AND (p_fund_id IS NULL OR jl.fund_id = p_fund_id)
        GROUP BY jl.account_id
    ),
    account_balances AS (
        SELECT
            a.id AS account_id,
            a.account_code,
            a.account_name,
            a.account_type,
            a.normal_balance,
            a.is_active,
            v_functional_currency AS functional_currency,
            GREATEST(COALESCE(la.opening_net, 0::NUMERIC), 0::NUMERIC) AS opening_debit,
            GREATEST(-COALESCE(la.opening_net, 0::NUMERIC), 0::NUMERIC) AS opening_credit,
            COALESCE(la.period_debits, 0::NUMERIC) AS period_debits,
            COALESCE(la.period_credits, 0::NUMERIC) AS period_credits,
            GREATEST(
                COALESCE(la.opening_net, 0::NUMERIC)
                  + COALESCE(la.period_debits, 0::NUMERIC)
                  - COALESCE(la.period_credits, 0::NUMERIC),
                0::NUMERIC
            ) AS closing_debit,
            GREATEST(
                -(
                    COALESCE(la.opening_net, 0::NUMERIC)
                      + COALESCE(la.period_debits, 0::NUMERIC)
                      - COALESCE(la.period_credits, 0::NUMERIC)
                ),
                0::NUMERIC
            ) AS closing_credit
        FROM public.accounting_accounts AS a
        LEFT JOIN ledger_activity AS la
          ON la.account_id = a.id
        WHERE a.church_id = p_church_id
          AND (
              (a.is_active IS TRUE AND a.allow_direct_posting IS TRUE)
              OR la.account_id IS NOT NULL
          )
    ),
    totals AS (
        SELECT
            COALESCE(pg_catalog.sum(ab.opening_debit), 0::NUMERIC) AS opening_debit,
            COALESCE(pg_catalog.sum(ab.opening_credit), 0::NUMERIC) AS opening_credit,
            COALESCE(pg_catalog.sum(ab.period_debits), 0::NUMERIC) AS period_debits,
            COALESCE(pg_catalog.sum(ab.period_credits), 0::NUMERIC) AS period_credits,
            COALESCE(pg_catalog.sum(ab.closing_debit), 0::NUMERIC) AS closing_debit,
            COALESCE(pg_catalog.sum(ab.closing_credit), 0::NUMERIC) AS closing_credit
        FROM account_balances AS ab
    ),
    report_rows AS (
        SELECT
            0 AS sort_order,
            'account'::TEXT AS row_kind,
            ab.account_id,
            ab.account_code,
            ab.account_name,
            ab.account_type,
            ab.normal_balance,
            ab.is_active,
            ab.functional_currency,
            ab.opening_debit,
            ab.opening_credit,
            ab.period_debits,
            ab.period_credits,
            ab.closing_debit,
            ab.closing_credit,
            NULL::BOOLEAN AS is_balanced
        FROM account_balances AS ab

        UNION ALL

        SELECT
            1 AS sort_order,
            'total'::TEXT AS row_kind,
            NULL::UUID AS account_id,
            NULL::TEXT AS account_code,
            'TOTAL'::TEXT AS account_name,
            NULL::TEXT AS account_type,
            NULL::TEXT AS normal_balance,
            NULL::BOOLEAN AS is_active,
            v_functional_currency AS functional_currency,
            t.opening_debit,
            t.opening_credit,
            t.period_debits,
            t.period_credits,
            t.closing_debit,
            t.closing_credit,
            (
                t.opening_debit = t.opening_credit
                AND t.period_debits = t.period_credits
                AND t.closing_debit = t.closing_credit
            ) AS is_balanced
        FROM totals AS t
    )
    SELECT
        rr.row_kind,
        rr.account_id,
        rr.account_code,
        rr.account_name,
        rr.account_type,
        rr.normal_balance,
        rr.is_active,
        rr.functional_currency,
        rr.opening_debit,
        rr.opening_credit,
        rr.period_debits,
        rr.period_credits,
        rr.closing_debit,
        rr.closing_credit,
        rr.is_balanced
    FROM report_rows AS rr
    ORDER BY rr.sort_order, rr.account_code NULLS LAST;
END;
$function$
;

ALTER FUNCTION public.accounting_trial_balance(uuid, date, date, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.accounting_trial_balance(uuid, date, date, uuid) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.accounting_trial_balance(uuid, date, date, uuid) TO authenticated;
