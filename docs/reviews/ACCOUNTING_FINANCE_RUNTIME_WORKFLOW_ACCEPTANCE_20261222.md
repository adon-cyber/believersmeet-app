# Accounting & Finance Runtime Workflow Acceptance — 22 December 2026

## Purpose

Record the role and maker-checker workflow tests performed after recovering the verified 38-pair advanced Accounting permission baseline. These tests were executed only in a disposable Neon PostgreSQL 17.12 child branch. They did not access or modify BelieversMeet-Staging or Production.

## Test environment and identity

- Disposable Neon project: `BelieversMeet-Accounting-Final-Replay`.
- Disposable runtime test branch: `bm-accounting-role-runtime-test-20261222` (`br-lively-wildflower-bdix9yvz`).
- Parent: the repaired permission-catalogue replay branch. No Staging or Production rows were copied into this runtime fixture.
- Synthetic churches, profiles, finance role assignments, currencies, periods, accounts and accounting records were created only in the disposable branch.
- The full maker-checker workflow scenarios were exercised through the actual repository `SECURITY DEFINER` RPCs using synthetic `request.jwt.claim.sub` / `request.jwt.claims` identities and the real `auth.uid()`-based authorization helpers. Those full workflow calls used the Neon owner connection (`neondb_owner`, `rolsuper=false`, `rolbypassrls=true`).
- A separate authenticated-role pass was also completed. The Neon owner initially lacked the SET option on its `authenticated` role membership. In this disposable branch only, I temporarily granted the SET option, ran the authorization/RLS checks with `SET LOCAL ROLE authenticated` and verified `current_user = authenticated`, then revoked the temporary membership grant by its grantor. A final catalog check confirmed the original `cloud_admin` membership was the only remaining membership row, with its original admin/inherit/set options unchanged.
- The actual authenticated-role pass checked the six role boundaries, blocked-user denial, cross-church isolation, successful Finance Administrator rate creation, Financial Viewer and other-church denial of the approval RPC, independent Financial Approver approval, and direct RLS row visibility.
- Neon does not reproduce the Supabase Auth `handle_new_user()` signup-trigger path in this replay. Synthetic profile rows were inserted directly in the disposable database; live-user signup and guarded profile-link acceptance were not tested here.

## Role boundary results

The six approved Finance roles were checked against the actual `has_church_financial_permission(church_id, permission_key)` function. These checks passed both in the synthetic JWT RPC pass and again under `SET ROLE authenticated`:

| Role | Runtime checks |
|---|---|
| Finance Administrator | Currency management, native-account currency configuration, FX valuation management, fiscal-year finalization and period reopening allowed; independent exchange-rate, FX-valuation and reconciliation approval not granted to the single-role fixture. |
| Accountant | FX valuation management, exchange-rate reading and fiscal-year preparation allowed; FX-valuation and reconciliation approval denied. |
| Treasurer | FX valuation management, reconciliation management and budget approval allowed; FX-valuation approval denied. |
| Financial Approver | Exchange-rate, FX-valuation, reconciliation and journal approval plus period reopening allowed; journal creation, FX preparation and fiscal-year finalization denied. |
| Budget Manager | Budget management and submission allowed; budget approval denied. The authenticated-role assertion used a separate single-role Budget Manager fixture, distinct from the multi-role self-approval negative-test user. |
| Financial Viewer | Currency/rate/FX read access allowed; currency management, FX management, reconciliation approval and period reopening denied. |

Additional checks confirmed:
- A blocked Financial Approver profile had no effective financial permission.
- Church A's Finance Administrator could not use the helper to obtain Church B permissions.
- Church B's Finance Administrator could not obtain Church A permissions.
- Under the authenticated SQL role, a Church B administrator was denied the Church A exchange-rate approval RPC, and a Church A Financial Viewer was denied that approval RPC.

## Maker-checker and workflow results

| Workflow | Positive path | Negative path / separation | Outcome |
|---|---|---|---|
| Exchange rates | Finance Administrator created a draft rate; a separate Financial Approver approved it. | A creator who also held an approver role was denied when trying to approve their own rate. A Financial Viewer and a different church's administrator were denied the approval RPC under `SET ROLE authenticated`. | Passed |
| Period reopening | Financial Approver reopened an eligible closed period with a reason. | The user recorded as the period closer was denied when attempting to reopen that same period. | Passed |
| Fiscal-year close | Accountant prepared the FY2025 close; a separate Finance Administrator finalized it. | A dual-role preparer/approver was denied when attempting to finalize their own FY2024 close. | Passed |
| Budgets | Budget Manager created a budget, supplied all 12 monthly allocations and submitted it; Financial Approver approved it. | The submitter was additionally assigned the Financial Approver role for the negative test, but still could not approve their own budget. | Passed |
| Reconciliation V2 | Treasurer prepared and submitted a cash-count reconciliation; Financial Approver independently approved it after RPC snapshot checks. | A Finance Administrator who prepared/submitted another reconciliation was denied when attempting self-approval, even though the fixture also held Financial Approver. | Passed |
| Double-entry journal | Finance Administrator created and submitted a journal; Financial Approver approved it; Finance Administrator posted it. | Journal approval was performed by a distinct identity from the journal creator. | Passed |
| FX valuation — Finance Administrator/Financial Approver dual-role fixture | A USD 100 position was valued using an approved closing rate of UGX 3,800/USD; the UGX 10,000 revaluation journal was generated and posted. | The user who prepared/submitted the valuation was denied when attempting to approve it, despite also holding Financial Approver. A separate Financial Approver approved it. | Passed |
| FX valuation — Treasurer | Treasurer prepared, calculated, submitted and generated a second valuation using an approved closing rate of UGX 4,000/USD; a Finance Administrator posted the generated journal. | A separate Financial Approver approved the Treasurer's valuation. | Passed |

### FX valuation reconciliation details

The first cycle used a synthetic USD cash/bank monetary position:
- Before valuation: USD 100 native balance, UGX 370,000 functional carrying amount.
- Approved January closing rate: UGX 3,800 per USD.
- Calculated target: UGX 380,000.
- Revaluation adjustment: UGX 10,000.
- Result: FX run and generated revaluation journal both reached `posted`.

The Treasurer cycle used the subsequent position snapshot:
- Before valuation: USD 100 native balance, UGX 380,000 functional carrying amount.
- Approved November closing rate: UGX 4,000 per USD.
- Calculated target: UGX 400,000.
- Revaluation adjustment: UGX 20,000.
- Result: FX run and generated revaluation journal both reached `posted`.

Final disposable FX position: USD 100 native balance, UGX 400,000 functional carrying amount, position version 3.

## Authenticated-role RLS and table privilege checks

The authenticated-role pass directly queried the RLS-protected accounting tables:
- Church A Finance Administrator could read Church A exchange rates and journals.
- Church A Financial Viewer could read Church A exchange rates and FX valuation runs.
- Church B Finance Administrator saw zero Church A rows for exchange rates, budgets and reconciliations.
- The blocked user saw zero Church A rows for exchange rates and journals.

The following nine finance tables had RLS and FORCE RLS enabled. Authenticated had SELECT but no direct INSERT, UPDATE or DELETE privilege on each:
- `accounting_budget_allocations`
- `accounting_budgets`
- `accounting_exchange_rates`
- `accounting_fx_valuation_items`
- `accounting_fx_valuation_runs`
- `accounting_journals`
- `accounting_periods`
- `accounting_reconciliation_statements`
- `accounting_reconciliations`

This supports the intended model: financial data is read through scoped RLS and mutations go through the controlled RPC workflows rather than direct table writes.

## Execute privilege inspection

A read-only privilege query checked 20 workflow RPCs across journals, budgets, exchange rates, reconciliation, FX valuation, fiscal-year close and period reopening. All 20 returned:
- `authenticated_execute = true`
- `anon_execute = false`

## Remaining acceptance gates

1. The dedicated workflow `.github/workflows/accounting-trial-balance-integration.yml` has been added to PR #87. It starts a **local disposable Supabase stack on a GitHub-hosted runner**, applies the repository migration tree from scratch with `supabase db reset --local --no-seed`, and runs `supabase/tests/accounting_trial_balance_behavior.sql` as `postgres`. It does not link to or authenticate against any cloud Supabase project. The first Actions execution is still pending; no run was returned for the connector-authored workflow commit, so this gate is **not yet passed**.
2. After the Trial Balance/Auth integration workflow passes, expand automated CI coverage to include the broader runtime scenarios already exercised on Neon: exchange-rate approval, period reopen, fiscal-year close, budget approval, Reconciliation V2, journal approval/posting and FX valuation maker-checker cycles. Those broader workflows are not yet part of the new CI job.
3. Complete browser/UI acceptance for Finance Administrator, Accountant, Treasurer, Financial Approver, Budget Manager and Financial Viewer when a fresh Vercel Preview is available.
4. Review PR #87 and keep it Draft until the remaining gates are complete. The migration repair has not been applied to Staging.

## Safety boundary

No Staging migration was applied. No Production database or configuration was changed. The temporary Neon role membership change was confined to the disposable runtime test branch and was fully revoked; the original membership options were verified restored. All synthetic runtime test data remains only in the disposable Neon branch identified above.

## Additional clean-replay finding — 22 December 2026

The disposable local Supabase replay progressed through the initial schema, initial RLS policies, admin helper, and profiles table, then detected an invalid INSERT policy in `202607281231_rls_policies_for_profiles.sql`: PostgreSQL permits only `WITH CHECK` for an INSERT policy, not `USING`. The admin profile INSERT policy was corrected to `WITH CHECK (public.is_admin())`. The fresh migration replay and Trial Balance behavior test are pending another CI execution; this correction is not yet marked passed.
