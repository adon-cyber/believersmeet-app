# BelieversMeet – Native Multicurrency Source-Recovery Audit

**Date:** 14 December 2026  
**Environment inspected:** BelieversMeet Staging (`namosoubpvwbspuczzqj`)  
**Recovery branch:** `work/accounting-multicurrency-source-recovery-20261214`  
**Base:** `work/accounting-multicurrency-setup-ui-20261214`  
**Purpose:** Recover source for the native multicurrency schema and workflows already present in Staging, without changing the live database.

## Executive finding

The native multicurrency database foundation exists in Staging, but its complete supporting DDL and workflow source is not represented by the migration history currently available in the repository branch. The tracked feature-gate migration and audit-action migration are present, while the underlying schema and journal/FX workflow objects are not accounted for by the searched migration history.

This is a **migration source-reproducibility gap**. It is not evidence that the live schema is absent or that the frontend RPCs are missing.

## Recovery evidence

### Git and repository history

The read-only Git investigation found:

- `0c93c72` – “Add guided native multicurrency setup workflows”: frontend file only (`js/accounting-admin-ui.js`).
- `8227391` – “Add multicurrency setup workflow regression tests”: test file only.
- `e35afeb` – “Add audited native multicurrency feature gate migration”: `20261213202455_accounting_native_multicurrency_feature_gate.sql` only.
- `3cafd0f` – wired setup forms and independent approval actions: frontend file only.
- `f4692ae` – independent rate approval permissions: test file only.

The history search for the five setup RPC definitions, the FX account validation trigger function and the supporting table-creation statements returned no matching migration definitions. The deleted-migration history scan did not reveal a deleted native multicurrency foundation migration.

### Staging migration ledger

The live migration ledger includes these related source entries:

| Recorded version | Recorded name | Source represented in the current branch |
|---|---|---|
| `20261125100000` | `accounting_currency_catalogue` | ISO currency catalogue and minor-unit helper |
| `20261211142152` | `accounting_threshold_iso_4217_precision` | accounting threshold precision update |
| `20261213202455` | `accounting_native_multicurrency_feature_gate` | readiness and audited feature-gate functions |
| `20261214082803` | `20261214113000_accounting_native_multicurrency_audit_actions` | audit-action allow-list update |

The database records the final audit-action migration under version `20261214082803`, whereas the checked-in filename carries `20261214113000`. Preserve this mismatch for investigation; do not silently rewrite migration history.

## Live Staging objects inspected

### New native multicurrency tables

The following six tables exist in `public`:

1. `accounting_church_currencies`
2. `accounting_exchange_rates`
3. `accounting_fx_account_config`
4. `accounting_fx_account_fund_positions`
5. `accounting_fx_valuation_runs`
6. `accounting_fx_valuation_items`

Their live columns, defaults, constraints, indexes, triggers, RLS flags, policies and direct table privileges were inspected through PostgreSQL catalogue queries.

### Existing accounting tables extended by multicurrency

The following four existing tables contain multicurrency fields or links that also need source recovery:

- `accounting_settings`: `reporting_currency`, `native_multicurrency_journals_enabled`, enabled-currency foreign keys and related guards.
- `accounting_accounts`: `currency_code`, `is_monetary_account`, `monetary_account_kind`, currency/FK uniqueness and account-currency guard.
- `accounting_journal_lines`: native account amounts, transaction-currency snapshots, rate metadata, position snapshots, generated FX line linkage and valuation-item linkage.
- `accounting_journals`: `fx_valuation_run_id`, FX valuation source type and the valuation lifecycle synchronization trigger.

### Important live functions and RPCs

Live definitions were retrieved for these areas:

**Currency and monetary accounts**
- `accounting_enable_church_currency`
- `accounting_disable_church_currency`
- `accounting_configure_monetary_account`
- `accounting_guard_account_currency`
- `accounting_guard_currency_disable_account_dependency`
- `accounting_guard_enabled_currency_settings`
- `accounting_seed_initial_functional_currency`

**Exchange-rate history and approval**
- `accounting_create_exchange_rate`
- `accounting_update_draft_exchange_rate`
- `accounting_correct_exchange_rate`
- `accounting_approve_exchange_rate`
- `accounting_select_approved_exchange_rate`
- `accounting_guard_exchange_rate_mutation`

**Fund mappings and positions**
- `accounting_upsert_fx_account_config`
- `accounting_guard_fx_account_config`
- `accounting_guard_fx_position`

**Native journal processing**
- `accounting_guard_journal_line_functional_compat`
- `accounting_validate_journal_line_native_precision`
- `accounting_assert_journal_native_snapshots`
- `accounting_replace_journal_lines`
- `accounting_post_journal`
- related journal create/update/approve/reversal workflow functions

**Period-end valuation**
- `accounting_prepare_fx_valuation`
- `accounting_calculate_fx_valuation`
- `accounting_validate_fx_valuation_snapshot`
- `accounting_submit_fx_valuation`
- `accounting_approve_fx_valuation`
- `accounting_create_fx_valuation_journal`
- `accounting_complete_fx_valuation_no_adjustment`
- `accounting_cancel_fx_valuation`
- `accounting_sync_fx_valuation_journal_status`

**Feature-gate functions already represented in tracked source**
- `accounting_get_native_multicurrency_readiness`
- `accounting_set_native_multicurrency_journals_enabled`

The ISO minor-unit helper `accounting_currency_minor_unit` is already represented in the tracked currency catalogue migration and must not be duplicated in a recovered foundation migration.

## Security characteristics recovery must preserve

- All six native multicurrency tables have RLS enabled and forced.
- `accounting_church_currencies` has an authenticated SELECT policy requiring `accounting.currencies.read`.
- `accounting_exchange_rates` has an authenticated SELECT policy requiring `accounting.exchange_rates.read`.
- `accounting_fx_account_config` has an authenticated SELECT policy requiring `accounting.fx_accounts.manage`.
- FX valuation runs and items have authenticated SELECT policies requiring `accounting.fx_valuation.read`.
- `accounting_fx_account_fund_positions` has no authenticated/anonymous SELECT policy and no direct browser table privileges in the inspected state. Preserve it as an internal position ledger accessed through controlled database functions.
- Mutating public RPCs inspected are `SECURITY DEFINER`, use an empty `search_path`, reject anonymous execution and allow authenticated execution subject to in-function church-permission checks.
- Internal helpers such as approved-rate selection and snapshot validation do not grant authenticated execution directly.
- Exchange-rate history is append-only after approval; corrections create a new revision and cannot overwrite the approved parent.
- Exchange-rate approval rejects self-approval.
- FX valuation approval separates preparation/submission from approval and rejects the preparer/submitter approving their own run.
- Position writes and valuation lifecycle transitions are guarded by transaction-local settings and controlled RPCs.

## Verified workflow behavior

- The guided UI calls server RPCs; it does not directly write to the multicurrency tables.
- Foreign-currency journal lines are server-built using approved spot-rate history and position snapshots; client-supplied functional values/rates are not trusted.
- Foreign-currency positions are locked and updated atomically during posting.
- FX valuation snapshots are revalidated against the ledger, position version and approved closing-rate history before approval/posting.
- The feature gate remains disabled pending real church-level readiness; no activation was performed in this audit.

## Export limitation and workaround

`supabase db dump --remote=<project> --schema public` was attempted with Supabase CLI 3.5.0. The CLI reached the target project but stopped because Docker/Podman was unavailable (`docker: command not found`). No dump file was produced.

Instead, read-only SQL catalogue queries retrieved live function definitions and table metadata directly through the connected Supabase SQL interface.

## Proposed recovery work packages

These are proposed organizational packages, not recovered original migration names:

1. **Currency enablement and account denomination foundation:** church currency table, account/settings changes, currency guards, seed/disable rules and policies.
2. **Exchange-rate and fund FX configuration:** exchange-rate history, revision constraints, mapping table, guards, RPCs, grants and audit integration.
3. **Native journal and position workflow:** position table, journal-line/account extensions, native journal guards, snapshot validation, controlled posting and reversal logic.
4. **Period-end FX valuation:** valuation runs/items, immutable snapshot workflow, lifecycle RPCs, journal linkage and synchronization.
5. **Existing feature gate and audit allow-list:** retain the already tracked migrations; reconcile their ordering/version metadata without duplicating their definitions.

Before any file is treated as an executable migration, its dependency order, backfill logic for existing accounting rows, function owners/grants, constraints, RLS and trigger behavior must be reviewed against a clean database built from the tracked base migrations.

## Actions explicitly not performed

- No DDL or DML was executed against Staging.
- No feature-gate activation/deactivation was performed.
- No migration was applied or repaired in the live migration ledger.
- No Production database, deployment, branch merge or release was changed.
- No local working tree, existing user branch, Staging database, or Production environment was modified. The new isolated remote recovery branch contains only the audit and clearly labeled reference snapshots; no executable migration has been applied.

## Immediate next tasks

1. Complete extraction of remaining native journal and reversal function definitions, including exact function owners and execute grants.
2. Identify original migration backfill assumptions for accounts and journal lines; do not infer those solely from their current final column state.
3. Assemble non-executable recovery SQL drafts with dependency ordering and a verification checklist.
4. Test drafts against a clean disposable database or branch database before proposing an executable migration PR.
5. Keep Staging data and the feature gate protected until a separate, explicit deployment decision.


## Additional journal-workflow and permission extraction

The deeper pass also retrieved live definitions for the journal submission, approval, reversal and posting path. The native-currency protections are not confined to separate FX routines:

- `accounting_submit_journal` invokes `accounting_assert_journal_native_snapshots` before submission.
- `accounting_approve_journal` revalidates the same native snapshots before approval.
- `accounting_post_journal` revalidates snapshots again, checks accounting period and ledger balance, then updates foreign positions in the same transaction as journal posting.
- `accounting_reverse_journal` builds exact inverse lines using the original native/rate snapshots and the current position version. It does not recalculate a historical reversal using a new spot rate.
- `accounting_replace_journal_lines` builds the line details server-side, validates approved rate records, creates/locks foreign account positions and calculates realized FX gain/loss lines.

This confirms that recovery must include the modified journal lifecycle functions, not just the FX tables and valuation functions.

### Function owner and EXECUTE policy

The inspected public multicurrency RPCs and their supporting security-definer functions are owned by `postgres` and use `search_path = ""`.

Observed execute permissions follow this pattern:

- User-facing RPCs: `authenticated` can execute; `anon` cannot.
- Internal trigger functions and helpers: neither `anon` nor `authenticated` can execute directly.
- `accounting_assert_journal_native_snapshots`, `accounting_replace_journal_lines`, `accounting_select_approved_exchange_rate` and `accounting_validate_fx_valuation_snapshot` are internal-only in the inspected grants.
- The feature-gate functions are callable by `authenticated` but still require server-side church permission checks.

All these details must be represented explicitly in the recovered source. Do not rely on PostgreSQL's default function EXECUTE grants.

### Additional existing-table indexes verified

The live inventory includes these multicurrency-related indexes on the four extended accounting tables:

- `accounting_accounts_church_currency_idx`
- `accounting_accounts_currency_id_uq`
- `accounting_journal_lines_native_account_idx`
- `accounting_journal_lines_position_idx`
- `accounting_journal_lines_transaction_currency_idx`
- `accounting_journal_lines_one_reversal_per_original_line_uq`
- `accounting_journals_one_fx_valuation_journal_uq`

Other indexes on those tables are part of the pre-existing accounting foundation and must be left to their existing migrations.


## Recovery branch and reference snapshot work completed

The isolated branch `work/accounting-multicurrency-source-recovery-20261214` was created from `work/accounting-multicurrency-setup-ui-20261214`. It contains the audit and reference-only recovery materials under:

`supabase/recovery/native-multicurrency-staging-snapshot/`

The directory now includes:
- Reference DDL for all six native multicurrency tables.
- Reference DDL for the four extended accounting tables, with unresolved historical backfills deliberately excluded.
- Exact live function definitions and observed owners/EXECUTE grants for currency enablement, monetary account setup, exchange-rate management, FX mappings/positions, native journal creation/submission/approval/posting/reversal, and period-end valuation.
- A tracked-migration override comparison and dependency/security README.

### Tracked function override comparison

The following six functions in the tracked `20261121100000_accounting_double_entry_journals.sql` migration have different live Staging function bodies:

- `accounting_replace_journal_lines`
- `accounting_submit_journal`
- `accounting_approve_journal`
- `accounting_post_journal`
- `accounting_reverse_journal`
- `accounting_update_draft_journal`

The comparison normalized whitespace and compared the text inside the PL/pgSQL function body delimiters. The tracked `accounting_create_journal` body matches the live Staging definition.

### Existing tracked migrations verified against Staging

- `accounting_get_native_multicurrency_readiness` matches the tracked feature-gate migration body.
- `accounting_set_native_multicurrency_journals_enabled` matches the tracked feature-gate migration body.
- `accounting_audit_log_action_chk` in Staging has the same 71 action values, in the same order, as the checked-in audit-actions migration.

This means the tracked feature-gate and audit-action source should remain intact and must not be duplicated in the missing foundation recovery.

### Outstanding release blockers

1. Historical data backfills for `accounting_accounts.currency_code` and native/transaction journal snapshots remain unverified.
2. Existing foreign-currency journal history must be checked before any position-ledger backfill is designed.
3. Candidate recovery files still need to be applied to a disposable clean database built from the tracked baseline and compared to this reference; they have not been tested as executable migrations.
4. The migration ledger's audit-action version/name mismatch remains open: live version `20261214082803`, checked-in file version `20261214113000`.

### Branch activity status

Only the new isolated remote recovery branch received the audit and reference snapshot files. No local worktree or existing user branch was modified. There is not yet a PR, merge, deployment or executable recovery migration.


## Existing Neon test branches and Staging data evidence

Read-only inspection found the user-created Neon project `BelieversMeet-SQL-Compile-20261126` and its existing branches. No Neon branch was modified.

- The `bm-multicurrency-recovery-compile3-20261214` branch matches Staging exactly for all six native multicurrency tables, including columns, constraints, indexes, triggers, forced-RLS flags and policies.
- Normalized function-body comparisons also match Staging for 28 important currency, FX, valuation, native journal and guard functions.
- It remains an incomplete Staging replica: three live journal functions are absent (`accounting_submit_journal`, `accounting_approve_journal`, `accounting_update_draft_journal`), and four base accounting tables differ in columns/defaults/nullability, constraints/indexes/triggers and RLS/policies.
- The separate `bm-multicurrency-backfill-test-20261214` branch contains a small legacy fixture (1 church, 1 settings row, 1 asset account, 2 posted journals and 2 journal lines, no funds). It is not a full Staging baseline; notably its journal-line `fund_id` is nullable whereas Staging enforces NOT NULL.

Read-only Staging data profiling found:
- 2 Accounting settings rows, both functional currency UGX; 3 church-currency rows (2 UGX, 1 USD).
- 74 ledger accounts, all denominated UGX; 2 marked monetary. No account denomination differs from its church functional currency.
- 20 journal lines: 18 `functional_identity` and 2 `reversal_snapshot`.
- All 20 lines match their linked account currency and legacy debit/credit values; functional identity rows use 1:1 rate, identity rate basis and journal-date effective date.
- No non-null transaction-currency fields, FX position snapshots, FX account mappings, FX positions, or FX valuation runs/items.
- Three UGX/USD spot-rate records (2 approved, 1 draft); the feature gate remains disabled for all observed churches.

This evidence supports a carefully classified functional-identity legacy backfill design. It does not replace testing against a complete baseline or prove the original migration text/backfill order.


## Final existing-accounting security pass

The four existing accounting tables extended by the multicurrency design are all protected in live Staging with RLS enabled and forced:

- `accounting_settings`: authenticated SELECT requires `accounting.settings.read`.
- `accounting_accounts`: authenticated SELECT requires `accounting.accounts.read`.
- `accounting_journals`: authenticated SELECT requires `accounting.journals.read`.
- `accounting_journal_lines`: authenticated SELECT is restricted through its parent journal and `accounting.journals.read`.

None has anonymous table access or direct authenticated INSERT/UPDATE/DELETE grants.

The base table trigger inventory also includes budget settings guards, account currency guards, journal immutability, ledger truncate prevention, event-ticket receipt posting and updated-at triggers. These are not replaceable by the native FX triggers and must remain in the complete baseline.

A new reference file, `09-existing-accounting-security-and-catalog-diff.md`, records the Staging policy/grant/trigger state and why compile3 is not a full security test baseline.

**Correction/clarification:** `03-existing-ledger-extensions-reference.sql` is a partial reference sketch of selected multicurrency additions, not a complete final-state DDL for the four existing accounting tables. Its header and README now state this clearly. It must not be treated as executable SQL or a complete migration delta.

## Current recovery status after this pass

The audit, table/function snapshots, branch assessments, backfill design, base-table security inventory and tracked-source comparisons are preserved in draft PR #35. No SQL was applied to Staging or any Neon branch; no feature gate was changed. PR #35 remains a draft stacked on PR #34.


## Neon compile project default branch check

The existing compile3 and backfill-test branches descend from a default Neon branch named `production` inside the separate Neon SQL-Compile project. A read-only check found zero public tables, routines or policies on that default branch. This branch is not the Supabase Production project. It is an empty branch within the disposable Neon compile project and cannot serve as a clean Accounting baseline without replaying the full tracked foundation first.

No objects or data were created or changed on that branch.


## Dedicated Neon recovery project and integration test results

The user approved creating a separate Neon project. The new project is:

- Name: `BelieversMeet-Multicurrency-Recovery-20261214`
- Project ID: `sparkling-snow-97175072`
- Branch: `bm-multicurrency-clean-recovery`
- Branch ID: `br-solitary-frog-bdxigs21`
- PostgreSQL 17, AWS US East 2

This is independent of the old Neon compile project, Supabase Staging and Supabase Production.

### Live catalogue comparisons now complete

- All 34 Accounting tables match Staging exactly across columns/defaults/nullability, constraints, indexes, triggers, RLS/forced-RLS flags, policies and table grants.
- All 123 `accounting_%` function signatures are present in recovery. Function owners, SECURITY DEFINER, settings/search_path and execute grants match Staging. Function body hashes match except the intentional candidate change to `accounting_guard_account_currency()`.
- The role-permission catalogue now matches all 139 Staging grants by per-role hash. The new recovery branch has a reference delta file `15h-role-permission-catalogue-delta-reference.sql`.
- The ISO minor-unit helper, feature-gate function bodies and 71-action audit allow-list match their tracked migration sources.

### Additional functions recovered

The new reference package includes the missing reconciliation, fiscal-year close, event-ticket accounting, reporting-currency and live trial-balance functions (files 15a–15f). Together with the earlier currency/journal/FX snapshots, this covers the currently inspected Staging Accounting function inventory.

### Synthetic integration tests passed

All writes below were confined to the dedicated Neon recovery project, using synthetic users/church/financial records:

- New church Accounting initialization: 34 starter accounts and 12 accounting periods.
- UGX journal: create, submit, separate approval, post and exact reversal.
- Legacy backfill: four journal lines reconstructed as two `functional_identity` and two `reversal_snapshot`; native amounts, rates and dates validated; all required columns made NOT NULL.
- USD currency enabled, USD monetary bank accounts configured, fund FX mappings configured, USD/UGX spot and closing rates created and independently approved.
- Native USD100 inflow at 3,700 UGX/USD posted; position = USD100 / UGX370,000.
- Period-end valuation at 3,800 UGX/USD produced and posted UGX10,000 unrealized gain; first position = USD100 / UGX380,000.
- Second USD account opened at 3,600; USD20 outflow at 3,700 produced UGX2,000 realized gain; exact reversal restored USD100 / UGX360,000.
- Trial balance for the synthetic 2026 year balanced at UGX1,188,000 debits and credits.
- Attempt to disable multicurrency while non-zero FX positions remained was refused; the synthetic church gate remained enabled.

### Fresh Accounting setup bootstrap defect

A genuine initialization defect was found in the live `accounting_guard_account_currency()` + `initialize_church_accounting()` pair: the account guard requires `setup_completed_at` before accepting accounts, but the initializer sets that timestamp only after inserting starter system accounts. The candidate fix in `15g-accounting-initialization-system-account-bootstrap-fix-candidate.sql` uses a transaction-local setup flag and allows only system accounts during that short initializer phase. It passed the synthetic Neon setup test.

This is a candidate code change, not the current Staging behavior. It has not been deployed to Staging or Production and needs security/regression review and a new executable migration before release.

### Current release blocker

The recovery project was assembled incrementally from tracked migrations, schema/function snapshots and controlled test scaffolding. It is now a strong matching integration reference, but it does not yet prove that a single ordered recovery migration package can recreate the result from an empty database.

Remaining work is to consolidate the snapshots into executable migrations, build a separate empty replay database, run the full tracked + new migration sequence from scratch, then run repository tests, GitHub Actions and Preview validation. PR #35 remains draft. No Staging/Production DDL/DML, merge or deployment has occurred.
