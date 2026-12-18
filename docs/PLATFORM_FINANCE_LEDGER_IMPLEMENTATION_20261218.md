# Platform Finance Ledger — Foundation Implementation Plan

**Status:** Branch preparation and read-only schema preflight only. No migration file has been created or applied.
**Date:** 18 December 2026
**Branch:** `work/platform-finance-ledger-20261218`
**Target:** BelieversMeet Staging workflow first; Production excluded.

## 1. Approved direction

- UGX is the initial platform functional currency.
- Additional currencies are supported from the foundation release, not bolted on later.
- Each journal must retain both transaction/native currency and functional currency amounts.
- ISO 4217 currency metadata supplies minor-unit precision; binary floating-point is not permitted for posted monetary values.
- Currency enablement, FX-rate approval and provider collection/settlement capability are three separate controls.
- Functional currency may not be changed through ordinary settings after the first journal is posted.

## 2. Read-only Staging preflight — 18 December 2026

Project: BelieversMeet-Staging (`namosoubpvwbspuczzqj`), PostgreSQL 17.11.0.011.

### Reuse the existing ISO currency catalogue

Staging already has `public.accounting_currency_catalog`, populated by the existing accounting currency catalogue migration. It provides:

- `currency_code` (ISO alpha code; primary currency identifier)
- `iso_numeric_code`
- `currency_name`
- `minor_unit_exponent`
- `iso_item_type`
- `is_current` and `valid_from` / `valid_to`
- `is_platform_supported`
- Import provenance, including source list, publication date and snapshot hash

Read-only samples verified these catalogue entries:

| Code | Currency | Minor-unit exponent |
|---|---|---:|
| UGX | Uganda Shilling | 0 |
| USD | US Dollar | 2 |
| EUR | Euro | 2 |
| KES | Kenyan Shilling | 2 |
| TZS | Tanzanian Shilling | 2 |
| JPY | Yen | 0 |
| KWD | Kuwaiti Dinar | 3 |

All sampled entries were current and marked platform-supported in the catalogue. This is catalogue support only; it does **not** mean every provider is configured to collect or settle each currency.

**Implementation rule:** do not create a duplicate platform ISO catalogue. Platform currency settings should reference `public.accounting_currency_catalog(currency_code)`, and only allow current supported items whose `iso_item_type = 'currency'`. Store the exponent snapshot on each posted source event/journal line so historical accounting is reproducible if catalogue metadata is later corrected.

### Do not reuse church-scoped FX tables as platform books

Staging has `public.accounting_exchange_rates`, but its schema requires `church_id` and records a church-specific base/quote rate, effective date, rate type, source, revision, approval and supersession. The existing FX positions and valuation-run/item tables also require `church_id` and use church accounting periods/accounts.

These objects serve a different legal and authorization boundary. Platform FX records must not be inserted with a fabricated church ID, nor should platform finance inherit church Finance Admin/Accountant policies.

**Implementation rule:** create a platform-owned FX-rate and valuation model in the non-exposed `private` schema. Reuse the ISO catalogue for currency identity/precision, but keep platform exchange rates, period references, valuation snapshots and journals independent.

### Existing ledger separation

- Church accounting objects remain church-owned and require `church_id`.
- Subscription invoices, payments and entitlements remain in the church billing subledger.
- No platform finance accounts, periods, journals, source-event ledger or platform settlement ledger were found.
- The payment candidate migrations are not a reason to place platform subscription receipts into a church donation transaction or church accounting journal.

No Staging schema, migration history or data was changed during this preflight.

## 3. Foundation schema scope

Create the initial private platform ledger in additive, reviewable units. Proposed tables:

| Table | Initial responsibility |
|---|---|
| `private.platform_finance_settings` | Singleton platform accounting setup: legal entity identity, functional currency (seed UGX), fiscal calendar, timezone and posting policy state. |
| `private.platform_finance_currencies` | Platform-specific currency enablement, activation/deactivation actor, timestamp and reason, FK to the shared ISO catalogue. Seed UGX enabled; do not auto-enable every catalogue row. |
| `private.platform_finance_exchange_rates` | Platform base/quote rates, effective date/time, rate type/source/reference, revision, approval and supersession. Positive finite decimal rates only. |
| `private.platform_finance_periods` | Platform-owned periods with open/closed/locked state, close actor/timestamps and period-control metadata. |
| `private.platform_finance_accounts` | Platform chart of accounts: code, label, account type, normal balance, currency policy, system-account marker and active state. |
| `private.platform_finance_source_events` | Immutable, idempotent verified provider/business source events with sanitized evidence and links to customer church/invoice/payment identifiers for traceability only. |
| `private.platform_finance_journals` | Platform-owned journal headers, source link, accounting date/period, functional-currency snapshot and maker/checker/posting lifecycle. |
| `private.platform_finance_journal_lines` | Debit/credit lines with transaction currency/amount, minor-unit snapshot, functional currency/amount, conversion-rate snapshot and line-level account identity. |
| `private.platform_finance_audit_log` | Append-only actor/action/reason/entity log for currency, rate, account, period and journal-control changes. |

Provider settlement batches and subscription revenue-recognition schedules are follow-on tables for their dedicated workflow tranche. The first foundation migration must not pretend that settlements have reconciled or revenue has been recognized.

### Core invariants

1. Ledger ownership is global/platform. Optional `church_id`, invoice ID and payment ID on a source event are traceability references, never journal ownership or access scope.
2. One verified external business event can be accepted once. Unique provider/event/idempotency keys must block duplicate callbacks and imports.
3. Pending, mismatched, unverified or rejected provider results cannot produce a posted receipt journal.
4. Posted journals are immutable. Corrections use linked reversal/replacement journals.
5. Journal header and lines share one platform period and a functional-currency snapshot.
6. Total functional-currency debits equal total functional-currency credits before posting.
7. Each foreign-currency amount is validated against its ISO minor-unit exponent; functional-currency conversion is independently rounded to the functional currency's exponent.
8. FX rate direction is explicit (base currency units per one quote currency unit, or another single documented convention). The convention must be consistent across entry, conversion and reporting.
9. Missing, stale, unapproved or ambiguous FX rates fail closed to a review state; no hidden 1:1 fallback.
10. A posted-journal existence check blocks ordinary changes to functional currency. A true functional-currency transition requires a separate approved conversion/opening-balance process.

## 4. Security model

- Keep all platform financial tables in `private`, not an exposed Data API schema.
- Enable RLS on every private ledger table as defence in depth.
- Grant no direct table privileges to `anon` or `authenticated`; do not make a client-facing policy that exposes platform books.
- Keep privileged mutation and posting paths server-only. The Vercel API must authenticate the session and verify canonical Super Admin authorization before calling any platform-finance server operation.
- Super Admin read/review access must use narrowly shaped server endpoints or guarded RPCs; never send provider credentials or raw private tables to the browser.
- Use `SECURITY DEFINER` only when the operation requires it, pin `search_path = ''`, schema-qualify all objects, revoke default `PUBLIC` execution, and grant execution only to the intended role. Authorization must be checked inside the privileged boundary, not only in the UI.
- Maker and checker identities must differ for manual journals, FX-rate approvals, material adjustments and period close.
- Use append-only audit records for actor, action, reason, before/after state and related source/journal IDs.
- Review Supabase security advisors after the migration, distinguishing intentional private-table RLS-without-client-policies from accidental exposure or overbroad function execution.

## 5. First chart-of-accounts seed proposal

The accountant must confirm account numbering and legal-entity treatment before any posting is enabled. A starter chart can reserve distinct codes for:

- Provider clearing — Pesapal
- Provider clearing — Flutterwave
- Bank/cash accounts, by actual platform bank account and currency
- Deferred subscription revenue / contract liability
- Recognized subscription revenue
- Payment-processing fee expense
- Refunds/chargebacks payable or receivable, as applicable
- Realized FX gain/loss
- Unrealized FX gain/loss

Do not seed fabricated bank accounts, balances or live provider settlement records. System account mappings must be validated before source-event posting is enabled.

## 6. Validation gates

### Disposable PostgreSQL 17 runtime

- Apply the exact migration chain to a disposable PostgreSQL 17 database only.
- Confirm all tables are in `private`, RLS is enabled, and anon/authenticated have no table privileges.
- Confirm service/server roles receive only the access explicitly required by the implemented RPC/API pattern.
- Confirm catalogue FK and seed UGX at exponent zero; test USD/EUR/TZS two-decimal, JPY zero-decimal and KWD three-decimal amounts.
- Test enabled versus disabled currencies and reject obsolete, unsupported or non-currency catalogue rows.
- Test positive FX rate, explicit rate direction, approval/supersession, missing/stale rate failure and historical snapshot stability.
- Test platform ledger rows cannot be scoped or read via church accounting roles.
- Test period locks, functional-currency immutability after first posting, journal balance, maker-checker separation and posted-journal immutability.
- Check every RPC's effective EXECUTE privileges and run Supabase security advisors against the disposable target if available.

### Shared Staging

No shared Staging migration is authorized by this branch creation or documentation work. Before any Staging rollout, compare the exact migration against live schema and migration history, back up and verify restore readiness, review the SQL and security model, and obtain explicit rollout approval.

### Production

Production is expressly out of scope.

## 7. Required local migration-generation step

Supabase CLI v3 creates migration files locally with `supabase migration new <name>`. This workspace does not contain the user's local repository checkout or PowerShell session, so I must not invent a migration timestamp or claim the CLI created the migration.

From the repository root on the new branch, use:

```powershell
git status --short --branch
git switch work/platform-finance-ledger-20261218
npx --yes supabase@3.6.0 migration new platform_finance_ledger_foundation
```

The CLI-generated filename in `supabase/migrations` becomes the canonical migration path. Keep the generated file empty until its contents have been reviewed. Do not run `db push --remote`, `migration repair --remote` or any Supabase hosted mutation as part of this step.

Once the CLI-generated migration path is committed or supplied for review, the foundation SQL and disposable PostgreSQL runtime tests can be added against that exact file. Do not fabricate the timestamp or apply it to the shared Staging project.
