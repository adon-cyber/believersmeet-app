# Native Multicurrency Recovery – Remaining Completion Checklist

**Updated:** 14 December 2026  
**Recovery PR:** https://github.com/adon-cyber/believersmeet-app/pull/35  
**Current recovery head:** `work/accounting-multicurrency-source-recovery-20261214`  
**Target validation environment:** disposable Neon only; never Staging/Production during this work

## Current status

The evidence and reference recovery package has been committed. The six new native multicurrency tables and 28 important live function bodies have been compared to the existing Neon `compile3` harness. The Staging backfill data profile and existing Accounting table security baseline have been documented.

**This is not an executable migration package yet.** All SQL under `supabase/recovery/native-multicurrency-staging-snapshot/` remains reference-only.

## Immediate environment blocker

The requested new Neon branch `bm-multicurrency-clean-recovery-20261214` could not be created: Neon returned `branches limit exceeded`. The compile project currently has 10 branches.

Do not delete or reuse any existing Neon branches without explicit approval. The next test environment needs one of:
- an approved separate disposable Neon project (fresh project/default branch); or
- explicit approval to reuse a specifically named existing disposable branch.

The Neon compile project's current default branch `production` is empty; it is not Supabase Production.

## Remaining work, in order

### 1. Establish a clean, complete Accounting baseline
- Provision a separate disposable Neon project or an explicitly authorized test branch.
- Replay the exact tracked migrations from the repository's baseline through the current accounting/currency prerequisites.
- Include the required auth compatibility objects, church/profile fixtures, financial permission functions and role/permission seed data.
- Verify the baseline against Staging for the four existing accounting tables, all base constraints/indexes/triggers, forced RLS/read policies, table grants and default privileges.

### 2. Turn reference snapshots into ordered executable migrations
- Recover/derive the six native table definitions, extensions and foreign-key cycles in dependency order.
- Preserve original object ownership, SECURITY DEFINER state, empty search_path, function signatures and exact EXECUTE grants.
- Preserve all existing base accounting triggers: budget settings guard, account currency/update timestamp, journal immutability, ledger truncate prevention, event-ticket receipt posting, journal-line mutation guard and updated-at behavior.
- Keep feature-gate and audit-action migrations that already match live Staging; do not duplicate them.
- Reconcile the audit-action migration ledger's recorded version `20261214082803` against its tracked filename `20261214113000` without rewriting live history.

### 3. Implement and test historical backfills
- Seed the functional currency row for each initialized church before adding currency FKs.
- Backfill existing accounts from their owning church's functional currency; do not classify a monetary account without verified source evidence.
- Backfill ordinary historical functional lines to native amounts equal to legacy debit/credit, 1:1 identity rate, and journal-date snapshot.
- Handle the two reversal-snapshot rows separately; preserve exact reversal linkage and snapshot semantics.
- Leave transaction-currency fields NULL where no historical transaction currency exists.
- Do not manufacture FX position balances. If positions ever need opening balances, derive them from posted journal history and reconcile account/fund/currency totals.

### 4. Recover missing journal workflow overrides
- Include Staging's live `accounting_submit_journal`, `accounting_approve_journal`, and `accounting_update_draft_journal` bodies, which are currently absent from compile3.
- Compare the six journal functions overridden after the tracked base migration and the remaining new guard functions.
- Check function owner, SECURITY DEFINER, `search_path = ""`, role grants, trigger firing order and event-ticket integration.

### 5. Validate complete security and accounting behavior
- Compare all relevant table columns/defaults/nullability, constraints, indexes, triggers, RLS/forced-RLS, policies, grants and default ACLs against Staging.
- Test role boundaries: Finance Administrator can configure; Financial Approver can independently approve; creator cannot approve own rate; unauthorized roles cannot write.
- Test FX rate revisions, account mapping, native account setup, journal creation/edit/submit/approve/post/reversal, position locking and atomicity.
- Test period-end FX valuation from prepare through calculate, submit, independent approval, journal creation, posting, no-adjustment and cancellation/reversal.
- Ensure no test activates the live Staging feature gate or touches real Staging/Production money.

### 6. Run regression and application tests
- Run `node --test tests/*.test.cjs` with the repository's LF-normalized checkout so exact-line static tests are not broken by Windows CRLF conversion.
- Run syntax checks on every tracked JavaScript file.
- Add SQL integration tests for the legacy backfill, self-approval prevention, position concurrency and reversal snapshots.
- Ensure PR checks actually run. The current PR #35 commit has no GitHub Actions workflow run; the current Vercel status reports `build-rate-limit`.
- Once a clean validation deployment is available, manually verify the Accounting UI with Finance Administrator and Financial Approver accounts.

### 7. Release decision
- Keep PR #35 draft until executable migrations and tests pass.
- Stack/retarget the completed source migration package correctly; do not target Staging directly while the source PR is stacked on the UI branch.
- Only after review, merge and apply the approved migrations to Staging with an explicit deployment plan.
- Confirm live schema, RLS, migration ledger and feature gate after Staging rollout.
- Production requires a separate explicit approval and a separate backup/rollout/rollback plan.

## Done criteria

This workstream is complete only when a fresh database can be built entirely from tracked migrations, its schema/security and tested accounting workflows match Staging, the existing ledger history is preserved, all tests pass, and the Staging rollout succeeds without enabling native multicurrency until the church has real eligible foreign-currency accounts, approved FX mappings and documented exchange rates.

## Actions performed in the latest continuation

- Attempted creation of the requested clean Neon test branch from the empty Neon compile-project default branch.
- Neon rejected branch creation with `branches limit exceeded`; branch listing confirmed 10 existing branches.
- No existing Neon branch was deleted or modified.
- No DDL or DML was executed on Neon or Supabase in this continuation.
- Checked PR #35's current commit: no GitHub Actions workflow run; Vercel status `failure` with target indicating `build-rate-limit`.
