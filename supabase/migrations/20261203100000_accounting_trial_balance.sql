-- Accounting Trial Balance reporting RPC.
-- Depends on accounting foundation, financial roles/permissions, secure
-- configuration, and double-entry journal migrations.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';

-- Fail closed if an unknown function or incompatible accounting foundation is
-- already present. For an existing exact signature, include its definition,
-- return type, owner, and ACL in the error so it can be reviewed explicitly.
DO $preflight$
DECLARE
    v_exact_oid OID;
    v_exact_result TEXT;
    v_exact_definition TEXT;
    v_exact_owner TEXT;
    v_exact_acl TEXT;
    v_overloads TEXT;
    v_missing TEXT[] := ARRAY[]::TEXT[];
    v_required_column RECORD;
    v_required_constraint RECORD;
    v_actual_type TEXT;
    v_actual_expression TEXT;
    v_constraint_expression TEXT;
    v_actual_columns TEXT[];
    v_constraint_validated BOOLEAN;
    v_probe RECORD;
    v_probe_result BOOLEAN;
    v_probe_value TEXT;
BEGIN
    SELECT pg_catalog.string_agg(
               pg_catalog.format('%s (%s)', p.oid::pg_catalog.regprocedure, pg_catalog.pg_get_function_result(p.oid)),
               ', ' ORDER BY p.oid
           )
      INTO v_overloads
      FROM pg_catalog.pg_proc AS p
      JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public'
       AND p.proname = 'accounting_trial_balance';

    v_exact_oid := pg_catalog.to_regprocedure(
        'public.accounting_trial_balance(uuid,date,date,uuid)'
    );

    IF v_exact_oid IS NOT NULL THEN
        SELECT pg_catalog.pg_get_function_result(p.oid),
               pg_catalog.pg_get_functiondef(p.oid),
               pg_catalog.pg_get_userbyid(p.proowner),
               COALESCE(p.proacl::TEXT, '<default ACL>')
          INTO v_exact_result, v_exact_definition, v_exact_owner, v_exact_acl
          FROM pg_catalog.pg_proc AS p
         WHERE p.oid = v_exact_oid;

        RAISE EXCEPTION USING
            ERRCODE = '55000',
            MESSAGE = 'Trial Balance preflight failed: exact function signature already exists; review before creating a migration.',
            DETAIL = pg_catalog.format(
                'Signature: %s; return: %s; owner: %s; ACL: %s; definition: %s',
                v_exact_oid::pg_catalog.regprocedure,
                v_exact_result,
                v_exact_owner,
                v_exact_acl,
                v_exact_definition
            );
    END IF;

    IF v_overloads IS NOT NULL THEN
        RAISE EXCEPTION USING
            ERRCODE = '55000',
            MESSAGE = 'Trial Balance preflight failed: another overload with this function name already exists.',
            DETAIL = v_overloads;
    END IF;

    IF pg_catalog.to_regclass('public.accounting_settings') IS NULL
       OR pg_catalog.to_regclass('public.accounting_funds') IS NULL
       OR pg_catalog.to_regclass('public.accounting_accounts') IS NULL
       OR pg_catalog.to_regclass('public.accounting_journals') IS NULL
       OR pg_catalog.to_regclass('public.accounting_journal_lines') IS NULL
       OR pg_catalog.to_regclass('public.church_financial_role_permissions') IS NULL THEN
        RAISE EXCEPTION USING
            ERRCODE = '55000',
            MESSAGE = 'Trial Balance preflight failed: required accounting tables are missing.';
    END IF;

    IF EXISTS (
        SELECT required.table_name
          FROM (VALUES
            ('accounting_settings'),
            ('accounting_funds'),
            ('accounting_accounts'),
            ('accounting_journals'),
            ('accounting_journal_lines'),
            ('church_financial_role_permissions')
          ) AS required(table_name)
          CROSS JOIN pg_catalog.pg_namespace AS n
          LEFT JOIN pg_catalog.pg_class AS r
            ON r.relnamespace = n.oid
           AND r.relname = required.table_name
         WHERE n.nspname = 'public'
           AND (r.oid IS NULL OR r.relkind NOT IN ('r', 'p'))
    ) THEN
        RAISE EXCEPTION USING
            ERRCODE = '55000',
            MESSAGE = 'Trial Balance preflight failed: a required public accounting relation is not a table.',
            DETAIL = 'Expected public accounting settings/funds/accounts/journals/lines and church financial permissions tables.';
    END IF;

    IF pg_catalog.to_regprocedure('auth.uid()') IS NULL
       OR pg_catalog.to_regprocedure('public.has_church_financial_permission(uuid,text)') IS NULL
       OR pg_catalog.to_regprocedure('public.assert_church_accounting_permission(uuid,text)') IS NULL THEN
        v_missing := pg_catalog.array_append(v_missing, 'authentication or financial permission helper functions');
    END IF;

    IF pg_catalog.to_regprocedure('public.accounting_currency_minor_unit(text)') IS NULL THEN
        v_missing := pg_catalog.array_append(
            v_missing,
            'public.accounting_currency_minor_unit(text) currency catalogue helper'
        );
    END IF;

    FOR v_required_column IN
        SELECT required.table_name, required.column_name, required.expected_type
          FROM (VALUES
            ('accounting_settings', 'church_id', 'uuid'),
            ('accounting_settings', 'functional_currency', 'text'),
            ('accounting_funds', 'id', 'uuid'),
            ('accounting_funds', 'church_id', 'uuid'),
            ('accounting_accounts', 'id', 'uuid'),
            ('accounting_accounts', 'church_id', 'uuid'),
            ('accounting_accounts', 'account_code', 'text'),
            ('accounting_accounts', 'account_name', 'text'),
            ('accounting_accounts', 'account_type', 'text'),
            ('accounting_accounts', 'normal_balance', 'text'),
            ('accounting_accounts', 'is_active', 'boolean'),
            ('accounting_accounts', 'allow_direct_posting', 'boolean'),
            ('accounting_journals', 'id', 'uuid'),
            ('accounting_journals', 'church_id', 'uuid'),
            ('accounting_journals', 'journal_date', 'date'),
            ('accounting_journals', 'status', 'text'),
            ('accounting_journals', 'functional_currency', 'text'),
            ('accounting_journal_lines', 'church_id', 'uuid'),
            ('accounting_journal_lines', 'journal_id', 'uuid'),
            ('accounting_journal_lines', 'account_id', 'uuid'),
            ('accounting_journal_lines', 'fund_id', 'uuid'),
            ('accounting_journal_lines', 'debit_amount', 'numeric(20,4)'),
            ('accounting_journal_lines', 'credit_amount', 'numeric(20,4)'),
            ('church_financial_role_permissions', 'permission_key', 'text')
          ) AS required(table_name, column_name, expected_type)
    LOOP
        SELECT pg_catalog.format_type(a.atttypid, a.atttypmod)
          INTO v_actual_type
          FROM pg_catalog.pg_attribute AS a
          JOIN pg_catalog.pg_class AS r ON r.oid = a.attrelid
          JOIN pg_catalog.pg_namespace AS n ON n.oid = r.relnamespace
         WHERE n.nspname = 'public'
           AND r.relname = v_required_column.table_name
           AND a.attname = v_required_column.column_name
           AND a.attnum > 0
           AND NOT a.attisdropped;

        IF NOT FOUND OR v_actual_type IS DISTINCT FROM v_required_column.expected_type THEN
            v_missing := pg_catalog.array_append(
                v_missing,
                pg_catalog.format(
                    'public.%s.%s must be %s (found %s)',
                    v_required_column.table_name,
                    v_required_column.column_name,
                    v_required_column.expected_type,
                    COALESCE(v_actual_type, 'missing')
                )
            );
        END IF;
    END LOOP;

    IF NOT EXISTS (
        SELECT 1
          FROM public.church_financial_role_permissions AS rp
         WHERE rp.permission_key = 'accounting.reports.read'
    ) THEN
        v_missing := pg_catalog.array_append(v_missing, 'accounting.reports.read permission seed');
    END IF;

    FOR v_required_constraint IN
        SELECT required.table_name, required.constraint_name,
               required.expected_columns, required.allowed_values,
               required.rejected_values, required.expected_expression
          FROM (VALUES
            ('accounting_journals', 'accounting_journals_status_chk', ARRAY['status']::TEXT[],
             ARRAY['draft','submitted','approved','posted','reversed','voided']::TEXT[], ARRAY['invalid-status']::TEXT[],
             '(status=any(array[''draft'',''submitted'',''approved'',''posted'',''reversed'',''voided'']))'),
            ('accounting_settings', 'accounting_settings_functional_currency_supported_chk', ARRAY['functional_currency']::TEXT[],
             ARRAY['UGX','USD']::TEXT[], ARRAY['CAD']::TEXT[],
             '(functional_currency=any(array[''ugx'',''usd'']))'),
            ('accounting_journals', 'accounting_journals_currency_chk', ARRAY['functional_currency']::TEXT[],
             ARRAY['UGX','USD']::TEXT[], ARRAY['CAD']::TEXT[],
             '(functional_currency=any(array[''ugx'',''usd'']))'),
            ('accounting_accounts', 'accounting_accounts_type_chk', ARRAY['account_type']::TEXT[],
             ARRAY['asset','liability','net_assets','income','expense']::TEXT[], ARRAY['invalid-type']::TEXT[],
             '(account_type=any(array[''asset'',''liability'',''net_assets'',''income'',''expense'']))'),
            ('accounting_accounts', 'accounting_accounts_normal_balance_chk', ARRAY['normal_balance']::TEXT[],
             ARRAY['debit','credit']::TEXT[], ARRAY['invalid-balance']::TEXT[],
             '(normal_balance=any(array[''debit'',''credit'']))'),
            ('accounting_journal_lines', 'accounting_journal_lines_finite_amounts_chk', ARRAY['debit_amount','credit_amount']::TEXT[],
             NULL::TEXT[], NULL::TEXT[],
             '(((debit_amount)::text<>all(array[''nan'',''infinity'',''-infinity'']))and((credit_amount)::text<>all(array[''nan'',''infinity'',''-infinity''])))')
          ) AS required(table_name, constraint_name, expected_columns, allowed_values, rejected_values, expected_expression)
    LOOP
        -- Normalize case, whitespace, schema qualification, and redundant
        -- text casts on string literals, but preserve parentheses and grouping.
        -- The canonical pg_get_expr comparison remains intentionally
        -- conservative: a PostgreSQL release that changes AST deparsing or
        -- parenthesization may cause a safe false rejection. The semantic
        -- probes below supplement this check; they do not make deparsing
        -- version-independent.
        SELECT pg_catalog.pg_get_expr(c.conbin, c.conrelid),
               pg_catalog.regexp_replace(
                   pg_catalog.regexp_replace(
                       pg_catalog.lower(pg_catalog.pg_get_expr(c.conbin, c.conrelid)),
                       $$('([^']|'')*')::text$$,
                       E'\\1',
                       'g'
                   ),
                   '[[:space:]]|pg_catalog\.',
                   '',
                   'g'
               ),
               ARRAY(
                   SELECT a.attname::TEXT
                     FROM pg_catalog.unnest(c.conkey) WITH ORDINALITY AS key(attnum, ordinality)
                     JOIN pg_catalog.pg_attribute AS a
                       ON a.attrelid = c.conrelid
                      AND a.attnum = key.attnum
                    ORDER BY key.ordinality
               ),
               c.convalidated
          INTO v_constraint_expression, v_actual_expression, v_actual_columns, v_constraint_validated
          FROM pg_catalog.pg_constraint AS c
          JOIN pg_catalog.pg_class AS r ON r.oid = c.conrelid
          JOIN pg_catalog.pg_namespace AS n ON n.oid = r.relnamespace
         WHERE n.nspname = 'public'
           AND r.relname = v_required_constraint.table_name
           AND c.conname = v_required_constraint.constraint_name
           AND c.contype = 'c';

        IF NOT FOUND
           OR v_constraint_validated IS NOT TRUE
           OR v_actual_columns IS DISTINCT FROM v_required_constraint.expected_columns
           OR v_actual_expression IS DISTINCT FROM v_required_constraint.expected_expression THEN
            v_missing := pg_catalog.array_append(
                v_missing,
                pg_catalog.format(
                    'public.%s constraint %s has unexpected columns or an unexpected/unvalidated definition (columns %s, expression %s)',
                    v_required_constraint.table_name,
                    v_required_constraint.constraint_name,
                    COALESCE(v_actual_columns::TEXT, 'missing'),
                    COALESCE(v_actual_expression, 'missing')
                )
            );
        ELSE
            -- Evaluate only after the catalog expression has matched the
            -- conservative, reviewed canonical form above. This prevents an
            -- altered catalog expression from being executed as dynamic SQL.
            IF v_required_constraint.table_name = 'accounting_journal_lines' THEN
                FOR v_probe IN
                    SELECT * FROM (VALUES
                        ('1', '0', TRUE),
                        ('0', '1', TRUE),
                        ('NaN', '0', FALSE),
                        ('0', 'NaN', FALSE),
                        ('NaN', 'NaN', FALSE),
                        ('Infinity', '0', FALSE),
                        ('-Infinity', '0', FALSE),
                        ('0', 'Infinity', FALSE),
                        ('0', '-Infinity', FALSE)
                    ) AS probes(debit_value, credit_value, expected_result)
                LOOP
                    EXECUTE pg_catalog.format(
                        'SELECT (%s) IS TRUE FROM (VALUES ($1::numeric, $2::numeric)) AS probe(debit_amount, credit_amount)',
                        v_constraint_expression
                    )
                    INTO v_probe_result
                    USING v_probe.debit_value, v_probe.credit_value;

                    IF v_probe_result IS DISTINCT FROM v_probe.expected_result THEN
                        v_missing := pg_catalog.array_append(
                            v_missing,
                            pg_catalog.format(
                                'public.%s constraint %s failed semantic probe (%s, %s)',
                                v_required_constraint.table_name,
                                v_required_constraint.constraint_name,
                                v_probe.debit_value,
                                v_probe.credit_value
                            )
                        );
                    END IF;
                END LOOP;
            ELSE
                FOREACH v_probe_value IN ARRAY v_required_constraint.allowed_values
                LOOP
                    EXECUTE pg_catalog.format(
                        'SELECT (%s) IS TRUE FROM (VALUES ($1::text)) AS probe(%I)',
                        v_constraint_expression,
                        v_required_constraint.expected_columns[1]
                    )
                    INTO v_probe_result
                    USING v_probe_value;

                    IF v_probe_result IS DISTINCT FROM TRUE THEN
                        v_missing := pg_catalog.array_append(
                            v_missing,
                            pg_catalog.format(
                                'public.%s constraint %s rejected expected value %s',
                                v_required_constraint.table_name,
                                v_required_constraint.constraint_name,
                                v_probe_value
                            )
                        );
                    END IF;
                END LOOP;

                FOREACH v_probe_value IN ARRAY v_required_constraint.rejected_values
                LOOP
                    EXECUTE pg_catalog.format(
                        'SELECT (%s) IS FALSE FROM (VALUES ($1::text)) AS probe(%I)',
                        v_constraint_expression,
                        v_required_constraint.expected_columns[1]
                    )
                    INTO v_probe_result
                    USING v_probe_value;

                    IF v_probe_result IS DISTINCT FROM TRUE THEN
                        v_missing := pg_catalog.array_append(
                            v_missing,
                            pg_catalog.format(
                                'public.%s constraint %s accepted rejected value %s',
                                v_required_constraint.table_name,
                                v_required_constraint.constraint_name,
                                v_probe_value
                            )
                        );
                    END IF;
                END LOOP;
            END IF;
        END IF;
    END LOOP;

    IF pg_catalog.cardinality(v_missing) > 0 THEN
        RAISE EXCEPTION USING
            ERRCODE = '55000',
            MESSAGE = 'Trial Balance preflight failed: required accounting prerequisites are missing or incompatible.',
            DETAIL = pg_catalog.array_to_string(v_missing, ', ');
    END IF;
END;
$preflight$;

CREATE FUNCTION public.accounting_trial_balance(
    p_church_id UUID,
    p_start_date DATE,
    p_end_date DATE,
    p_fund_id UUID DEFAULT NULL
)
RETURNS TABLE (
    row_kind TEXT,
    account_id UUID,
    account_code TEXT,
    account_name TEXT,
    account_type TEXT,
    normal_balance TEXT,
    is_active BOOLEAN,
    functional_currency TEXT,
    opening_debit NUMERIC,
    opening_credit NUMERIC,
    period_debits NUMERIC,
    period_credits NUMERIC,
    closing_debit NUMERIC,
    closing_credit NUMERIC,
    is_balanced BOOLEAN
)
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

    -- Preserve the live Staging contract: the current platform currency
    -- catalogue must recognize this currency. The returned minor-unit value
    -- is validation metadata; ledger amounts remain stored NUMERIC snapshots.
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

    -- Journal amounts are immutable functional-currency snapshots. Refuse to
    -- combine historical posted/reversed amounts under a different currency.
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
                    CASE WHEN j.journal_date < p_start_date
                         THEN jl.debit_amount - jl.credit_amount
                         ELSE 0::NUMERIC
                    END
                ), 0::NUMERIC
            ) AS opening_net,
            COALESCE(
                pg_catalog.sum(
                    CASE WHEN j.journal_date >= p_start_date
                               AND j.journal_date <= p_end_date
                         THEN jl.debit_amount
                         ELSE 0::NUMERIC
                    END
                ), 0::NUMERIC
            ) AS period_debits,
            COALESCE(
                pg_catalog.sum(
                    CASE WHEN j.journal_date >= p_start_date
                               AND j.journal_date <= p_end_date
                         THEN jl.credit_amount
                         ELSE 0::NUMERIC
                    END
                ), 0::NUMERIC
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
                -(COALESCE(la.opening_net, 0::NUMERIC)
                  + COALESCE(la.period_debits, 0::NUMERIC)
                  - COALESCE(la.period_credits, 0::NUMERIC)),
                0::NUMERIC
            ) AS closing_credit
        FROM public.accounting_accounts AS a
        LEFT JOIN ledger_activity AS la ON la.account_id = a.id
        WHERE a.church_id = p_church_id
          AND ((a.is_active IS TRUE AND a.allow_direct_posting IS TRUE)
               OR la.account_id IS NOT NULL)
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
            1,
            'total'::TEXT,
            NULL::UUID,
            NULL::TEXT,
            'TOTAL'::TEXT,
            NULL::TEXT,
            NULL::TEXT,
            NULL::BOOLEAN,
            v_functional_currency,
            t.opening_debit,
            t.opening_credit,
            t.period_debits,
            t.period_credits,
            t.closing_debit,
            t.closing_credit,
            (t.opening_debit = t.opening_credit
             AND t.period_debits = t.period_credits
             AND t.closing_debit = t.closing_credit)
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
$function$;

ALTER FUNCTION public.accounting_trial_balance(UUID, DATE, DATE, UUID)
    OWNER TO postgres;

REVOKE ALL ON FUNCTION public.accounting_trial_balance(UUID, DATE, DATE, UUID)
    FROM PUBLIC, anon, authenticated, service_role;

GRANT EXECUTE ON FUNCTION public.accounting_trial_balance(UUID, DATE, DATE, UUID)
    TO authenticated;

COMMENT ON FUNCTION public.accounting_trial_balance(UUID, DATE, DATE, UUID) IS
    'Read-only church-scoped Trial Balance in the church functional currency. Includes posted and reversed journals, supports an optional fund filter, and returns a TOTAL row with opening, period, closing, and balance-check amounts.';

COMMIT;
