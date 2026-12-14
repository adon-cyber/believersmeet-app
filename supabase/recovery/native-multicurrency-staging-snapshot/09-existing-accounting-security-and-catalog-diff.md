# Existing Accounting Tables – Staging Security and Catalogue Baseline

**Inspected:** 14 December 2026  
**Project:** BelieversMeet Staging (`namosoubpvwbspuczzqj`)  
**Status:** Read-only catalogue evidence. No SQL writes or migrations.

## 1. Existing accounting table RLS and grants in live Staging

All four tables below have RLS enabled and forced. Each has one authenticated SELECT policy; anonymous access and authenticated direct writes are denied.

| Table | SELECT policy | Required permission | Anon table grants | Authenticated table grants |
|---|---|---|---|---|
| `accounting_settings` | `accounting_settings_financial_read` | `accounting.settings.read` | None | SELECT only |
| `accounting_accounts` | `accounting_accounts_financial_read` | `accounting.accounts.read` | None | SELECT only |
| `accounting_journals` | `accounting_journals_financial_read` | `accounting.journals.read` | None | SELECT only |
| `accounting_journal_lines` | `accounting_journal_lines_financial_read` | `accounting.journals.read`, through the parent journal row | None | SELECT only |

These four RLS states differ from the existing Neon `compile3` branch: the same four compile3 tables have RLS disabled and not forced, and do not reproduce the Staging base-table policies. This is an acceptance blocker for using compile3 as a full Staging-security test environment.

## 2. Live Staging triggers on the four tables

### `accounting_settings`
- `accounting_budget_guard_settings_change` – BEFORE UPDATE OF `functional_currency, fiscal_year_start_month`
- `accounting_settings_currency_guard` – BEFORE INSERT OR UPDATE
- `accounting_settings_guard_enabled_currency_trg` – BEFORE UPDATE OF `functional_currency, reporting_currency`
- `accounting_settings_seed_functional_currency_trg` – AFTER INSERT
- `accounting_settings_set_updated_at` – BEFORE UPDATE

### `accounting_accounts`
- `accounting_accounts_currency_guard_trg` – BEFORE INSERT OR relevant currency/monetary/account-classification UPDATE
- `accounting_accounts_set_updated_at` – BEFORE UPDATE

### `accounting_journals`
- `accounting_event_ticket_receipt_posted_trg` – AFTER UPDATE OF status, when new status is posted
- `accounting_journals_fx_valuation_status_sync_trg` – AFTER UPDATE OF status
- `accounting_journals_immutable_states` – BEFORE DELETE OR UPDATE
- `accounting_journals_no_truncate` – BEFORE TRUNCATE
- `accounting_journals_updated_at` – BEFORE UPDATE

### `accounting_journal_lines`
- `accounting_journal_lines_10_native_compat_trg` – BEFORE INSERT
- `accounting_journal_lines_20_native_precision_trg` – BEFORE INSERT OR UPDATE
- `accounting_journal_lines_guard_mutation` – BEFORE INSERT OR DELETE OR UPDATE
- `accounting_journal_lines_no_truncate` – BEFORE TRUNCATE

The trigger inventory is broader than the FX-only triggers. A complete reconstruction must preserve the base accounting immutability, truncate-prevention, update timestamps, budget guard, and event-ticket receipt effects as well as the native multicurrency guards.

## 3. Important existing table constraints

The Staging catalogue contains additional base constraints that a native-multicurrency extension alone does not define. Examples include:

- Accounts: church identity, account name/code, parent-account integrity, account type and normal balance checks.
- Journal lines: legacy debit/credit validity and finite amount checks, department/fund/journal/account FKs, line number uniqueness, description length, reversal lineage, and the native-currency/position/transaction checks.
- Journals: church/period/source-event references, journal number and description checks, valid lifecycle status, posted/reversed/voided state consistency, totals and currency precision, and FX valuation linkage.
- Settings: church ownership, fiscal month, setup state, timezone, approval threshold finiteness/range, functional currency support, enabled currency linkage and multicurrency gate checks.

The full definitions from the Staging catalogue should be compared to their tracked baseline migrations rather than reconstructing these constraints from only the multicurrency-specific extension list.

## 4. Implication for recovery material

`03-existing-ledger-extensions-reference.sql` is **not** a complete CREATE/ALTER script for these four tables. It captures selected final-state multicurrency additions and representative constraints/triggers, while the underlying accounting foundation constraints, base RLS policies, table grants, and some non-FX triggers remain owned by the existing accounting migrations.

Do not execute it as a standalone migration. Any future recovery package must be a delta layered on top of the existing accounting baseline, then compared with the complete Staging catalogue.

## 5. Neon compile3 differences

The compile3 Neon branch matches all six new multicurrency tables and 28 important function bodies, but it differs substantially from live Staging on the four existing accounting tables:

- RLS/forced RLS and four read policies are absent.
- Several Staging columns, defaults, nullability, types and constraints are not present.
- Base-table trigger sets are incomplete/different.

The branch is useful for the new multicurrency object comparison, not complete release/security acceptance. Do not alter its RLS or base-table schema until a separate test baseline plan is approved.
