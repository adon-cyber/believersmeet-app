# Native Multicurrency Recovery – Remaining Completion Checklist

**Updated:** 14 December 2026  
**Recovery PR:** https://github.com/adon-cyber/believersmeet-app/pull/35  
**Recovery branch:** `work/accounting-multicurrency-source-recovery-20261214`  
**Dedicated test project:** `BelieversMeet-Multicurrency-Recovery-20261214`  
**Neon project ID:** `sparkling-snow-97175072`  
**Neon branch:** `bm-multicurrency-clean-recovery` (`br-solitary-frog-bdxigs21`)

## Current status

<badge color="success">Dedicated recovery environment created and integration-tested</badge>

The dedicated recovery reference and a **second, newly created empty Neon PostgreSQL 17 project** now have matching Accounting catalogues. The complete tracked Accounting baseline and the ordered executable migrations replayed chronologically from empty. The follow-up reversal fix adds no objects and changes only one native-amount constraint definition; all counts remain 34 tables, 494 columns, 421 constraints, 152 indexes, 45 triggers, 34 RLS metadata rows, 32 policies, 123 function signatures/body/ACL hashes and 139 role-permission grants. The other 420 constraint definitions and all remaining catalogue/ACL hashes match.

**Migration packaging and clean-install replay are complete.** Focused negative/terminal-state tests now pass, including a follow-up FX valuation reversal guard fix. Remaining work is final GitHub CI confirmation for the latest recovery head, Preview/browser acceptance, and a separately approved Staging rollout. See `docs/accounting-native-multicurrency-clean-replay-results-20261214.md` for exact evidence.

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
- [x] Test exchange-rate creator amendment, immutable approved-parent correction, revision numbering, duplicate-correction rejection and independent child approval.
- [x] Test simultaneous posting of two journals with the same position-version snapshot; exactly one posts and the other fails stale-snapshot validation with SQLSTATE `40001`.
- [x] Test valuation `no_adjustment`, cancellation and posted FX valuation reversal terminal paths; the reversal fix preserves zero-native historical snapshots and restores the original carrying position.

Detailed evidence: `16-neon-integration-test-results-20261214.md`.

## Important candidate bug found

The live Staging initializer/guard pair blocks fresh Accounting setup because the guard requires `setup_completed_at` to be set before allowing starter system-account inserts, while the initializer sets it after it seeds those accounts.

The initializer correction from `15g-accounting-initialization-system-account-bootstrap-fix-candidate.sql` is now included in executable migration `20261209091856`. It uses a transaction-local, initializer-only flag and only permits pre-completion system accounts. Fresh synthetic initialization passed in the separate Neon recovery project. It is not applied to Supabase Staging or Production.

## Remaining work, in order

### 1. Assemble ordered executable migration candidates
- [x] Turn the 11 additional Accounting table snapshots into migrations, including constraints, indexes, RLS, policies, triggers and grants.
- [x] Turn event-ticket/source-event precision columns and trigger functions into a migration.
- [x] Turn multicurrency columns, six new tables, constraints, circular journal/run foreign keys, indexes, triggers, policies and grants into dependency-ordered migrations.
- [x] Include the 40 missing role-permission inserts and removal of the one extra recovery-only grant.
- [x] Add the safe functional-identity and reversal-snapshot data backfills with explicit preflight checks.
- [x] Preserve transaction-currency fields as NULL when no source evidence exists; do not manufacture FX positions.
- [x] Replace the six journal workflow functions that differ from their tracked base definitions with the live Staging-aware versions.
- [x] Include the reconciliation/fiscal-close/event-ticket/reporting/trial-balance functions missing from migration history.
- [x] Ship the initializer bootstrap correction in the native journal/FX workflow migration; it remains disabled outside the controlled initializer.
- [x] Keep already tracked feature-gate and audit-action migrations; do not duplicate them.
- [x] Preserve exact function owners, SECURITY DEFINER, `search_path = ""`, grants and internal helper execute restrictions.

### 2. Prove the migration package from an empty database
- [x] Create a fresh, empty replay database/project or branch; do not reuse the already-built recovery database as the starting state.
- [x] Replay the tracked baseline from scratch in order, with the minimum required Supabase auth compatibility scaffold.
- [x] Apply only the newly authored executable recovery migrations.
- [ ] Verify Supabase migration-ledger version/name reconciliation at Staging release time; clean Neon replay executed each migration transactionally in order.
- [x] Compare all 34 Accounting tables and all 123 Accounting functions against the Staging-matched recovery reference by catalogue hashes.
- [x] Verify role/permission catalogue, policies, RLS force flags, table owners/ACLs and function owners/ACLs. Default ACL review remains a release preflight.

### 3. Complete automated SQL and integration tests
- [x] Verify synthetic functional-identity and exact reversal-snapshot backfill on the recovery project; add schema/security assertions for clean replay.
- [x] Execute an RPC-level negative test proving a rate creator with both manage and approve permissions cannot self-approve; the actual RPC rejected the same-user attempt and left the rate in draft on a disposable Neon test branch.
- [x] Execute a focused correction/revision-history regression test, including immutable approved-parent checks and duplicate-correction rejection.
- [x] Verify synthetic foreign inflow, moving-average outflow, realized FX gain, position versioning and exact reversal; concurrent-session stale-snapshot protection also passed.
- [x] Execute the valuation terminal paths (posted/no-adjustment/cancel/reversal), including an actual generated-journal exact reversal.
- [x] Verify feature-gate disable is rejected while non-zero foreign positions remain in the recovery integration test.
- [x] Use separate disposable Neon recovery/replay projects; no Staging or Production financial rows were written.

### 4. Run repository regression and CI
- [x] Run `node --test tests/*.test.cjs` in LF-normalized checkout — all 360 tests passed.
- [x] Run syntax checks for every tracked JavaScript file.
- [x] Add the source regression test under `tests/*.test.cjs` and the SQL structural/security test under `supabase/tests/`.
- [x] Trigger GitHub Actions for the latest recovery head `27e60248601fa00663e8acf1e9c3b7c335119c42` — push run `49307986193` and pull-request run `49307995663` both completed successfully; JavaScript syntax and all 360 Node regression tests passed.
- [ ] Re-verify Vercel Preview from an eligible `preview/*` branch when the limit clears. The project currently ignores all `work/*` branch deployments and the latest GitHub Vercel status reports `Deployment rate limited — retry in 24 hours`.
- [ ] Manually test Finance Administrator and Financial Approver flows in Preview.

### 5. Staging release and Production decision
- [x] PR #35 remains draft; merge/deployment is blocked pending latest-head CI confirmation and Preview/browser acceptance.
- [x] Keep PR #35 stacked on the multicurrency UI branch; do not deploy this branch directly to Staging.
- [ ] Prepare backup, rollout, verification and rollback steps for a separately approved Staging release.
- [ ] Apply approved migrations to Staging only after explicit release approval.
- [ ] Verify Staging schema, role permissions, migration ledger, balances and disabled multicurrency gate after rollout.
- [x] Production remains a separate approval and deployment decision.

## Done criteria

This workstream is complete only when an empty database can be reconstructed entirely from tracked plus new executable migrations; the full schema, security, role permissions and tested accounting workflows match Staging; legacy data is preserved; all automated checks pass; and the Staging rollout is separately approved and verified.

## Protection status

- All writes so far were to the separate Neon recovery project only.
- Existing Neon compile-project branches were not modified.
- Supabase Staging received read-only catalogue/data-profile queries only.
- Supabase Production was not accessed or changed.
- No PR was merged and no deployment was performed.


## Follow-up FX valuation reversal correction

A focused terminal-path test found that `accounting_journal_lines_account_native_amount_chk` rejected zero-native FX revaluation reversal snapshots even though `accounting_guard_journal_line_functional_compat()` already validates such reversals against the original `fx_revaluation` line. Migration `20261214170000_accounting_fx_valuation_reversal_snapshot_fix.sql` adds the narrow check-constraint allowance only for linked `reversal_snapshot` rows with zero native movement. The trigger and snapshot validator remain authoritative. The new migration was applied to a child of the clean replay; the revised structural SQL test passed. A generated valuation journal was then reversed, independently approved and posted; its run moved to `reversed` and the native/functional position returned exactly to its pre-valuation amount.

**Remaining external gate:** eligible Preview deployment and Finance Administrator/Financial Approver browser acceptance. Staging/Production remain unchanged.
