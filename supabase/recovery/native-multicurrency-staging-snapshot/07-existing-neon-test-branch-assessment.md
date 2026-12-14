# Existing Neon Multicurrency Test Branch Assessment

**Reviewed:** 14 December 2026  
**Neon project:** `BelieversMeet-SQL-Compile-20261126` (`crimson-moon-63195535`)  
**Purpose:** Identify existing user-created disposable branches that can help validate the source recovery. This review was read-only.

## Finding

The existing branch `bm-multicurrency-recovery-compile3-20261214`
(`br-hidden-surf-bd7t5pw5`) is a useful **partial native-multicurrency test harness**. It contains the six native multicurrency tables and their structural metadata matches the Staging database exactly:

| Native table | Columns | Constraints | Indexes | Triggers | RLS enabled + forced | Policies |
|---|---|---|---|---|---|---|
| `accounting_church_currencies` | Match | Match | Match | Match | Match | Match |
| `accounting_exchange_rates` | Match | Match | Match | Match | Match | Match |
| `accounting_fx_account_config` | Match | Match | Match | Match | Match | Match |
| `accounting_fx_account_fund_positions` | Match | Match | Match | Match | Match | Match |
| `accounting_fx_valuation_runs` | Match | Match | Match | Match | Match | Match |
| `accounting_fx_valuation_items` | Match | Match | Match | Match | Match | Match |

The comparison used sorted catalogue representations and hashes for columns/defaults/nullability, constraints, indexes, triggers and policy definitions, plus direct RLS/force flags.

## Function-body comparison

Whitespace-normalized hashes of the live Staging function bodies and Neon compile3 bodies match for **28 functions**:

- All 24 currency, exchange-rate, FX-account, FX-valuation and feature-readiness functions checked.
- `accounting_assert_journal_native_snapshots`
- `accounting_replace_journal_lines`
- `accounting_post_journal`
- `accounting_reverse_journal`
- `accounting_guard_journal_line_functional_compat`
- `accounting_validate_journal_line_native_precision`
- `accounting_guard_fx_valuation_run_mutation`
- `accounting_guard_fx_valuation_item_mutation`

The compile3 branch is missing these live Staging journal functions:

- `accounting_submit_journal`
- `accounting_approve_journal`
- `accounting_update_draft_journal`

They are present in the tracked base migration in their original form, but their current Staging bodies are native-currency-aware overrides preserved in the recovery reference files.

## Why compile3 is not a complete Staging replica

The four existing accounting tables are not exact matches. This branch should not be treated as a fully faithful integration environment.

Observed differences include:

- `accounting_accounts` is missing `description`, `is_system_account` and `updated_at`.
- `accounting_journal_lines.fund_id` is nullable in compile3 but NOT NULL in Staging.
- `accounting_journals.journal_number`, `period_id`, `description` and `source_type` are nullable in compile3 but NOT NULL in Staging.
- `accounting_journals.approval_required` defaults to false in compile3 but true in Staging.
- Journal timestamp defaults are `now()` in compile3 and `clock_timestamp()` in Staging.
- `accounting_settings.functional_currency` has no default in compile3; Staging defaults it to UGX.
- Time zone default is UTC in compile3; Staging uses Africa/Kampala.
- Fiscal-year start month is integer in compile3, smallint in Staging.
- Approval-threshold precision differs.
- RLS is not enabled/forced on `accounting_settings`, `accounting_accounts`, `accounting_journals` or `accounting_journal_lines` in compile3, whereas Staging protects those base accounting tables.

These differences are substantive, not cosmetic. Do not use compile3 as the final security or full-schema acceptance baseline.

## Existing backfill-test fixture

The branch `bm-multicurrency-backfill-test-20261214`
(`br-morning-leaf-bd4cf9uf`) is a separate user-created baseline test branch.
Read-only inspection found:

- 1 church and 1 Accounting settings row.
- Functional currency UGX.
- 1 asset account.
- 0 accounting funds.
- 2 posted journals and 2 journal lines.
- Both journal-line debit and credit totals are UGX 1,000.00 in the aggregate.
- The two original journal `source_type` values are NULL.

This is a small legacy-data fixture that may help evaluate a functional-currency identity backfill. It does not yet test foreign monetary positions, fund-specific FX mappings, exchange rates or valuation because it has no funds and no foreign-currency setup.

The fixture also comes from a different baseline than current Staging: several required table columns/nullability/defaults differ as listed above. It cannot be the sole acceptance environment.

## Safe reuse recommendation

- Keep these existing Neon branches intact; do not alter or delete them as part of this read-only assessment.
- Use compile3 as a targeted reference/compile harness for the six native tables and the 28 matching function bodies.
- Use the backfill-test branch only to reason about a minimal legacy functional-currency backfill; first reconcile its base schema differences with the tracked accounting foundation.
- A complete candidate migration must still be validated on an environment whose baseline matches the tracked migrations and Staging's actual base-table security model. No SQL was written to either branch during this assessment.


## Neon project default branch check

The parent/default branch for these compile branches is named `production`
(`br-red-forest-bds7rqkf`) **inside the separate Neon SQL-Compile project**. A read-only catalogue check found zero public tables, zero public routines and zero public policies on it. This is not the Supabase Production project; it is the empty default branch of the disposable Neon compile project.

It therefore does not currently provide a usable Accounting base on its own. A future clean validation branch based on it would need to replay the complete tracked Accounting migrations and the required auth compatibility fixtures before the multicurrency recovery can be tested. No object was created or changed on this branch during the inspection.
