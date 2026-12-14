# Native Multicurrency Recovery – Remaining Completion Checklist

**Updated:** 14 December 2026  
**Recovery PR:** https://github.com/adon-cyber/believersmeet-app/pull/35  
**Recovery branch:** `work/accounting-multicurrency-source-recovery-20261214`  
**Dedicated test project:** `BelieversMeet-Multicurrency-Recovery-20261214`  
**Neon project ID:** `sparkling-snow-97175072`  
**Neon branch:** `bm-multicurrency-clean-recovery` (`br-solitary-frog-bdxigs21`)

## Current status

<badge color="success">Dedicated recovery environment created and integration-tested</badge>

The dedicated Neon project now has a complete Staging-matched Accounting catalogue (34 tables), all 123 live Accounting functions, and the Staging financial role-permission catalogue (139 grants). Synthetic functional and multicurrency journal, reversal, exchange-rate, FX valuation, position and trial-balance tests have passed.

**The remaining main task is migration packaging and replayability.** The current Neon recovery database was assembled incrementally from tracked migrations, reference snapshots, and test scaffolding. It is not yet proof that the proposed recovery migrations can build the same result from an empty database in one clean replay.

## Completed in the dedicated Neon recovery project

- [x] Create a separate Neon PostgreSQL 17 project; preserve the old compile project and its branches.
- [x] Replay tracked Accounting foundation, role/permission, double-entry, budget, currency catalogue, trial balance, precision, event-ticket readiness, feature-gate and audit-action migrations.
- [x] Recover the 11 additional Staging Accounting tables not represented in tracked migration history.
- [x] Recover the multicurrency table structures, columns, constraints, indexes, RLS, policies, triggers and grants.
- [x] Recover reconciliation, fiscal-close, event-ticket, reporting-currency, journal, FX valuation and trial-balance function definitions.
- [x] Reconcile the role-permission catalogue to Staging: 139 grants and matching per-role hashes.
- [x] Compare all 34 Accounting tables to Staging: no column/constraint/index/trigger/RLS/policy/table-grant differences.
- [x] Compare the 123 `accounting_%` function signatures; all are present with matching ACL/owner/settings, with the intentional initializer-guard candidate body difference.
- [x] Test legacy functional identity and reversal snapshot backfill, then enforce the eight required NOT NULL columns.
- [x] Test fresh Accounting initialization with a narrow candidate bootstrap fix.
- [x] Test UGX journal create/submit/independent approve/post/reverse.
- [x] Test USD currency enablement, monetary account configuration, FX mappings and approved spot/closing rates.
- [x] Test USD native inflow, journal submission/approval/posting and native position creation.
- [x] Test period-end USD valuation, separate submit/approval, generated FX journal and posting.
- [x] Test moving-average USD outflow, realized FX gain and exact native snapshot reversal.
- [x] Test balanced UGX trial balance.
- [x] Test that feature-gate disable is refused while non-zero foreign-currency positions remain.

Detailed evidence: `16-neon-integration-test-results-20261214.md`.

## Important candidate bug found

The live Staging initializer/guard pair blocks fresh Accounting setup because the guard requires `setup_completed_at` to be set before allowing starter system-account inserts, while the initializer sets it after it seeds those accounts.

The candidate fix in `15g-accounting-initialization-system-account-bootstrap-fix-candidate.sql` uses a transaction-local, initializer-only flag and only permits pre-completion system accounts. It passed the synthetic setup test. It is **not applied to Staging** and needs a focused security review and automated regression test before becoming an executable migration.

## Remaining work, in order

### 1. Assemble ordered executable migration candidates
- [ ] Turn the 11 additional Accounting table snapshots into migrations, including constraints, indexes, RLS, policies, triggers and grants.
- [ ] Turn event-ticket/source-event precision columns and trigger functions into a migration.
- [ ] Turn multicurrency columns, six new tables, constraints, circular journal/run foreign keys, indexes, triggers, policies and grants into dependency-ordered migrations.
- [ ] Include the 40 missing role-permission inserts and removal of the one extra recovery-only grant.
- [ ] Add the safe functional-identity and reversal-snapshot data backfills with explicit preflight checks.
- [ ] Preserve transaction-currency fields as NULL when no source evidence exists; do not manufacture FX positions.
- [ ] Replace the six journal workflow functions that differ from their tracked base definitions with the live Staging-aware versions.
- [ ] Include the reconciliation/fiscal-close/event-ticket/reporting/trial-balance functions missing from migration history.
- [ ] Decide how to ship the candidate initializer bootstrap fix after security review.
- [ ] Keep already tracked feature-gate and audit-action migrations; do not duplicate them.
- [ ] Preserve exact function owners, SECURITY DEFINER, `search_path = ""`, grants and internal helper execute restrictions.

### 2. Prove the migration package from an empty database
- [ ] Create a fresh, empty replay database/project or branch; do not reuse the already-built recovery database as the starting state.
- [ ] Replay the tracked baseline from scratch in order, with the minimum required Supabase auth compatibility scaffold.
- [ ] Apply only the newly authored executable recovery migrations.
- [ ] Verify migration ledger versions/names and transaction behavior.
- [ ] Compare all 34 Accounting tables and all 123 Accounting functions against live Staging again.
- [ ] Verify role/permission catalogues, default ACLs, policies, RLS force flags and table/function grants.

### 3. Complete automated SQL and integration tests
- [ ] Add repeatable tests for backfill classification and reversal lineage.
- [ ] Add a test proving a rate creator cannot approve their own rate with both create and approval permissions.
- [ ] Test exchange-rate correction/revision history.
- [ ] Test foreign inflow, moving-average outflow, realized gain/loss and concurrent position locks.
- [ ] Test period-end valuation prepare/calculate/submit/independent approve/journal create/post/no-adjustment/cancel/reversal.
- [ ] Test feature-gate disable refusal while non-zero foreign positions remain.
- [ ] Ensure all synthetic test transactions/fixtures are isolated and cannot touch real churches or financial rows.

### 4. Run repository regression and CI
- [ ] Run `node --test tests/*.test.cjs` in LF-normalized checkout.
- [ ] Run syntax checks for every tracked JavaScript file.
- [ ] Add the candidate migration tests to CI.
- [ ] Trigger GitHub Actions for the latest PR #35 commit; the prior recovery head had no workflow run.
- [ ] Re-verify Vercel Preview when the build-rate-limit condition clears; previous status reported `build-rate-limit`.
- [ ] Manually test Finance Administrator and Financial Approver flows in Preview.

### 5. Staging release and Production decision
- [ ] Keep PR #35 draft until migration replay, database tests, CI and Preview all pass.
- [ ] Rebase/stack the executable migration package correctly; do not target Staging directly while PR #35 is stacked on the UI branch.
- [ ] Prepare backup, rollout, verification and rollback steps for a separately approved Staging release.
- [ ] Apply approved migrations to Staging only after explicit release approval.
- [ ] Verify Staging schema, role permissions, migration ledger, balances and disabled multicurrency gate after rollout.
- [ ] Production remains a separate approval and deployment decision.

## Done criteria

This workstream is complete only when an empty database can be reconstructed entirely from tracked plus new executable migrations; the full schema, security, role permissions and tested accounting workflows match Staging; legacy data is preserved; all automated checks pass; and the Staging rollout is separately approved and verified.

## Protection status

- All writes so far were to the separate Neon recovery project only.
- Existing Neon compile-project branches were not modified.
- Supabase Staging received read-only catalogue/data-profile queries only.
- Supabase Production was not accessed or changed.
- No PR was merged and no deployment was performed.
