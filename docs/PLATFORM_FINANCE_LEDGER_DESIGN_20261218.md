# BelieversMeet Platform Finance Ledger — Design Proposal

**Status:** Design proposal only — no SQL migration, table, account, journal or live finance record has been created.

**Date:** 18 December 2026

**Purpose:** Define a separate accounting ledger for BelieversMeet's own subscription revenue and payment-provider settlements. This ledger must never post BelieversMeet income into a subscribing church's Accounting workspace.

## 1. Verified Staging findings

A read-only inspection of BelieversMeet-Staging (`namosoubpvwbspuczzqj`) confirmed:

- Project is healthy on PostgreSQL 17.11.0.011.
- The existing `public.accounting_*` model is church-scoped. In particular, `accounting_accounts`, `accounting_journals`, `accounting_journal_lines` and `accounting_source_events` require a `church_id`.
- Existing journal/source-event RLS policies authorize authenticated users through church financial permissions such as `accounting.journals.read`.
- Subscription billing currently uses `church_subscriptions`, `church_invoices`, `church_payments` and `subscription_events`. These hold customer billing, invoice, provider payment and entitlement information, not a separate BelieversMeet general ledger.
- `private.platform_admins` exists with RLS enabled. Direct SELECT/INSERT/UPDATE by `anon` and `authenticated` is not granted. The existing `public.is_super_admin()` security-definer function is available for platform authorization.
- No platform chart of accounts, platform journals, platform ledger source-event table or platform settlement ledger was found.
- Neither multi-gateway payment migration (`20261218150000`, `20261218160000`) is present in the Staging migration ledger. No Staging objects or data were changed during this inspection.

**Conclusion:** Do not reuse the church accounting tables for platform subscription revenue. Doing so would incorrectly assign platform revenue to a church and expose platform finance to church-level financial-role policies.

## 2. Accounting boundary

Keep two related but separate records:

1. **Church billing subledger:** `church_invoices`, `church_payments`, `church_subscriptions` and `subscription_events` continue to identify the customer church, the amount it owes, provider payment status and service entitlement.
2. **BelieversMeet platform general ledger:** a separate, platform-owned chart of accounts, journal, period, source-event, settlement and recognition schedule model records the platform's financial position and results.

A platform source event may retain the customer `church_id`, invoice ID and church payment ID as traceability fields. Those fields identify the customer and originating transaction; they must not make the church the owner of the platform journal.

No platform subscription receipt should create a row in the church donation `transactions` table or a journal in the church's `accounting_journals`.

## 3. Proposed private data model

Use a non-API-exposed `private` schema for platform finance tables. Enable RLS as defence in depth, and grant no direct table access to `anon` or `authenticated`. Use narrowly scoped server-only posting functions and Super Admin-protected read/approval RPCs. Do not return raw platform tables or provider secrets to the browser.

| Proposed object | Purpose |
|---|---|
| `private.platform_finance_settings` | Platform legal entity, functional currency, timezone, fiscal calendar, posting controls and configured accounting policy. |
| `private.platform_finance_accounts` | Platform chart of accounts, including processor clearing, bank, fees, deferred subscription revenue, recognized subscription revenue, refunds and FX accounts. |
| `private.platform_finance_periods` | Platform accounting periods, lock/close status and close-control metadata. |
| `private.platform_finance_source_events` | Immutable verified provider events and idempotency keys for completed payments, settlements, fees, refunds, reversals and chargebacks. |
| `private.platform_finance_journals` | Platform-owned journal headers, source links, currency snapshots, maker/checker and posting lifecycle. |
| `private.platform_finance_journal_lines` | Balanced debit/credit lines, account snapshots, functional-currency values and transaction-currency values. |
| `private.platform_payment_settlements` | Provider settlement batch/reference, gross amount, withheld fees, net payout, value date, currency and reconciliation state. |
| `private.platform_subscription_revenue_schedules` | Service-period schedule for recognizing monthly/annual subscription fees over the contracted service period. |
| `private.platform_finance_audit_log` | Append-only actor, action, reason, previous/new status and linked source/journal identifiers. |

All names are proposals, not committed DDL. The exact schema is subject to accounting-policy decisions and disposable PostgreSQL tests.

## 4. Suggested accounting lifecycle

The implementation should distinguish provider confirmation from provider settlement and from revenue recognition.

### A. Verified subscription payment

Only after server-side provider verification of exact merchant reference, tracking ID, amount, currency and final status:

- Record one idempotent platform source event linked to the church invoice/payment.
- Record the gross customer receipt to the appropriate processor-clearing asset account.
- Credit deferred subscription revenue / contract liability until the service period is earned, subject to accountant-approved policy.
- Never create a church donation transaction or church accounting journal.

### B. Provider settlement

When a provider settlement statement or verified settlement record is available:

- Debit the platform bank account for the net payout.
- Debit the relevant payment-processing fee expense for withheld fees.
- Credit the provider-clearing account for the gross settlement amount.
- Reconcile the settlement reference, currency, gross, fee and net to the source payments. Keep unmatched or short-paid settlements in an exception queue.

### C. Subscription revenue recognition

For monthly and annual plans, create an auditable recognition schedule tied to the invoice's service period. Recognize deferred revenue over the service period using the approved accounting policy and platform fiscal calendar. A payment receipt alone must not silently recognize the full annual amount immediately.

### D. Refunds, reversals and chargebacks

- Preserve the original completed source event and posted journal.
- Create a new provider event and a separately linked reversal/refund journal; never delete or mutate posted history to hide a reversal.
- Keep provider status, cash settlement and revenue-recognition consequences distinct.
- Route post-settlement or post-period-close exceptions to an authorized reviewer. Do not automatically reverse a posted journal without the approved reversal workflow.

### E. Multi-currency and approved functional-currency direction

**Approved product direction (18 December 2026): UGX is the initial platform functional currency. The ledger must support additional ISO 4217 currencies from its first release.** UGX is the initial configuration, not a hard-coded system limitation and not a reason to discard foreign-currency source values.

- Seed the platform finance settings with functional currency `UGX`. Before the first accounting period is opened or any journal is posted, an authorized setup workflow must be able to confirm the platform legal entity, fiscal calendar and currency configuration.
- Keep the functional currency as a platform-level setting, separate from church functional currencies and provider settlement currencies. Do not infer the platform currency from a church profile, donation currency, provider account or browser locale.
- Use the ISO 4217 currency catalogue as the authoritative list of supported codes and minor-unit exponents. The initial UGX setup uses the catalogue's zero-decimal precision. Other enabled currencies must retain their own catalogue-defined precision; do not assume two decimal places or hard-code currency-specific rounding in application code.
- Store currency codes and amounts explicitly on every monetary source event, journal line, invoice/payment link and settlement. Retain both the original transaction amount/currency and the functional-currency amount/currency. Use exact decimal or integer-minor-unit representations with explicit precision; do not use binary floating-point for posted money.
- Snapshot the conversion rate, rate direction, source/provider, effective timestamp, rate date and rounding policy used for each conversion. A posted journal must remain reproducible if the currency catalogue, rate source or platform settings change later.
- For UGX-denominated activity, use a 1:1 conversion to functional currency. For other currencies, require an approved rate for the relevant event/effective date. Missing, stale or ambiguous rates must fail closed into a review queue; never silently substitute 1:1 or the browser's displayed exchange rate.
- Permit authorized Super Admin finance setup to enable additional currencies and maintain approved rate sources/rates. Every rate edit and currency enable/disable action must be audited. Disabling a currency must not prevent reading, reconciling or reversing historical activity denominated in it.
- Track provider settlement currency and amount separately from the customer's payment currency. Where the provider converts before payout, retain the provider's gross transaction amount, settlement amount, fees and disclosed conversion details so the clearing and bank reconciliation can explain the difference.
- Recognize realized FX differences when foreign-currency clearing balances are settled or otherwise derecognized. Provide period-end revaluation for open foreign-currency monetary balances, with approved rates, valuation journals and traceable reversal/recalculation controls.
- Balance every journal in the platform functional currency while retaining the applicable transaction-currency values on foreign-currency lines. Validate each amount against that currency's ISO 4217 exponent and validate the functional-currency rounding outcome independently.
- Once the first journal has been posted, changing the platform functional currency must be blocked in ordinary settings. A genuine legal-entity functional-currency change requires a separately approved conversion/opening-balance process with a complete audit trail; it must not rewrite historical journals.
- Keep currency enablement distinct from provider capability. A currency may exist in the catalogue without being enabled for BelieversMeet, and an enabled currency must not be offered at checkout unless the selected merchant/provider supports collection and settlement for it.

## 5. Security and control model

- Platform finance is independent of church roles such as Finance Admin, Accountant and Financial Approver.
- Use the existing `is_super_admin()` authorization pattern for Super Admin read, review and approval actions; do not query the private Platform Admin registry from the browser.
- Provider callbacks and payment settlement must be server-only, idempotent and restricted to verified provider events.
- Use `SECURITY DEFINER` only where necessary, pin `search_path` to an empty value, schema-qualify objects, revoke default `PUBLIC`/anon/authenticated execution, and grant only the intended role.
- Keep private finance tables out of the exposed Data API. Supabase grants and RLS are separate controls; table exposure must not be inferred from RLS alone.
- Enforce maker-checker separation for manual journals, provider settlement adjustments, refunds, reversals and period close. A maker must not approve their own action.
- Posted journals must be immutable; corrections use auditable reversal and replacement records.
- Keep platform merchant credentials in Vercel server-side environment variables or an approved secret store, never in church settings, SQL rows or browser code.
- Reuse the existing `api/payments.js` dispatcher if a payment API route is later needed, preserving the Vercel Hobby function-entry limit.

## 6. Required acceptance tests

1. A verified completed Pesapal or Flutterwave subscription payment creates exactly one platform source event and one balanced journal; a pending, invalid or mismatched payment creates no posted receipt.
2. Duplicate callbacks, IPNs and repeated verification requests do not create duplicate source events, journal headers or lines.
3. The receipt is linked to the correct church billing invoice/payment while the platform ledger remains platform-owned.
4. No event writes a church donation transaction or church accounting journal.
5. Provider settlement gross = net payout + withheld fees, by provider, date and currency; partial, duplicate and unmatched settlements enter an exception state.
6. Annual subscription income follows the approved service-period recognition schedule; monthly recognition is idempotent and period-aware.
7. Refund, reversal and chargeback events preserve the original journal and create traceable correcting entries.
8. UGX is seeded as the initial functional currency; an additional enabled currency can be transacted and reported without changing the functional currency; ISO 4217 zero-, two- and three-decimal precision cases validate correctly; missing/stale rates fail closed; historical rate snapshots remain reproducible; realized and period-end unrealized FX entries balance and reverse correctly.
9. Direct table access is denied to anon/authenticated; unauthorized users cannot call platform finance RPCs; a non-Super-Admin cannot view platform finance.
10. Maker-checker, immutable posted journals, period lock/close and audit log controls pass PostgreSQL 17 runtime tests.

## 7. Delivery sequence

| Tranche | Deliverable | Gate |
|---|---|---|
| 0 | Configure UGX as the initial platform functional currency; confirm the legal entity, enabled ISO 4217 currencies, FX rate governance, revenue-recognition policy, fee/refund/chargeback treatment and fiscal calendar. | Platform accounting policy owner / accountant review; currency and rate settings frozen before the first posted journal. |
| 1 | Private platform finance schema, chart of accounts, periods, RLS, grants, constraints and audit model. | Disposable PostgreSQL 17 migration, RLS/ACL and negative-access tests. |
| 2 | Verified payment source-event capture for Pesapal and Flutterwave subscriptions. | Duplicate, mismatch, pending and replay tests. |
| 3 | Deferred revenue schedule and period-based recognition workflow. | Monthly/annual recognition and close tests. |
| 4 | Provider settlement imports/reconciliation, fees, short-payments and exceptions. | Settlement-to-bank reconciliation tests. |
| 5 | Refund/reversal/chargeback workflow with maker-checker. | Posted-period and reversal audit tests. |
| 6 | Platform Super Admin Finance workspace and reports. | Browser role and audit acceptance. |

## 8. Release boundary and immediate next action

This document is a design proposal. No platform finance migration has been created or applied. No Supabase Staging or Production schema has been changed.

Next engineering action: review this design with the platform accounting policy owner, then create a dedicated feature branch/migration using the Supabase CLI migration workflow. Apply it first to a disposable PostgreSQL 17 database and run security/runtime tests. Do not apply it to shared Staging until exact schema reconciliation and explicit rollout approval are complete.

The existing multi-gateway PR #56 remains a separate Draft candidate and still needs exact-commit Preview deployment, provider Sandbox configuration and end-to-end browser acceptance.
