# Native Multicurrency Recovery — Clean Replay Results

**Date:** 14 December 2026  
**Repository:** `adon-cyber/believersmeet-app`  
**Branch:** `work/accounting-multicurrency-source-recovery-20261214`  
**Pull request:** [#35 — Accounting: recover native multicurrency Staging source](https://github.com/adon-cyber/believersmeet-app/pull/35)  
**Status:** The tracked Accounting baseline and recovered migration chain replayed successfully from an empty PostgreSQL database. A follow-up FX-valuation-reversal constraint fix was applied and structurally tested on a child branch of that clean replay. PR remains draft pending final GitHub CI and Preview/browser acceptance.

## Delivered migration package

The recovered Staging definitions have been separated from the forensic reference snapshots and converted into timestamped migrations:

1. `20261209091853_accounting_recovered_support_foundation.sql` — restores the 11 missing Accounting support tables, constraints, indexes, RLS, policies, table grants and immutable/audit triggers. A church-scoped journal-line key supports the recovered reconciliation relationship.
2. `20261209091854_accounting_native_multicurrency_foundation.sql` — adds six native currency/FX tables; extends settings, accounts, journals and journal lines; installs account/rate/position/valuation guards and controlled RPCs; and performs a guarded legacy backfill.
3. Existing `20261209091855_prevent_event_ticket_checkout_without_accounting_readiness.sql` — follows the native foundation because it depends on the church currency and approved-rate objects.
4. `20261209091856_accounting_native_journal_and_fx_workflows.sql` — installs the Staging-aware journal create/update/submit/approve/post/reverse functions, the FX valuation lifecycle, the new-account initialization bootstrap correction, and the role-permission delta.
5. Existing `20261209091858_allow_member_to_recheck_own_event_ticket_payment.sql`.
6. Existing `20261211142152_accounting_threshold_iso_4217_precision.sql`.
7. `20261211142153_accounting_reconciliation_fiscal_close_and_event_ticket_workflows.sql` — restores reconciliation, fiscal close, event-ticket accounting, reporting currency and the multicurrency-aware Trial Balance; adds source-event currency precision snapshots, their guarded backfill and trigger, and the expanded audit entity allow-list.
8. Existing `20261213202455_accounting_native_multicurrency_feature_gate.sql` — retained and corrected with missing function terminators so its two functions and following owner/ACL statements execute as separate SQL statements.
9. Existing `20261214113000_accounting_native_multicurrency_audit_actions.sql`.
10. `20261214170000_accounting_fx_valuation_reversal_snapshot_fix.sql` — narrowly permits zero-native `reversal_snapshot` rows only when linked to their original journal line; the existing compatibility trigger and snapshot validator verify that the source line is an FX revaluation.

All recovery DDL and data changes are transaction-wrapped. The source-event backfill uses the ISO minor-unit catalogue for payment events and the immutable ticket-order precision snapshot for ticket events. It aborts when ticket-order evidence is missing or ambiguous.

## Legacy ledger preservation rules

The migration does not infer foreign currency from an exchange-rate row or payment currency. Existing ledger accounts inherit only their church's functional currency. Historic journal lines inherit the linked account currency and existing debit/credit amounts as native amounts. Reversal rows are classified separately and must resolve to exactly one inverse source line in their original journal; ambiguous or missing lineage aborts the migration. Transaction-currency snapshots and FX opening positions are not manufactured.

The new-church initialization guard permits its pre-completion exception only inside the controlled initializer and only for system accounts. The native multicurrency gate remains disabled by default.

## Empty-database replay

The full tracked Accounting migration baseline and all recovered migrations were applied in timestamp/dependency order to a newly created, separate Neon PostgreSQL 17 project:

- Project: `BelieversMeet-Accounting-Final-Replay-20261214`
- Project ID: `steep-river-41729874`
- Branch: `bm-accounting-final-replay`

Only a minimal disposable Supabase-compatible Auth, churches, profiles, transactions and ticket-order scaffold was created before replay. No Supabase Staging or Production database was used for writes. The migrations were executed one at a time inside transactions. Every migration in the chain completed successfully.

The pre-fix empty replay was compared by catalogue hashes to the separately assembled Staging-matched Neon recovery reference. It matched exactly. The follow-up reversal correction keeps all object counts unchanged and intentionally changes only `accounting_journal_lines_account_native_amount_chk`; the other 420 Accounting constraints remain identical. The follow-up migration was then applied to a child branch of the clean replay and its catalogue/security assertions passed:

| Catalogue group | Final replay | Staging-matched reference | Result |
|---|---:|---:|---|
| Accounting tables | 34 | 34 | Match |
| Accounting columns | 494 | 494 | Match |
| Constraints | 421 | 421 | 1 intentional reversal-guard correction; 420 exact matches |
| Indexes | 152 | 152 | Match |
| Triggers | 45 | 45 | Match |
| Accounting tables with RLS metadata | 34 | 34 | Match |
| Policies | 32 | 32 | Match |
| Accounting function signatures | 123 | 123 | Match |
| Financial role/permission grants | 139 | 139 | Match |

Hash comparisons matched for columns/defaults/nullability/precision, all constraints before the follow-up fix, index definitions, trigger definitions, RLS/forced-RLS flags, policy expressions, function bodies/owners/SECURITY DEFINER/search_path/EXECUTE ACLs, and table owner/ACLs. After the follow-up migration, only the single documented native-amount check definition differs; object counts and all other catalogues remain unchanged.

## Automated database assertions

`supabase/tests/accounting_native_multicurrency_recovery_behavior.sql` passed on a child branch after the follow-up migration (run with `SET ROLE postgres`). It verifies the expected table/function/permission counts; forced RLS on all six native multicurrency tables; no browser SELECT policy or direct SELECT grant on the internal FX position ledger; creator self-approval rejection in the exchange-rate approval routine; separate valuation preparer/submitter checks; journal posting locks and versions FX positions; controlled valuation-run mutations; postgres ownership/SECURITY DEFINER/empty search_path and authenticated-only public RPC execution; internal-only helper execution; source-event precision column/FK/trigger and audit allow-lists; the guarded zero-native FX valuation reversal constraint/trigger pairing; and a disabled-by-default feature gate with no fabricated FX position or valuation rows.

The migration-source static assertions also passed when checked against the committed files.

## Remaining release gates

The database foundation and clean-install replay are complete. The following release validation is still required before marking these PRs ready for merge:

- Run `node --test tests/*.test.cjs` and the tracked JavaScript syntax checks through GitHub Actions. The current CI workflow is filtered to PRs targeting `staging`; PR #35 is intentionally stacked on the multicurrency UI branch, so no GitHub Actions run was triggered for this head.
- Deploy a fresh Vercel Preview and complete browser acceptance for Finance Administrator and Financial Approver setup/approval, journal posting/reversal, reconciliation and FX valuation. A fresh Preview has previously been blocked by the team's daily deployment quota.
- The exchange-rate self-approval negative test passed: the actual approval RPC rejected the creator and left the rate in draft.
- The focused correction/revision-history test passed: creator edits were audited, the approved parent remained immutable, a new revision superseded it, independent approval succeeded, and duplicate correction from the old parent was rejected.
- Concurrent position posting passed: two approved journals built against the same position version were posted concurrently; one succeeded and one returned the expected stale-snapshot `40001`, with only one position increment.
- All tested valuation terminal paths passed: normal journal posting, zero-adjustment completion, cancellation, and exact reversal. The reversal test exposed a latent zero-native constraint mismatch; migration `20261214170000` fixes only that constraint, keeps the original-line trigger guard, and passed the structural test on a child branch of the clean replay.
- A fresh Vercel Preview and browser acceptance are still pending because of the current deployment quota and the intentional `work/*` ignore rule. Use a dedicated eligible `preview/*` branch when the quota clears.
- Prepare and separately approve a Staging rollout with backup, verification and rollback steps.

## Environment protection

All writes described here were confined to the two dedicated Neon recovery/replay projects. The earlier Staging source extraction was read-only. Supabase Staging received no migration application or data writes during this recovery package work. Supabase Production was not accessed or changed. No PR was merged, no Vercel deployment was created, and the church multicurrency feature gate was not enabled.
