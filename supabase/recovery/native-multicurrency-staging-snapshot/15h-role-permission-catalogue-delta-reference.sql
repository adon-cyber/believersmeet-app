-- Accounting role-permission catalogue reconciliation from live Staging.
-- Captured 2026-12-14. RECOVERY / TEST ONLY until independently reviewed.
-- Staging contains 139 role-permission grants.
-- Clean tracked migration replay contained 100.
-- Missing Staging combinations: 40.
-- Extra recovery-only combinations: 1.
--
-- The statements below reconcile by role_code + permission_key so role UUIDs
-- remain environment-specific. This file is not to be applied to Supabase
-- Staging/Production without a separately approved migration and review.

DELETE FROM public.church_financial_role_permissions p
USING public.church_financial_roles r
WHERE r.id=p.role_id
  AND ((r.role_code='finance_administrator' AND p.permission_key='accounting.roles.manage'));

INSERT INTO public.church_financial_role_permissions
    (role_id, permission_key, permission_description)
SELECT r.id, v.permission_key, v.permission_description
FROM public.church_financial_roles r
JOIN (
  VALUES
    ('accountant', 'accounting.currencies.read', 'View the ISO catalogue and church-enabled currencies.'),
    ('accountant', 'accounting.exchange_rates.read', 'View exchange rates and revision history.'),
    ('accountant', 'accounting.fiscal_year.prepare', 'Prepare a fiscal-year close and its draft closing journal.'),
    ('accountant', 'accounting.fiscal_year.read', 'View fiscal-year closing runs, close lines and fund net-asset mappings.'),
    ('accountant', 'accounting.fx_valuation.manage', 'Prepare, calculate, submit and generate approved FX valuation journals.'),
    ('accountant', 'accounting.fx_valuation.read', 'View period-end foreign-exchange valuation runs and item details.'),
    ('budget_manager', 'accounting.fiscal_year.read', 'View fiscal-year closing runs, close lines and fund net-asset mappings.'),
    ('finance_administrator', 'accounting.accounts.currency.manage', 'Configure native currency and cash/bank/mobile-money classification for a ledger account.'),
    ('finance_administrator', 'accounting.currencies.manage', 'Enable and disable currencies for the church.'),
    ('finance_administrator', 'accounting.currencies.read', 'View the ISO catalogue and church-enabled currencies.'),
    ('finance_administrator', 'accounting.exchange_rates.manage', 'Create and correct draft exchange rates.'),
    ('finance_administrator', 'accounting.exchange_rates.read', 'View exchange rates and revision history.'),
    ('finance_administrator', 'accounting.fiscal_year.close', 'Finalize an independently reviewed fiscal-year close.'),
    ('finance_administrator', 'accounting.fiscal_year.configure', 'Configure the net-asset account mapping for an accounting fund.'),
    ('finance_administrator', 'accounting.fiscal_year.prepare', 'Prepare a fiscal-year close and its draft closing journal.'),
    ('finance_administrator', 'accounting.fiscal_year.read', 'View fiscal-year closing runs, close lines and fund net-asset mappings.'),
    ('finance_administrator', 'accounting.fx_accounts.manage', 'Configure fund-specific realized and unrealized foreign-exchange gain/loss accounts.'),
    ('finance_administrator', 'accounting.fx_valuation.manage', 'Prepare, calculate, submit and generate approved FX valuation journals.'),
    ('finance_administrator', 'accounting.fx_valuation.read', 'View period-end foreign-exchange valuation runs and item details.'),
    ('finance_administrator', 'accounting.periods.reopen', 'Reopen an eligible closed accounting period with an audited reason.'),
    ('financial_approver', 'accounting.currencies.read', 'View the ISO catalogue and church-enabled currencies.'),
    ('financial_approver', 'accounting.exchange_rates.approve', 'Independently approve exchange rates created by another user.'),
    ('financial_approver', 'accounting.exchange_rates.read', 'View exchange rates and revision history.'),
    ('financial_approver', 'accounting.fiscal_year.read', 'View fiscal-year closing runs, close lines and fund net-asset mappings.'),
    ('financial_approver', 'accounting.fx_valuation.approve', 'Independently approve period-end foreign-exchange valuation runs.'),
    ('financial_approver', 'accounting.fx_valuation.read', 'View period-end foreign-exchange valuation runs and item details.'),
    ('financial_approver', 'accounting.periods.reopen', 'Reopen an eligible closed accounting period with an audited reason.'),
    ('financial_approver', 'accounting.reconciliation.approve', 'Independently approve submitted bank and cash reconciliations.'),
    ('financial_approver', 'accounting.reconciliation.read', 'View bank and cash reconciliations.'),
    ('financial_viewer', 'accounting.currencies.read', 'View the ISO catalogue and church-enabled currencies.'),
    ('financial_viewer', 'accounting.exchange_rates.read', 'View exchange rates and revision history.'),
    ('financial_viewer', 'accounting.fiscal_year.read', 'View fiscal-year closing runs, close lines and fund net-asset mappings.'),
    ('financial_viewer', 'accounting.fx_valuation.read', 'View period-end foreign-exchange valuation runs and item details.'),
    ('treasurer', 'accounting.currencies.read', 'View the ISO catalogue and church-enabled currencies.'),
    ('treasurer', 'accounting.exchange_rates.read', 'View exchange rates and revision history.'),
    ('treasurer', 'accounting.fiscal_year.read', 'View fiscal-year closing runs, close lines and fund net-asset mappings.'),
    ('treasurer', 'accounting.fx_valuation.manage', 'Prepare, calculate, submit and generate approved FX valuation journals.'),
    ('treasurer', 'accounting.fx_valuation.read', 'View period-end foreign-exchange valuation runs and item details.'),
    ('treasurer', 'accounting.roles.read', 'View financial role assignments.'),
    ('treasurer', 'accounting.settings.read', 'View accounting settings.')
) AS v(role_code, permission_key, permission_description)
  ON r.role_code = v.role_code
WHERE NOT EXISTS (
  SELECT 1
  FROM public.church_financial_role_permissions existing
  WHERE existing.role_id = r.id
    AND existing.permission_key = v.permission_key
);

-- Expected post-reconciliation count: 139.
