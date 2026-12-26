# Event Ticket Refunds — Reconciled V2 Architecture and Acceptance Plan

**Date:** 26 December 2026 (Africa/Kampala)  
**Status:** V2 private ledger and gated Preview/Sandbox provider-submit adapter implemented in source; exact-head CI passed before this documentation update; no Staging migration application, provider call, deployment or merge  
**Working branch:** `work/event-ticket-refund-reconciliation-20261226`  
**Base:** `preview/user-guide-pastoral-care-p2-2-20261226`  
**Production:** untouched

## 1. Executive decision

Do not merge or apply PR #119 and PR #120 together, and do not choose either as-is.

Both branches create `private.event_ticket_refund_requests` and `private.event_ticket_refund_provider_events` using migration version `20261224180000`, but their table definitions, RPC names, permissions and lifecycle models differ. They are mutually exclusive schema alternatives.

The reconciled implementation should use **PR #120 as the architectural foundation** for the private ledger, immutable evidence, trusted file attestation and independent evidence verification. It should selectively adapt the provider-submission and finalization behavior from **PR #119**, but only after rewriting those transitions to use the PR #120 ledger and the approved accounting, admission and capacity contracts.

This is a new V2 implementation line. The existing PRs #117–#120 and their branches remain untouched, Draft and unmerged.

## 2. Source audit and what each branch contributes

### PR #119 — full Pesapal refund lifecycle

Useful behavior to carry forward after adaptation:

- Buyer-only request for an eligible completed Pesapal member ticket.
- Independent Finance approve/reject decision with reason and maker-checker separation.
- A single provider-submission claim per original transaction before the external request.
- Safe classification of accepted, rejected and unknown provider outcomes. An accepted response remains pending; an unknown result is held for reconciliation and is not automatically resubmitted.
- The original payment transaction remains completed.
- An eventual settlement action is intended to update the ticket order and create a distinct Accounting source event.
- Check-in is serialized against an active refund request.

Do not carry forward its duplicate request/provider-event schema, the `events.refunds.*` permission namespace, or its automatic Finance permission seeding. Its settlement reference/evidence-note fields are not a substitute for the trusted evidence-file attestation and independent verification model.

### PR #120 — private refund ledger and evidence controls

Use as the foundation for:

- Private refund request and decision history.
- Dedicated church-scoped `accounting.event_ticket_refunds.*` permissions, checked through the existing Finance authorization helper.
- No direct API-role table access; RLS and Force-RLS on private ledger/evidence data.
- Immutable, append-only decision, provider, evidence and verification history.
- Buyer-only request creation and buyer/authorized-Finance listing.
- One logical provider attempt per original payment and durable idempotency claims.
- Preview-only, feature-flagged private evidence upload; server-generated object key, download-after-upload, SHA-256 over retained bytes and one-use service-role attestation.
- A second authenticated actor independently downloads and re-hashes the same private object before consuming a separate verification attestation.
- No public or signed Storage URL and no browser-supplied object path or digest.
- Fail-closed authorization with no automatic Finance role mappings.

PR #120 deliberately does not yet implement Pesapal RefundRequest execution, final settlement finalization, refund accounting posting, ticket revocation, attendee mutation or capacity release. Those are separate V2 work packages.

## 3. Canonical V2 invariants

1. **One schema and state machine.** There must be one refund-request table, one provider-attempt model, one evidence model and one set of RPCs. Do not layer the two `20261224180000` migrations.
2. **One permission namespace.** Retain `accounting.event_ticket_refunds.*` from PR #120. Do not broaden the central permission-key constraint merely to support `events.refunds.*`.
3. **Fail closed by default.** Do not seed read, approve, submit, evidence-record, evidence-verify or posting permissions to any Finance role until the control owner approves a role matrix and any amount limits.
4. **Server-derived identity and snapshots.** The browser cannot choose or override church, buyer, order, event, transaction, merchant, original amount, currency, currency exponent, provider confirmation code, provider attempt, settlement state, evidence path or digest.
5. **Preserve original payment evidence.** Never rewrite the original `transactions.status` or original payment journal to say the later merchant refund occurred.
6. **No premature admission or capacity effects.** A request, approval, provider claim, provider acceptance or evidence upload alone must not revoke a ticket, mutate an attendee projection or release a place.
7. **No automatic second provider request.** Claim once before the external call. A timeout, malformed response or ambiguous result remains in a reconciliation state; it is not permission to submit again.
8. **Guest/manual lane is separate.** Do not send cash, bank transfer, manual mobile money, POS, cheque or guest/manual orders to Pesapal's RefundRequest API. That lane requires a separate reimbursement design.
9. **Production stays untouched.** This branch is source/design only until the user explicitly approves later Staging operations. No merge or deployment is included.

## 4. Proposed lifecycle contract

The exact database enum/check constraints must be derived from the reconciled migration, not copied blindly from either branch. The logical stages are:

| Stage | Required control | Payment, ticket and capacity effect |
|---|---|---|
| Request | Authenticated purchaser; server verifies own completed Pesapal member ticket and matching immutable snapshots | Original transaction remains COMPLETED; issued ticket and capacity unchanged |
| Finance decision | Dedicated church-scoped approval permission; requester cannot decide own request; reason and amount/currency snapshot recorded | No payment, ticket, attendee or capacity mutation |
| Provider claim | Trusted server only; approved request; unique claim/idempotency key per original payment | No mutation; at most one provider submission |
| Provider accepted | Strict response classification and bounded/redacted result persistence | Pending merchant/provider processing; no refund finality |
| Provider rejected | Append provider outcome and preserve all source evidence | No ticket or capacity mutation; Finance can review |
| Provider unknown | Record ambiguity and require reconciliation | No retry and no ticket or capacity mutation |
| Evidence recorded | Trusted Preview service uploads to private Storage, re-downloads and hashes retained bytes, then obtains one-use attestation | Evidence only; no finality |
| Evidence independently verified | A different eligible actor re-downloads and re-hashes; requester and original approver are excluded | Evidence only; no finality |
| Settlement finalized | All accounting, currency, admission and capacity gates pass; one trusted database transaction commits all effects | New refund accounting event/journal; exact order becomes REFUNDED/REVOKED; approved attendee projection is updated; one seat is released |
| Any unresolved condition | Hold for Finance reconciliation | Ticket remains held and historical evidence remains intact |

Evidence recording and verification should be append-only evidence events, not a shortcut that marks the request settled. Only the finalizer can establish the terminal settled state.

## 5. Eligibility and product decisions

The source branches do not establish final product policy. Keep these decisions explicit and fail closed until approved:

- Full refund only versus partial refunds, including tender-specific Pesapal constraints.
- Refund eligibility window and accepted reasons.
- Processing, merchant and platform fee treatment.
- Organizer cancellation/postponement rules.
- Treatment of a ticket already checked in or otherwise admitted.
- Whether a purchaser can repurchase after a settled refund.
- Whether a historical member registration remains on the roster as a revoked record.
- Who may read, approve, submit, record evidence, independently verify and post the accounting outcome; whether any role has amount limits.
- Which Pesapal merchant-account artifact or report conclusively proves that funds were actually returned.
- Accounting treatment before and after revenue recognition, refund/disbursement account mapping, accounting period, functional currency and FX basis.

Until the already-checked-in policy is approved, the finalizer must fail closed for successful admission evidence. It must never delete or rewrite check-in history to make a refund succeed.

Until the full/partial and fee policy is approved, do not enable the provider submit action. The server must validate the requested amount using the original order's immutable currency code and minor-unit exponent, not browser values or a current catalogue setting.

## 6. Accounting finalization contract

A merchant refund is not a provider reversal and must not reuse the provider-reversal processor or source type.

The finalizer must:

- Create a distinct refund-settlement source event linked idempotently to the refund request, original transaction, order, provider attempt and verified settlement evidence.
- Use a distinct, balanced journal source type and an approved refund/disbursement account mapping.
- Preserve the original ticket-payment source event, receipt journal, mapping snapshot and original completed transaction.
- Inspect whether the original receipt journal exists and is posted, whether revenue remains deferred, and whether a revenue-recognition journal is draft or posted.
- Prevent an unposted revenue-recognition journal from posting after refund finalization; use the established approved reversal/contra-revenue workflow for already-posted recognition. Never mutate posted journals.
- Check active mappings, open accounting period, functional currency precision and the approved FX basis. Missing mappings, missing FX, closed periods, missing/unposted original receipt evidence or any accounting mismatch must stop finalization and route the case to review.

Refund settlement, the refund source event, required journal state, order transition, attendee projection and capacity release must either commit together or leave the original admission/payment state unchanged for reconciliation.

## 7. Ticket, attendee and capacity contract

- Lock and revalidate the original transaction and exact ticket order using the established event-ticket/payment lock order.
- Coordinate with the event-capacity admission lock when Capacity V1 is part of the integrated schema.
- Set only the exact ticket order to `REFUNDED/REVOKED` after independently verified final settlement and successful accounting.
- Keep the original transaction `COMPLETED`.
- Preserve member registration history, guest check-in evidence and every existing check-in row.
- Make repeated original COMPLETED IPN/verification callbacks a safe no-op for a refund-finalized order; they must not reissue its ticket.
- Deny subsequent check-in for a refunded/revoked ticket.
- Release one place exactly once, in the same database transaction as the settled refund/order/attendee effects. A duplicate finalizer call must not decrement capacity twice.
- If accounting, attendee or capacity work fails, roll back all finalization effects. The seat remains occupied.

The combined lock order must be tested against the exact integrated event-ticket, Accounting, Guest/Manual and Capacity source. Do not assume separately passing feature fixtures prove cross-feature deadlock safety.

## 8. Dependencies and integration order

Do not treat the presence of a Draft PR or a Staging migration-ledger row as proof that a matching source branch is already integrated or safe to deploy.

Before implementing provider/finalizer code, verify exact source and schema compatibility for:

1. Event-ticket order, payment, registration and check-in foundations.
2. Private Pesapal confirmation/tender persistence from PR #118. The current P2.2 base contains the source migration, but the final V2 branch must verify the matching writer/reader RPC signatures and API behavior at its exact head.
3. Guest / Manual Payment foundation from PR #105, solely for integrated attendee/finance fixture compatibility; manual refunds remain excluded.
4. Event Capacity V1 from PR #116, including its event advisory lock and seat-count semantics.
5. The current Accounting source-event, journal posting, revenue recognition, period and FX contracts.
6. The current Preview feature-flag and shared API route/function-count constraints.

Integration order for acceptance: first reconcile exact source and migrations; next run disposable PostgreSQL 17 replay against the complete dependency set; then run the full permission, provider, evidence, Accounting, admission and capacity contracts; only then deploy the exact integrated head to Preview for authenticated browser and real private-Storage acceptance.

## 9. Required PostgreSQL 17 and Node 24 acceptance

### Schema, permissions and privacy

- Exactly one refund migration version and one set of private refund tables/RPCs.
- Migration replay succeeds after the verified dependency migrations and fails closed when a prerequisite is missing or an incompatible refund object already exists.
- RLS and Force-RLS are enabled on private request, decision, attempt, provider-event, settlement, evidence, verification and attestation records.
- No direct anon/authenticated/service-role table mutation or read bypasses the approved RPC boundary.
- Anonymous, cross-church, inactive, blocked, revoked and unassigned actors are denied.
- No Finance role gains a refund permission unless its mapping is explicitly approved and independently tested.

### Request, decision and provider

- Pending, failed, reversed, unpaid, free, non-Pesapal, guest/manual, already-refunded, past-event, checked-in or mismatched tickets cannot enter an ineligible request/provider path.
- Buyer ownership, church, event, order, transaction, merchant reference, amount, currency and saved exponent are verified against locked server-side records.
- Same-key request replay is idempotent; competing requests for one original payment yield at most one active request.
- Requester cannot approve; requester and original approver cannot submit or verify evidence where prohibited.
- Provider claim is unique per original transaction; only the trusted server can claim/record provider outcome.
- Duplicate request, approval, provider response or submit retry cannot create a second provider call.
- Accepted, rejected, malformed, timed-out and unknown provider responses have separate tests. Accepted is not settlement. Unknown never auto-retries.
- Provider logs and browser responses contain no confirmation code, secrets or raw sensitive payload.

### Evidence and settlement

- Only genuine supported file signatures within the configured byte limit are accepted.
- Upload uses a generated private object key, no overwrite, private bucket and no public/signed URLs.
- The server re-downloads retained bytes and computes the digest; browser-supplied paths/digests are ignored or rejected.
- The database consumes actor/request/object/hash/MIME/length attestations exactly once.
- Independent verifier downloads and re-hashes the same object with a separate one-use attestation.
- Requester, original approver, recorder and verifier separation is enforced according to the approved policy.
- Evidence and verification rows are append-only.
- Evidence upload or verification alone never changes the original payment, order, attendee or capacity.

### Accounting, admission and capacity

- Refund source event and journal are distinct from payment/reversal, idempotent and balanced.
- Deferred revenue and already-recognized revenue paths are tested against approved account mappings.
- Missing receipt journal/snapshot, pending recognition journal, posted recognition journal, closed period, missing mapping and missing FX each route to the expected safe review/reversal path.
- Failure in Accounting rolls back ticket revocation, attendee mutation and seat release.
- Original payment transaction and payment journal remain unchanged.
- Previously checked-in tickets are denied or routed by the approved policy without deleting check-in history.
- Repeated completed-payment callbacks cannot reissue a settled-refund ticket.
- Member and guest admission projections are both preserved; guest/manual reimbursement remains excluded.
- Concurrent final settlement and registration for the last place cannot oversell; only one admission obtains the released place.
- Duplicate settlement delivery/finalizer replay releases no more than one place.

All SQL fixtures must run against disposable PostgreSQL 17 databases and roll back their data. Node tests must run under the repository's Node 24 CI contract.

## 10. Release controls

- This reconciliation branch is documentation-only at this stage.
- PRs #117, #118, #119 and #120 remain separate and untouched.
- Do not apply either conflicting `20261224180000` migration.
- Do not change role assignments, feature flags, Storage buckets or provider credentials without explicit approval.
- Do not perform Staging writes/migrations, Vercel deployment/alias changes, Production actions or PR merges as part of this plan.
- Before a future Staging migration, perform a read-only inventory and preflight, confirm a unique migration version against both Git source and Staging history, show the exact migration order and request explicit authorization.
- Production remains untouched.


## 11. V2 implementation tranche — 26 December 2026

The first V2 runtime-source tranche is now present on this reconciliation branch:

- `supabase/migrations/20261226180000_event_ticket_refund_v2_ledger.sql` — the single V2 migration version. It carries the private ledger foundation, purchaser-only request/list RPCs, independent Finance decision RPC, one-time service-role provider claim/outcome RPCs, and private settlement evidence/verification/attestation RPCs. It does not create the conflicting `20261224180000` migration version.
- Eight private ledger tables retain RLS + Force-RLS and deny direct API-role table access: requests, decisions, provider attempts, provider events, settlement evidence, settlement verifications, evidence-file attestations and one-use attestation consumption.
- Refund authorization uses only the existing `accounting.event_ticket_refunds.*` namespace. This migration does not seed any church Finance role assignment.
- The provider attempt remains unique per original transaction. A same-request replay cannot authorize a second Pesapal call; rejected and ambiguous outcomes preserve the one-attempt restriction.
- Evidence record and verification remain distinct authenticated actions, with server-created one-use byte attestations. Evidence alone does not finalize a refund.
- The original transaction, ticket order, attendee rows and Accounting source events are not mutated by this tranche.

### Exact-head validation

Exact head: `bd08842c4a0f4632e9da53185033f131b17855d0`.

- Dedicated V2 GitHub Actions PostgreSQL 17 contract: **passed** (push run #51981989369).
- Node 24 migration safety/security static tests: **passed** in that same workflow.
- Disposable PostgreSQL 17 migration replay, request/decision/provider/evidence runtime contract, RLS/grants checks and two-session request-concurrency harness: **passed** in that same workflow.
- Existing PR acceptance workflows for Event Drafts, Guest/Manual Payment, Pesapal confirmation persistence and repository JavaScript syntax: passed on the exact PR head. The backup-helper workflow was still running at the time this status was written and must be checked again before claiming all PR checks complete.
- Vercel Preview is not claimed. The existing Vercel check is handled by the repository's ignored-build rule for this `work/*` branch.
- This is a disposable-fixture test, not a complete Staging schema replay. It does not establish real Supabase Storage browser upload/download acceptance.

### Current release boundary and outstanding work

- The Preview-only Pesapal RefundRequest adapter is implemented in source, but is not enabled. No live or Sandbox RefundRequest call has been made by this work.
- No refund finalization RPC, Accounting refund source event/journal, ticket revocation, attendee projection mutation or capacity release is implemented.
- The private Storage upload/download/hash API from PR #120 is integrated into this V2 branch through the existing shared Vercel API function. It uses a pre-provisioned private bucket, verified user session, server re-download/hash and one-use attestation. No real Storage bucket or authenticated browser evidence workflow has been tested.
- No Guest/Manual refund or offline reimbursement lane exists.
- No Finance role mapping, feature flag, Storage bucket, credentials, Staging migration, Production change, Vercel deployment, alias change or PR merge has been performed.

The next implementation package is the atomic settlement finalizer and its integrated PostgreSQL 17 contract. A finalizer must not be implemented as a partial one-step status update: it must atomically coordinate independently verified merchant settlement, balanced Accounting treatment, the original transaction and ticket evidence, attendee/check-in history, and capacity release. The already-checked-in ticket policy and Finance role/amount-limit matrix still require explicit product/control-owner approval.



## 12. Preview/Sandbox provider-submit adapter — 26 December 2026

The second source tranche adds a dormant server-side provider-submit path against the V2 ledger:

- `lib/event-ticket-refund-submit-api.js` implements the handler exposed as `POST /api/event-ticket-refund-submit`.
- `vercel.json` rewrites that public path to the existing `api/pesapal-event-ticket-capabilities.js` entry point. The Vercel API directory remains at the 12-function Hobby limit; no thirteenth function was added.
- The route accepts only a refund-request UUID. It verifies the caller's bearer session with `admin.auth.getUser()`, reads the submission context through the authenticated user-scoped client, and gets the submitter identity from the verified Auth response.
- The database claim remains service-role-only. The server passes the verified user ID into the claim RPC; the database rechecks the current active/unblocked profile, approved church, non-revoked church Finance role and `accounting.event_ticket_refunds.submit` permission under row locks. Requester and original approver are excluded. The claim records the submitter and remains unique per original transaction.
- The private Pesapal confirmation code and original provider payment method are read only through PR #118's service-role-only refund-details RPC. The browser cannot supply the amount, currency, confirmation code or tender.
- A versioned, fail-closed allowlist classifies recognized card aliases as card and recognized mobile-money aliases as full-refund-only. Unknown or malformed values are routed to Finance manual review.
- Refund amount snapshots are returned as exact decimal text. The helper validates the saved minor-unit exponent and checks that conversion to the JSON number expected by Pesapal round-trips to the exact same minor units; unsafe values are rejected.
- Preview is hard-pinned to the Pesapal Sandbox base URL and the receiving church's own merchant credentials. Authentication uses a 12-second timeout; RefundRequest uses an 18-second timeout.
- The handler claims the provider attempt only after local validation and Pesapal authentication. A repeated claim does not make a second provider call. Accepted, rejected and ambiguous responses are persisted via the trusted service-role outcome RPC. An accepted response is explicitly pending merchant approval, not a settled refund; an unknown result is held for reconciliation and is never automatically resubmitted.

### Hard-off release gates

The submit handler returns disabled unless all four conditions are true:

1. `VERCEL_ENV=preview`
2. `EVENT_TICKET_REFUNDS_ENABLED=true`
3. `EVENT_TICKET_ACCOUNTING_READY=true`
4. `EVENT_TICKET_REFUNDS_POLICY_APPROVED=true`

No such feature flag was changed by this work. The control owner must approve the refund amount policy, fee treatment, refund-after-check-in treatment, actor matrix and the evidence that proves final merchant settlement before these gates can be enabled.

### Exact-head validation before this documentation update

Exact tested code head: `1f4eb3568c3ca3749b367628686cbbd67b2210e3`.

- All 7 applicable GitHub Actions PR workflows passed.
- V2 PostgreSQL 17 contract: **passed** on PR run [#51984709892](https://github.com/adon-cyber/believersmeet-app/actions/runs/51984709892) and push run [#51984705092](https://github.com/adon-cyber/believersmeet-app/actions/runs/51984705092).
- The V2 workflow ran **26 Node tests, 0 failed**, then replayed the V2 migration and PostgreSQL 17 lifecycle/security contract.
- The two-session refund-request concurrency harness passed: `EVENT TICKET REFUND REQUEST MULTI-SESSION CONCURRENCY CONTRACT: PASS`.
- Event Drafts PostgreSQL 17 [#51984709854], Guest/Manual PostgreSQL 17 [#51984709848], Pesapal confirmation persistence PostgreSQL 17 [#51984709972], JavaScript syntax [#51984709932] and backup-helper static validation [#51984709838] all passed.
- These are disposable CI tests, not a complete Staging schema replay, live provider request or real Supabase Storage/browser acceptance. Vercel Preview is not claimed; the `work/*` branch remains skipped by the existing Ignore Build Step.

This documentation edit creates a new branch head; require the checks to rerun on that exact new head before treating it as fully validated.

## 13. Shared API raw-body integration and final claim hardening — 26 December 2026

The submit and evidence endpoints share `api/pesapal-event-ticket-capabilities.js`, whose Vercel config disables automatic body parsing so private evidence uploads can be streamed as raw bytes. The refund-submit endpoint now uses a separate dependency-free bounded JSON reader, `lib/event-ticket-refund-request-body.js`, to parse the same raw request stream safely. It enforces a 64 KiB limit for streamed, buffered, string and pre-parsed bodies and rejects malformed/non-object JSON.

The final Finance claim contract was strengthened so the trusted database claim independently rejects the refund requester and original approver, rejects a same-church user with no submit permission, and rechecks the current active, unblocked, non-revoked assignment at claim time. The PostgreSQL 17 fixture tests a permission revoked after the authenticated submission-context lookup but before the service-role claim.

No provider call is made unless the four Preview/Accounting/refund/policy gates are set. The feature remains disabled in this source branch. The evidence service also requires the same core gates and a separate `EVENT_TICKET_EVIDENCE_STORAGE_ENABLED=true` flag; a missing or mismatched private bucket fails closed and is not auto-created.

This section is documentation-only; its commit changes the branch head and requires CI to rerun on the new exact head before validation is claimed.

## 14. Guest identity exclusion and settlement-finalizer audit — 26 December 2026

### Guest/Manual separation

The Guest/Manual foundation creates venue orders with `event_ticket_orders.buyer_user_id IS NULL` and stores guest identity in `private.event_ticket_guest_attendees`. The V2 migration now requires that private identity table to exist and explicitly excludes its rows in all three member-only layers:

- Buyer request lookup and locked eligibility check.
- Finance submission-context eligibility check.
- Final trusted service-role provider-claim eligibility check.

The disposable PostgreSQL 17 fixture now includes a completed, issued, memberless guest order. Tests prove the normal buyer request RPC denies it, and that even a deliberately malformed legacy buyer-labelled refund row for that guest order is rejected by submission context and the trusted provider claim. The request guard is re-enabled before approval and provider checks; only the disposable test transaction disables it momentarily to construct the legacy-row scenario. Guest/manual/offline reimbursement remains a separate future workflow.

### Capacity and admission-history constraints

The existing Capacity V1 function counts qualifying ticket orders as seats and excludes orders whose `ticket_status = 'REVOKED'`. Linked paid member registrations do not create a second seat; free registrations without a linked ticket order are counted separately.

The ticket-order capacity trigger returns early when an order no longer occupies a seat. Therefore a refund finalizer cannot rely on that trigger to serialize seat release: it must explicitly take the event capacity advisory lock while holding the ticket order row lock, following the established transaction/order lock discipline. The exact lock order must be verified against the payment fulfilment and accounting recognition paths in the integrated finalizer contract.

Paid registration deletion is guarded; the existing guard only permits it when the order is both `payment_status = 'REVERSED'` and `ticket_status = 'REVOKED'`. A Pesapal refund is not permission to rewrite the original payment transaction to a reversal. Private check-in rows reference the registration with `ON DELETE RESTRICT`, and check-in validates that the paid ticket remains `ISSUED`. The intended finalizer must therefore preserve the original transaction, registration and check-in history, revoke the ticket order only after the refund journal is properly posted, and block future admissions through the revoked ticket state. Any active-roster projection change needs a separate, explicit contract; no attendee/check-in row deletion is part of this tranche.

### Accounting finalizer is blocked on explicit treatment decisions

The existing event-ticket Accounting mapping stores clearing, deferred-revenue and ticket-income accounts plus fund/department dimensions. The immutable payment snapshot captures the original mapping/version and currency/FX context. It does **not** define an explicit refund payout/settlement account or a refund-specific FX/fee mapping.

The event-ticket source-journal helper currently recognizes only `event_ticket_payment` and `event_ticket_revenue` source types. Its journals flow through the existing submit/approve/post controls: journal totals and each fund must balance, accounts/dimensions must remain active, the accounting period must be open, and threshold-based journals require independent approval. Revenue recognition is separately gated by explicit event delivery confirmation and the posted original receipt journal.

The refund finalizer must not post a guessed entry. A refund before revenue recognition may reduce deferred revenue; a refund after recognition needs a revenue reduction/contra-revenue treatment. The balancing credit depends on where the merchant actually pays the refund from (unsettled Pesapal clearing versus a settled bank/wallet/payout balance). Currency differences and provider fees may also affect the journal. Those are not determined by the current event-ticket mapping.

The following controls must be decided before building or enabling the finalizer:

1. Whether card partial refunds remain valid tickets or revoke admission; the one-provider-attempt rule means the remaining ticket lifecycle must be explicit.
2. Refunds requested after check-in: block automatically, or allow only a separately approved exception?
3. Which ledger accounts represent Pesapal clearing, merchant payout/bank, deferred revenue and contra-ticket-income, including account mapping effective dates.
4. Refund fee treatment and actual payout evidence; distinguish Pesapal acceptance/merchant approval from confirmed settlement to the recipient.
5. Refund currency/FX basis, rounding and realised FX gain/loss when original transaction and actual refund settlement differ.
6. Finance submission/approval/posting permissions and amount thresholds, preserving maker-checker across refund request, provider submission, evidence verification and journal approval/posting.

The recommended implementation boundary is to create a distinct refund Accounting source event and immutable refund snapshot, then make ticket revocation/capacity release atomic with the successful posting of that refund journal (or an equivalently transactionally coupled posting operation). It must never rewrite the original payment transaction or posted receipt/revenue journal. No finalizer, refund journal mapping, Staging migration or role/flag change is included in this PR.

### Exact-head validation immediately before this documentation update

Code head: `c3661b2d8f647705aa9af5f3f278c85efe0394d5`.

- All 7 applicable PR workflows passed.
- V2 refund PostgreSQL 17 contract: [PR run #51987249519](https://github.com/adon-cyber/believersmeet-app/actions/runs/51987249519) and [push run #51987244743](https://github.com/adon-cyber/believersmeet-app/actions/runs/51987244743); **48 Node tests passed, 0 failed**, PostgreSQL 17 migration/lifecycle/security contract passed, and two-session request concurrency passed.
- Guest/Manual PostgreSQL 17 [#51987249489](https://github.com/adon-cyber/believersmeet-app/actions/runs/51987249489), Event Drafts PostgreSQL 17 [#51987249487](https://github.com/adon-cyber/believersmeet-app/actions/runs/51987249487), Pesapal confirmation persistence PostgreSQL 17 [#51987249787](https://github.com/adon-cyber/believersmeet-app/actions/runs/51987249787), JavaScript syntax [#51987249547](https://github.com/adon-cyber/believersmeet-app/actions/runs/51987249547), and backup-helper validation [#51987249514](https://github.com/adon-cyber/believersmeet-app/actions/runs/51987249514) all passed.
- The guest-specific request/context/claim denials passed in that V2 PostgreSQL contract.
- This documentation commit changes the branch head and requires the checks to rerun on the resulting exact head before it is treated as fully validated.

## 15. Legacy V1 settlement-finalizer audit — do not port unchanged

The V1 branch `work/event-ticket-refund-v1-20261224`, migration `20261224180000_event_ticket_refund_workflow_v1.sql`, was inspected against the V2 ledger and the current Capacity V1 / ticket Accounting contracts. Its `public.confirm_event_ticket_refund_settlement(...)` function is useful as a lifecycle reference only; it is **not** a safe V2 finalizer implementation.

Specific incompatibilities:

- V1 updates the order to `payment_status='REFUNDED'` and `ticket_status='REVOKED'`, then changes `public.event_attendees.status` to `revoked`, before creating an Accounting source event whose status is only `requires_review`. It does not create, balance, submit, approve or post a distinct refund journal in the same transaction. That ordering releases admission before Accounting has accepted the refund.
- V1 records a settlement reference and free-text evidence note. V2 instead requires the independently verified, immutable file-byte evidence and one-use attestation flow. A note is not a substitute for that evidence contract.
- V1 checks whether a private check-in exists but still revokes an already-used ticket, adding only a fulfillment warning. The checked-in refund policy is still unapproved; V2 must reject or route such cases according to an explicit policy and must preserve every check-in row.
- V1's settlement function does not call `private.lock_event_capacity(event_id)`. Capacity V1 excludes `REVOKED` orders from occupied seats, while its order trigger can return early for an order that no longer occupies a seat. A V2 finalizer must explicitly coordinate on the Capacity V1 event advisory lock under the integrated lock order, and prove exactly-once seat release under concurrent admission.
- V1 seeds `events.refunds.*` role permissions. V2 deliberately uses only `accounting.event_ticket_refunds.*` and makes no role assignment. Do not carry the V1 permission seed or broaden the permission namespace.
- V1's full-refund-only amount contract cannot silently define V2's partial-card behavior. The partial-refund admission rule remains an explicit policy decision.

Therefore, adapt no V1 SQL settlement function directly. Rebuild the finalizer on the V2 private ledger and trusted service/Finance authorization boundary only after refund account/fee/FX mapping, partial-refund admission behavior, checked-in-ticket policy, and maker-checker limits are approved.

The integrated V2 finalizer acceptance must include, at minimum: exact verified settlement-to-request binding; posted balanced refund journal before order/attendee/capacity effects; atomic rollback when any Accounting/admission/capacity step fails; immutable original payment and posted receipt/revenue journals; idempotent duplicate settlement delivery; no double capacity release; concurrent check-in versus refund; completed-payment IPN replay cannot reissue a revoked ticket; and preserved registration/check-in history.

## 16. Check-in/refund serialization V2 — implemented and PostgreSQL-verified (26 December 2026)

The first-release rule for checked-in paid tickets is now explicit: **a ticket with an immutable `private.event_checkins` record is ineligible for the initial V2 refund request workflow**. No exception path is enabled. Registration and check-in history remain preserved.

New additive candidate migration: `20261226190000_event_ticket_checkin_lock_order_v2.sql`.

- Paid check-in now performs a non-locking registration discovery read, then locks the payment transaction, ticket order and registration in that order. The locked registration is re-read and its order link is validated before admission.
- This aligns the check-in lock order with `event_ticket_process_verified_transaction` and the V2 refund request/claim/evidence paths. It removes the prior registration-first versus transaction/order-first inversion.
- A paid ticket is not checked in while its refund request is in `requested`, `approved`, `provider_pending`, `provider_accepted` or `requires_review`.
- A new BEFORE INSERT trigger on the private refund request ledger takes transaction then order locks and rejects a request when the ticket already has a check-in record. It runs before the existing immutable-request guard and uses the same lock order.
- The request/check-in race is therefore serialized: request-first blocks admission; check-in-first blocks refund request creation.
- Free coupon admission remains available through its original path. Paid check-in history is retained; no transaction, registration or check-in row is deleted or rewritten.

Disposable PostgreSQL 17 acceptance now replays the original secure check-in foundation, the V2 lock-order migration and `tests/event-ticket-refund-checkin-lock-order-postgres-contract.sql`. The multi-session shell harness additionally races a real buyer refund request against an event-manager check-in for the same ticket and asserts exactly one winner.

Exact code head at the time of the completed run: `5785e96c2115daad3870fb86ab4d590b6f33ea62`.

- Refund V2 PostgreSQL 17 workflow: [#51989963541](https://github.com/adon-cyber/believersmeet-app/actions/runs/51989963541) — **success**.
- The integrated run passed the V2 ledger lifecycle/security/guest exclusion contract, the check-in lock-order PostgreSQL contract, the check-in/refund race and the existing two-session refund-request idempotency/concurrency checks.
- The PR remains Draft. This is a disposable CI replay, not a Staging migration or a provider refund call.

The check-in race and checked-in-ticket eligibility rule are now implemented. The settlement finalizer is still blocked on the separate financial policy: refund payout account, fee treatment, partial-refund admission effect, FX basis/rounding and final Finance posting permissions. No financial entry is inferred from the original payment mapping.
