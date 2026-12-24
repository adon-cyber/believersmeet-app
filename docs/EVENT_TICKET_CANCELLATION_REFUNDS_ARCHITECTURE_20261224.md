# Event Ticket Cancellation and Refunds — Architecture and Release Audit

**Date:** 24 December 2026 (Africa/Kampala)  
**Status:** Design-only candidate; no refund implementation or migration in this document  
**Review base:** `preview/full-feature-acceptance-20261218` at `c7a0a5341f2de05a923cde19da6e53e4cfa83a89`  
**Production:** untouched

## 1. Executive summary

BelieversMeet currently has distinct paths for free-event registration cancellation, unpaid Pesapal order cancellation, and provider-reported payment reversal. It does **not** yet have a complete buyer refund-request and Finance-approved refund-settlement workflow for a paid event ticket.

These paths must not be collapsed:

- Cancelling a free registration removes a zero-value registration.
- Cancelling an unpaid Pesapal order asks Pesapal to close an order that has not completed.
- Refunding a completed paid ticket is a separate financial operation. It requires internal church controls and Pesapal's refund process, or an independently evidenced offline/manual disbursement.
- A provider reversal is an inbound provider outcome. It is not the same as a merchant-initiated refund.

The recommended next implementation is a separate, church-scoped, append-only refund workflow with independent Finance approval. The original payment and its evidence remain intact. A ticket is revoked only after a refund is confirmed as completed, or an offline/manual refund is recorded as paid and independently verified. A Pesapal API response saying a refund request was received must never be treated as proof that the money has been returned.

## 2. Verified current-state findings

### 2.1 Existing paid/free cancellation boundaries

Read-only inspection of the live BelieversMeet-Staging project found:

- `public.cancel_event_registration(uuid)` is a postgres-owned SECURITY DEFINER RPC with an empty `search_path`, granted to `authenticated`. It requires an active signed-in user and rejects any event whose `pricing_type` is not `free`. It only deletes the current user's registration for that event.
- `public.remove_event_registration(uuid)` is also server-authorized for an event manager and rejects paid or not-yet-priced event registrations. It is not a paid-ticket refund action.
- `public.event_ticket_process_verified_transaction(uuid)` is a server-only RPC (service role) for verified Pesapal ticket outcomes. It validates the transaction/order relationship. A verified `REVERSED` outcome marks the order `REVERSED`, sets the ticket to `REVOKED`, and removes or revokes only the attendee rows linked to that order. It does not request a refund.
- The event-ticket order status constraint includes `REFUNDED`, but an allowed status value does not implement a refund request, an approval, a provider call, evidence that money moved, or accounting settlement.

The current paid-event member cancellation and administrator removal actions therefore correctly fail closed. Do not loosen either RPC to make paid tickets cancellable.

### 2.2 Guest/manual payment foundation is not deployed to Staging

Read-only Staging queries confirm that `public.event_ticket_orders` and `private.event_drafts` exist, but these private Guest / Manual Payment objects do not currently exist:

- `private.event_ticket_guest_attendees`
- `private.event_ticket_guest_checkins`
- `private.event_ticket_manual_payments`
- `private.event_ticket_manual_payment_audit`

Source migration `20261217180000_add_event_guest_manual_payment_workflow.sql` is present in Preview source, and PR #105 carries a hardening edit to that migration, but the migration has not been applied to the current Staging project. The Preview-source manual-payment reversal guard explicitly rejects a manual reversal and says that it requires a separate approved refund/reversal workflow.

Consequences:

- Do not implement manual-payment refund execution against an assumed live Staging table.
- The manual refund tranche must depend on the reviewed/hardened Guest / Manual Payment foundation being deliberately included in a future Staging rollout.
- No refund migration may be applied by itself to current Staging.

### 2.3 Pesapal confirmation-code persistence gap

Pesapal API 3.0 requires the payment's `confirmation_code` for a refund request and explicitly instructs integrators to save it when payment completes. The Get Transaction Status response supplies it.

The current Staging `public.transactions` inventory contains `pesapal_tracking_id` and `pesapal_reversed_at`, but no confirmation-code or refund fields. The current Preview source `api/pesapal-event-ticket-verify.js` updates transaction status and tracking ID but does not persist `confirmation_code`; the IPN handler also does not persist it.

A future refund implementation must add a protected server-side persistence field for the Pesapal confirmation code and save it from the verified status response. It must not be returned to the browser or made available through ordinary client table reads. An alternative design may re-query Get Transaction Status using the saved tracking ID at refund submission time, but the code should still be persisted at payment completion as Pesapal recommends.

## 3. Verified Pesapal API 3.0 contract

Official Pesapal documentation was reviewed on 24 December 2026:

- Refund endpoint: `POST /api/Transactions/RefundRequest`, using a bearer token and the body fields `confirmation_code`, `amount`, `username`, and `remarks`.
- Only payments with status `COMPLETED` can be refunded.
- One refund request is allowed per payment.
- Card payments can be refunded partially or fully; mobile-money payments can only be refunded in full.
- A refund cannot exceed the original payment and is returned in the original currency to the original card or wallet.
- A `status: "200"` response means Pesapal accepted the refund request. It does **not** mean the money has moved. The merchant account must approve the refund before Pesapal pays it back.
- The separate `POST /api/Transactions/CancelOrder` endpoint is for unpaid/failed/pending orders only. It is not the mechanism for completed payments, and the documentation says an order can be cancelled only once.

Primary references:

- Refund: https://developer.pesapal.com/api/refund/
- Get transaction status: https://developer.pesapal.com/api/transaction-status/
- Cancel order: https://developer.pesapal.com/api/cancel-order/
- API error/response handling: https://developer.pesapal.com/api/errors/

**Integration rule:** a successful HTTP response or Pesapal `status: "200"` for `RefundRequest` must be stored as `request accepted / awaiting merchant-provider processing`, never as `refunded`. The current API documentation does not describe a refund-completion callback or a refund-status lookup endpoint. Before automating final settlement detection, confirm with Pesapal whether a refund-specific notification/status facility exists for the actual merchant account. Until then, completion needs separately evidenced merchant-portal/settlement confirmation recorded by an authorized Finance user.

## 4. Recommended V1 scope

### 4.1 Keep cancellation and refund as separate workflows

**Unpaid Pesapal order**

- The user or an authorized event manager may request cancellation of an unpaid order.
- Server-side code verifies the order is still unpaid/pending and checks current provider status.
- The system may call Pesapal CancelOrder once for an eligible unpaid order.
- A confirmed provider cancellation closes the unpaid order and releases its reservation. A timeout or ambiguous response remains pending review; do not assume cancellation succeeded.

**Completed Pesapal ticket**

- Create a refund request against the original completed transaction and ticket order.
- Preserve the original payment, provider confirmation code, transaction reference and order record.
- Require an independent internal Finance approval before submitting a provider refund request.
- Record Pesapal's response as accepted or rejected. Accepted means awaiting merchant approval/processing, not paid back.
- Record external completion evidence separately, using a second authorized Finance action if the provider has no refund-completion notification/status integration.
- Only after completion is confirmed should the system atomically mark the order `REFUNDED`, revoke the ticket, and revoke/remove the attendee projection associated with that order.
- Repeated requests and repeated submissions must be idempotently rejected or return the existing refund state; never submit a second Pesapal refund request for the same payment.

**Offline/manual ticket payment**

- Do not call Pesapal for a cash, bank-transfer, cheque, mobile-money-at-venue or other manually recorded payment.
- Use a separate Finance refund-disbursement record with original order/payment linkage, amount/currency, disbursement method, paid date, reference/evidence and reason.
- Require a different Finance Approver from the person who records the disbursement.
- Only after the disbursement is evidenced and independently approved should the ticket be revoked and the payment be marked refunded.
- Do not set a manual transaction to Pesapal `REVERSED`; the provider did not reverse it.

### 4.2 V1 refund amount policy

Recommended conservative V1: **full refunds only**. This fits Pesapal's mobile-money requirement and avoids ambiguous ticket states and split financial settlement during the first implementation. The data model should use precise `numeric` values and ISO currency exponent snapshots so a future card-only partial refund capability can be added without redesigning the ledger.

This is a product-policy recommendation, not an already-approved BelieversMeet rule. Before implementation, the product owner must decide whether V1 should remain full-refund-only or expose Pesapal's card partial-refund capability. Even if partial refunds are later enabled, Pesapal documents only one refund request per payment, so multiple instalment refunds must not be assumed.

### 4.3 Proposed internal lifecycle

Use a dedicated private refund-request ledger rather than overloading `event_ticket_orders.payment_status` with workflow stages.

Suggested states:

1. `requested` — buyer or authorized staff submitted the reason.
2. `rejected_internal` — authorized reviewer denied it with a required reason.
3. `approved_internal` — separate Finance Approver approved submission.
4. `provider_submit_pending` — server is preparing the one allowed provider request; safe retry/idempotency metadata is present.
5. `provider_request_accepted` — Pesapal accepted the request, but funds have not been confirmed returned.
6. `awaiting_provider_merchant_approval` — merchant-side approval / processing remains outstanding.
7. `refund_confirmed` — independent provider or merchant settlement evidence has been recorded.
8. `refund_failed` / `requires_review` — provider rejected, returned an ambiguous result, or records do not reconcile.

For manual/offline settlement, use a distinct settlement path and evidence ledger rather than pretending that it went through Pesapal.

The request ledger should be append-only for decisions and provider submissions. Mutable status may be a derived/current projection, but the immutable event trail records each actor, timestamp, reason, amount, currency, original payment/order, provider response classification, and settlement evidence reference.

### 4.4 Authorization and maker-checker

Use dedicated permission keys rather than inferring refund authority from the existing event-payment read permission:

- `events.refunds.read`
- `events.refunds.request`
- `events.refunds.approve`
- `events.refunds.submit`
- `events.refunds.confirm`

The audited Finance role matrix must explicitly assign these permissions. Do not silently grant every role that can view or record event payments the ability to approve refunds.

Required server-side controls:

- Requester/recorder cannot approve, reject or confirm their own request.
- Refund approval is distinct from the event manager's operational decision.
- The approver must have the explicit church-scoped permission for the original order's receiving church.
- Verify event, church, buyer/guest, original transaction, completed state, amount, currency, payment method, order-time precision and ticket linkage under row locks.
- Check for a prior refund request/provider submission on the same transaction before allowing another.
- Do not permit the browser to supply the provider confirmation code, provider amount, merchant reference, church, original payer or final status.
- Provider calls use server-side credentials only. No provider secret or full confirmation code is returned to the browser.
- All private tables remain RLS/Force-RLS protected with no direct API-role table mutations; lifecycle changes use narrowly scoped SECURITY DEFINER RPCs with an empty `search_path`.

## 5. Accounting and admission consistency

A refund is not just a ticket-status update.

- Preserve the original payment and its audit history. Never delete the transaction, payment order, original manual evidence or original ticket.
- Create separate refund source events and settlement records so the original income/cash entry remains traceable.
- Align the refund accounting event with the deferred event-ticket revenue model, the payment-time accounting snapshot, and the receiving church's functional currency. Do not silently reuse today's FX rate or rewrite the original transaction.
- The existing verified Pesapal reversal path sends the accounting outcome to review. A refund workflow must not re-label a merchant refund as a provider reversal merely to reuse the existing callback.
- Finance must reconcile the refunded source amount/currency against the original ticket payment, the provider/manual evidence, and the related accounting journal or review state.
- Capacity must remain occupied while a paid ticket is still issued. A seat is released only when its ticket is actually revoked after a verified refund/reversal or other explicitly approved cancellation outcome. When Capacity V1 is later integrated, add a combined refund-capacity acceptance case.

## 6. Implementation sequence

1. **Source/provenance integration:** verify the exact deployed Preview baseline, the reviewed Guest / Manual Payment migration, the event-ticket currency and accounting prerequisites, and the existing role matrix. The Guest / Manual Payment migration and its PR #105 hardening are not in current Staging.
2. **Provider reference persistence:** add a server-only Pesapal confirmation-code field and save it on verified completion; protect it from direct client reads/writes.
3. **Private refund ledger:** add church/order/transaction-scoped request, immutable decision, provider-attempt and settlement-evidence records, plus uniqueness preventing more than one provider refund request per original payment.
4. **Maker-checker RPCs:** request, approve/reject, submit-to-provider, and confirm settlement. Provider submission must be bounded and idempotent; ambiguous timeout must become a review state, not an automatic second submission.
5. **Pesapal API adapter:** call RefundRequest only after internal approval; classify `status: "200"` as accepted/pending and `status: "500"` as rejected, reading the body even when HTTP status is 200. Confirm with Pesapal how merchant approval and final refund completion are surfaced before claiming automation.
6. **Manual/offline refund path:** implement only after the Guest / Manual Payment foundation is deliberately included in the release line and Staging rollout is approved.
7. **Accounting + ticket effects:** record the refund settlement source event/journal review and revoke the exact linked ticket/attendee projection only after confirmed settlement.
8. **Acceptance:** PostgreSQL 17 runtime contracts, API static contracts, role-matrix checks, provider Sandbox lifecycle where supported, browser acceptance on the exact integrated Preview, and a complete read-only Staging preflight before any separately approved migration rollout.

## 7. Required acceptance tests

- Free self-cancellation continues to work; paid member and guest tickets cannot use the free cancellation route.
- Pending/failed Pesapal order cancellation is separate from completed-payment refund; completed payments cannot use CancelOrder.
- Only verified completed Pesapal payments can enter the refund submission path.
- Wrong event, church, buyer, transaction, amount, currency, minor-unit precision or payment method is denied.
- A second refund request or provider submission for the same payment is rejected/idempotent.
- The original requester/recorder cannot approve, reject or confirm their own refund.
- Event Manager, Finance Admin, Accountant, Treasurer, Financial Approver and Financial Viewer receive only explicitly assigned refund capabilities.
- Pesapal `status: "200"` results in an awaiting-provider/merchant-approval state, not a refunded payment or revoked ticket.
- Provider `status: "500"`, timeouts, malformed responses and uncertain outcomes do not trigger automatic duplicate requests.
- A ticket remains valid/issued and capacity remains occupied until refund completion is independently confirmed.
- After confirmed refund, only the ticket/attendee rows linked to the refunded order are revoked; unrelated registrations and records remain unchanged.
- Manual/offline refund is not sent to Pesapal; it requires separate independent Finance evidence and approval.
- Refund accounting preserves the original payment transaction and records a separately traceable settlement/review.
- Cross-church refund reads/actions are denied.
- Entire database fixtures run in disposable PostgreSQL 17 and end with rollback.

## 8. Open product/policy decisions before implementation

- Refund eligibility window: before event start, a number of hours/days, or case-by-case church policy?
- Who may initiate: attendee only, event manager, church admin, or Finance role as well?
- Is full-refund-only acceptable for V1, or should card-only partial refunds be included in the first release?
- Are processing fees ever deducted, or does the church refund the full amount received?
- Which manual refund methods are accepted and what evidence is mandatory?
- For a cancelled/postponed event, should the system support a bulk refund workflow? Recommended separate tranche after single-ticket refund acceptance.
- Does Pesapal provide a refund-completion callback or status lookup for this merchant account? The current public API 3.0 documentation reviewed here describes the request and merchant approval, but not a dedicated refund completion callback/status endpoint. Confirm with Pesapal before automating settlement confirmation.

## 9. Release boundaries and not-deployed work

At the time of this design:

- Current general Preview deployment is based on `c7a0a5341f2de05a923cde19da6e53e4cfa83a89`.
- Capacity V1 is in separate Draft PR #116, head `39477b936a4400c36ae5025d5a0fbf81166565f4`; CI is green, but Vercel reports a deployment rate limit. It has not been merged, deployed or applied to Staging.
- PR #105 (receiving-church venue-order hardening and Guest / Manual Payment migration amendment) remains Draft/open/unmerged.
- PR #103 (Events usability) remains Draft/open/unmerged.
- PR #95 (public church event feed visibility) is a separate open change with its own Staging migration history and outstanding Preview/browser acceptance.
- The Reconciliation/Accounting workflow stack is still Draft/open/unmerged and awaiting Preview/browser acceptance.
- No migration in this design has been created or applied. No Staging write, Production action, Vercel deployment, alias change or PR merge is authorized by this document.

This design is intentionally based on the deployed Preview SHA, not on Capacity V1 or another unmerged feature branch. Refund work must be integrated only after its dependencies and the selected product policy are reviewed.
