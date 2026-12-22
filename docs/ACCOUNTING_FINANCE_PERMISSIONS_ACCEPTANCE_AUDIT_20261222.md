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

## Read-only Staging verification — live grants versus migration provenance

The live BelieversMeet-Staging database was queried read-only on 22 December 2026. The active role-permission rows **do exist** for the permissions listed below. The earlier source-only finding must therefore be stated precisely: this is a **migration-source/provenance gap**, not proof that Staging lacks the permissions.

The current advanced-role grants are:

| Role | Live Staging grants in the advanced Accounting areas |
|---|---|
| Finance Administrator | Currency read/manage; native-currency account configuration and FX account configuration; exchange-rate read/manage; FX valuation read/manage; fiscal-year read/prepare/configure/finalize; period reopen; reconciliation read/manage. |
| Accountant | Currency and exchange-rate read; FX valuation read/manage; fiscal-year read/prepare. |
| Treasurer | Currency and exchange-rate read; FX valuation read/manage; reconciliation read/manage; fiscal-year read. |
| Financial Approver | Currency and exchange-rate read/approve; FX valuation read/approve; journal read/approve; budget read/approve; reconciliation read/approve; fiscal-year read; period reopen. |
| Budget Manager | Fiscal-year read; budget read/manage/submit; no budget-approval grant. |
| Financial Viewer | Read-only currency, rate, FX valuation, fiscal-year, reconciliation and core financial views; no management or approval grants in these areas. |

The Staging matrix also confirms the core separation already established by the source seed: Accountant and Finance Administrator have journal create/post permissions; Financial Approver has journal approval but not journal creation/posting. Budget Manager can prepare and submit budgets but does not have the budget-approval permission.

### Why these grants cannot yet be reproduced from the migration history

- The Staging migration ledger currently ends at `20261222092730 event_ticket_pesapal_currency_capabilities`.
- The applied migration statements were checked for the advanced permission keys above. Those exact keys do not occur in the recorded migration SQL.
- The permission rows have these recorded `created_at` batches: reconciliation approval on **23 November 2026**; currency and exchange-rate grants on **25 November 2026**; FX valuation/account-currency grants later on **25 November 2026**; fiscal-year and period-reopen grants on **26 November 2026**.
- The recovery, Preview and integration branches were checked for matching Accounting permission-seed migration files. No separate migration containing these grants was found.
- `20261214201500_accounting_financial_role_descriptions.sql` changes role descriptions only; it does not insert or update role-permission rows. `20261214113000_accounting_native_multicurrency_audit_actions.sql` changes the audit-action constraint, not role permissions.
- The permission table records the permission key, description and row creation timestamp, but not a migration version or actor identity for each grant. The timestamps do not prove whether the rows were added through the SQL Editor, another direct database operation or an unrecorded script. The exact original SQL and actor cannot be reconstructed from the migration ledger alone.

Do not delete, revoke or recreate these live Staging grants merely to make the migration history look tidy. The right repair is a reviewed, forward-only source migration that reproduces the verified role-to-permission matrix for future environments, with preflight checks and PostgreSQL 17 tests. It must be created and tested separately; it has not been generated or applied in this audit.

### RPC-level security inspection on Staging

The following live RPC definitions were inspected read-only. Each is `SECURITY DEFINER`, pins `search_path` to empty, is not executable by `anon`, and is executable by `authenticated`:

- `accounting_reopen_period(uuid,text)`
- `accounting_approve_exchange_rate(uuid)`
- `accounting_approve_fx_valuation(uuid)`
- `accounting_approve_reconciliation_v2(uuid)`
- `accounting_prepare_fiscal_year_close(uuid,date,text)`
- `accounting_finalize_fiscal_year_close(uuid,text)`

The inspected approval/reopen controls include:

- Exchange-rate approver must differ from the rate creator.
- FX-valuation approver must differ from both preparer and submitter.
- Reconciliation approver must differ from both preparer and submitter.
- Period reopening requires a 10–500 character reason, applies only to a closed (not locked) period, blocks reopening by the user who closed it, requires reverse-chronological reopening, blocks periods covered by prepared or completed fiscal-year close runs, and appends an audit record containing the reason.
- Fiscal-year preparation and finalization use separate permissions. Finalization requires a different user from the preparer and rechecks the approved/posted closing journal, period calendar, unresolved journals and source events, reconciliation coverage, FX valuation and ledger readiness.

These are source-definition inspections, not end-to-end execution tests. The SQL RPC paths still need disposable-database behavior tests using synthetic users for each role.

### Role-description differences requiring a decision

- Staging gives Treasurer `accounting.fx_valuation.manage`, but the current Treasurer description does not mention preparing or submitting FX valuations.
- Staging gives Accountant `accounting.fx_valuation.manage` and `accounting.fiscal_year.prepare`, while the latest Accountant description focuses on journals and authorized posting.
- Staging gives Finance Administrator `accounting.periods.reopen` as well as Financial Approver. The current Finance Administrator description refers generally to period management but does not explicitly explain that reopen grant. The Financial Approver description does explicitly describe reopening.
- The checked-in role seed grants some bill/expense permissions to roles whose latest descriptions say those workspaces are not part of the current release. Keep the dormant permissions from being mistaken for available UI workflows.

These are not automatic grounds to revoke permissions. Confirm the intended product role matrix first, then align descriptions, UI visibility and RPC availability with that approved matrix.
 
## Existing runtime-test coverage and remaining work

- `supabase/tests/accounting_trial_balance_behavior.sql` already contains disposable-fixture checks for role permissions, journal approval by a separate Financial Approver, posting by the original authorized preparer, reversals, report permissions and cross-church denial.
- Its header says it has not yet been executed by the reviewer, and no current GitHub Actions workflow runs it.
- The repository therefore has source-level checks and an executable SQL acceptance script, but the full Accounting permission/workflow contract is not yet a green CI gate.
- Staging RPC definitions and grants have now been inspected read-only, but full synthetic-user execution coverage is still required for Reconciliation V2, exchange-rate approval, FX-valuation approval, fiscal-year close/reopen and period reopening.

## Release recommendation

Keep the Accounting permission package in **review-only** status until a forward-only migration is prepared to reproduce the verified Staging grants, the role descriptions and active UI workflows are reconciled, and the Accounting SQL acceptance contract is executed successfully against a disposable database. Then test Finance Administrator, Accountant, Financial Approver, Treasurer, Budget Manager and Financial Viewer separately, including same-church, cross-church, inactive-user and blocked-user cases.

No Staging or Production changes are authorized by this audit.

## Addendum — 22 December 2026: permission recovery candidate generated and tested

The intended baseline was confirmed as the exact live Staging permission matrix, including Treasurer's `accounting.fx_valuation.manage` and Finance Administrator's `accounting.periods.reopen`.

A forward-only migration was generated with Supabase CLI v3.6.0:
`20261222143300_accounting_advanced_role_permissions_recovery.sql`.

The migration restores the 38 advanced role-permission pairs using role codes and insert-only conflict handling. It verifies all six active Finance roles and the expected key/description pairs. It also aligns the Accountant, Treasurer and Finance Administrator role descriptions with their existing grants; these are metadata-only updates and do not add or remove authority.

Disposable PostgreSQL 17 validation completed:
- A new Neon child replay branch was used; the 38 target pairs were removed only in that isolated branch to simulate the source-provenance gap.
- The exact generated migration restored all 38 expected pairs.
- `supabase/tests/accounting_advanced_role_permissions_contract.sql` passed after the first run.
- The exact migration was run a second time; it completed without duplicates, and the contract passed again. The final target-pair count remained 38.

A read-only Staging migration-ledger check still shows `20261222092730 event_ticket_pesapal_currency_capabilities` as the latest applied migration. This recovery candidate has **not** been applied to Staging or Production. Broader Accounting workflow acceptance and explicit Staging rollout approval remain separate release gates.

## Addendum — 22 December 2026: disposable Accounting workflow runtime acceptance

A dedicated runtime acceptance pass was completed in the disposable Neon PostgreSQL 17.12 child branch `bm-accounting-role-runtime-test-20261222`. The complete test matrix, detailed results and test identities are recorded in `docs/reviews/ACCOUNTING_FINANCE_RUNTIME_WORKFLOW_ACCEPTANCE_20261222.md`.

The exercised RPC workflows passed for independent exchange-rate approval, period reopening, fiscal-year preparation/finalization, budget approval, Reconciliation V2 approval, double-entry journal creation/approval/posting, and two full FX valuation cycles. Negative maker-checker paths rejected the creator/submitter/preparer even when the same synthetic user held multiple Finance roles. Six-role permission boundaries, blocked-user denial and cross-church isolation passed.

The main workflow sequence used synthetic JWT claims through the actual `SECURITY DEFINER` RPCs. In addition, an authenticated-role pass was completed: on the disposable Neon branch only, the `neondb_owner` connection temporarily received the SET option for `authenticated`, executed role checks, real RPC calls and direct RLS queries with `current_user = authenticated`, and then had that temporary membership fully revoked. The original role membership from `cloud_admin` was verified restored. The authenticated-role checks confirmed Church A/Church B isolation, blocked-user zero-row visibility, authorized Finance Admin/Financial Viewer reads, and RLS/FORCE RLS plus no direct authenticated INSERT/UPDATE/DELETE privileges on nine finance tables.

A read-only catalogue query also confirmed 20 relevant Finance workflow RPCs have `EXECUTE` for `authenticated` and no `EXECUTE` for `anon`.

**Remaining test boundary:** this Neon replay did not exercise Supabase Auth's `handle_new_user()` signup trigger or the full canonical membership/profile-link workflow. The existing `supabase/tests/accounting_trial_balance_behavior.sql` remains intended for a fresh disposable Supabase database executed as `postgres`; it was not run in this pass. Full browser/UI acceptance remains pending a fresh Vercel Preview.

No Staging or Production changes were made. PR #87 remains Draft and unmerged; the recovery migration has not been applied to Staging.


## Addendum — 22 December 2026: disposable Supabase integration workflow prepared

PR #87 now includes `.github/workflows/accounting-trial-balance-integration.yml`. The job is designed to boot a local disposable Supabase stack on a GitHub-hosted runner, rebuild the database using the repository migration tree, and execute `supabase/tests/accounting_trial_balance_behavior.sql` as `postgres`. The workflow contains no Staging or Production connection, credentials, or remote database command.

The workflow file has been committed to the PR branch, but its first GitHub Actions run has not yet been observed. It is therefore an automation harness **prepared, not a passing test result**. The existing Neon runtime acceptance remains separate from this fresh Supabase Auth/trigger integration gate.

## Addendum — 22 December 2026: further fresh-replay policy correction

The new isolated Supabase CI run exposed an invalid policy clause in the original profiles RLS migration: an `INSERT` policy used `USING`, whereas PostgreSQL requires `WITH CHECK`. The policy now uses `WITH CHECK (public.is_admin())`. This is a syntax/command-clause correction preserving the intended admin authorization predicate. The subsequent fresh replay and integration test remain pending and must pass before this acceptance gate is marked complete.
