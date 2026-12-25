# Event Ticket Refund Ledger — Implementation Plan

**Date:** 24 December 2026 (Africa/Kampala)  
**Status:** Draft implementation branch; private ledger, purchaser request creation and buyer/Finance listing are implemented in source; PostgreSQL 17 contract passed on exact current head; no Staging/Production rollout  
**Base:** `preview/full-feature-acceptance-20261218`  
**Base SHA:** `c7a0a5341f2de05a923cde19da6e53e4cfa83a89`  
**Production:** untouched

## 1. Purpose and scope

This plan defines the next engineering tranche after the read-only refund architecture and authorization audits in PR #117. It is deliberately separate from provider confirmation persistence (PR #118), Guest / Manual Payment foundation (PR #105), and event capacity (PR #116).

This branch started as a planning-only workstream and now contains the additive private-ledger migration, purchaser request-creation RPC, buyer-own and church-scoped Finance listing RPC, and a disposable PostgreSQL 17 contract harness. It adds protected request, decision, provider-attempt, provider-event and settlement-evidence tables with narrow authorization and provider-state RPCs. It still does not call Pesapal, confirm final settlement, alter original payment/ticket records, write to Staging, deploy, or merge anything.

## 2. Dependency register — do not assume deployed

| Dependency | Current evidence | Required treatment |
|---|---|---|
| PR #117 refund architecture + finance authorization audit | Open Draft, unmerged; documentation only | Treat as design evidence, not deployed behavior |
| PR #118 private Pesapal confirmation-code persistence | Open Draft, unmerged; SQL/API/tests on a separate branch | Review and integrate deliberately before server-side Pesapal refund execution |
| PR #105 Guest / Manual Payment foundation and receiving-church hardening | Open Draft, unmerged; objects absent from Staging | Exclude manual/offline refund lane until foundation is reviewed and separately rolled out |
| PR #116 event capacity V1 | Open Draft, unmerged; not deployed | Refund integration must later test capacity release only after the approved final refund point |
| Accounting/reconciliation feature work | Draft/unmerged and awaiting exact Preview/browser acceptance | Define accounting event integration against the audited source; do not assume deployed ledger behavior |
| Vercel Preview | Current reported rate limit | No browser acceptance can be claimed until exact integrated head receives a Preview deployment |

## 3. Proposed ledger boundaries

The implementation should keep distinct records for:

1. **Refund request** — immutable reference to church, event, ticket order, original transaction, buyer/requester, original amount/currency snapshot, requested amount/currency, reason and evidence pointer.
2. **Decision history** — append-only approve/reject/return decisions with actor, timestamp, reason and approved-value snapshot.
3. **Provider attempt** — one logical Pesapal refund submission per original payment, with a unique idempotency/claim key, bounded attempt metadata and redacted provider response classification.
4. **Settlement evidence** — separate evidence that the refund actually completed; do not infer this from the initial Pesapal acceptance response.
5. **Current status projection** — a constrained projection of the immutable events, not the only source of truth.

The original transaction, payment order, ticket and evidence must never be deleted or rewritten to disguise the refund. Avoid putting workflow states into the original payment status field when a separate refund lifecycle is required.

## 4. Schema decisions and remaining design questions

The source-only schema in `supabase/migrations/20261224180000_event_ticket_refund_ledger.sql` resolves the initial database shape: UUID identities, explicit church/order/transaction relationships, one active request per original payment, one provider claim per original transaction, immutable decision/provider/settlement evidence protections, and a constrained request-status projection. The migration uses the existing church-scoped Finance permission helper and does not seed role mappings.

The remaining design questions are deliberately outside this tranche:

- whether private Storage evidence uploads are required in V1 and their retention/access controls;
- how the exact Pesapal `payment_method` response value is persisted privately and mapped to a fail-closed card/mobile-money family for provider eligibility;
- the approved full-versus-partial refund policy, including Pesapal card/mobile-money rules;
- which Finance roles receive read, approve and audit permissions, and any amount limits;
- the provider/merchant evidence and independent actor required to confirm final settlement;
- the refund accounting source-event and balanced journal treatment;
- full-schema multi-session concurrency acceptance against the complete integrated schema;
- how manual/offline disbursement should be handled after the Guest / Manual Payment foundation is separately reviewed and integrated.

## 5. Authorization invariants

Reuse the audited church-scoped financial authorization model; do not introduce a parallel role catalogue.

Required invariants:

- Only the verified purchaser may request a refund for their own completed paid ticket in the current implementation. Event-manager, Church Admin, Super Admin and Finance-initiated requests are not exposed or authorized.
- Event manager access to an order is not refund authority.
- Financial read/approval permissions are dedicated and church scoped; existing expense, bill, budget or journal approval permissions do not imply refund approval.
- Requester and submitter identities are distinct from the approver. A person cannot approve/reject/confirm their own request even when holding multiple roles.
- The decision is revalidated against active church membership, approved church, unblocked profile, active/unrevoked role assignment and explicit permission at action time.
- Cross-church access is denied.
- No browser role, Church Admin status, Super Admin status, or event-management permission can directly invoke a Pesapal refund.
- Provider execution is a trusted server action available only after an immutable, valid independent approval.
- No direct anon/authenticated table mutation is granted for private ledger objects. Expose narrowly scoped RPC/actions with fixed search paths and explicit grants only after security review.

## 6. Provider execution and finality

Pesapal API 3.0 refund submission is separate from unpaid-order cancellation and provider-originated reversals.

- Verify the original payment is completed and all immutable order/payment/currency/amount relationships match.
- Obtain the confirmation code only from protected server-side persistence/retrieval; never accept it from the browser or return it to the browser.
- Enforce Pesapal's one-refund-request-per-payment rule in the database, including concurrent submissions.
- Apply provider-specific amount rules and preserve original currency.
- A response that Pesapal accepted the refund request is a pending provider/merchant process, not a completed refund.
- Bounded timeouts and ambiguous outcomes become a manual-review state. Never automatically submit a second refund request after an uncertain timeout.
- Confirm with Pesapal how the actual merchant account exposes final refund completion before building automated settlement confirmation.
- Keep provider reversal, merchant refund, unpaid-order cancellation and offline/manual disbursement as separate concepts.

## 7. Product decisions — intentionally unresolved

Implementation must not silently decide these:

1. Refund eligibility window and allowed reasons.
2. Who may initiate beyond the implemented buyer-only path. Event-manager, Church Admin and Finance initiation remain disabled unless a separate policy and authorization design is approved.
3. Full-refund-only V1 versus partial card refunds. Conservative recommendation in PR #117 is full refunds only for V1; this remains unapproved.
4. Treatment of processing fees and service fees.
5. Whether organizer cancellation/postponement receives a separate refund workflow.
6. Whether offline/manual refund is included in V1. It should remain excluded until PR #105 foundation is deliberately integrated and rolled out.
7. Whether Treasurer is a delegated independent approver alongside Financial Approver, including any amount limits.
8. What provider/merchant evidence constitutes final completion and who may confirm it.
9. Whether the ticket stays valid until refund completion or is blocked at an earlier approved stage; any admission policy must be explicit and must not release event capacity prematurely.

## 8. Implementation work packages

### WP0 — exact-source and dependency audit
Inspect the exact base source and the PR #118, #105, #116 and accounting feature diffs. Map current event ticket schemas, accounting source events, role permission RPCs, Storage evidence controls, and idempotency patterns. Record merge/integration order without changing any dependency branch.

### WP1 — private ledger schema proposal
**Initial source implementation added to PR #120.** The migration creates the five private ledger tables, indexes, integrity constraints, RLS/Force-RLS, no-direct-API-table-grant boundary, immutable evidence protections and fail-closed preflight. It has a disposable PostgreSQL 17 fixture and contract harness. Review and acceptance remain open; do not apply it to Staging.

### WP2 — server authorization contracts
**Purchaser and Finance-read boundaries implemented in PR #120; later controls remain outstanding.** The authenticated purchaser request RPC derives the payment/order snapshot from locked server-side rows and enforces buyer ownership, completed Pesapal payment, issued ticket, exact church/event/transaction/merchant-reference/amount/currency linkage, idempotency and one-active-request rules. The buyer-own / church-scoped Finance list RPC requires the dedicated read permission. The independent approve/reject RPC and service-role-only provider claim/outcome RPCs are also present. Event-manager initiation remains disabled. Settlement-evidence registration and final settlement/ticket effects remain unimplemented. Every future transition must validate current state and actor separation inside the database/trusted server boundary, not only in JavaScript.

### WP3 — idempotent provider adapter contract
The database claim and response-classification boundary is present in PR #120. The actual server-side Pesapal adapter is not implemented. It must consume PR #118's protected confirmation/refund-detail retrieval, which now provides the privately persisted verified provider `payment_method` value alongside the confirmation code. PR #118 remains a separate Draft and must be deliberately integrated before adapter use. The exact adapter must classify only confirmed tender aliases, fail closed for unknown values, enforce provider amount constraints, use bounded timeouts and redacted logs, and never automatically replay an ambiguous claim.

### WP4 — settlement and accounting contract
**Source integration audit completed; implementation not started.** The audit is recorded in `docs/EVENT_TICKET_REFUND_ACCOUNTING_ATTENDEE_CAPACITY_INTEGRATION_AUDIT_20261224.md`. The current accounting source-event vocabulary has no refund-settlement event, the journal helper accepts only ticket payment and ticket revenue, and the existing ticket mapping has no approved refund-specific account. The future tranche must add a distinct refund-settled source event and journal source type, link them idempotently to the refund request and settlement evidence, preserve original payment snapshots, and distinguish deferred-revenue from already-recognized revenue treatment. The treatment and FX policy require Finance approval before implementation.

### WP5 — ticket and capacity outcome
**Source integration audit completed; implementation not started.** The exact target is one atomic, trusted finalization after independent settlement evidence: order `REFUNDED/REVOKED`, the approved member/guest attendee projection effect, and capacity release. Do not call the provider-reversal processor. Preserve private check-in records, coordinate with the Capacity V1 event advisory lock, and do not free a seat on request/approval/provider acceptance. Refund-after-check-in and re-purchase policy remain open product decisions.

### WP6 — security and acceptance
A disposable PostgreSQL 17 fixture, contract suite, Node 24 tender-classifier test and GitHub Actions workflow are present. The exact current PR head passed the ledger contract, fail-closed classifier suite and two-session request-concurrency harness on Run #51642171120, SHA `39fbeb666b01fe031dd956d7985b10547e000e8e`. All 10 current-head pull-request acceptance workflows also passed on that SHA. Contract cases cover purchaser ownership, payment/order linkage, currency precision, pending-payment denial, request idempotency/uniqueness, buyer-own listing, dedicated church-scoped Finance read, inactive/cross-church denials, event-manager initiation denial, maker-checker, browser denial of provider RPCs, provider claim replay, response classification, no premature refund/ticket state changes, immutable evidence and private-table grants. The multi-session harness proves different-key simultaneous requests yield exactly one active request and same-key concurrent retries converge idempotently, while the original payment and ticket remain unchanged. Full-schema concurrency, complete role-matrix fixtures, malicious provider payloads, full accounting reconciliation and exact integrated-head browser acceptance remain outstanding.

## 9. Mandatory acceptance gates

- A pending, failed, reversed, unpaid or already-refunded payment cannot enter a new merchant refund submission.
- A free registration cannot be converted into a paid refund, and paid orders cannot use the free-cancellation RPC.
- Exact buyer/order/church/event/transaction/amount/currency linkage is verified server-side.
- Concurrent refund-request creation must produce at most one active request per original payment. The database transaction-row lock and active-request guard passed a true two-session PostgreSQL 17 contract on exact head `39fbeb666b01fe031dd956d7985b10547e000e8e`; same-key retries also passed idempotently. Full-schema integrated concurrency acceptance remains a release gate before provider execution.
- A requester cannot approve their own request, including through multiple role assignments.
- Existing financial roles receive no refund capability unless explicit approved mapping is added.
- An event manager cannot approve or execute a refund merely by managing the event.
- Browser-supplied provider IDs, confirmation code, amount, currency, church ID or final status are ignored/rejected.
- Pesapal acceptance does not mark a payment refunded, revoke a ticket, or release event capacity.
- Timeout, malformed response, HTTP/API status mismatch and uncertain outcome do not trigger a duplicate refund request.
- Settlement completion requires independently captured evidence plus an independent verifier.
- Original transaction and payment-time accounting snapshot remain intact; the original completed transaction is not rewritten to `REFUNDED` or `REVERSED`.
- Refund accounting uses a distinct source event and journal source type, is balanced, and routes missing/unposted receipt journals, uncertain mappings, closed periods and missing FX to review.
- Refund finalization preserves existing member and guest check-in evidence. Its policy for already-checked-in tickets must be approved and server-enforced.
- Capacity is released only in the same successful database transaction that finalizes the refund and updates the ticket order to `REFUNDED/REVOKED`.
- Cross-church access and direct table writes are denied.
- Manual/offline reimbursements never call Pesapal and remain out of scope until the manual-payment foundation is separately integrated.
- Disposable PostgreSQL 17 fixtures roll back all data.
- Preview/browser acceptance is run only against the exact integrated commit when Vercel allows deployment.
- Staging migration application requires separate explicit approval. Production remains untouched.

## 10. Release and safety boundary

- This branch now contains the source-only ledger, purchaser request/read boundaries, tender classifier and disposable multi-session concurrency contract. It remains Draft and is not a release candidate until full-schema integration, approved role/policy decisions, provider execution/finality, accounting, ticket/capacity and integrated browser acceptance gates pass.
- PRs #105, #116, #117 and #118 remain open Drafts and unmerged as of the audit.
- No source migration from those branches is presumed applied to Staging.
- No Staging write, migration, payment/refund provider call, Production change, deployment, alias change or merge is authorized by this plan.
- Keep this work separate from other pending changes. Do not force-push, reset, overwrite or merge another branch.


## 11. Exact-source dependency audit — 24 December 2026

The following source review was performed against the named refs. It is source inspection only; it does not establish that any dependency is merged or deployed.

### 11.1 Event-ticket order and payment invariants on the Preview base

Reviewed:

- `supabase/migrations/20261129170000_event_ticket_order_foundation.sql`
- `supabase/migrations/20261129180000_event_ticket_checkout_fulfillment.sql`
- `supabase/migrations/20261129190000_event_ticket_deferred_revenue_accounting.sql`
- `supabase/migrations/20261130100000_event_ticket_multicurrency_foundation.sql`

Confirmed from source:

- `public.event_ticket_orders` has immutable church, event, buyer, merchant-reference and price snapshots; a transaction link can be attached once and cannot be replaced.
- Original payment lifecycle and ticket lifecycle are separate. The order's allowed payment states include `REFUNDED`, but that value alone does not create a refund workflow.
- Original payment transactions are linked one-to-one to ticket orders by the unique transaction link and validated against church, buyer, merchant reference, amount, currency and `payment_type='event_ticket'`.
- Event-ticket accounting is a distinct source-event workflow. A refund must not rewrite the original payment snapshot or masquerade as the existing provider-reversal accounting outcome.
- Ticket currency precision is captured in the order's currency metadata by the later multicurrency foundation. Any refund amount validation must use that immutable order/payment precision, not a browser-supplied exponent or today's currency catalogue setting.
- Existing order read policy is for the buyer or event manager. It does not authorize refund decisions.

### 11.2 PR #118 confirmation persistence contract

Reviewed the original PR #118 confirmation persistence source at `d17a1386e30d2c3323509b5d7cb35c87f707604e` and its current tender extension at `c055656c78b1a18a5c4ec55b9523830ebb782382`, including:

- `supabase/migrations/20261224170000_event_ticket_provider_confirmation_persistence.sql`
- `lib/event-ticket-provider-confirmation.js`
- `api/pesapal-event-ticket-verify.js`
- `api/pesapal-ipn.js`

Confirmed from source:

- The proposed confirmation code is stored in `private.event_ticket_provider_confirmations`, with RLS and Force-RLS enabled, no direct API-role table privileges, and immutable update/delete protection.
- The writer and retrieval RPCs are service-role-only. The extended writer persists the verified `payment_method` alongside the confirmation code; `event_ticket_get_provider_refund_details(uuid)` returns only those private values when the linked transaction and ticket order remain completed.
- The table enforces one confirmation row per transaction and one per order. Conflicting replays fail closed for manual review.
- Both member verification and IPN call the persistence helper after the transaction is updated to `COMPLETED`, before ticket fulfillment.
- The helper does not return or log either provider value.
- PR #118 remains unmerged. Its extended migration, APIs, Node 24/static tests and PostgreSQL 17 contract passed all 10 current-head PR workflows on `c055656c78b1a18a5c4ec55b9523830ebb782382`; it remains a source-only dependency that must be deliberately integrated before refund adapter use.

### 11.3 Authorization integration

Reviewed the financial-role foundation migration `20261120110000_church_financial_roles_permissions.sql`.

- The permission catalogue constraint requires keys to use the `accounting.*` namespace. The request/list implementation uses the existing helper with `accounting.event_ticket_refunds.read` and the approval RPC uses `accounting.event_ticket_refunds.approve`.
- Use the already-audited `public.has_church_financial_permission(church_id, permission_key)` and companion assertion function rather than a new role-name or profile-role check.
- Do not seed new role mappings until the product/control owner approves the exact role matrix. In particular, do not infer refund authority from expense, bill, budget, journal or reconciliation approval.

### 11.4 Important design consequence: do not update the original transaction to REFUNDED as the first action

The order schema permits a `REFUNDED` payment status, but the original transaction is the payment-time evidence used by accounting and provider verification. The refund ledger should be the authoritative record of request, decision, provider attempt and settlement. The final order projection may be moved to `REFUNDED` only in the transaction that records independently confirmed settlement and performs the approved ticket effect. Preserve the original transaction status and evidence unless a separately audited accounting/provider contract explicitly requires a distinct, safe projection.

### 11.5 Source-audit completion and remaining integration gates

The Preview-base accounting, order, attendee, check-in and multicurrency definitions have now been inspected. The current Guest / Manual Payment and Capacity V1 Draft branches were separately inspected at their exact heads. The complete source findings, dependency relationships and proposed finalization design are recorded in `docs/EVENT_TICKET_REFUND_ACCOUNTING_ATTENDEE_CAPACITY_INTEGRATION_AUDIT_20261224.md`.

Completed source findings include:
- accounting source-event and journal allowlists, their idempotency/unique-journal constraints, existing event-ticket deferred-revenue mapping/snapshot and the current reversal/posted-journal treatment;
- ticket-order state transitions and the existing `REVERSED/REVOKED` attendee cleanup path;
- the check-in foreign key that prevents deleting a checked-in member registration, and the separate guest check-in evidence table;
- Capacity V1's one-seat-per-paid-order count, pending reservation semantics and event-scoped advisory lock;
- PR #105 manual-payment evidence and role mappings, and PR #116's hard dependency on the PR #105 migration.

**Still required before finalization code:** approved refund-account mapping/FX policy; approved refund-after-check-in and re-purchase policy; confirmed Pesapal final-settlement evidence; exact integration tests after the dependent branches are deliberately consolidated; and a full-schema Preview/Staging rehearsal under separate rollout approval. This source audit did not query or change Staging.

The ledger/request/classifier/concurrency source contract remains green on exact PR #120 head `26a55856ae120bfadd4b099900ed5c1bc7e3d93d`; the multi-session request harness passed on the code/workflow parent `39fbeb666b01fe031dd956d7985b10547e000e8e`. Disposable-fixture evidence is not full-schema or browser acceptance. No Staging migration is authorized by this audit.


## 12. Tranche 1 — source implementation added to PR #120

**Migration:** `supabase/migrations/20261224180000_event_ticket_refund_ledger.sql`  
**Fixture:** `tests/event_ticket_refund_ledger_postgres_fixture.sql`  
**Contract:** `tests/event-ticket-refund-ledger-postgres-contract.sql`  
**Workflow:** `.github/workflows/event-ticket-refund-ledger-postgres.yml`

The additive foundation currently defines:

- `private.event_ticket_refund_requests` — immutable request and payment snapshots with an active-request uniqueness guard.
- `private.event_ticket_refund_decisions` — append-only approval/rejection evidence; the requester cannot decide their own request.
- `private.event_ticket_refund_provider_attempts` — one logical submission claim per original transaction, with immutable idempotency identity.
- `private.event_ticket_refund_provider_events` — append-only claimed/accepted/rejected/unknown classifications.
- `private.event_ticket_refund_settlement_evidence` — private independent settlement evidence, requiring recorder and verifier separation from requester and approver.

The current RPC boundary is:

- `public.event_ticket_refund_decide(uuid,text,text)` — authenticated and gated by the existing `accounting.event_ticket_refunds.approve` church permission.
- `public.event_ticket_refund_claim_provider_submission(uuid,uuid)` — service-role only; records a one-time claim and returns an existing attempt on replay without authorizing a second provider call.
- `public.event_ticket_refund_record_provider_outcome(uuid,text,text,text,text)` — service-role only; accepted means pending merchant/provider processing, rejected means provider rejection, unknown means manual review. Accepted and rejected classifications are checked against the expected Pesapal status code.

No role mapping is seeded for the new approval permission. The purchaser request-creation and buyer/Finance listing RPCs are implemented, but no user-facing refund UI or event-manager initiation path is included. No Pesapal call, final settlement RPC, accounting source event, journal, order update, ticket revocation or seat release is included. The original transaction and order stay untouched by provider acceptance.

### 12.1 Exact accounting, check-in and capacity integration findings

The complete findings are now in `docs/EVENT_TICKET_REFUND_ACCOUNTING_ATTENDEE_CAPACITY_INTEGRATION_AUDIT_20261224.md`. The core invariants are:

- Existing source-event idempotency is `(church_id, source_type, source_transaction_id, event_type)`; one journal is uniquely linked to a source event. Add a distinct refund-settlement event and journal source type. Never reuse `ticket_payment_reversed`, `payment_reversed`, or the provider-reversal processor.
- The ticket accounting mapping currently has clearing, deferred-revenue and ticket-income accounts only. A refund-specific account/treatment, including deferred versus recognized revenue, fees and FX, must be approved and snapshotted before implementation.
- The reversal path changes the order to `REVERSED/REVOKED`, deletes only its linked member registration, and marks its linked attendee revoked. The existing registration-delete guard permits only that reversal state; it does not yet recognize a merchant refund.
- The member check-in table has a unique registration FK with `ON DELETE RESTRICT`. A successfully checked-in registration cannot be deleted without destroying its admission lineage. Guest check-ins use a separate private order-keyed table and also remain historical evidence.
- Refund request creation currently does not inspect whether a ticket was already checked in. Refund-after-check-in is a product/control decision; until approved, do not automate provider execution/finalization for an already-admitted ticket.
- Capacity V1 counts the paid order and its linked registration once; it excludes orders with `ticket_status='REVOKED'`. It holds places for provider-submitted pending and awaiting-manual-approval orders. Request/approval/provider acceptance must not release capacity.
- A finalizer must explicitly coordinate on the same event-capacity advisory lock, and the order, attendee projection, accounting record and refund-settlement projection must commit atomically after independent settlement proof.
- Guest/manual/offline payments are excluded from the current buyer/Pesapal request path. Any reimbursement for those payments requires a separate, non-Pesapal workflow after PR #105 is integrated.

These rules remain design findings, not a migration or product-policy approval.

### 12.2 Test and release status

The expanded PostgreSQL 17 CI contract passed on Runs #36 and #38 during the initial source tranches, then passed on exact later PR heads. The latest exact-head combined Node 24 + PostgreSQL 17 workflow, Run #51642171120 at `39fbeb666b01fe031dd956d7985b10547e000e8e`, passed the ledger, fail-closed tender classifier and multi-session request-concurrency contracts. All 10 current-head pull-request acceptance workflows passed on the same SHA. This remains disposable-PostgreSQL contract evidence, not full-schema Staging/browser/production acceptance.

This PR remains Draft. No Staging write/migration, Production action, live provider call, Vercel deployment, alias change or merge has occurred.


## 13. Tranche 2 — purchaser request creation and Finance read boundary

**Added to the same Draft PR #120 branch.** The migration now exposes two narrowly scoped authenticated RPCs:

- `public.event_ticket_refund_request(uuid,numeric,text,uuid)`: the authenticated purchaser may request a refund only for their own matching completed Pesapal ticket whose ticket state is still `ISSUED`. The browser submits only the order ID, requested amount, reason and idempotency key. Church, event, buyer, original transaction, original amount, original currency and saved minor-unit exponent are derived from the locked order/payment rows.
- `public.event_ticket_refund_list(uuid,integer,timestamptz,uuid)`: with a null church ID, a buyer sees only their own refund requests. With a church ID, the caller must hold the exact church-scoped `accounting.event_ticket_refunds.read` permission. The function uses bounded keyset pagination and returns only the request projection, not provider secrets or settlement object keys.

The purchaser creation path uses the transaction-before-order lock order, checks exact user/order/payment/merchant-reference/amount/currency relationships, enforces order-time currency precision, limits the requested amount to the original payment, and uses both request-key idempotency and the one-active-request-per-payment constraint. If a provider attempt has already been claimed, a new request is refused because Pesapal permits only one refund submission per payment.

**Event-manager initiation remains disabled.** The private request-source constraint now permits `buyer` only, and the request RPC exposes no event-manager source parameter. No manager, Church Admin, Super Admin or Finance role can create a request on behalf of a purchaser in this tranche.

**No role-to-permission mapping is seeded.** The new read permission is defined as a gate only; it does not silently grant access to Finance Administrator, Treasurer, Accountant, Financial Approver, Financial Viewer or Budget Manager. Existing read/approval/report permissions do not imply refund read. A later role-matrix decision must explicitly approve the roles and scope that receive this permission.

The expanded disposable PostgreSQL contract covers:
- own-order purchaser request success and stable idempotent replay;
- changed-payload reuse of an idempotency key and duplicate active request denial;
- another buyer's order, pending/unissued payment and invalid currency precision denial;
- own-request reads without Finance permission;
- approval/report permission not substituting for refund-read permission;
- inactive profile denial despite a mapped test permission;
- successful church-scoped Finance read only for an active approved-church profile with the dedicated key;
- cross-church Finance read denial, bounded pagination and direct private-table denial;
- no event-manager request source and RPC grants limited to authenticated callers.

The CI fixture models the central Finance helper's relevant eligibility checks (active/unblocked profile, approved church, exact church and exact permission key). It remains a minimal contract fixture, not a substitute for full-schema Staging integration tests.


## 14. Current Pesapal API 3.0 refund contract — 24 December 2026

Reviewed the current official Pesapal API 3.0 Refund and Get Transaction Status references on 24 December 2026:

- Refund submission is `POST /api/Transactions/RefundRequest` with `confirmation_code`, `amount`, `username` and `remarks`.
- Pesapal accepts only completed payments, permits one refund request per payment, caps the amount at the original payment, and refunds in the original currency to the original card or wallet.
- Card payments may be refunded partially or fully; mobile-money payments may only be refunded in full.
- A body `status: "200"` means the refund request was accepted for processing. The merchant must approve it before Pesapal pays the customer. It is not settlement evidence.
- Get Transaction Status is an original-payment status endpoint. Its documented response includes `payment_method` (examples include card brands and mobile money), `confirmation_code`, original amount/currency and payment states `INVALID/COMPLETED/FAILED/REVERSED`. The public reference reviewed does not document a refund-completion status or refund-specific IPN/callback.

Official references:
- https://developer.pesapal.com/api/refund/ (last updated 18 December 2026)
- https://developer.pesapal.com/api/transaction-status/ (last updated 21 December 2026)

### 14.1 Private tender snapshot — source added, exact-head validation pending

The original PR #118 confirmation-persistence tranche stored only the raw `confirmation_code`. Its current Draft branch head `c055656c78b1a18a5c4ec55b9523830ebb782382` has now been extended in source to persist the verified Pesapal `payment_method` value alongside the code in `private.event_ticket_provider_confirmations`. The existing `public.transactions.payment_method` remains the gateway label `pesapal`, not the tender.

The extension now includes:
- a bounded, immutable `provider_payment_method` snapshot in the private evidence table;
- member-verification and IPN calls passing the provider tender only from the verified Pesapal status response and only for completed event-ticket payments;
- a service-role-only `public.event_ticket_get_provider_refund_details(uuid)` RPC returning only the confirmation code and provider tender, and only while the original transaction and ticket order remain completed;
- disposable PostgreSQL 17 contract coverage for Visa and M-Pesa snapshots, same-value replay, conflicting tender rejection, browser-role denial, and completed-payment/order gating.

**Exact-head validation passed:** PR #118 head `c055656c78b1a18a5c4ec55b9523830ebb782382` passed all 10 of 10 pull-request workflows, including the extended confirmation/tender PostgreSQL 17 migration/runtime contract and Super Admin profile-verification security suite. The current PR remains Draft and unmerged. The migration and API are still source-only.

### 14.2 Versioned fail-closed tender classifier — source added and validated in PR #120

Added `lib/pesapal-event-ticket-tender.js` and `tests/pesapal-event-ticket-tender.test.js` to the refund-ledger branch.

- The classifier accepts only a server-verified provider `payment_method` value; it must never accept a browser-supplied method.
- It uses an explicit, exact-match allowlist for card brands and mobile-money method names. It does not use fuzzy substring matching or infer a tender from the generic gateway label `pesapal`.
- Recognized card methods expose only the provider constraint `partial_or_full`; recognized mobile-money methods expose `full_only`.
- Missing, invalid, overlong or unfamiliar values return no tender type and no refund-amount rule, and require manual review.
- The result includes a classifier version. The classifier does not approve refunds, set application policy, make provider calls, or establish settlement.
- Because Pesapal's API 3.0 reference describes `payment_method` as a card brand or mobile-money method but does not publish an exhaustive value catalogue, this allowlist is deliberately finite. Actual merchant response values not listed must stay in review until verified and added with regression tests.

The PR #120 workflow runs this Node.js 24 unit suite before the disposable PostgreSQL 17 migration/contract. The classifier and ledger contract passed on head `6f3bd2c865087feb7c4732c67ad3aa60e9cf29fa`; both plus the multi-session harness passed on the latest exact head `39fbeb666b01fe031dd956d7985b10547e000e8e`. All 10 current-head pull-request acceptance workflows passed on that same SHA.

Before implementing the refund adapter:

1. Compare real sandbox/merchant response values with the classifier allowlist and add only confirmed aliases.
2. Enforce full-amount-only mobile-money refunds and partial/full card provider constraints using the original order currency and saved minor-unit precision. The final product policy may still choose full refunds only for V1.
3. Confirm with Pesapal/merchant support what merchant-side evidence proves final settlement and whether any merchant portal export, webhook, callback or supported status endpoint is available. Do not use the original payment status endpoint or RefundRequest acceptance response as proof of refund completion.

This remains source-only work on two separate Draft branches. No provider call, Staging write/migration, Production action, deployment or merge was performed.


## 15. Two-session refund-request concurrency acceptance — 24 December 2026

Added to the same Draft PR #120 branch:

- `tests/event_ticket_refund_ledger_concurrency_setup.sql` seeds two independent completed Pesapal ticket payments in the disposable PostgreSQL 17 database.
- `tests/event-ticket-refund-ledger-concurrency.sh` coordinates a lock-holder connection and launches two authenticated request sessions against the same original payment.
- Different-key race: exactly one request succeeds; the other must fail specifically with the active-request conflict. The database must contain exactly one active request.
- Same-key/same-payload race: both calls succeed, at least one reports `idempotent_replay=true`, and the database contains exactly one request.
- Both tests ensure request creation leaves the completed original transaction and issued ticket unchanged.
- The workflow executes the concurrency harness after the ordinary SQL contract, in the same ephemeral PostgreSQL 17 CI database.

**Exact-head result:** GitHub Actions Run #51642171120 passed on commit `39fbeb666b01fe031dd956d7985b10547e000e8e`. The logs contain both:
- `EVENT TICKET REFUND LEDGER POSTGRESQL 17 CONTRACT: PASS`
- `EVENT TICKET REFUND REQUEST MULTI-SESSION CONCURRENCY CONTRACT: PASS`

This proves concurrency behavior in the minimal test fixture only. Full integrated-schema/Staging acceptance is still required before enabling provider execution. No Staging write, Production action, provider call, deployment or merge occurred.


## 16. Accounting, attendee and capacity integration audit — 24 December 2026

The detailed source-only audit is maintained in `docs/EVENT_TICKET_REFUND_ACCOUNTING_ATTENDEE_CAPACITY_INTEGRATION_AUDIT_20261224.md`. It records exact inspected refs for accounting core, event-ticket deferred revenue, ticket order/attendee integration, check-in, multicurrency, Guest / Manual Payment PR #105, Capacity V1 PR #116, Pesapal confirmation/tender PR #118 and refund ledger PR #120.

The principal release rules are:
- Refund settlement is a new accounting event, not a provider reversal.
- Original transaction and original completed-payment journal remain intact.
- Accounting treatment differs depending on whether ticket revenue remains deferred or has already been recognized; the correct mapping and FX policy require Finance approval.
- Check-in records are historical admission evidence. The member check-in FK prevents deleting a checked-in registration; guest check-ins are separately persisted. Eligibility after check-in remains unresolved and must be server-enforced once approved.
- Capacity is held through request, approval and provider acceptance. A confirmed, independently evidenced refund must atomically update the order to `REFUNDED/REVOKED`, apply the approved attendee effect and release only that order's seat.
- Guest/manual/offline payment reimbursements are outside the current buyer/Pesapal refund lane.

This work remains documentation-only. No settlement/finalization code, migration, provider call, Staging write, Production action, Preview deployment, alias change or merge was performed.


## 17. Two-person settlement evidence authorization and finalization contract — 24 December 2026

Added the companion contract document `docs/EVENT_TICKET_REFUND_SETTLEMENT_FINALIZATION_CONTRACT_20261224.md`. The database layer has separate authenticated evidence recording and verification actions:
- `event_ticket_refund_record_settlement_evidence` derives the recorder from `auth.uid()`, validates the original payment/order/request and consumes a server-issued one-use upload attestation.
- `event_ticket_refund_verify_settlement_evidence` derives the verifier from `auth.uid()`, consumes a separate server hash attestation, and appends an independent immutable verification event.
- The existing `assert_church_accounting_permission` helper rechecks active, unblocked same-church membership in an approved church and the assigned permission.
- Requester, original approver and evidence recorder are excluded from the verifier action.
- No role-to-permission mappings are seeded. The new evidence record/verify permission keys remain unavailable until the product/control owner approves the actor matrix.

The disposable PostgreSQL 17 contract covers the service-role-only attestation boundary, invalid path/MIME/hash, authorized record preflight, unauthorized preflight denial, exact server-attested object metadata, one-use attestation consumption, independent verification attestation, requester/approver/recorder conflicts, inactive/blocked/cross-church/unassigned users, immutable evidence/attestation/consumption records, and no refund/ticket mutation from evidence actions.

## 18. Trusted private refund-evidence storage — 24 December 2026

Added:
- `lib/event-ticket-refund-evidence.js`: 4 MiB bounded reader, PDF/JPEG/PNG signature checks, SHA-256 calculation, server-generated refund-scoped object keys, bearer parsing and JSON parsing.
- `lib/event-ticket-refund-evidence-api.js`: POST-only, Preview-only handler gated by `EVENT_TICKET_EVIDENCE_STORAGE_ENABLED=true`. It authenticates the user, checks the evidence.record permission before reading/uploading bytes, ensures a private bucket configuration, uploads with `upsert=false`, downloads the retained object again and hashes the returned bytes.
- `api/pesapal-event-ticket-capabilities.js` shares one Vercel function between the existing capability GET and the evidence POST; `vercel.json` rewrites `/api/event-ticket-refund-evidence` to that function with an internal dispatch marker. This preserves the public evidence URL while keeping the project within the Hobby 12-function deployment limit.
- A service-role-only database attestation function ties each verified file to a refund request, actor, object key, digest, MIME type and byte length. The authenticated record and verifier RPCs consume their separate attestations exactly once. No browser-supplied storage path or digest is accepted.
- A scoped metadata RPC for the independent verifier. The API downloads and re-hashes the private file before requesting the second actor's attestation. No signed or public object URL is created or returned.
- Runtime/static contracts for the file-signature parser, size limits, server-only attestation, preflight permission gate, one-use consumption, object metadata matching and private RLS table coverage.

**What CI proves:** Node 24 tests exercise the file utility and static API boundary; disposable PostgreSQL 17 tests exercise the database attestation and consumption contracts. They do not call a real Supabase Storage bucket, Vercel Preview route or browser upload/download.

**Still required before the feature can be enabled:** deploy to the exact Preview candidate only after the deployment gate is approved, set the feature flag only in that Preview environment, and perform real bucket-configuration, raw upload, stored-object re-download/hash, independent verification, unauthorized access, duplicate/replay and cleanup acceptance. The feature flag remains off by default. No Staging/Production database, Storage or deployment actions were performed.

This remains a pre-finalization tranche. It does not implement Pesapal settlement finality, a refund accounting event/journal, ticket revocation, attendee mutation or capacity release. Full integrated-schema acceptance after PR #105, #116, #118 and Accounting consolidation remains mandatory.
