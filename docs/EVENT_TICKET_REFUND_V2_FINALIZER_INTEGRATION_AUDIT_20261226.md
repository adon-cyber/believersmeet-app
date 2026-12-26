# Event Ticket Refund V2 — Finalizer Integration Audit

**Date:** 26 December 2026 (Africa/Kampala)  
**PR:** #126 — Reconciled V2 private ledger and gated Preview/Sandbox provider adapter  
**Status:** source audit and regression gate; no settlement finalizer implemented  
**Scope:** Accounting, native currency/FX, capacity, check-in, payment fulfilment and maker-checker integration

## 1. Decision

Do not port the V1 `confirm_event_ticket_refund_settlement(...)` function into V2. The V2 finalizer must post a distinct balanced refund journal and apply the approved admission/capacity effects in the same PostgreSQL transaction. A provider response, evidence upload, evidence verification or manually entered reference is not a completed refund.

This audit is source-only. It does not apply migrations, change feature flags, write to Supabase, configure Storage, call Pesapal, deploy Vercel or alter Production.

## 2. Existing Accounting contract

### Source-event vocabulary and immutable source precision

The current Event Ticket Accounting migration (`20261129190000_event_ticket_deferred_revenue_accounting.sql`) permits the source event types:

- `ticket_payment_completed`
- `ticket_payment_reversed`
- `ticket_revenue_recognized`

The source type remains `pesapal_transaction`; the idempotency key is church + source type + original transaction + event type. A refund must add one distinct refund event type (proposed: `ticket_refund_settled`) without rewriting the original payment source event.

The native ticket currency migration (`20261130100000_event_ticket_multicurrency_foundation.sql`) allows ISO currency precision from the saved ticket order for ticket source events. The insert precision guard currently recognizes only the three ticket event types above and obtains the saved order amount, currency and minor-unit exponent. A refund event must be added to both the source-event CHECK constraint and this guard. Its source amount/currency/exponent must exactly match the immutable approved refund request and its settlement evidence; the request itself must remain bounded by the original order amount.

The source-event update guard treats identity, amount, currency and precision as immutable. The finalizer must never rewrite the original `ticket_payment_completed` event to represent the later refund.

### Journal source type and posting controls

The Event Ticket Accounting migration currently extends journal `source_type` with `event_ticket_payment` and `event_ticket_revenue`. Its internal `accounting_event_ticket_create_journal(...)` helper only accepts those two values. A dedicated refund source type (proposed: `event_ticket_refund`) and dedicated internal refund-journal builder are required. Do not reuse `manual`, `pesapal_reversal` or mutate the original receipt/revenue journal.

The standard journal functions already provide the posting boundary:

- `accounting_approve_journal` requires `accounting.journals.approve`, accepts only a submitted journal and rejects the creator approving their own journal when a creator identity is present.
- `accounting_post_journal` requires `accounting.journals.post`; verifies at least two lines, header/line totals, overall balance, per-fund balance, an open period containing the journal date, active/postable accounts and active dimensions. It refuses to post when `approval_required = true` unless the journal is approved.
- Posting marks the linked source event `journal_posted` in the same transaction and writes an Accounting audit record.

Refund journals should require independent approval regardless of the ordinary amount threshold. The new internal builder must force `approval_required = true`; it must not inherit the existing payment/revenue helper's threshold-based option to post a small journal without approval. The finalizer should use the established approve/post controls rather than create a second ledger-posting implementation.

### What the existing ticket mapping does not provide

`accounting_event_ticket_mappings` contains clearing, deferred-revenue and ticket-income account IDs plus fund and department. The immutable `accounting_event_ticket_accounting_snapshots` retain those IDs, mapping version, source amount/currency, functional currency, original exchange rate and functional amount.

The mapping does **not** identify a refund payout account (Pesapal clearing versus a merchant bank/wallet account), a fee treatment/account, or a refund-specific FX/realised-gain-loss rule. The finalizer must require explicit approved refund mappings and must not infer the payout destination from the original payment clearing account.

For a refund before revenue recognition, the intended debit may be deferred revenue. After revenue recognition, the debit may instead reverse ticket income or use an explicitly configured contra-income account. The credit depends on where the merchant actually funds the refund. Fees require separate treatment. These choices are not resolved by the current ticket mapping.

Functional accounting currency is UGX/USD while ticket source currency may be any currently supported ISO currency with a saved exponent. The finalizer must reuse the approved native-currency/FX accounting path and must fail closed when a required currency, rate, mapping, native account or rounding rule is unavailable. It must not assume source currency equals functional currency or round by display formatting.

## 3. Capacity contract

Capacity V1 defines `private.lock_event_capacity(event_id)` using an event-scoped transaction advisory lock and excludes `ticket_status = 'REVOKED'` orders from occupied seats.

The existing `enforce_event_ticket_order_capacity()` trigger calculates whether the *new* order state occupies a seat and returns immediately when it does not. A transition to `REVOKED` therefore does not itself take the capacity lock. The V2 finalizer must explicitly call `private.lock_event_capacity(v_event_id)` before releasing a seat.

Capacity must be released only for the ticket policy approved for that request, exactly once, and only after the refund journal has successfully posted. A duplicate evidence callback/finalizer call must not decrement capacity again. If posting, ticket state, attendee update or capacity validation fails, the entire finalization transaction must roll back.

## 4. Check-in and payment-fulfilment lock order

The inspected source currently has two different lock orders:

- `event_ticket_check_in` first selects the paid `event_registrations` row `FOR UPDATE`, and then reads the linked ticket order and transaction `FOR SHARE`.
- `event_ticket_process_verified_transaction` locks the payment transaction `FOR UPDATE`, then the ticket order `FOR UPDATE`, then calls `event_ticket_sync_registration` to upsert the registration and attendee projection.

A finalizer that locks transaction/order and then waits for the registration can deadlock with check-in holding the registration and waiting for the order. The implementation must first reconcile this lock inversion. A safe candidate is for check-in to discover the linked order without a row lock, lock transaction then order, then lock and revalidate the registration before writing the check-in; however, this must be verified against the exact deployed functions and tested rather than assumed.

The integrated concurrency contract must exercise simultaneous check-in versus refund finalization, fulfilment replay versus refund finalization, and checkout/capacity admission versus seat release. The established transaction/order locking discipline and event advisory lock must be honoured.

Registration and check-in rows are historical evidence. Never delete registrations or private check-in rows as a shortcut to revoke admission. Only the approved attendee projection may change; a full refund may mark the linked attendee projection revoked after successful Accounting posting. A partial refund may have a different admission effect and is not decided here.

## 5. Completed-payment callback protection

The current payment fulfilment function rejects a COMPLETED callback when the order is already `REFUNDED` or `REVERSED`, or the ticket is `REVOKED`. Preserve this guard. The integrated test must prove that a repeated original COMPLETED IPN/verification callback cannot reissue a refund-finalized ticket or recreate an active attendee state.

## 6. Required V2 finalization sequence

After the product/control decisions in Section 7 are approved, the intended transaction boundary is:

1. Authenticate the Finance finalizer and check church scope, active/unblocked profile, approved church, dedicated refund permissions and actor separation from purchaser, original approver, provider submitter, evidence recorder and evidence verifier.
2. Lock the original payment transaction, ticket order, refund request, refund decision, provider attempt and verified evidence in a single documented global order. Re-read all state after locks.
3. Prove exactly one accepted/known provider attempt, one independently verified V2 evidence record, one matching one-use storage attestation, exact settlement reference/amount/currency/precision and no prior finalization. Unknown provider outcomes remain held for reconciliation.
4. Require an approved refund accounting policy/mapping, active accounts and dimensions, an open period, required FX data and a valid recognition state. Stop for Finance review on missing or ambiguous evidence.
5. Create/verify the refund-specific Accounting source event and a distinct refund journal from the approved mapping. Preserve the original payment source event, receipt journal, revenue-recognition journal and transaction.
6. Force independent journal approval, then post through the standard Accounting controls. Only after successful posting, apply the approved ticket and attendee effect.
7. Explicitly acquire the event capacity advisory lock and release one seat only when the approved policy requires revocation. Preserve registration/check-in evidence.
8. Append the finalization audit/event and return an idempotent settled result. Any error before commit rolls back the refund source event/journal state and all ticket/attendee/capacity mutations together.

If a product policy requires a separately scheduled journal approval step, the refund remains pending and the ticket/capacity do not change until the later finalization transaction posts the journal successfully.

## 7. Product/control decisions required before enabling settlement

These are intentionally unresolved; no schema default or code path should silently decide them:

1. **Partial refund admission:** does a partial card refund leave the ticket valid, revoke it, or require manual review? V2's request and provider layer can represent partial-card refunds, but one provider attempt is allowed per original transaction.
2. **Already checked in:** are checked-in tickets automatically ineligible, or can a separately authorized exception permit a refund while retaining attendance history?
3. **Refund funding account:** should the refund credit Pesapal clearing when funds are still in clearing, or the specific merchant bank/wallet account after payout? Which account mapping identifies that source for each church/merchant settlement destination?
4. **Provider fees:** can the refund carry a fee or net settlement difference? Which account and evidence capture the fee, and who bears it?
5. **FX:** use the original payment snapshot rate for reversing the original functional amount, or settlement-date valuation with realized FX gain/loss? What are rounding and currency-mismatch rules for native-currency accounts?
6. **Finance matrix:** who may request/approve/submit/verify/post, which actions require distinct actors, and what amount thresholds or exceptions apply? The existing V2 permission namespace `accounting.event_ticket_refunds.*` remains the only refund namespace; do not seed roles before approval.

## 8. Acceptance gates before Preview

- Disposable PostgreSQL 17 full dependency replay with Guest/Manual, confirmation persistence, Event Drafts, Accounting, Capacity V1 and refund V2 migrations in their exact intended order.
- Source-event/journal CHECK constraints and currency-precision guards accept the new refund source types only for valid ticket refund events.
- Refund journal is distinct, balanced overall and by fund, approved even below ordinary thresholds, posted in an open period and immutable afterwards.
- Tests for deferred revenue before recognition and ticket income after posted revenue recognition; missing receipt journal; unposted recognition journal; posted recognition journal; closed period; inactive account/dimension; missing payout/fee/FX mappings.
- No change to the original payment transaction, original payment source event, posted receipt journal or posted revenue-recognition journal.
- Partial refund admission and post-check-in behavior follow the approved policy.
- Two-session tests for concurrent request/provider claim, check-in versus finalizer, fulfilment replay versus finalizer, concurrent new admission versus capacity release, duplicate settlement/finalizer delivery and exactly-once seat release.
- Failure injection at each stage proves atomic rollback of source event, journal posting, order/attendee state and capacity.
- Authenticated Preview browser and private Storage upload/re-download/hash/independent-verification acceptance on the exact deployed SHA.

## 9. Current boundary

This audit adds no migration and no finalizer RPC. PR #126 remains Draft/unmerged. The V2 provider adapter remains hard-gated to Preview/Sandbox. Evidence storage remains separately feature-gated and requires an explicitly provisioned private bucket. No flags, merchant credentials, role assignments, Staging records, Production records, aliases or deployments were changed.
