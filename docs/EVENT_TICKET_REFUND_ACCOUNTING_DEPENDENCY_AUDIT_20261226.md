# Event Ticket Refund V2 — Accounting Integration Dependency Audit

**Audit date:** 26 December 2026 (Africa/Kampala)  
**Refund branch:** `work/event-ticket-refund-reconciliation-20261226`  
**Refund PR:** #126, Draft, based on `preview/user-guide-pastoral-care-p2-2-20261226`  
**Accounting integration branch:** `work/accounting-v2-source-integration-20261223`  
**Accounting PR:** #102, Draft, based on `preview/full-feature-acceptance-20261218`  
**Scope:** read-only source and branch comparison. No migration or runtime behavior changed by this audit.

## Executive decision

Do **not** implement the settlement finalizer directly on the current PR #126 base yet.

The current P2.2 refund base contains the event-ticket Accounting and multicurrency migration files, but it does not contain the earlier Accounting recovery/native-currency dependencies that those files call or assume. Those dependencies exist on the separate Accounting integration branch in PR #102, whose base is an older Preview branch.

The safe order is:

1. Converge the P2.2 user-guide/Pastoral Care Preview base with the complete Accounting integration source in one reviewed integration branch/PR.
2. Validate the complete Accounting migration order and native-currency/FX runtime against a disposable PostgreSQL 17 replay.
3. Rebase or recreate the refund integration line on that converged base.
4. Only then implement and test the refund Accounting snapshot, journal, approval, posting and atomic capacity finalizer.

Do not cherry-pick isolated native-currency SQL into the refund branch or let the refund finalizer duplicate Accounting's native-ledger logic.

## 1. Missing dependency chain on the current refund base

The current refund branch contains the following ticket-accounting files:

- `20261129190000_event_ticket_deferred_revenue_accounting.sql`
- `20261130100000_event_ticket_multicurrency_foundation.sql`
- `20261222092730_event_ticket_pesapal_currency_capabilities.sql`

But its P2.2 base does not contain these prerequisite migrations that are present in PR #102's branch:

- `20261129184000_restore_accounting_church_currencies.sql`
- `20261129185000_restore_accounting_exchange_rates.sql`
- `20261209091853_accounting_recovered_support_foundation.sql`
- `20261209091854_accounting_native_multicurrency_foundation.sql`
- `20261209091856_accounting_native_journal_and_fx_workflows.sql`
- `20261211142153_accounting_reconciliation_fiscal_close_and_event_ticket_workflows.sql`
- `20261222143300_accounting_advanced_role_permissions_recovery.sql`

This is a real source dependency, not just a missing UI feature:

- Ticket multicurrency calls `accounting_select_approved_exchange_rate(...)`; the native-currency foundation supplies it.
- Ticket journal creation calls `accounting_assert_journal_native_snapshots(...)`; the native journal/FX workflow supplies it.
- Event-ticket mapping validation reads `accounting_accounts.currency_code`; the native-currency foundation adds and backfills that column.
- The native journal workflow extends journal lines with account-currency, native-amount, FX-rate, position and transaction-currency snapshots and enforces them during submit, approval and posting.
- Reconciliation and fiscal-close support tables and functions are prerequisites of the recovered Accounting workflow set.

Therefore the current PR #126 base is not a complete executable Accounting foundation for a refund finalizer. The disposable refund fixture can test the refund ledger in isolation, but it cannot prove this cross-feature Accounting integration.

## 2. Existing ticket mapping is not a refund payout mapping

The existing `accounting_event_ticket_mappings` row is one mapping per church. It stores:

- Functional-currency Pesapal clearing account.
- Functional-currency deferred-revenue account.
- Functional-currency ticket-income account.
- Fund and optional department.
- Mapping version and immutable payment-time snapshots.

The existing `accounting_set_event_ticket_mapping(...)` validates all three accounts against the church's functional currency. This is the receipt/revenue-recognition mapping. It should remain unchanged for historical receipts.

The adopted refund policy is different: a Pesapal RefundRequest refunds the buyer in the original payment currency. The refund funding account therefore needs to resolve to the receiving church's **Pesapal merchant clearing ledger account in that original currency**, scoped to the actual receiving merchant and currency.

The native-currency foundation supplies the account fields `currency_code`, `is_monetary_account` and `monetary_account_kind`, and supports native-currency positions. The currently permitted monetary kinds are `cash`, `bank` and `mobile_money`; there is no explicit `payment_processor_clearing` kind. Do not silently classify a Pesapal processor balance as a bank account. The accounting owner should add an explicit processor-clearing classification or approve a clearly documented existing classification before enabling the mapping.

Recommended separate refund mapping contract:

- Church + actual Pesapal merchant identity + original payment currency -> one active, postable Pesapal refund-clearing ledger account.
- That ledger account must be denominated in the original payment currency and configured as a supported monetary asset account.
- Refund mapping must have its own version/effective-date audit and immutable settlement-time snapshot.
- Missing or ambiguous merchant/currency mappings fail closed. Never fall back to the receipt's functional-currency clearing account or to a generic church bank account.

## 3. Dedicated refund event and snapshot are required

The current Accounting source-event vocabulary covers payment completed/reversed and ticket revenue recognition. It does not include a settled event-ticket refund.

The finalizer should create a dedicated idempotent refund-settlement source event linked to:

- The exact V2 refund request.
- The original completed Pesapal transaction and ticket order.
- The accepted provider attempt.
- The independently verified evidence that the customer was actually refunded.
- The original currency and minor-unit exponent.
- The refund amount, merchant identity and the approved refund mapping version.
- The settlement timestamp and approved settlement-date exchange-rate snapshot.

The existing `accounting_source_events` currency-precision guard validates ticket payment events against the **full ticket-order amount**. A partial-card refund has an amount smaller than the original order. The refund event must have its own validation path against the immutable V2 refund-request amount and saved exponent; it must not be forced through the full-order equality check.

A dedicated immutable refund accounting snapshot should bind the request to its source event and capture the selected refund funding account, applicable revenue/deferred account context, native currency movement, functional valuation and exchange-rate evidence. Preserve the original receipt snapshot and all original payment/revenue journals. A future policy allowing multiple partial refunds against one original payment would also require revisiting the existing one-event-per-transaction idempotency key; current V2 permits one provider attempt per original transaction.

## 4. The existing ticket journal helper cannot be reused unchanged

The current `accounting_event_ticket_create_journal(...)` helper accepts only:

- `event_ticket_payment`
- `event_ticket_revenue`

It creates a system journal with `created_by = NULL`, submits it immediately, and sets `approval_required` according to `total_debits >= journal_approval_threshold`.

That is not the right refund control:

- Refunds require an independent approval even when the amount is below the church's normal threshold.
- A refund journal needs a dedicated `event_ticket_refund` source type and a source event tied to the exact refund request.
- The journal maker/submitter identity must be auditable. A system-created row with a null creator does not prove a human maker-checker boundary.
- The generic posting path checks creator/approver separation when a creator exists, but the inspected function does not itself require the posting actor to differ from the approver. The refund finalizer must enforce the approved actor separation explicitly.

Implement a dedicated trusted refund journal builder/submit path or a narrowly reviewed extension to the current Accounting journal framework. It must use the same period, active-account, fund-balancing, native-currency and FX validation used by existing journals. Do not write directly to the journal tables as a shortcut around the approved Accounting workflows.

## 5. Native currency and realised FX requirements

The Pesapal recipient refund is in the original payment currency. The selected Pesapal clearing account is consequently a native-currency monetary asset account.

The native journal workflow records account currency, native debit/credit amounts, movement basis, rate basis, FX rate and rate ID/effective date, transaction currency context, and native position snapshots. Its validator is invoked during journal submit/approval/posting and the posting function updates foreign-currency positions under the native-ledger rules.

A refund that reduces a foreign-currency Pesapal clearing balance cannot be balanced by simply reusing the original payment's functional amount without analysing the currency movement:

- The original receipt has a payment-date FX and functional-amount snapshot.
- The refund reduces the provider-clearing position in the original currency.
- If the refund settlement date has a different approved exchange rate, the functional carrying amount and refund-date value can differ.
- The resulting realized FX treatment must be explicitly mapped and snapshotted. Do not use an unapproved rate, silently reuse today's rate, or discard the difference.

The exact refund-date rate convention, rounding, realized FX gain/loss accounts and treatment of provider fees remain release-blocking policy decisions. If the approved rate, native position or FX mapping is unavailable, the refund journal must remain in review and the ticket/capacity must remain unchanged.

## 6. Revenue debit remains recognition-state dependent

The refund funding credit is the Pesapal clearing account for the original currency, under the adopted default policy. The debit cannot be guessed:

- Before revenue recognition, the ticket amount may still be carried as deferred revenue.
- After the revenue-recognition journal posts, a refund requires an approved revenue-reduction/contra-revenue treatment and must not mutate the posted income journal.
- If recognition is draft/submitted/approved but not posted, the finalizer must coordinate/void or block that unposted recognition journal under an explicit race-safe contract.

The exact debit account, partial-refund proportional basis, fee treatment and FX balancing entries require approved mappings and tests. The immutable original receipt/revenue journal and the original completed Pesapal transaction must remain unchanged.

## 7. Finalizer and concurrency contract

The future finalizer must:

1. Lock and revalidate the exact refund request, original transaction, order and verified settlement/evidence.
2. Resolve and validate the merchant/currency refund-clearing mapping and all functional/FX/revenue mappings.
3. Build a distinct balanced refund journal using native-currency line snapshots and the approved settlement-date FX basis.
4. Force independent journal approval regardless of the normal threshold.
5. Require the approved poster/actor separation before finalization.
6. Post the refund journal through the established native Accounting posting workflow.
7. In the same PostgreSQL transaction, update the refund request's terminal state, revoke only the exact ticket where the approved partial/full policy requires it, update permitted attendee projections and release capacity exactly once.
8. Roll back the journal posting, native position update, refund finalization and capacity effects together if any step fails.

The final integrated PostgreSQL 17 suite must race refund settlement against ticket check-in, event-capacity admission, payment fulfilment/IPN replay and competing finalizer calls. It must prove no deadlock, no duplicate journal, no double seat release, no reissue of a refunded ticket, and no mutation/deletion of prior registration or check-in history.

## 8. Branch sequencing and current release status

- PR #126 is still Draft and targets `preview/user-guide-pastoral-care-p2-2-20261226`.
- PR #102 is still Draft and targets `preview/full-feature-acceptance-20261218`.
- PR #102's head contains the missing Accounting support/native-currency migrations. Its recorded exact-head workflow run [#51330102249](https://github.com/adon-cyber/believersmeet-app/actions/runs/51330102249) failed at the Supabase local-service startup step; the JavaScript syntax job in that run passed. Treat that run as an environment/replay blocker to be rerun and resolved, not as proof that the Accounting code is fully green.
- The current refund head passed its dedicated PostgreSQL 17 workflow [#51990541824](https://github.com/adon-cyber/believersmeet-app/actions/runs/51990541824). That isolated result does not replace a complete Accounting + native-multicurrency + ticket + refund replay.
- No PR was retargeted or merged by this audit. No Staging or Production database was changed; no deployment, feature-flag change, role assignment, merchant credential change or live Pesapal refund request was made.

**Next recommended engineering action:** converge the PR #102 Accounting source with the P2.2 Preview base in a separately reviewed integration branch/PR, clear the exact-head full migration replay, and then base the refund finalizer on that converged source. Keep PR #126 Draft until this dependency is resolved.
