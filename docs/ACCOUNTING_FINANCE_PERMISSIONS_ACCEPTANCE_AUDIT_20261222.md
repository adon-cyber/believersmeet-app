# Accounting & Finance Permissions Acceptance Audit — 22 December 2026

## Purpose and boundary

This is a source-level release-readiness audit of the Accounting role model and workflow controls on the platform integration branch. It does not approve any database rollout. No Staging or Production database has been changed.

The source files reviewed include:

- `20261120110000_church_financial_roles_permissions.sql`
- `20261127190000_church_admin_managed_financial_roles.sql`
- `20261121100000_accounting_double_entry_journals.sql`
- `20261122100000_accounting_budget_foundation.sql`
- `20261122110000_accounting_budget_workflow.sql`
- `20261214191500_accounting_budget_creator_checker_guard.sql`
- `20261214201500_accounting_financial_role_descriptions.sql`
- Accounting UI modules for administration, journals, budgets, reconciliation, exchange rates and FX valuation.
- `supabase/tests/accounting_trial_balance_behavior.sql`

## Source-level controls confirmed

### Church-scoped role authority

- `has_church_financial_permission(church_id, permission_key)` requires the caller to belong to the requested church, have an active and unblocked profile, and belong to an approved church.
- A financial assignment must be active, its role active, and the exact permission row present.
- Platform Super Admin status is not an accounting permission bypass.
- Church Admin is the authority for assigning and revoking financial roles. The later role-management migration removes `accounting.roles.manage` from Finance Administrator and makes the role-management helper Church Admin-only.
- Assignment and revocation use RPCs with mandatory reasons and audit rows. The last effective Finance Administrator cannot be revoked before a replacement is assigned.

### Journal maker-checker boundary

- Finance Administrator and Accountant receive journal create/post/reverse capabilities, but the checked-in journal migration grants `accounting.journals.approve` to Financial Approver.
- A journal creator is the only user allowed to submit that user's own draft.
- A submitted journal cannot be approved by its creator.
- Posting requires the relevant posting permission, balanced line totals and an open period. Where approval is required, the journal must already be approved and its creator and approver must differ.
- Financial Approver receives journal approval but is not granted journal creation or posting by the checked-in role seed.

### Budget maker-checker boundary

- Finance Administrator can prepare, submit and approve budgets, subject to independent-review controls.
- Budget Manager can prepare and submit budgets but does not receive budget approval in the checked-in role seed.
- Financial Approver and Treasurer receive budget approval.
- The budget RPC rejects a reviewer who is also the submitter.
- The later creator-checker trigger closes the alternate-submitter/multi-role path by checking the original creator as well as the submitter.

### Role boundaries visible in the checked-in seed

| Role | Main source-defined capabilities |
|---|---|
| Finance Administrator | Accounting configuration, periods, chart of accounts, funds, journals, expenses, bills, budgets, approval rules, reconciliations and reports. Does not manage staff financial-role assignments after the Church Admin-only hardening migration. |
| Accountant | Prepare and post authorized journals, manage chart of accounts and supplier-bill records, prepare/submit expenses, read budgets and reconciliation data. No journal, budget, bill or expense approval grant in the base role seed. |
| Financial Approver | Independent journal, expense, bill and budget approval; read access to the relevant financial records. |
| Treasurer | Treasury/reconciliation oversight and delegated budget, expense and bill approval as seeded. |
| Budget Manager | Prepare, revise and submit budgets; no budget approval grant in the base role seed. |
| Financial Viewer | Read-only financial information and reports. |

## Source-provenance gaps to resolve before release

The current Accounting UI asks the permission helper for the following permission keys, but the checked-in Accounting migration sources reviewed do not define corresponding role-permission seed entries for them:

- Period reopening: `accounting.periods.reopen`.
- Fiscal-year actions: `accounting.fiscal_year.read`, `accounting.fiscal_year.configure`, `accounting.fiscal_year.prepare`, `accounting.fiscal_year.close`.
- Currency administration: `accounting.currencies.read`, `accounting.currencies.manage`, `accounting.accounts.currency.manage`.
- Exchange rates: `accounting.exchange_rates.read`, `accounting.exchange_rates.manage`, `accounting.exchange_rates.approve`.
- FX valuation: `accounting.fx_valuation.read`, `accounting.fx_valuation.manage`, `accounting.fx_valuation.approve`.
- Reconciliation approval: `accounting.reconciliation.approve`.

There is a specific conflict for period reopening. The candidate Financial Approver role-description migration claims the role has a period-reopen grant, but the 19 December Staging readiness record says **no built-in finance role has the default `accounting.periods.reopen` grant** and that reopening remains hidden unless separately assigned. The UI checks the permission, but the checked-in migration sources reviewed here do not show a role grant being inserted. Treat period reopening as **not granted by default** until the original Staging migration history and current permission rows are reconciled. The same source-of-truth question applies to the newer currency, exchange-rate, FX-valuation, fiscal-year and reconciliation-approval permissions. The 14 December role-description candidate must not be treated as evidence that those capabilities are actually granted.

These keys must not be assumed to exist merely because the UI requests them or a role description mentions them. Reconcile them against the recorded Staging migration history and recover the original SQL migration sources where available. If a new forward-only permission migration is needed, first document the exact intended role-to-permission matrix and test it on a disposable database. Do not apply a guessed grant to Staging or Production.

## Existing runtime-test coverage and remaining work

- `supabase/tests/accounting_trial_balance_behavior.sql` already contains disposable-fixture checks for role permissions, journal approval by a separate Financial Approver, posting by the original authorized preparer, reversals, report permissions and cross-church denial.
- Its header says it has not yet been executed by the reviewer, and no current GitHub Actions workflow runs it.
- The repository therefore has source-level checks and an executable SQL acceptance script, but the full Accounting permission/workflow contract is not yet a green CI gate.
- Reconciliation V2, exchange-rate approval, FX-valuation approval, fiscal-year close/reopen and period-reopen permissions still need role-by-role runtime coverage after the permission-source discrepancies are resolved.

## Release recommendation

Keep the Accounting permission package in **review-only** status until the missing permission provenance is reconciled and the Accounting SQL acceptance contract is executed successfully against a disposable database using the intended migration set. Then test Finance Administrator, Accountant, Financial Approver, Treasurer, Budget Manager and Financial Viewer separately, including same-church, cross-church, inactive-user and blocked-user cases.

No Staging or Production changes are authorized by this audit.
