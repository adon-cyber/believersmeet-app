-- Restore the audited Expense Requests permission matrix for clean V4 replay.
-- These 13 role/key pairs were verified read-only against BelieversMeet-Staging
-- on 27 December 2026. This migration restores shared role definitions only;
-- it does not assign or revoke any church user's Finance roles.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Expense permission recovery must run as postgres';
    END IF;
    IF pg_catalog.to_regclass('public.church_financial_roles') IS NULL
       OR pg_catalog.to_regclass('public.church_financial_role_permissions') IS NULL THEN
        RAISE EXCEPTION 'Expense permission recovery requires the Finance role catalogue';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM public.church_financial_roles
        WHERE role_code IN (
            'finance_administrator','accountant','financial_approver',
            'treasurer','financial_viewer','budget_manager'
        )
        GROUP BY role_code
        HAVING pg_catalog.count(*) <> 1
    ) OR EXISTS (
        SELECT 1
        FROM (VALUES
            ('finance_administrator'),('accountant'),('financial_approver'),
            ('treasurer'),('financial_viewer'),('budget_manager')
        ) AS expected(role_code)
        WHERE NOT EXISTS (
            SELECT 1 FROM public.church_financial_roles r
            WHERE r.role_code=expected.role_code AND r.is_active IS TRUE
        )
    ) THEN
        RAISE EXCEPTION 'Expense permission recovery requires the six expected active Finance roles';
    END IF;
END;
$preflight$;

CREATE TEMP TABLE _bm_expected_expense_permissions (
    role_code text NOT NULL,
    permission_key text NOT NULL,
    permission_description text NOT NULL,
    PRIMARY KEY (role_code, permission_key)
) ON COMMIT DROP;

INSERT INTO pg_temp._bm_expected_expense_permissions
    (role_code, permission_key, permission_description)
VALUES
    ('finance_administrator','accounting.expenses.read','View expense requests and records.'),
    ('finance_administrator','accounting.expenses.create','Create expense requests.'),
    ('finance_administrator','accounting.expenses.submit','Submit expense requests for approval.'),
    ('finance_administrator','accounting.expenses.approve','Approve eligible expense requests.'),
    ('accountant','accounting.expenses.read','View expense requests and records.'),
    ('accountant','accounting.expenses.create','Create expense requests.'),
    ('accountant','accounting.expenses.submit','Submit expense requests for approval.'),
    ('financial_approver','accounting.expenses.read','View expense requests and records.'),
    ('financial_approver','accounting.expenses.approve','Approve eligible expense requests.'),
    ('treasurer','accounting.expenses.read','View expense requests and records.'),
    ('treasurer','accounting.expenses.approve','Approve eligible expense requests.'),
    ('financial_viewer','accounting.expenses.read','View expense records.'),
    ('budget_manager','accounting.expenses.read','View expense requests for budget monitoring.');

DO $conflict_preflight$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM pg_temp._bm_expected_expense_permissions e
        JOIN public.church_financial_roles r ON r.role_code=e.role_code
        JOIN public.church_financial_role_permissions p
          ON p.role_id=r.id AND p.permission_key=e.permission_key
        WHERE p.permission_description IS DISTINCT FROM e.permission_description
    ) THEN
        RAISE EXCEPTION 'An existing Expense permission description differs from the audited Staging catalogue; inspect before recovery';
    END IF;

    IF EXISTS (
        SELECT 1
        FROM public.church_financial_roles r
        JOIN public.church_financial_role_permissions p ON p.role_id=r.id
        WHERE p.permission_key LIKE 'accounting.expenses.%'
          AND NOT EXISTS (
              SELECT 1 FROM pg_temp._bm_expected_expense_permissions e
              WHERE e.role_code=r.role_code AND e.permission_key=p.permission_key
          )
    ) THEN
        RAISE EXCEPTION 'An unexpected Expense permission grant exists; inspect the role matrix before recovery';
    END IF;
END;
$conflict_preflight$;

INSERT INTO public.church_financial_role_permissions (
    role_id, permission_key, permission_description
)
SELECT r.id, e.permission_key, e.permission_description
FROM pg_temp._bm_expected_expense_permissions e
JOIN public.church_financial_roles r ON r.role_code=e.role_code
ON CONFLICT (role_id, permission_key) DO NOTHING;

DO $postflight$
DECLARE
    v_count integer;
BEGIN
    SELECT pg_catalog.count(*)::integer
      INTO v_count
      FROM pg_temp._bm_expected_expense_permissions e
      JOIN public.church_financial_roles r ON r.role_code=e.role_code
      JOIN public.church_financial_role_permissions p
        ON p.role_id=r.id
       AND p.permission_key=e.permission_key
       AND p.permission_description=e.permission_description;

    IF v_count <> 13 THEN
        RAISE EXCEPTION 'Expected to restore exactly 13 audited Expense permission pairs, verified %', v_count;
    END IF;
END;
$postflight$;

COMMIT;
