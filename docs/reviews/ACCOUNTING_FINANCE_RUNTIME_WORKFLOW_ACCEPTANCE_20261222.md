# Accounting & Finance Runtime Workflow Acceptance — 22 December 2026

## Purpose

Record the role and maker-checker workflow tests performed after recovering the verified 38-pair advanced Accounting permission baseline. These tests were executed only in a disposable Neon PostgreSQL 17.12 child branch. They did not access or modify BelieversMeet-Staging or Production.

## Test environment and identity caveat

- Disposable Neon project: `BelieversMeet-Accounting-Final-Replay`.
- Disposable runtime test branch: `bm-accounting-role-runtime-test-20261222` (`br-lively-wildflower-bdix9yvz`).
- Parent: the repaired permission-catalogue replay branch. No production or Staging rows were copied into this runtime fixture.
- Synthetic churches, profiles, finance role assignments, currencies, periods, accounts and transactions were created in the disposable branch.
- RPC tests set synthetic `request.jwt.claim.sub` and `request.jwt.claims` values and invoked the repository's actual `SECURITY DEFINER` functions. The tests exercised the `auth.uid()` identity and the real church-scoped financial role/permission lookup.
- The connection role was `neondb_owner` (`rolsuper=false`, `rolbypassrls=true`). Although the connection role is a member of `authenticated`, PostgreSQL denied `SET ROLE authenticated`. Therefore these results are **not** a proof of normal authenticated-role RLS execution. The role-helper and RPC authorization logic was tested using synthetic JWT claims, but policy behavior under the actual Supabase `authenticated` SQL role must still be tested in a Supabase-controlled disposable database.
- Neon does not reproduce the Supabase Auth `handle_new_user()` signup-trigger path in this replay. Synthetic profile rows were inserted directly in the disposable database; live-user signup and guarded profile-link acceptance were not tested here.

## Role boundary results

The six approved Finance roles were checked against the actual `has_church_financial_permission(church_id, permission_key)` function:

| Role | Runtime checks |
|---|---|
| Finance Administrator | Currency management, native-account currency configuration, FX valuation management, fiscal-year finalization and period reopening allowed; independent exchange-rate, FX-valuation and reconciliation approval not granted to this single-role fixture. |
| Accountant | FX valuation management, exchange-rate reading and fiscal-year preparation allowed; FX-valuation and reconciliation approval denied. |
| Treasurer | FX valuation management, reconciliation management and budget approval allowed; FX-valuation approval denied. |
| Financial Approver | Exchange-rate, FX-valuation, reconciliation and journal approval plus period reopening allowed; journal creation, FX preparation and fiscal-year finalization denied. |
| Budget Manager | Budget management and submission allowed; budget approval denied. |
| Financial Viewer | Currency/rate/FX read access allowed; currency management, FX management, reconciliation approval and period reopening denied. |

Additional checks confirmed:
- A blocked Financial Approver profile had no effective financial permission.
- Church A's Finance Administrator could not use the helper to obtain Church B permissions.
- Church B's Finance Administrator could not obtain Church A permissions.

## Maker-checker and workflow results

| Workflow | Positive path | Negative path / separation | Outcome |
|---|---|---|---|
| Exchange rates | Finance Administrator created a draft rate; a separate Financial Approver approved it. | A creator who also held an approver role was denied when trying to approve their own rate. | Passed |
| Period reopening | Financial Approver reopened an eligible closed period with a reason. | The user recorded as the period closer was denied when attempting to reopen that same period. | Passed |
| Fiscal-year close | Accountant prepared the FY2025 close; a separate Finance Administrator finalized it. | A dual-role preparer/approver was denied when attempting to finalize their own FY2024 close. | Passed |
| Budgets | Budget Manager created a budget, supplied all 12 monthly allocations and submitted it; Financial Approver approved it. | The submitter was additionally assigned the Financial Approver role for the negative test, but still could not approve their own budget. | Passed |
| Reconciliation V2 | Treasurer prepared and submitted a cash-count reconciliation; Financial Approver independently approved it after RPC snapshot checks. | A Finance Administrator who prepared/submitted another reconciliation was denied when attempting self-approval, even though the fixture also held Financial Approver. | Passed |
| Double-entry journal | Finance Administrator created and submitted a journal; Financial Approver approved it; Finance Administrator posted it. | Journal approval was performed by a distinct identity from the journal creator. | Passed |
| FX valuation — Finance Administrator/Financial Approver dual-role fixture | A USD 100 position was valued using an approved closing rate of UGX 3,800/USD; the UGX 10,000 revaluation journal was generated and posted. | The user who prepared/submitted the valuation was denied when attempting to approve it, despite also holding Financial Approver. A separate Financial Approver approved it. | Passed |
| FX valuation — Treasurer | Treasurer prepared, calculated, submitted and generated a second valuation using an approved closing rate of UGX 4,000/USD; Finance Administrator posted the generated journal. | The separate Financial Approver approved the Treasurer's valuation. | Passed |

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

## Execute privilege inspection

A read-only privilege query checked 20 workflow RPCs across journals, budgets, exchange rates, reconciliation, FX valuation, fiscal-year close and period reopening. All 20 returned:
- `authenticated_execute = true`
- `anon_execute = false`

This verifies the catalogue of function execute privileges, not a successful SQL `SET ROLE authenticated` execution; the connection role could not switch into that role as noted above.

## Remaining acceptance gates

1. Run the broader Accounting behavior suite against a **fresh disposable Supabase database** as `postgres`, so the real Auth trigger, grants and RLS policies are exercised. The existing `supabase/tests/accounting_trial_balance_behavior.sql` is intended for that environment; it was not run as part of this Neon replay.
2. Repeat the role and RPC acceptance under the actual Supabase `authenticated` role, and add the synthetic-user test fixture to a dedicated automated Supabase/PostgreSQL CI workflow if the fresh-environment replay proves stable.
3. Complete browser/UI acceptance for Finance Administrator, Accountant, Treasurer, Financial Approver, Budget Manager and Financial Viewer when a fresh Vercel Preview is available.
4. Review PR #87 and keep it Draft until the remaining gates are complete. The migration repair has not been applied to Staging.

## Safety boundary

No Staging migration was applied. No Production database or configuration was changed. The runtime test data exists only in the disposable Neon branch identified above.
