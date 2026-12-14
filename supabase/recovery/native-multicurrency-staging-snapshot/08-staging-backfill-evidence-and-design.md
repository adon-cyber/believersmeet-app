# Staging Evidence and Safe Legacy Backfill Design

**Date:** 14 December 2026  
**Source:** Read-only catalogue/data-profile queries against BelieversMeet Staging  
**Status:** Evidence and design notes only. No backfill SQL has been applied.

## 1. Observed live Staging data profile

| Area | Observed result |
|---|---|
| Accounting settings | 2 rows; both use functional currency UGX |
| Church currency rows | 3 total: 2 UGX, 1 USD |
| Ledger accounts | 74 total; all denominated UGX; 2 are marked monetary |
| Accounts differing from their church functional currency | 0 |
| Journal lines | 20 total |
| Journal movement basis | 18 `functional_identity`; 2 `reversal_snapshot` |
| Journal rate basis | 18 `identity`; 2 `reversal_snapshot` |
| Journal line currency mismatches against account currency | 0 |
| Native account debit/credit snapshot mismatches against legacy debit/credit | 0 |
| Invalid functional-identity snapshot rows | 0 |
| Functional-identity rate effective-date mismatches against journal date | 0 |
| Transaction-currency rows | 0 |
| FX position-linked journal lines | 0 |
| Exchange-rate rows | 3: 2 approved UGX/USD spot, 1 draft UGX/USD spot |
| FX account mappings | 0 |
| FX account/fund positions | 0 |
| FX valuation runs/items | 0 |
| Native multicurrency enabled churches | 0 |

The current Staging ledger therefore has **functional-currency-only posted history**. One church has USD enabled and rate history exists, but the live chart of accounts has no USD-denominated monetary account and there are no foreign positions. The feature gate being disabled is consistent with that readiness state.

## 2. What the Staging data supports

The existing Staging data supports these properties for historical journal lines:

- `account_currency` matches the linked ledger account's `currency_code`.
- `account_debit_amount` and `account_credit_amount` equal legacy `debit_amount` and `credit_amount`.
- Ordinary functional-currency lines use `account_movement_basis = 'functional_identity'`.
- Their rate basis is `identity`, conversion rate is 1, and rate effective date equals the journal date.
- No account exchange-rate ID or FX position snapshot is attached to those functional identity rows.
- The two reversal-snapshot rows are distinct and should not be rewritten to functional identity merely to simplify a backfill.

These are observed final-state facts. They do not, by themselves, prove the exact original migration statements or the order in which the live schema reached this state.

## 3. Candidate legacy backfill sequence

This sequence is a design candidate for a future executable migration. It is intentionally not expressed as runnable SQL.

1. **Seed enabled functional currencies.** For each initialized church, ensure its `functional_currency` has an enabled row in `accounting_church_currencies`. This has to happen before enforcing account/settings currency foreign keys.
2. **Backfill account denomination.** Set each pre-existing ledger account's `currency_code` to its owning church's functional currency. Leave `is_monetary_account = false` and `monetary_account_kind = NULL` unless there is explicit verified evidence to classify it otherwise.
3. **Backfill functional identity journal snapshots.** For each historical journal line, read its linked account currency and journal date. Only classify the line as `functional_identity` if the account denomination equals the church's functional currency and the historical debit/credit amounts are already functional-currency amounts. Set the account native debit/credit amounts equal to the legacy debit/credit amounts and use identity rate basis/1:1 conversion.
4. **Handle reversal rows separately.** Preserve existing reversal lineage and exact inverse semantics. A reversal snapshot is not interchangeable with a newly created ordinary identity line. Where historical reversal rows predate the native snapshot model, prove how the original line and its reversal reconcile before filling rate/amount snapshots.
5. **Leave transaction-currency fields NULL for ordinary functional identity history.** The current Staging profile contains no historical transaction-currency snapshots. Do not fabricate external-source currencies or exchange rates.
6. **Do not manufacture FX positions.** The current Staging database has none. Future positions must be derived from posted journal history after the position ledger rules are implemented and reconciled account-by-account/fund-by-fund.
7. **Validate before tightening constraints.** Check all candidate rows against the target check constraints and unique/FK requirements; only then apply NOT NULL/FK/check constraints in a disposable test database.

## 4. Important constraints and cautions

- The final Staging journal-line `fund_id` is NOT NULL. The separate Neon backfill-test branch has a nullable `fund_id` and no accounting funds; it is not an exact Staging base.
- Staging's `account_movement_basis` permitted values are `functional_identity`, `foreign_inflow_spot`, `foreign_outflow_moving_average`, `fx_revaluation`, and `reversal_snapshot`.
- Staging's `account_rate_basis` permitted values are `identity`, `spot`, `moving_average`, `closing`, and `reversal_snapshot`.
- FX revaluation lines are a special case: their native debit/credit amounts are both zero while the functional carrying-value adjustment is posted. Do not use the ordinary identity-line backfill rule for them.
- USD spot rates in the database do not imply that historical ledger entries were denominated in USD.
- Existing rate rows should remain immutable. Do not recast them as functional account snapshots.
- Avoid a one-size-fits-all update across all rows unless a preflight classification proves each row is functional identity or a valid reversal snapshot.

## 5. Backfill fixture assessment

The user-created Neon branch `bm-multicurrency-backfill-test-20261214` has one church, one Accounting settings row, one asset account, no funds, two posted journals and two journal lines. It is a useful small fixture for exploring identity snapshots, but not an exact Staging clone: in particular, its journal line `fund_id` is nullable and several journal/settings defaults and nullability rules differ from Staging.

A complete test must be built from the actual tracked migration baseline and must include the required funds/RLS/base-table security and all current journal constraints. The fixture is not a reason to relax Staging's NOT NULL constraint or to invent a default fund.

## 6. No actions performed

All queries used to produce this report were SELECT/catalogue reads. No table rows, schema objects, RLS settings, feature-gate values, or migration history were changed. The Neon `compile3` and `backfill-test` branches were inspected read-only and remain unchanged.
