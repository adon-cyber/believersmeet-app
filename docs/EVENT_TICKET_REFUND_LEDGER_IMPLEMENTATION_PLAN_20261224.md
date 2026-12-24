# Event Ticket Refund Ledger — Implementation Plan

**Date:** 24 December 2026 (Africa/Kampala)  
**Status:** Draft implementation branch; first private-ledger migration and PostgreSQL 17 contract added; no Staging/Production rollout  
**Base:** `preview/full-feature-acceptance-20261218`  
**Base SHA:** `c7a0a5341f2de05a923cde19da6e53e4cfa83a89`  
**Production:** untouched

## 1. Purpose and scope

This plan defines the next engineering tranche after the read-only refund architecture and authorization audits in PR #117. It is deliberately separate from provider confirmation persistence (PR #118), Guest / Manual Payment foundation (PR #105), and event capacity (PR #116).

This branch started as a planning-only workstream and now contains the first additive private-ledger migration plus a disposable PostgreSQL 17 contract harness. The current tranche adds protected request, decision, provider-attempt, provider-event and settlement-evidence tables, with narrow decision/provider-state RPCs. It still does not add a public request-creation RPC, call Pesapal, confirm settlement, alter original payment/ticket records, write to Staging, deploy, or merge anything.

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

## 4. Initial schema design questions to resolve during source audit

The first schema proposal is now in `supabase/migrations/20261224180000_event_ticket_refund_ledger.sql`. It is a source-only draft and must be reviewed against the exact integrated release baseline before rollout. The remaining design questions are:

- whether identifiers are UUIDs and which foreign-key deletion rules preserve financial history;
- whether church/event/order/transaction identifiers are duplicated for efficient policy checks or derived through locked joins;
- whether one refund request per order and one provider submission per original payment are enforced with unique constraints;
- how to enforce immutable decision and attempt history against table-owner and SECURITY DEFINER paths;
- what evidence is stored as a private Storage object reference versus structured metadata;
- how currency and amount precision are snapshotted from the original ticket payment;
- how a future card-only partial-refund capability would be represented without enabling it by default;
- how request status projection is updated atomically with event append;
- how to model manual/offline disbursement as a separate lane only after PR #105 foundation is deliberately integrated.

## 5. Authorization invariants

Reuse the audited church-scoped financial authorization model; do not introduce a parallel role catalogue.

Required invariants:

- Only a verified purchaser may request for their own completed paid ticket, unless a separately specified event-manager administrative request path is explicitly authorized.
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
2. Who may initiate: buyer only, event manager, Church Admin, or some combination.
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
**Partially implemented in PR #120.** The independent approve/reject RPC and service-role-only provider claim/outcome RPCs are present. The public request-creation RPC, request-source ownership checks for event-manager initiation, settlement-evidence registration RPC and final settlement/ticket effect remain unimplemented. Each future action must validate state transitions and actor separation inside the database/trusted server boundary, not only in JavaScript.

### WP3 — idempotent provider adapter contract
The database claim and response-classification boundary is present in PR #120. The actual server-side Pesapal adapter is not implemented. It must consume PR #118's protected confirmation-code retrieval only after that dependency is reviewed/integrated, use bounded timeouts and redacted logs, and never automatically replay an ambiguous claim.

### WP4 — settlement and accounting contract
Define independent settlement evidence and the accounting source event required to recognize the refund in the church's functional currency without rewriting the original payment snapshot. Balance the accounting treatment and route uncertain mappings to review.

### WP5 — ticket and capacity outcome
Only after the product decision and independent final settlement evidence, define the atomic order/ticket/attendee/capacity effect. The eventual test must include unrelated tickets and registrations to prove no collateral revocation.

### WP6 — security and acceptance
A disposable PostgreSQL 17 fixture, contract suite and GitHub Actions workflow are now present. Current contract cases cover church/order/payment linkage, currency precision, pending-payment denial, duplicate active requests, maker-checker, browser denial of provider RPCs, provider claim replay, response classification, no premature refund/ticket state changes, immutable evidence and private-table grants. True multi-session concurrency, full role-matrix fixtures, malicious provider payloads, accounting reconciliation and exact-head browser acceptance remain outstanding.

## 9. Mandatory acceptance gates

- A pending, failed, reversed, unpaid or already-refunded payment cannot enter a new merchant refund submission.
- A free registration cannot be converted into a paid refund, and paid orders cannot use the free-cancellation RPC.
- Exact buyer/order/church/event/transaction/amount/currency linkage is verified server-side.
- Concurrent submissions must produce at most one provider request; the database uniqueness/claim boundary is implemented, but a true multi-session concurrency test remains outstanding.
- A requester cannot approve their own request, including through multiple role assignments.
- Existing financial roles receive no refund capability unless explicit approved mapping is added.
- An event manager cannot approve or execute a refund merely by managing the event.
- Browser-supplied provider IDs, confirmation code, amount, currency, church ID or final status are ignored/rejected.
- Pesapal acceptance does not mark a payment refunded or revoke a ticket.
- Timeout, malformed response, HTTP/API status mismatch and uncertain outcome do not trigger a duplicate refund request.
- Settlement completion requires independently captured evidence.
- Original transaction and audit evidence remain intact.
- Refund accounting remains separately traceable and balanced; uncertain accounting is routed to review.
- Cross-church access and direct table writes are denied.
- Manual/offline reimbursements never call Pesapal and remain out of scope until the manual-payment foundation is separately integrated.
- Disposable PostgreSQL 17 fixtures roll back all data.
- Preview/browser acceptance is run only against the exact integrated commit when Vercel allows deployment.
- Staging migration application requires separate explicit approval. Production remains untouched.

## 10. Release and safety boundary

- This branch now contains the first source-only ledger foundation. It remains Draft and is not a release candidate until the outstanding source, role, concurrency, accounting and browser acceptance gates pass.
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

Reviewed PR #118 at `d17a1386e30d2c3323509b5d7cb35c87f707604e`, including:

- `supabase/migrations/20261224170000_event_ticket_provider_confirmation_persistence.sql`
- `lib/event-ticket-provider-confirmation.js`
- `api/pesapal-event-ticket-verify.js`
- `api/pesapal-ipn.js`

Confirmed from source:

- The proposed confirmation code is stored in `private.event_ticket_provider_confirmations`, with RLS and Force-RLS enabled, no direct API-role table privileges, and immutable update/delete protection.
- The storage RPC and retrieval RPC are service-role-only. The retrieval RPC returns a code only when the linked transaction and ticket order remain completed.
- The table enforces one confirmation row per transaction and one per order. Conflicting replays fail closed for manual review.
- Both member verification and IPN call the persistence helper after the transaction is updated to `COMPLETED`, before ticket fulfillment.
- The helper does not return or log the raw confirmation code.
- PR #118 remains unmerged. Its proposed retrieval RPC is a suitable trusted-server boundary for later refund submission, but its exact integration and tests must be reviewed before use.

### 11.3 Authorization integration

Reviewed the financial-role foundation migration `20261120110000_church_financial_roles_permissions.sql`.

- The permission catalogue constraint requires keys to use the `accounting.*` namespace. The request/list implementation uses the existing helper with `accounting.event_ticket_refunds.read` and the approval RPC uses `accounting.event_ticket_refunds.approve`.
- Use the already-audited `public.has_church_financial_permission(church_id, permission_key)` and companion assertion function rather than a new role-name or profile-role check.
- Do not seed new role mappings until the product/control owner approves the exact role matrix. In particular, do not infer refund authority from expense, bill, budget, journal or reconciliation approval.

### 11.4 Important design consequence: do not update the original transaction to REFUNDED as the first action

The order schema permits a `REFUNDED` payment status, but the original transaction is the payment-time evidence used by accounting and provider verification. The refund ledger should be the authoritative record of request, decision, provider attempt and settlement. The final order projection may be moved to `REFUNDED` only in the transaction that records independently confirmed settlement and performs the approved ticket effect. Preserve the original transaction status and evidence unless a separately audited accounting/provider contract explicitly requires a distinct, safe projection.

### 11.5 Next source-audit gate

Before extending the ledger or creating ticket/accounting finalization, inspect and record the complete definitions and constraints for:

- `accounting_source_events`, `accounting_journals`, journal lines and the event-ticket accounting processor's idempotency keys;
- the exact event attendee/order linkage and cleanup path;
- `event_ticket_process_verified_transaction` and all triggers that can fire when order/ticket status changes;
- current Staging/Preview role helper signatures and grants on the exact intended integration line;
- the full PR #118 confirmation migration tests, especially concurrent duplicate capture and mismatch behavior.

The expanded disposable PostgreSQL 17 contract now passes for both the private ledger foundation and purchaser-request/Finance-read boundary (GitHub Actions run #36, commit `8f936d3679ba969a1731b7ba53e6f103884816ba`). Complete the remaining accounting/attendee source review before adding settlement finalization. This minimal fixture is not a substitute for full-schema Staging integration tests. No Staging migration is authorized by this source audit.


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

No role mapping is seeded for the new approval permission. No user-facing request-creation RPC exists yet. No Pesapal call, final settlement RPC, accounting source event, journal, order update, ticket revocation or seat release is included. The original transaction and order stay untouched by provider acceptance.

### 12.1 Exact accounting and attendee integration findings

The source audit of `20261121100000_accounting_double_entry_journals.sql` confirms:

- Current `accounting_source_events.event_type` is constrained to `payment_completed` and `payment_reversed`.
- Its idempotency index is `(church_id, source_type, source_transaction_id, event_type)`.
- Journals have a unique source-event link per church and a source-type check currently limited to `manual`, `pesapal_payment`, `pesapal_reversal` and `manual_reversal`.

A future refund accounting tranche therefore needs an explicit, audited extension of the source-event and journal vocabularies, with its own unique refund source event. It must not reuse `payment_reversed` or overwrite the original completed-payment source event.

The source audit of `20261129200000_event_ticket_attendee_registration_integration.sql` confirms the verified reversal path changes only the linked order to `REVERSED/REVOKED`, deletes registration rows linked to that order, and marks only the matching attendee rows as revoked. The delete guard currently recognizes the reversal lifecycle, not a merchant refund. A future settlement transaction must explicitly add a safe `REFUNDED` path to the guard and perform order/ticket/attendee/capacity updates atomically; do not call the reversal processor to simulate a merchant refund.

### 12.2 Test and release status

The expanded PostgreSQL 17 CI contract passed on GitHub Actions run #36 at commit `8f936d3679ba969a1731b7ba53e6f103884816ba`. It exercised the purchaser request path, request idempotency and uniqueness, buyer-own reads, exact church-scoped Finance read permission, inactive-profile and cross-church denials, authenticated-only RPC grants, and the earlier ledger/provider/maker-checker/settlement-evidence contracts. Earlier iterations exposed and corrected test-harness issues; do not treat those earlier failed attempts as passing validation. This run is disposable-PostgreSQL contract evidence, not full-schema Staging/browser/production acceptance.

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
