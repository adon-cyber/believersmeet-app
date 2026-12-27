-- BelieversMeet Accounting advanced role-permission recovery.
--
-- Canonical source: read-only BelieversMeet-Staging role-permission snapshot
-- inspected 2026-12-22. Restores the 38 advanced permission pairs missing from
-- the tracked migration history while preserving the live Staging baseline.
--
-- Safety:
--   * role_code is used instead of generated role UUIDs.
--   * Missing pairs only are inserted; existing rows are never overwritten.
--   * Expected descriptions are validated after insert.
--   * The six expected active Finance roles are required.
--   * Role descriptions are aligned to the preserved grants; no permission is
--     granted or revoked by these description updates.
--
-- This is a forward-only source migration. It must not be applied to Staging
-- or Production without separate rollout approval.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';

CREATE TEMP TABLE _bm_accounting_advanced_permission_seed (
    role_code TEXT NOT NULL,
    permission_key TEXT NOT NULL,
    permission_description TEXT NOT NULL,
    PRIMARY KEY (role_code, permission_key)
) ON COMMIT DROP;

INSERT INTO pg_temp._bm_accounting_advanced_permission_seed (
    role_code, permission_key, permission_description
) VALUES
    -- Accountant (6)
    ('accountant', 'accounting.currencies.read',
        'View the ISO catalogue and church-enabled currencies.'),
    ('accountant', 'accounting.exchange_rates.read',
        'View exchange rates and revision history.'),
    ('accountant', 'accounting.fiscal_year.prepare',
        'Prepare a fiscal-year close and its draft closing journal.'),
    ('accountant', 'accounting.fiscal_year.read',
        'View fiscal-year closing runs, close lines and fund net-asset mappings.'),
    ('accountant', 'accounting.fx_valuation.manage',
        'Prepare, calculate, submit and generate approved FX valuation journals.'),
    ('accountant', 'accounting.fx_valuation.read',
        'View period-end foreign-exchange valuation runs and item details.'),

    -- Budget Manager (1)
    ('budget_manager', 'accounting.fiscal_year.read',
        'View fiscal-year closing runs, close lines and fund net-asset mappings.'),

    -- Finance Administrator (13)
    ('finance_administrator', 'accounting.accounts.currency.manage',
        'Configure native currency and cash/bank/mobile-money classification for a ledger account.'),
    ('finance_administrator', 'accounting.currencies.manage',
        'Enable and disable currencies for the church.'),
    ('finance_administrator', 'accounting.currencies.read',
        'View the ISO catalogue and church-enabled currencies.'),
    ('finance_administrator', 'accounting.exchange_rates.manage',
        'Create and correct draft exchange rates.'),
    ('finance_administrator', 'accounting.exchange_rates.read',
        'View exchange rates and revision history.'),
    ('finance_administrator', 'accounting.fiscal_year.close',
        'Finalize an independently reviewed fiscal-year close.'),
    ('finance_administrator', 'accounting.fiscal_year.configure',
        'Configure the net-asset account mapping for an accounting fund.'),
    ('finance_administrator', 'accounting.fiscal_year.prepare',
        'Prepare a fiscal-year close and its draft closing journal.'),
    ('finance_administrator', 'accounting.fiscal_year.read',
        'View fiscal-year closing runs, close lines and fund net-asset mappings.'),
    ('finance_administrator', 'accounting.fx_accounts.manage',
        'Configure fund-specific realized and unrealized foreign-exchange gain/loss accounts.'),
    ('finance_administrator', 'accounting.fx_valuation.manage',
        'Prepare, calculate, submit and generate approved FX valuation journals.'),
    ('finance_administrator', 'accounting.fx_valuation.read',
        'View period-end foreign-exchange valuation runs and item details.'),
    ('finance_administrator', 'accounting.periods.reopen',
        'Reopen an eligible closed accounting period with an audited reason.'),

    -- Financial Approver (9)
    ('financial_approver', 'accounting.currencies.read',
        'View the ISO catalogue and church-enabled currencies.'),
    ('financial_approver', 'accounting.exchange_rates.approve',
        'Independently approve exchange rates created by another user.'),
    ('financial_approver', 'accounting.exchange_rates.read',
        'View exchange rates and revision history.'),
    ('financial_approver', 'accounting.fiscal_year.read',
        'View fiscal-year closing runs, close lines and fund net-asset mappings.'),
    ('financial_approver', 'accounting.fx_valuation.approve',
        'Independently approve period-end foreign-exchange valuation runs.'),
    ('financial_approver', 'accounting.fx_valuation.read',
        'View period-end foreign-exchange valuation runs and item details.'),
    ('financial_approver', 'accounting.periods.reopen',
        'Reopen an eligible closed accounting period with an audited reason.'),
    ('financial_approver', 'accounting.reconciliation.approve',
        'Independently approve submitted bank and cash reconciliations.'),
    ('financial_approver', 'accounting.reconciliation.read',
        'View bank and cash reconciliations.'),

    -- Financial Viewer (4)
    ('financial_viewer', 'accounting.currencies.read',
        'View the ISO catalogue and church-enabled currencies.'),
    ('financial_viewer', 'accounting.exchange_rates.read',
        'View exchange rates and revision history.'),
    ('financial_viewer', 'accounting.fiscal_year.read',
        'View fiscal-year closing runs, close lines and fund net-asset mappings.'),
    ('financial_viewer', 'accounting.fx_valuation.read',
        'View period-end foreign-exchange valuation runs and item details.'),

    -- Treasurer (5)
    ('treasurer', 'accounting.currencies.read',
        'View the ISO catalogue and church-enabled currencies.'),
    ('treasurer', 'accounting.exchange_rates.read',
        'View exchange rates and revision history.'),
    ('treasurer', 'accounting.fiscal_year.read',
        'View fiscal-year closing runs, close lines and fund net-asset mappings.'),
    ('treasurer', 'accounting.fx_valuation.manage',
        'Prepare, calculate, submit and generate approved FX valuation journals.'),
    ('treasurer', 'accounting.fx_valuation.read',
        'View period-end foreign-exchange valuation runs and item details.');

DO $preflight$
DECLARE
    v_active_role_count INTEGER;
    v_expected_count INTEGER;
BEGIN
    IF pg_catalog.to_regclass('public.church_financial_roles') IS NULL
       OR pg_catalog.to_regclass('public.church_financial_role_permissions') IS NULL THEN
        RAISE EXCEPTION
            'Preflight failed: church financial role catalogue or permission table is missing';
    END IF;

    SELECT pg_catalog.count(*)
      INTO v_active_role_count
      FROM public.church_financial_roles
     WHERE role_code IN (
         'accountant', 'budget_manager', 'finance_administrator',
         'financial_approver', 'financial_viewer', 'treasurer'
     )
       AND is_active IS TRUE;

    IF v_active_role_count <> 6 THEN
        RAISE EXCEPTION
            'Preflight failed: expected six active Finance roles, found %',
            v_active_role_count;
    END IF;

    SELECT pg_catalog.count(*)
      INTO v_expected_count
      FROM pg_temp._bm_accounting_advanced_permission_seed;

    IF v_expected_count <> 38 THEN
        RAISE EXCEPTION
            'Preflight failed: expected 38 permission pairs in this source snapshot, found %',
            v_expected_count;
    END IF;
END;
$preflight$;

-- Add only missing pairs. Existing rows and descriptions are preserved.
INSERT INTO public.church_financial_role_permissions (
    role_id, permission_key, permission_description
)
SELECT
    r.id,
    e.permission_key,
    e.permission_description
FROM pg_temp._bm_accounting_advanced_permission_seed e
JOIN public.church_financial_roles r
  ON r.role_code = e.role_code
 AND r.is_active IS TRUE
ON CONFLICT (role_id, permission_key) DO NOTHING;

DO $postflight$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM pg_temp._bm_accounting_advanced_permission_seed e
        LEFT JOIN public.church_financial_roles r
          ON r.role_code = e.role_code
         AND r.is_active IS TRUE
        LEFT JOIN public.church_financial_role_permissions p
          ON p.role_id = r.id
         AND p.permission_key = e.permission_key
        WHERE p.id IS NULL
           OR p.permission_description IS DISTINCT FROM e.permission_description
    ) THEN
        RAISE EXCEPTION
            'Postflight failed: one or more advanced Accounting permission pairs are missing or have a different description';
    END IF;
END;
$postflight$;

-- Align the three role descriptions that previously understated these live
-- grants. These are metadata-only updates; they do not alter permissions.
UPDATE public.church_financial_roles
   SET description =
       'Leads the church Accounting function and manages financial configuration and oversight, including the chart of accounts, funds, departments, accounting settings, native account currencies and FX accounts, church-enabled currencies, exchange-rate drafts, FX valuation preparation and submission, fiscal-year configuration and close preparation/finalization, reconciliation management, and reopening eligible closed accounting periods with an audited reason. Does not assign or revoke financial staff roles; that authority belongs to the active Church Admin of the same approved church.'
 WHERE role_code = 'finance_administrator'
   AND is_active IS TRUE
   AND description IS DISTINCT FROM
       'Leads the church Accounting function and manages financial configuration and oversight, including the chart of accounts, funds, departments, accounting settings, native account currencies and FX accounts, church-enabled currencies, exchange-rate drafts, FX valuation preparation and submission, fiscal-year configuration and close preparation/finalization, reconciliation management, and reopening eligible closed accounting periods with an audited reason. Does not assign or revoke financial staff roles; that authority belongs to the active Church Admin of the same approved church.';

UPDATE public.church_financial_roles
   SET description =
       'Maintains accounting records, prepares and posts authorized journals, manages the chart of accounts, prepares and submits FX valuation runs, generates approved FX valuation journals, and prepares fiscal-year close runs and draft closing journals. Supplier-bill and expense workspaces are not part of the current Accounting release.'
 WHERE role_code = 'accountant'
   AND is_active IS TRUE
   AND description IS DISTINCT FROM
       'Maintains accounting records, prepares and posts authorized journals, manages the chart of accounts, prepares and submits FX valuation runs, generates approved FX valuation journals, and prepares fiscal-year close runs and draft closing journals. Supplier-bill and expense workspaces are not part of the current Accounting release.';

UPDATE public.church_financial_roles
   SET description =
       'Oversees treasury activity and bank/cash reconciliation, prepares and submits FX valuation runs, generates approved FX valuation journals, and approves submitted budgets within delegated controls. Expense and supplier-bill approval workspaces are not part of the current Accounting release.'
 WHERE role_code = 'treasurer'
   AND is_active IS TRUE
   AND description IS DISTINCT FROM
       'Oversees treasury activity and bank/cash reconciliation, prepares and submits FX valuation runs, generates approved FX valuation journals, and approves submitted budgets within delegated controls. Expense and supplier-bill approval workspaces are not part of the current Accounting release.';

COMMIT;
