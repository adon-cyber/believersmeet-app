# Event Ticket Refund — Settlement Finalization Contract

**Date:** 24 December 2026 (Africa/Kampala)  
**Target:** Draft PR #120 — Event Ticket Refund Ledger  
**Base:** preview/full-feature-acceptance-20261218 at c7a0a5341f2de05a923cde19da6e53e4cfa83a89  
**Status:** Contract and evidence-boundary tests only. No settlement finalizer, accounting refund posting, ticket revocation, capacity-release code, provider call or migration rollout is implemented here.

## 1. Purpose

Define the database and cross-module contract that must be satisfied before an event-ticket merchant refund can be finalized. A refund is not complete merely because a purchaser requested it, Finance approved it, Pesapal accepted the submission, or a generic provider status endpoint still reports the original payment as completed.

The finalizer must be a single, idempotent trusted operation that coordinates independently verified settlement evidence, the church accounting ledger, the ticket order and attendee history, and event capacity. It must preserve the original payment and admission audit trails.

## 2. What the current ledger does and does not prove

The current PR #120 migration provides:
- a protected private settlement-evidence table separate from provider-attempt outcomes;
- a trigger requiring the evidence to match a request, original transaction, requested amount and currency;
- a state gate allowing evidence only for provider_accepted or requires_review requests;
- a required SHA-256-shaped evidence digest;
- unique evidence rows per refund request and original payment;
- separation between requester, approver, evidence recorder and evidence verifier;
- immutable settlement evidence and no direct anon/authenticated/service-role table grants.

The expanded PostgreSQL 17 contract in this branch tests valid two-person evidence metadata, invalid amount/currency/transaction linkage, requester/approver conflicts, recorder/verifier identity separation, invalid digest, duplicate evidence, premature evidence while the request is only approved, and the fact that evidence insertion alone leaves the request, original transaction and ticket order unchanged.

**Important limitation:** the current trigger checks actor IDs are distinct from the requester/approver and from each other. It does not itself prove that the recorder/verifier are active church users, hold a specific permission, or are authorized to attest to the particular evidence type. It also cannot prove that the supplied digest matches a real provider/merchant document. The future trusted evidence-recording RPC must validate current actor eligibility and church scope, verify the uploaded object/document hash, record the provenance, and enforce the approved verifier permission. Those controls must be tested on the integrated schema before any finalizer is enabled.

The evidence row is an audit input. It is not a self-authenticating proof that Pesapal paid the refund.

## 3. Required state gates

| Stage | Allowed result | Original transaction/order/admission |
|---|---|---|
| Request created | requested | Original transaction stays COMPLETED; ticket stays COMPLETED/ISSUED; seat remains held |
| Finance decision | approved or rejected | No original payment, ticket, attendee or capacity mutation |
| Provider submission claimed | provider_pending | No mutation |
| Pesapal accepts RefundRequest | provider_accepted | Still pending merchant/provider processing; no mutation |
| Provider outcome uncertain | requires_review | No mutation; no automatic second submission |
| Evidence recorded and independently verified | Evidence appended; request remains in its existing workflow state until finalizer | No mutation from evidence insertion alone |
| Settlement proof and accounting/ticket preconditions pass | Finalization may proceed in one database transaction | New refund accounting event/journal; order REFUNDED/REVOKED; approved attendee projection; one capacity release |
| Any unresolved condition | requires_review / no finalization | Original ticket and capacity reservation remain unchanged |

The original public.transactions row remains evidence of the original completed payment. Never rewrite it as REFUNDED or REVERSED to describe the later merchant refund.

## 4. Evidence contract

The trusted recorder must establish all of the following under transaction/row locks:

1. The refund request is approved, has one provider attempt and is linked to the exact church, event, order and original completed transaction.
2. Provider response classification is accepted or explicitly routed to a manual-review path; a timeout or unknown provider result is never treated as settlement proof.
3. The evidence is a supported, merchant-confirmed final-completion artifact for the actual Pesapal merchant account. Provider acceptance alone is insufficient.
4. The evidence reference, evidence type, original transaction, exact settled amount and original currency match the approved request. The saved minor-unit exponent is preserved.
5. The evidence digest is computed from the actual retained file/object, not supplied as an unchecked client string. Retention, immutable Storage key, authorized download and audit provenance are defined.
6. The recorder and verifier are separate people, neither is the requester nor original approver, and both pass the approved active-user, church-scope and evidence-verification authorization checks.
7. A duplicate evidence callback or retry returns the existing evidence/finalization result; it cannot create a second settlement or seat release.

The requires_review status may allow a trusted operator to attach evidence for investigation. It must not imply automatic settlement. A manual-review path must specify which evidence types and approvals can move a request into finalization.

## 5. Accounting contract

### 5.1 Distinct source event and journal

The future accounting integration must add a distinct refund-settlement source event and journal source type. Candidate names are ticket_refund_settled and event_ticket_refund; these are design labels, not implemented identifiers.

The event must be idempotently linked to the church, ticket order, original payment transaction, refund request, provider attempt, and immutable settlement-evidence record. The original ticket_payment_completed source event, receipt journal, payment-time mapping snapshot and original transaction are preserved.

Do not reuse ticket_payment_reversed, payment_reversed, pesapal_reversal or the provider-reversal processor for a merchant refund.

### 5.2 Original accounting state determines treatment

The finalizer must inspect the original receipt journal, current delivery confirmation, revenue-recognition source event/journal and accounting snapshot. It must not assume every refund simply reverses the original payment journal.

| Accounting state | Required gate |
|---|---|
| Receipt journal missing, not captured or not posted | Stop and reconcile; do not fabricate a successful refund journal |
| Ticket revenue remains deferred | Use a Finance-approved deferred-revenue/settlement treatment and the approved refund disbursement account |
| Revenue-recognition journal is draft/submitted/approved but not posted | Prevent the recognition journal from posting after refund finalization; source-event review state alone is not a posting block |
| Revenue-recognition journal is posted | Use the existing approved journal-reversal/contra-revenue process; never mutate a posted journal |
| Partial refund | Apply approved partial amount, fee policy, rounding, FX and revenue-allocation rules; do not infer from Pesapal eligibility |

Before posting, the system must validate active account/fund/department mappings, open accounting period, functional currency and precision. The refund requires its own immutable mapping/FX snapshot. Finance must approve whether translation uses original payment FX, settlement-date FX or a two-rate realized-FX treatment, and whether a dedicated refunds/contra-revenue account is required.

The finalizer must not report a settled refund if the accounting operation fails. Refund settlement, accounting event and required journal state must be committed or reconciled as one controlled workflow.

## 6. Ticket, attendee and admission contract

After all settlement and accounting gates pass:
- update only the exact ticket order to payment_status=REFUNDED and ticket_status=REVOKED, with the refund settlement/evidence reference and timestamps retained in the private refund ledger;
- keep the original transaction status COMPLETED;
- apply only the approved member/guest attendee projection transition for that order;
- make a repeated original COMPLETED IPN/verification callback an idempotent no-op for a refund-finalized order; it must never reissue the ticket;
- deny future check-in for the refunded/revoked ticket;
- preserve all existing check-in rows and guest check-in evidence.

The check-in table uses a restrictive registration foreign key. Do not delete a member registration when a check-in record exists. Guest check-ins use a separate private order-keyed table and also remain historical evidence. Do not delete or rewrite these rows as part of refund cleanup.

### Product decision: already checked-in tickets

Whether an already checked-in ticket is eligible for refund remains unapproved. Until the product/control owner approves the rule, the finalizer must fail closed for a ticket with successful admission evidence. The decision must address:
- ineligible versus manual-review-only treatment;
- exceptions for event cancellation/postponement;
- whether admission remains valid while a refund is pending;
- whether a refunded buyer can repurchase;
- whether a non-checked-in registration is retained as a revoked historical roster entry or removed under a specific safe guard.

No finalizer should solve this policy by deleting check-in evidence.

## 7. Capacity contract

When PR #116 Capacity V1 is deliberately integrated after its PR #105 Guest / Manual Payment dependency, the refund finalizer must coordinate using the same event-scoped advisory lock/key as capacity admission.

- Request, approval, provider claim and provider acceptance retain the seat.
- Evidence insertion alone retains the seat.
- Finalization obtains the event-capacity lock and revalidates all rows while holding the transaction, order and request locks.
- The order-to-REFUNDED/REVOKED transition, accounting posting/source event, attendee projection and refund ledger final state commit atomically.
- The capacity count then stops counting only the settled order. A linked paid registration remains one seat, never two.
- A duplicate finalizer call or duplicate settlement notification cannot free another seat.
- If accounting, admission or attendee projection fails, the transaction rolls back; the order remains occupied and the case is available for reconciliation.

The exact combined lock order must be verified against the merged ticket, Accounting and Capacity V1 implementations. Do not assume an order-lock/transaction-lock sequence without running a deadlock/concurrency test on the integrated schema.

## 8. Required PostgreSQL acceptance

### Evidence and authorization
- Valid settlement evidence matches the exact approved request, original transaction, requested amount and currency.
- Evidence is denied before provider acceptance unless an explicitly authorized review path is defined.
- Requester cannot record or verify their own evidence.
- Original approver cannot record or verify the same settlement.
- Recorder and verifier cannot be the same identity.
- The evidence writer validates active actor status, church membership/scope, role/permission and evidence-type authority.
- Invalid digest, unsupported evidence type, missing reference, duplicate evidence, mismatched transaction/amount/currency and premature timestamps are denied.
- Evidence is immutable, append-only, and private; browser/service-role direct table writes remain denied.
- Provider acceptance, outcome recording and evidence insertion do not mutate the original transaction, ticket order, attendee records or capacity.

### Accounting and finalization
- New refund source event and journal source type are distinct and idempotent.
- Deferred and recognized revenue paths produce approved balanced journals.
- Missing original receipt/snapshot, closed period, missing mapping, missing FX, pending recognition journal and already-posted recognition journal each exercise their expected review/void/reversal control.
- A failure in accounting rolls back ticket revocation, attendee changes and seat release.
- The original transaction and payment journal remain immutable.

### Admission and capacity
- Already checked-in tickets are blocked or routed according to the approved policy, without deleting historical check-ins.
- Refunded tickets cannot be checked in or reissued by repeated original payment callbacks.
- Member and guest admission records are independently covered.
- Request/approval/acceptance/evidence do not release a place.
- Final settlement frees one place exactly once.
- Concurrent final settlement and two competing registrations for the released final place yield no oversell and only one accepted registration.
- Duplicate settlement delivery/finalizer replay does not decrement capacity twice.
- Capacity status and capacity reduction validation remain correct after finalization.

The current PR #120 PostgreSQL 17 workflow exercises the evidence-table integrity and pre-finalization invariants only. The accounting/ticket/capacity tests above require the deliberately integrated schema line including PR #105, PR #116, PR #118 and the selected Accounting implementation. The current fixture is not a substitute for that integration.

## 9. Out-of-scope payment lanes

The current purchaser refund request flow is for completed Pesapal member tickets. Guest/manual/offline payment evidence from PR #105 is a different settlement and reimbursement lane. Cash, bank transfer, manually recorded mobile money, POS or cheque must never be sent to Pesapal's RefundRequest API. A separate manual-reimbursement policy, authority, payment evidence and accounting workflow is required before that lane is implemented.

## 10. Open decisions before implementation

1. Pesapal merchant-account evidence that conclusively proves funds were refunded, including the relevant portal/report or notification fields.
2. Active church Finance/merchant actors permitted to record and independently verify settlement evidence.
3. Refund policy after successful check-in and treatment of admission already delivered.
4. Full versus partial refund, processing/merchant fees and organizer cancellation/postponement rules.
5. Refund account mapping, journal treatment before/after revenue recognition, accounting-period handling and FX basis.
6. Whether ticket registration is retained as a revoked historical roster item and repurchase behavior.
7. Finance roles and amount limits for read, approval, evidence record, independent verification and accounting posting.

## 11. Current contract-test scope on PR #120

The current branch extends the disposable PostgreSQL 17 runtime contract to verify:
- settlement evidence is accepted only when the request is provider-accepted or in the explicit review state;
- settlement evidence amount, currency and original transaction match the approved request;
- requester and approver cannot record or verify settlement evidence;
- recorder and verifier must be different identities;
- malformed SHA-256 digests, duplicate evidence and premature evidence while the request is only approved are rejected;
- a valid evidence row does not change the refund request status, original completed transaction, or issued ticket.

The happy-path fixture uses two separate, active, same-church profiles, distinct from the purchaser and approver. This proves the test data is well-formed; **it does not prove the current trigger enforces active membership, church scope or a dedicated evidence-verification permission**. Those checks remain a required responsibility of the future trusted writer and need explicit authorization decisions and integrated tests.

A static Node contract also protects the current tranche from introducing a refund finalizer or mutating public payment/order/attendee/accounting records before the integrated design is approved. These tests verify the safety boundary, not actual settlement or accounting posting. The full accounting, admission, event-capacity and concurrency matrix in Sections 5–8 remains a release gate for the deliberately integrated schema.

## 12. Release boundary

This contract is documentation and disposable-test scope only. It does not add a finalization RPC, accounting source event/journal, Pesapal adapter, ticket status change, attendee update, capacity release, Staging write/migration, Production action, deployment, alias change or PR merge.

PR #120 remains Draft and unmerged. The dependent feature PRs remain separate. Provider finality, approved product/Finance policy, complete integrated PostgreSQL concurrency tests, and exact integrated Preview/browser acceptance remain mandatory.
