# Native Multicurrency Staging Snapshot – Recovery Materials

**Captured:** 14 December 2026  
**Source:** BelieversMeet Staging, project `namosoubpvwbspuczzqj`  
**Branch:** `work/accounting-multicurrency-source-recovery-20261214`  
**Base:** `work/accounting-multicurrency-setup-ui-20261214`

## Read this first

Every SQL file in this directory is a **reference snapshot**, not a migration. The files preserve the inspected final Staging schema/function state. They are not safe to execute against Staging or Production and must not be copied into executable migrations without completing the checks below.

The original historical migration names/timestamps and exact original backfill script were not recoverable. The reviewed executable reconstruction is now available in `supabase/migrations/` and has been replayed in chronological order on a new empty Neon PostgreSQL 17 project. See `docs/accounting-native-multicurrency-clean-replay-results-20261214.md` for the replay and exact catalogue-hash comparison. The files in this directory remain reference evidence only.


## Executable reconstruction now available

The timestamped migrations that reconstruct these objects are:
- `20261209091853_accounting_recovered_support_foundation.sql`
- `20261209091854_accounting_native_multicurrency_foundation.sql`
- `20261209091856_accounting_native_journal_and_fx_workflows.sql`
- `20261211142153_accounting_reconciliation_fiscal_close_and_event_ticket_workflows.sql`
- `20261214170000_accounting_fx_valuation_reversal_snapshot_fix.sql` — allows zero-native FX valuation reversal snapshots only when linked to their original journal line and verified by the existing compatibility trigger.

They are ordered around the tracked checkout-readiness, threshold-precision, feature-gate and audit-action migrations. Do not execute any reference file in this folder. The executable package and current release gates are documented in the clean replay report above.

## Files

| File | Contents |
|---|---|
| `01-currency-and-fx-configuration-reference.sql` | Church-enabled currency table, exchange-rate history, fund FX account mapping, indexes, RLS, policies, observed triggers |
| `02-positions-and-valuation-reference.sql` | FX account/fund positions, valuation runs and items, constraints, indexes, RLS and policies |
| `03-existing-ledger-extensions-reference.sql` | Final-state extension inventory for accounting settings, accounts, journal lines and journals; highlights unresolved backfills |
| `04a-currency-and-monetary-rpcs-reference.sql` | Currency enable/disable, monetary account configuration, FX account mapping RPCs |
| `04b-exchange-rate-and-fx-guards-reference.sql` | Rate creation/edit/correction/approval, rate selection, mutation and account mapping guards |
| `04c-currency-and-position-guards-reference.sql` | Currency/account/position guard and seed functions |
| `04d-journal-and-valuation-guards-reference.sql` | Native compatibility/precision guards and FX valuation lifecycle guard/sync functions |
| `04e-journal-native-snapshot-validator-reference.sql` | Exact live native journal snapshot validator |
| `04f-native-journal-line-builder-reference.sql` | Exact live server-side native journal line builder |
| `04g-journal-submit-approve-reference.sql` | Exact live journal submission and approval RPCs |
| `04h-journal-posting-reference.sql` | Exact live atomic journal posting RPC |
| `04i-journal-reversal-reference.sql` | Exact live native/functional snapshot reversal RPC |
| `04j-draft-journal-update-reference.sql` | Exact live draft journal update RPC |
| `06-tracked-migration-override-analysis.md` | Compares tracked accounting journal function bodies against live Staging definitions |
| `07-existing-neon-test-branch-assessment.md` | Read-only assessment of the existing Neon compile3 and backfill-test branches |
| `08-staging-backfill-evidence-and-design.md` | Actual Staging legacy account/journal profile and a candidate safe backfill design |
| `09-existing-accounting-security-and-catalog-diff.md` | Live Staging RLS, policies, grants and full base-table trigger/security inventory for the four extended accounting tables |
| `10-remaining-completion-checklist.md` | Ordered work plan, validation blockers and release completion criteria |
| `05a-fx-valuation-prepare-submit-approve-reference.sql` | FX valuation preparation, submission and independent approval |
| `05b-fx-valuation-calculation-reference.sql` | FX valuation calculation |
| `05c-fx-valuation-snapshot-validator-reference.sql` | FX valuation snapshot validation |
| `05d-fx-valuation-journal-and-terminal-actions-reference.sql` | Valuation journal generation, no-adjustment completion and cancellation |

| `11-additional-staging-accounting-tables-reference.sql` | Final column definitions for 11 additional Staging Accounting tables missing from tracked migration history |
| `12-additional-accounting-security-constraints-reference.sql` | Constraints, indexes, RLS/policies, triggers and grants for those 11 tables |
| `13-event-ticket-snapshot-trigger-function-reference.sql` | Event-ticket snapshot currency precision trigger function |
| `14a-event-ticket-receipt-trigger-function-reference.sql` | Event-ticket posted receipt trigger function |
| `14-existing-ledger-constraints-indexes-triggers-reference.sql` | Staging delta for constraints, indexes and triggers on the four extended ledger tables |
| `14b-source-event-currency-precision-guard-reference.sql` | Source-event ISO currency precision guard |
| `15a-reconciliation-account-and-statement-functions-reference.sql` | Reconciliation account and statement RPCs |
| `15b-reconciliation-workflow-functions-reference.sql` | Reconciliation prepare/submit/approve/match/complete/cancel workflow RPCs and helpers |
| `15c-fiscal-close-and-fund-mapping-functions-reference.sql` | Fiscal-year close and fund net-asset mapping functions |
| `15d-event-ticket-accounting-functions-reference.sql` | Event-ticket accounting readiness, mapping and journal workflow functions |
| `15e-reporting-currency-function-reference.sql` | Reporting-currency update RPC |
| `15f-trial-balance-live-reference.sql` | Live Staging multicurrency-aware trial balance function |
| `15g-accounting-initialization-system-account-bootstrap-fix-candidate.sql` | Candidate fix for fresh Accounting setup system-account bootstrap; Neon-tested only |
| `15h-role-permission-catalogue-delta-reference.sql` | Exact role-permission catalogue delta to reproduce Staging's 139 grants |
| `16-neon-integration-test-results-20261214.md` | Full Neon integration results and current completion blockers |

Feature-gate migration `20261213202455_accounting_native_multicurrency_feature_gate.sql` and audit-action migration `20261214113000_accounting_native_multicurrency_audit_actions.sql` remain in the tracked migration directory and are not duplicated here.

## Dependency order for a future clean reconstruction

This is a dependency guide, not an approved migration sequence.

1. Existing accounting base: churches, settings, accounts, funds, periods, journals, journal lines, audit log, financial permission helpers.
2. Existing ISO currency catalogue: `accounting_currency_catalog` and `accounting_currency_minor_unit`.
3. Church currency enablement and account currency metadata; create and seed the church currency rows before enforcing currency foreign keys on existing settings/accounts.
4. Exchange-rate table and approved-rate functions.
5. Fund-specific FX mapping.
6. Foreign account/fund position table and controlled position guards.
7. Journal-line native/transaction/position snapshot columns and journal processing RPC updates.
8. FX valuation runs/items, lifecycle RPCs and circular journal/run linkage constraints.
9. Keep the already tracked feature-gate and audit-action migrations after their prerequisites exist.
10. Apply `20261214170000_accounting_fx_valuation_reversal_snapshot_fix.sql` after the journal/FX compatibility trigger and snapshot validator are installed.

The exact original ordering must still be checked against a clean build from the tracked baseline. In particular, `accounting_fx_valuation_runs.generated_journal_id` points to journals, while `accounting_journals.fx_valuation_run_id` points back to valuation runs. One side of that link will need to be attached after both tables and their keys exist.

## Mandatory backfill investigation

Before any executable migration can be written:

- **Accounts:** establish the exact original derivation for `accounting_accounts.currency_code`. It likely follows each church's functional currency, but that is an inference, not recovered source.
- **Journal lines:** determine how existing functional-currency rows receive account currency, account debit/credit amounts, identity rate basis, and effective-date snapshots. Check for any old foreign-currency rows and recover their true source denomination/rate.
- **FX positions:** derive opening positions only from posted journal line history and reconcile them to each account/fund/currency. Do not seed balances from guesses or from current balances without a tie-out.
- **Foreign transaction fields:** determine whether historic source events contain enough evidence to reconstruct transaction-currency snapshots.
- **Audit log:** confirm the exact current constraint state and migration order for the allowed FX actions.
- **Grants and owners:** compare function owner, security-definer setting, empty search_path and exact EXECUTE ACLs in every reference file with a clean database restore.

## Security properties that must remain

- All six native multicurrency tables have RLS enabled and forced.
- `accounting_fx_account_fund_positions` has no direct client policy or table grant. Keep it inaccessible to the browser.
- Currency/rate/config/valuation read policies require their specific church financial permissions.
- No client INSERT/UPDATE/DELETE access to these tables.
- User-facing privileged RPCs must be owned by `postgres`, use the observed safe `search_path = ""`, revoke default PUBLIC/anon execution, and grant authenticated execution only where observed.
- Internal trigger and validator functions must not be granted directly to API roles.
- Keep the approved-rate history append-only and require different creators/approvers.
- Keep valuation and journal snapshot revalidation, row locks, and atomic position updates.

## Required validation before proposing an executable PR

1. Build a disposable database from the tracked base migrations through the currency catalogue.
2. Apply a manually curated candidate recovery sequence **only to that disposable database**, after the missing data backfills have explicit logic.
3. Compare catalogues against this reference: columns/defaults/not-null, constraints, indexes, triggers, policies, RLS force flags, table grants, function definitions, owners and EXECUTE grants.
4. Run existing project static tests, plus migration-specific SQL tests for backfills, self-approval blocks, FX revisions, position locks, snapshot validation, journal posting/reversal and valuation lifecycle. Revision-history, concurrent-position, no-adjustment, cancellation and exact FX valuation reversal runtime tests have now passed in disposable Neon branches.
5. Confirm no test can enable native multicurrency on the live Staging church or affect production financial records.
6. Review migration ledger version/name mismatch for audit actions independently; do not mutate live migration history as part of recovery.

## Current protection status

- No DDL/DML was run against Staging.
- No feature-gate activation was attempted.
- No migration was applied to Staging.
- No Production database, deployment, merge or release was touched.
- Only this isolated GitHub recovery branch received audit and reference snapshot files.


## Tracked-source comparison results

The live Staging bodies of six functions created in the tracked base migration
`20261121100000_accounting_double_entry_journals.sql` differ from their
tracked versions:

- `accounting_replace_journal_lines`
- `accounting_submit_journal`
- `accounting_approve_journal`
- `accounting_post_journal`
- `accounting_reverse_journal`
- `accounting_update_draft_journal`

The live `accounting_create_journal` body matches the tracked definition.
The exact live overrides have been preserved in the relevant reference files.

The two feature-gate functions are exact body matches between the live database
and the checked-in `20261213202455_accounting_native_multicurrency_feature_gate.sql`.
The current live `accounting_audit_log_action_chk` value list also matches all
71 values in the checked-in audit-actions migration and in the same order.
The migration ledger version/name mismatch remains a separate open bookkeeping
item (ledger version `20261214082803`, checked-in filename version
`20261214113000`).


## Read-only Neon validation findings

Your existing Neon `bm-multicurrency-recovery-compile3-20261214` branch exactly matches the live Staging catalogue for all six new native multicurrency tables (columns/defaults/nullability, constraints, indexes, triggers, forced RLS and policies). Normalized function-body hashes also match for 28 important currency/FX/valuation/journal guard and workflow functions.

The compile3 branch is **not** a complete Staging clone. It is missing `accounting_submit_journal`, `accounting_approve_journal`, and `accounting_update_draft_journal`; and its four existing accounting tables differ in columns, defaults, nullability, constraints/indexes/triggers and RLS/policies. See `07-existing-neon-test-branch-assessment.md` for details.

The separate `bm-multicurrency-backfill-test-20261214` branch contains a small legacy accounting fixture, but it is not a full Staging baseline. Its `journal_lines.fund_id` is nullable whereas Staging has it NOT NULL, and several journal/settings defaults differ. Use it only for limited reasoning about identity backfills.

## Live Staging backfill evidence

Staging currently has 74 UGX accounts, 20 journal lines (18 functional identity and 2 reversal snapshots), no native FX positions or valuation runs, no foreign-currency account balances, and no non-null transaction-currency journal lines. Current functional-identity lines reconcile exactly to the legacy debit/credit values, use 1:1 identity conversion and have an effective date equal to the journal date. Full details and candidate treatment are documented in `08-staging-backfill-evidence-and-design.md`.


**Important limitation:** `03-existing-ledger-extensions-reference.sql` is a partial reference sketch of selected multicurrency additions to four existing Accounting tables. It is not a complete final-state DDL or full migration delta. Base accounting constraints, RLS/policies, grants and non-FX triggers remain part of the existing tracked Accounting foundation and are documented in file 09. Do not execute file 03.


## Dedicated Neon integration results (14 December 2026)

The project `BelieversMeet-Multicurrency-Recovery-20261214` now reproduces the 34 Staging Accounting tables exactly across column definitions/defaults, constraints, indexes, triggers, forced RLS, policies and table grants. All 123 `accounting_%` function signatures are present, with matching bodies/ACLs except the intentional `accounting_guard_account_currency()` candidate bootstrap fix. The role-permission catalogue matches all 139 Staging grants by per-role hash.

Synthetic tests passed for:
- fresh Accounting setup (34 system accounts, 12 periods) using the candidate bootstrap fix;
- legacy functional identity and reversal snapshot backfill, including NOT NULL enforcement;
- UGX journal creation, submission, independent approval, posting and reversal;
- USD native account setup, rate entry/independent approval, fund FX mapping and feature-gate readiness;
- USD100 inflow at 3,700 UGX/USD;
- 31 December 2026 valuation at 3,800 UGX/USD, yielding and posting a UGX10,000 unrealized gain;
- USD20 outflow using 3,600 moving-average carrying rate vs 3,700 spot, yielding a UGX2,000 realized gain;
- exact native-currency reversal restoring USD100/UGX360,000;
- balanced UGX trial balance (UGX1,188,000 debits and credits);
- refusing to disable native multicurrency while non-zero foreign positions remain.

The synthetic church and all test money/rates/positions/feature-gate changes exist only in the dedicated Neon recovery project. See file 16 for the complete test result detail.

**Important remaining work:** consolidate the reference snapshots into an ordered set of executable migrations and replay them from a truly empty database as a self-contained build; then run the repository test suite/CI and a validated Preview. PR #35 remains draft, and Staging/Production remain untouched.


## Follow-up FX valuation reversal fix — 14 December 2026

A runtime test of the posted FX valuation reversal path exposed a mismatch between the native-amount CHECK constraint and the existing `accounting_guard_journal_line_functional_compat()` trigger. The trigger already accepts a zero-native `reversal_snapshot` only when it references an original `fx_revaluation` line; the table CHECK had not allowed that state. The appended migration `20261214170000_accounting_fx_valuation_reversal_snapshot_fix.sql` adds only that narrowly linked case. The existing trigger and `accounting_assert_journal_native_snapshots()` remain responsible for verifying source linkage and snapshot integrity.

The fix passed on a child branch of the clean PostgreSQL 17 replay, and the generated valuation journal reversal test restored the original USD100 / UGX380,100 position exactly. The only intentional schema-definition delta from the pre-fix Staging-matched catalogue is this one constraint; no new objects or permissions are added.
