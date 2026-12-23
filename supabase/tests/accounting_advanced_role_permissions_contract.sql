-- Disposable PostgreSQL 17 contract for the Accounting advanced role
-- permission recovery migration. This is a read-only post-migration check.

DO $contract$
DECLARE
    v_expected_count INTEGER;
    v_actual_count INTEGER;
BEGIN
    WITH expected(role_code, permission_key, permission_description) AS (
        VALUES
          ('accountant','accounting.currencies.read','View the ISO catalogue and church-enabled currencies.'),
          ('accountant','accounting.exchange_rates.read','View exchange rates and revision history.'),
          ('accountant','accounting.fiscal_year.prepare','Prepare a fiscal-year close and its draft closing journal.'),
          ('accountant','accounting.fiscal_year.read','View fiscal-year closing runs, close lines and fund net-asset mappings.'),
          ('accountant','accounting.fx_valuation.manage','Prepare, calculate, submit and generate approved FX valuation journals.'),
          ('accountant','accounting.fx_valuation.read','View period-end foreign-exchange valuation runs and item details.'),
          ('budget_manager','accounting.fiscal_year.read','View fiscal-year closing runs, close lines and fund net-asset mappings.'),
          ('finance_administrator','accounting.accounts.currency.manage','Configure native currency and cash/bank/mobile-money classification for a ledger account.'),
          ('finance_administrator','accounting.currencies.manage','Enable and disable currencies for the church.'),
          ('finance_administrator','accounting.currencies.read','View the ISO catalogue and church-enabled currencies.'),
          ('finance_administrator','accounting.exchange_rates.manage','Create and correct draft exchange rates.'),
          ('finance_administrator','accounting.exchange_rates.read','View exchange rates and revision history.'),
          ('finance_administrator','accounting.fiscal_year.close','Finalize an independently reviewed fiscal-year close.'),
          ('finance_administrator','accounting.fiscal_year.configure','Configure the net-asset account mapping for an accounting fund.'),
          ('finance_administrator','accounting.fiscal_year.prepare','Prepare a fiscal-year close and its draft closing journal.'),
          ('finance_administrator','accounting.fiscal_year.read','View fiscal-year closing runs, close lines and fund net-asset mappings.'),
          ('finance_administrator','accounting.fx_accounts.manage','Configure fund-specific realized and unrealized foreign-exchange gain/loss accounts.'),
          ('finance_administrator','accounting.fx_valuation.manage','Prepare, calculate, submit and generate approved FX valuation journals.'),
          ('finance_administrator','accounting.fx_valuation.read','View period-end foreign-exchange valuation runs and item details.'),
          ('finance_administrator','accounting.periods.reopen','Reopen an eligible closed accounting period with an audited reason.'),
          ('financial_approver','accounting.currencies.read','View the ISO catalogue and church-enabled currencies.'),
          ('financial_approver','accounting.exchange_rates.approve','Independently approve exchange rates created by another user.'),
          ('financial_approver','accounting.exchange_rates.read','View exchange rates and revision history.'),
          ('financial_approver','accounting.fiscal_year.read','View fiscal-year closing runs, close lines and fund net-asset mappings.'),
          ('financial_approver','accounting.fx_valuation.approve','Independently approve period-end foreign-exchange valuation runs.'),
          ('financial_approver','accounting.fx_valuation.read','View period-end foreign-exchange valuation runs and item details.'),
          ('financial_approver','accounting.periods.reopen','Reopen an eligible closed accounting period with an audited reason.'),
          ('financial_approver','accounting.reconciliation.approve','Independently approve submitted bank and cash reconciliations.'),
          ('financial_approver','accounting.reconciliation.read','View bank and cash reconciliations.'),
          ('financial_viewer','accounting.currencies.read','View the ISO catalogue and church-enabled currencies.'),
          ('financial_viewer','accounting.exchange_rates.read','View exchange rates and revision history.'),
          ('financial_viewer','accounting.fiscal_year.read','View fiscal-year closing runs, close lines and fund net-asset mappings.'),
          ('financial_viewer','accounting.fx_valuation.read','View period-end foreign-exchange valuation runs and item details.'),
          ('treasurer','accounting.currencies.read','View the ISO catalogue and church-enabled currencies.'),
          ('treasurer','accounting.exchange_rates.read','View exchange rates and revision history.'),
          ('treasurer','accounting.fiscal_year.read','View fiscal-year closing runs, close lines and fund net-asset mappings.'),
          ('treasurer','accounting.fx_valuation.manage','Prepare, calculate, submit and generate approved FX valuation journals.'),
          ('treasurer','accounting.fx_valuation.read','View period-end foreign-exchange valuation runs and item details.')
    )
    SELECT count(*) INTO v_expected_count FROM expected;

    WITH expected(role_code, permission_key, permission_description) AS (
        VALUES
          ('accountant','accounting.currencies.read','View the ISO catalogue and church-enabled currencies.'),
          ('accountant','accounting.exchange_rates.read','View exchange rates and revision history.'),
          ('accountant','accounting.fiscal_year.prepare','Prepare a fiscal-year close and its draft closing journal.'),
          ('accountant','accounting.fiscal_year.read','View fiscal-year closing runs, close lines and fund net-asset mappings.'),
          ('accountant','accounting.fx_valuation.manage','Prepare, calculate, submit and generate approved FX valuation journals.'),
          ('accountant','accounting.fx_valuation.read','View period-end foreign-exchange valuation runs and item details.'),
          ('budget_manager','accounting.fiscal_year.read','View fiscal-year closing runs, close lines and fund net-asset mappings.'),
          ('finance_administrator','accounting.accounts.currency.manage','Configure native currency and cash/bank/mobile-money classification for a ledger account.'),
          ('finance_administrator','accounting.currencies.manage','Enable and disable currencies for the church.'),
          ('finance_administrator','accounting.currencies.read','View the ISO catalogue and church-enabled currencies.'),
          ('finance_administrator','accounting.exchange_rates.manage','Create and correct draft exchange rates.'),
          ('finance_administrator','accounting.exchange_rates.read','View exchange rates and revision history.'),
          ('finance_administrator','accounting.fiscal_year.close','Finalize an independently reviewed fiscal-year close.'),
          ('finance_administrator','accounting.fiscal_year.configure','Configure the net-asset account mapping for an accounting fund.'),
          ('finance_administrator','accounting.fiscal_year.prepare','Prepare a fiscal-year close and its draft closing journal.'),
          ('finance_administrator','accounting.fiscal_year.read','View fiscal-year closing runs, close lines and fund net-asset mappings.'),
          ('finance_administrator','accounting.fx_accounts.manage','Configure fund-specific realized and unrealized foreign-exchange gain/loss accounts.'),
          ('finance_administrator','accounting.fx_valuation.manage','Prepare, calculate, submit and generate approved FX valuation journals.'),
          ('finance_administrator','accounting.fx_valuation.read','View period-end foreign-exchange valuation runs and item details.'),
          ('finance_administrator','accounting.periods.reopen','Reopen an eligible closed accounting period with an audited reason.'),
          ('financial_approver','accounting.currencies.read','View the ISO catalogue and church-enabled currencies.'),
          ('financial_approver','accounting.exchange_rates.approve','Independently approve exchange rates created by another user.'),
          ('financial_approver','accounting.exchange_rates.read','View exchange rates and revision history.'),
          ('financial_approver','accounting.fiscal_year.read','View fiscal-year closing runs, close lines and fund net-asset mappings.'),
          ('financial_approver','accounting.fx_valuation.approve','Independently approve period-end foreign-exchange valuation runs.'),
          ('financial_approver','accounting.fx_valuation.read','View period-end foreign-exchange valuation runs and item details.'),
          ('financial_approver','accounting.periods.reopen','Reopen an eligible closed accounting period with an audited reason.'),
          ('financial_approver','accounting.reconciliation.approve','Independently approve submitted bank and cash reconciliations.'),
          ('financial_approver','accounting.reconciliation.read','View bank and cash reconciliations.'),
          ('financial_viewer','accounting.currencies.read','View the ISO catalogue and church-enabled currencies.'),
          ('financial_viewer','accounting.exchange_rates.read','View exchange rates and revision history.'),
          ('financial_viewer','accounting.fiscal_year.read','View fiscal-year closing runs, close lines and fund net-asset mappings.'),
          ('financial_viewer','accounting.fx_valuation.read','View period-end foreign-exchange valuation runs and item details.'),
          ('treasurer','accounting.currencies.read','View the ISO catalogue and church-enabled currencies.'),
          ('treasurer','accounting.exchange_rates.read','View exchange rates and revision history.'),
          ('treasurer','accounting.fiscal_year.read','View fiscal-year closing runs, close lines and fund net-asset mappings.'),
          ('treasurer','accounting.fx_valuation.manage','Prepare, calculate, submit and generate approved FX valuation journals.'),
          ('treasurer','accounting.fx_valuation.read','View period-end foreign-exchange valuation runs and item details.')
    )
    SELECT count(*)
      INTO v_actual_count
      FROM expected e
      JOIN public.church_financial_roles r
        ON r.role_code = e.role_code
       AND r.is_active IS TRUE
      JOIN public.church_financial_role_permissions p
        ON p.role_id = r.id
       AND p.permission_key = e.permission_key
       AND p.permission_description = e.permission_description;

    IF v_expected_count <> 38 OR v_actual_count <> 38 THEN
        RAISE EXCEPTION
            'Advanced Accounting permission contract failed: expected 38; found % of %',
            v_actual_count, v_expected_count;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.church_financial_roles r
        JOIN public.church_financial_role_permissions p ON p.role_id = r.id
        WHERE r.role_code = 'treasurer'
          AND p.permission_key = 'accounting.fx_valuation.manage'
    ) THEN
        RAISE EXCEPTION 'Treasurer must retain accounting.fx_valuation.manage';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.church_financial_roles r
        JOIN public.church_financial_role_permissions p ON p.role_id = r.id
        WHERE r.role_code = 'finance_administrator'
          AND p.permission_key = 'accounting.periods.reopen'
    ) THEN
        RAISE EXCEPTION 'Finance Administrator must retain accounting.periods.reopen';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.church_financial_roles r
        JOIN public.church_financial_role_permissions p ON p.role_id = r.id
        WHERE r.role_code = 'budget_manager'
          AND p.permission_key = 'accounting.budgets.approve'
    ) THEN
        RAISE EXCEPTION 'Budget Manager must not receive accounting.budgets.approve';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.church_financial_roles r
        JOIN public.church_financial_role_permissions p ON p.role_id = r.id
        WHERE r.role_code = 'financial_viewer'
          AND p.permission_key IN (
              'accounting.accounts.currency.manage',
              'accounting.currencies.manage',
              'accounting.exchange_rates.manage',
              'accounting.exchange_rates.approve',
              'accounting.fx_accounts.manage',
              'accounting.fx_valuation.manage',
              'accounting.fx_valuation.approve',
              'accounting.periods.reopen',
              'accounting.reconciliation.manage',
              'accounting.reconciliation.approve'
          )
    ) THEN
        RAISE EXCEPTION 'Financial Viewer must remain read-only in advanced Accounting areas';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.church_financial_roles
        WHERE role_code = 'finance_administrator'
          AND description LIKE '%reopening eligible closed accounting periods%'
    ) THEN
        RAISE EXCEPTION 'Finance Administrator description must document period reopening';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.church_financial_roles
        WHERE role_code = 'accountant'
          AND description LIKE '%FX valuation runs%'
          AND description LIKE '%fiscal-year close runs%'
    ) THEN
        RAISE EXCEPTION 'Accountant description must document FX valuation and fiscal-year preparation';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.church_financial_roles
        WHERE role_code = 'treasurer'
          AND description LIKE '%FX valuation runs%'
    ) THEN
        RAISE EXCEPTION 'Treasurer description must document FX valuation management';
    END IF;
END;
$contract$;
