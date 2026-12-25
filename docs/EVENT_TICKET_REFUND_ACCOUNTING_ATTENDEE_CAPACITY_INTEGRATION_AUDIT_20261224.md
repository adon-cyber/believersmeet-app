# Event Ticket Refund — Accounting, Attendee and Capacity Integration Audit

**Audit date:** 24 December 2026 (Africa/Kampala)  
**Status:** Source-only integration audit; no settlement/finalization code added  
**Target workstream:** Draft PR #120 — Event Ticket Refund Ledger  
**Preview base:** `preview/full-feature-acceptance-20261218`  
**Preview base SHA:** `c7a0a5341f2de05a923cde19da6e53e4cfa83a89`

## 1. Executive result

The existing Event Ticket system has separate payment, ticket-issuance, attendee-projection, check-in, event-capacity and accounting lifecycles. A merchant refund must therefore be a **new, distinct settlement lifecycle**. It must not reuse the provider-reversal path, edit the original payment transaction, delete admission evidence, or release capacity when Pesapal merely accepts a refund request.

The source review establishes these safe boundaries:

1. Keep the original `public.transactions` row and original completed-payment accounting source event/journal as historical payment evidence.
2. Recognize the merchant refund through its own immutable refund-settlement evidence, its own accounting source event and a balanced, independently reviewed journal.
3. Only after independent proof of actual settlement should the same trusted database transaction move the ticket order to `payment_status='REFUNDED'` and `ticket_status='REVOKED'`, update the appropriate attendee projection, and release the capacity reservation.
4. Preserve check-in evidence. A paid registration with a check-in row cannot be deleted because of the check-in foreign key. Guest check-ins are stored in a separate private table and must also remain intact.
5. Do not call the reversal processor to simulate a merchant refund. Provider reversal and merchant refund are different events with different evidence and accounting consequences.

**No finalization implementation is authorized by this audit.** Refund eligibility after check-in, accounting treatment after delivery/revenue recognition, provider final-settlement evidence, and the Finance role matrix still require explicit decisions.

## 2. Exact source refs inspected

### Preview-base accounting and ticket lifecycle

| Source | Ref / blob SHA |
|---|---|
| `supabase/migrations/20261121100000_accounting_double_entry_journals.sql` | Preview base `c7a0a534…`; blob `a0dad5ad2a081bd950ad325b379665c6ff9fba56` |
| `supabase/migrations/20261129170000_event_ticket_order_foundation.sql` | Preview base; blob `277a9055fc7961daa8bd3ed8436d8f6f4265c112` |
| `supabase/migrations/20261129180000_event_ticket_checkout_fulfillment.sql` | Preview base; blob `fb55f3c84ad6243f924d53530cec6266a06b0415` |
| `supabase/migrations/20261129190000_event_ticket_deferred_revenue_accounting.sql` | Preview base; blob `3e79e76dd4ac0b6a3d6e1017adc355838671e6c4` |
| `supabase/migrations/20261129200000_event_ticket_attendee_registration_integration.sql` | Preview base; blob `7bddbb8d3c374fcda26fd2f6e5e9f0bf72e14017` |
| `supabase/migrations/20261130100000_event_ticket_multicurrency_foundation.sql` | Preview base; blob `b3f2641ee60fd4d14fe3af5d228be684b8feeba4` |
| `supabase/migrations/20261208141907_secure_event_ticket_checkin.sql` | Preview base; blob `c08a6e471594e3be84b7ad6c117e22f146299889` |

### Separate Draft dependency source

| Dependency | Exact branch head | Relevant source |
|---|---|---|
| PR #105 Guest / Manual Payment and receiving-church hardening | `689ec5d657f8eaafebc74c38d96e8602d7b65683` | `20261217180000_add_event_guest_manual_payment_workflow.sql`, blob `a0012f2a8a052c9327082892cc329ca1c6130e57` |
| PR #116 Event Capacity V1 | `941287eb209193e8ce077f6d3365f112bd0a0bf8` | `20261224160000_event_capacity_v1.sql`, blob `916f5627104a1e7d735811a93fdb00aa8fb8551e` |
| PR #118 private Pesapal confirmation/tender evidence | `c055656c78b1a18a5c4ec55b9523830ebb782382` | `20261224170000_event_ticket_provider_confirmation_persistence.sql` and API/helper changes |
| PR #120 refund ledger and request/read boundaries | `26a55856ae120bfadd4b099900ed5c1bc7e3d93d` | `20261224180000_event_ticket_refund_ledger.sql` plus classifier/concurrency tests |

All four implementation dependencies are open Draft PRs and unmerged. Their source is not presumed to be in Preview or Staging.

## 3. Payment and ticket state are deliberately separate

The order foundation allows separate `payment_status` and `ticket_status` values. It already includes `REFUNDED` as a permitted payment status and `REVOKED` as a ticket status, but these values alone do not implement refund settlement.

The verified ticket processor currently accepts original transaction states `COMPLETED`, `FAILED` and `REVERSED`:

- `COMPLETED` can issue the ticket and synchronize member registration/attendee projections.
- `FAILED` can mark an uncompleted order failed.
- `REVERSED` marks the order `REVERSED/REVOKED`, then removes only the registration linked to that order and marks its linked attendee projection revoked.
- A later `COMPLETED` notification is explicitly prevented from reactivating an order already marked `REVERSED`, `REFUNDED` or `REVOKED`.

The refund processor must not change the original transaction to `REFUNDED` or `REVERSED`. That row describes the original payment and is the source evidence used by Pesapal verification and accounting. A merchant refund should produce a new refund lifecycle alongside the original completed transaction.

**Required future behavior:** a repeated/or delayed original `COMPLETED` IPN or verification callback after a finalized refund must not issue the ticket again. Prefer an explicit idempotent `already_refunded` no-op result for a refund-finalized order, rather than letting a normal callback reach a generic error path. This must be tested against the real merged lifecycle.

## 4. Accounting source events and journal constraints

### 4.1 Existing source-event idempotency

The accounting foundation currently constrains source events to `source_type='pesapal_transaction'` and initially allows `payment_completed` / `payment_reversed`. Its idempotency key is:

```text
(church_id, source_type, source_transaction_id, event_type)
```

Event-ticket accounting expands the event vocabulary to include:

- `ticket_payment_completed`
- `ticket_payment_reversed`
- `ticket_revenue_recognized`

It also extends journal source types to include `event_ticket_payment` and `event_ticket_revenue`. It does **not** add a refund-settlement source event or refund journal source type.

A journal is uniquely linked to a source event by the unique `(church_id, source_event_id)` index. Therefore the future refund needs a distinct source event identity and a distinct journal source type; it must not collide with or reuse the original `ticket_payment_completed` event.

### 4.2 Current ticket journal treatment

The current event-ticket mapping contains clearing, deferred-revenue and ticket-income accounts, plus fund/department. Its immutable per-payment accounting snapshot preserves the mapping version, account IDs, source ticket amount/currency, functional currency, exchange rate and converted functional amount.

The internal `accounting_event_ticket_create_journal(...)` helper currently accepts only:

- `event_ticket_payment`
- `event_ticket_revenue`

A future refund journal will require a separately reviewed source type and dedicated trusted creation path. No refund-specific account/mapping is presently included in this mapping.

### 4.3 Refund accounting is conditional on delivery/revenue-recognition state

The original ticket receipt journal records deferred revenue (debit clearing, credit deferred ticket revenue). Recognition occurs only after the event manager explicitly confirms delivery and the receipt journal is posted. Calendar dates do not release revenue automatically.

The refund treatment must distinguish at least:

| Original ticket accounting state | Required design treatment |
|---|---|
| Receipt source event/journal missing, incomplete or not posted | Do not synthesize a clean refund journal. Route to reconciliation/manual review unless a fully specified safe void/correction path is approved. |
| Receipt posted; ticket revenue not yet recognized | Refund settlement must reduce the deferred-revenue liability and record the matching settlement/clearing credit, subject to approved account mapping and open-period checks. |
| Revenue-recognition journal submitted/approved but not posted | It must be prevented from posting after refund finalization. Source-event `requires_review` alone is not a posting guard in the current journal-posting RPC; explicitly void or block the unposted recognition journal in the same controlled workflow. |
| Revenue-recognition journal posted | The refund may require a separately approved reversal of recognized income/contra-revenue treatment plus the settlement entry. Do not mutate a posted journal or silently reverse it. |
| Partial refund | The amount, deferred-revenue allocation, fee treatment and income/contra-income accounting must be explicitly approved and balanced. |

The exact debits/credits and whether a dedicated refund/contra-revenue account is required remain a Finance policy decision. The current event-ticket mapping is not sufficient to assume that decision.

### 4.4 Proposed accounting identity — not yet implemented

Subject to Finance approval, the future design should add a distinct event such as `ticket_refund_settled` and a distinct journal source type such as `event_ticket_refund`. The event should be idempotently tied to:

- church, event, ticket order and original transaction;
- the exact approved refund request ID;
- the one provider attempt and independently verified settlement evidence;
- settled amount, original currency and saved minor-unit exponent;
- settlement date and provider/merchant reference;
- the functional-currency amount and approved FX treatment.

Do not reuse `ticket_payment_reversed`, `payment_reversed`, `pesapal_reversal` or the reversal processor to represent a merchant refund.

## 5. Multicurrency and FX requirements

The event-ticket multicurrency foundation stores `currency_minor_unit_exponent` on the order and `source_currency_minor_unit_exponent` on accounting source events and accounting snapshots. The values are derived from the currency catalogue and protected by precision checks.

For every refund:
- Use the immutable ticket order's saved amount, currency and exponent; never trust a browser-supplied value or current catalogue setting.
- Enforce provider tender rules from the verified private PR #118 snapshot: the current classifier maps recognized card methods to provider `partial_or_full` and mobile-money methods to `full_only`; unknown values require review.
- Preserve the original currency on Pesapal submission and on settlement evidence.
- Define whether the refund journal translates using the original payment-date FX snapshot, settlement-date approved FX, or a two-rate approach that records realized FX differences. Do not silently reuse the receipt FX rate as the refund settlement rate.
- Require an open accounting period for the approved accounting date, with a manual review path if the period is closed or the applicable rate is missing.
- Record a refund-specific immutable FX/account mapping snapshot so later mapping or catalogue changes cannot rewrite refund accounting.

The application may choose a full-refund-only V1 policy even though Pesapal allows partial card refunds. That remains unapproved and must not be inferred from the provider constraint alone.

## 6. Member attendee and registration integration

The paid ticket registration integration creates one `event_registrations` row and one `event_attendees` projection per ticket order. The order ID is stored on both records; partial unique indexes preserve one projection per order. The synchronization function validates completed payment, issued ticket, buyer, church, event, merchant reference, amount and currency before creating or repairing projections. An unrelated existing registration or attendee record is not overwritten; it sends the case to review.

The existing registration-delete guard only permits deletion of a ticket-linked registration when its order is exactly:

```text
payment_status = 'REVERSED'
ticket_status = 'REVOKED'
```

That guard currently models provider reversal only. A merchant refund needs an explicit, audited `REFUNDED/REVOKED` path if the product policy chooses to remove an unadmitted registration. It must not loosen the guard to permit arbitrary deletion.

### 6.1 Check-in evidence is protected

`private.event_checkins.event_registration_id` is unique and references `public.event_registrations(id)` with `ON DELETE RESTRICT`. This preserves the relationship between a successful member admission and the original registration. Deleting a checked-in registration will fail while its check-in record exists.

Guest/manual check-in uses a separate private table, `private.event_ticket_guest_checkins`, keyed to the order. It is also historical admission evidence and must not be deleted as a side effect of a refund.

The check-in RPC itself verifies a paid member ticket against a matching completed transaction and an issued ticket. It does not permit a refunded/revoked order to pass the paid-ticket admission check. That protects future admission after the order transition, but it does not decide whether a refund is allowed after an earlier successful check-in.

### 6.2 Outstanding admission policy

The current buyer refund-request RPC does not check whether a paid ticket has already been checked in. The product/control owner must decide whether:
- a ticket already used for admission is ineligible for automated refund;
- it may be requested but must always route to independent manual review; or
- a specific exception path is allowed with additional approval and evidence.

Until this is explicitly decided, the safe implementation boundary is **no automatic provider submission or automated finalization for an already-checked-in ticket**. Preserve existing check-in and registration history. Do not delete check-in rows, and do not silently turn a successful admission into a cancelled attendance record.

For tickets not yet checked in, the finalizer still needs a clear attendee-record treatment. Candidate design: retain the authoritative ticket order as `REFUNDED/REVOKED`, mark the associated `event_attendees` projection as revoked, and only remove the linked registration when no check-in record exists and the approved re-purchase policy permits it. This candidate is not a final product decision.

## 7. Event capacity V1 interaction

PR #116 counts:
- registrations whose `event_ticket_order_id IS NULL` (free/non-ticket admissions); and
- ticket orders whose `ticket_status IS DISTINCT FROM 'REVOKED'` and whose payment state is `COMPLETED`, or `PENDING` with an unexpired reservation, attached provider transaction, or awaiting manual approval.

A paid order and its linked attendee registration count as one seat, not two. Failed/expired unsubmitted orders release their reservation. A submitted-pending Pesapal order and an awaiting-approval manual receipt keep their reservation.

This means recording a refund request, approving it, or receiving Pesapal's refund-request acceptance must not release a place. The reservation remains while the order is still completed/issued. The final settled projection must move the order to `REFUNDED/REVOKED`; only then does the capacity count stop including it.

### 7.1 Capacity-lock coordination

Capacity V1 uses `private.lock_event_capacity(event_id)` with a transaction-scoped advisory lock on an event-specific hash. Its ticket-order trigger takes that lock for rows that still occupy a place. A transition to a non-occupying state can take an early return in the capacity trigger, so a future refund finalizer should explicitly coordinate on the event-capacity lock rather than assuming the trigger will serialize seat release.

Proposed finalization sequence, subject to integration testing:

1. Lock the original transaction, refund request and order in the established transaction-before-order discipline.
2. Validate approved request, one provider attempt, matching provider settlement evidence, amount/currency/exponent and independent verifier.
3. Acquire the event-capacity advisory lock using the same helper/key as Capacity V1.
4. Record the refund-settlement event and balanced refund journal.
5. In the same database transaction, update the order to `REFUNDED/REVOKED`, set `ticket_revoked_at`, update attendee projections under the approved check-in policy, and mark the refund request/settlement projection finalized.
6. Commit all database effects together. Any accounting or attendee failure must roll back settlement finalization and seat release, or leave the request in a clearly auditable manual-review state; never partially revoke a ticket while omitting its accounting record.

The implementation must validate the exact lock order against the merged capacity and ticket lifecycle source to avoid introducing a lock cycle. Add a concurrency test in which a refund finalization releases one place while two registrations compete for it: exactly one new registration may take the released place.

## 8. Guest and manual/offline payments are a separate refund lane

The current PR #120 request RPC is buyer-only and accepts a completed Pesapal ticket payment. It requires a non-null authenticated purchaser whose `profiles`, order and transaction identity all match. It does not cover walk-in guest orders or manual/offline payment methods.

PR #105 defines a separate private manual-payment evidence table with a one-time `awaiting_approval → approved/rejected` decision, maker-checker separation and append-only audit. Manual approval changes the transaction and order to completed/issued and produces a separate manual accounting source type. Guest check-ins also have a separate private evidence table.

Therefore:
- Do not submit a cash, bank transfer, mobile-money-receipt, POS or other manually recorded payment to Pesapal's RefundRequest API.
- Do not extend the current buyer-only Pesapal refund RPC to guest orders or manual-payment transactions.
- If manual/offline reimbursements are later included, define a separate request, approval, disbursement, proof-of-payment, accounting and attendee/capacity lane after PR #105 is deliberately integrated.
- Guest/manual refund eligibility, reimbursement actor, payout evidence and event manager authority are unresolved.

## 9. Recommended finalization state model

This is a proposed target, not implemented code:

| Stage | Refund ledger | Original transaction | Ticket order | Attendee / capacity |
|---|---|---|---|---|
| Buyer request | `requested` | remains `COMPLETED` | remains `COMPLETED/ISSUED` | unchanged; seat held |
| Finance decision | `approved` or `rejected` | unchanged | unchanged | unchanged; seat held |
| Provider submission accepted | `provider_pending` / accepted | unchanged | unchanged | unchanged; seat held |
| Provider outcome uncertain | `requires_review` | unchanged | unchanged | unchanged; seat held |
| Independent final settlement verified and accounting succeeds | settled/final projection | unchanged, still original completed-payment evidence | `REFUNDED/REVOKED` | preserve check-ins; apply approved registration/attendee treatment; release capacity atomically |
| Accounting/evidence/admission conflict | `requires_review` | unchanged | unchanged until reconciled | seat remains held |

Never use a client callback, provider acceptance response, original payment-status response, or an operator's unverified assertion as the final settlement signal.

## 10. Acceptance tests required before finalization implementation is release-ready

### Accounting
- New refund-settled source event is distinct from payment reversal and is idempotent per refund request/original payment.
- New refund journal source type is accepted by constraints and only one journal is linked to the source event.
- The approved debit/credit treatment is balanced for deferred-revenue and revenue-recognized cases.
- Missing/unposted original receipt journal, missing snapshot, mapping mismatch, closed period, missing FX or unposted recognition journal routes to review or is safely voided according to policy.
- Posted journals are never mutated; any required journal reversal follows the existing independent approval/posting workflow.
- Multi-currency amount/exponent and refund FX snapshot are preserved; partial rounding and FX gain/loss treatment are tested.

### Attendee / check-in
- A finalized refund cannot be reissued by a repeated original COMPLETED IPN/verification callback.
- A revoked/refunded ticket cannot be checked in after settlement.
- A previously checked-in registration/check-in record remains historically intact and cannot be deleted by refund processing.
- Guest/manual check-in evidence is preserved; no Pesapal workflow is used for manual/guest payments.
- Re-purchase after a refunded order behaves according to an explicit product policy and does not overwrite an unrelated registration.
- A failure to update an attendee projection cannot produce a partial refund finalization or capacity release.

### Capacity and concurrency
- Request, approval and provider acceptance leave the place reserved.
- Independently settled refund releases exactly one reservation.
- The paid linked registration is not double-counted.
- Concurrent registration/refund settlement under the event advisory lock yields no oversell or double release.
- A duplicate settlement notification/finalizer call is idempotent and cannot free a second place.
- Capacity reduction and aggregate capacity status remain correct after a refund.

### Security and dependency integration
- Exact church/order/transaction/refund-request linkage is validated under row locks.
- Only trusted service-role/database boundaries can record provider result or final settlement evidence.
- Final verifier differs from requester/approver according to the approved maker-checker model.
- No direct browser mutation or cross-church access to private evidence.
- Full tests run against the exact integrated Preview dependency line, not only the current minimal PR #120 fixture.

## 11. Dependency and release sequence

All dependency PRs remain separate Drafts and unmerged at audit time:

1. **PR #105** — Guest / Manual Payment foundation and receiving-church validation. This establishes the guest/manual-payment source and event Finance permission namespace.
2. **PR #116** — Capacity V1. Its migration explicitly requires the Guest / Manual Payment migration first; it must not be rolled out on its own to current Staging.
3. **PR #118** — private Pesapal confirmation and tender snapshot. Must be deliberately integrated before implementing/calling the refund provider adapter.
4. **PR #120** — private refund ledger, buyer request and Finance read/decision contracts. This audit is a source-only specification for its future accounting, attendee and capacity finalization work.

This dependency order is not merge approval. Consolidation, migration order, exact Preview acceptance and each Staging migration still require their own release approvals.

## 12. Product/control decisions still required

1. Whether an already checked-in ticket may ever be refunded automatically.
2. Whether a checked-in ticket may be requested but always routed to manual review.
3. Whether a non-checked-in refunded registration is removed or retained as a revoked historical roster record.
4. Whether a refunded buyer may repurchase the same event ticket, and how any existing registration/check-in projection is handled.
5. Full-refund-only V1 versus partial card refunds, and whether fees are refundable.
6. Which Finance roles may read/approve/verify refunds, and any independent amount limits.
7. Which provider/merchant evidence proves refund settlement for this specific Pesapal merchant account.
8. The accounting treatment and FX policy before/after ticket delivery and revenue recognition.
9. Whether organizer cancellation/postponement requires a separate refund reason and approval flow.
10. Whether manual/guest offline reimbursements are excluded from V1 (current technical scope says yes).

## 13. Release and safety boundary

This audit is source inspection and documentation only. It does not modify the database, ticket lifecycle, attendee records, accounting rules, provider behavior or capacity logic.

- No Staging migration/write or migration repair.
- No Production access or change.
- No Pesapal refund request or credential use.
- No Vercel Preview deployment/alias change.
- No PR merge or Draft/ready-state change.
- PR #105, #116, #118 and #120 remain independent Drafts until the integration plan and exact Preview acceptance are explicitly approved.


## 14. Trusted private evidence storage and two-person verification — 24 December 2026

The finalization contract is maintained in `docs/EVENT_TICKET_REFUND_SETTLEMENT_FINALIZATION_CONTRACT_20261224.md`. PR #120 now has a Preview-only server route at the public route `/api/event-ticket-refund-evidence` (rewritten in `vercel.json` to the shared `api/pesapal-event-ticket-capabilities.js` function) and the handler at `lib/event-ticket-refund-evidence-api.js`, with file primitives at `lib/event-ticket-refund-evidence.js`.

- The route requires a verified Bearer session, a Vercel Preview environment and the explicit `EVENT_TICKET_EVIDENCE_STORAGE_ENABLED=true` feature flag. It is disabled by default.
- A church-scoped read-only permission preflight rejects requesters, original approvers and users without `accounting.event_ticket_refunds.evidence.record` before the API reads or uploads the file. The authenticated record RPC repeats the checks under transaction locks.
- The API accepts only PDF/JPEG/PNG signatures up to 4 MiB, generates the object key server-side and writes to a private `event-ticket-refund-evidence` bucket with `upsert=false`.
- It downloads the stored object and hashes the actual retained bytes. A service-role-only database RPC creates a single-use attestation bound to actor, refund request, object key, SHA-256, MIME type and byte length. The authenticated record RPC consumes that attestation; the browser cannot submit a path or digest.
- Independent verification retrieves only minimal object metadata after the dedicated `evidence.verify` permission check, downloads and hashes the same retained object, creates a separate attestation for the verifier and consumes it once through the verification RPC.
- Evidence, verification, server attestation and attestation-consumption tables are RLS/Force-RLS protected and append-only. The API returns no signed/public object URL. No Finance permission role mappings have been added.

The disposable PostgreSQL 17 tests cover the service-only attestation boundary, path/MIME/hash validation, authorized preflight, unauthorized preflight denial, exact object metadata binding, one-use record and verify consumption, actor separation and no refund/ticket/capacity mutation from evidence actions. Node tests cover PDF/PNG/JPEG signature parsing, SHA-256 calculation, size limits, streamed request-body limits, bearer parsing and object-key namespace validation.

**Integration limitation:** the code has not been deployed to Preview or exercised against a real Supabase Storage bucket. The Preview-only feature flag remains off. The CI fixture proves the SQL attestation contract, not the live Storage API, Vercel body streaming, bucket configuration or browser round-trip. A dedicated Preview Storage/browser acceptance gate is still required before enabling the flag.

No finalizer, accounting refund posting, order/ticket transition, attendee mutation or capacity-release logic has been implemented. These remain blocked on confirmed Pesapal settlement finality, Finance accounting/FX treatment, admission policy, approved role mappings, the real Preview storage/browser acceptance and full integrated schema acceptance.
