# Benevolence & Community Welfare — Implementation Blueprint

**Date:** 18 December 2026 (Africa/Kampala)  
**Repository:** `adon-cyber/believersmeet-app`  
**Review branch:** `work/benevolence-ai-architecture-20261218`  
**Status:** W0 implementation blueprint. Design only; not a migration, rollout or authorization to collect welfare data.

> This blueprint turns the architecture contract into an implementation-ready set of boundaries and acceptance criteria. Table names, RPC names, permission keys, approval thresholds, consent wording, retention periods and accounting mappings remain proposals until the follow-on source verification and product/policy approvals are complete.

## 1. Release scope

The first Benevolence release is **one approved church at a time, church-scoped only**. The current Staging inventory found no branch entity/table, so neither the UI nor RPC contract accepts a `branch_id`.

The first operational release may support:

- A member submitting a practical assistance request for their own approved church.
- An authorized coordinator triaging a minimal queue and assigning an eligible assessor.
- An assigned assessor recording a structured assessment and recommendation.
- An independent approver deciding whether the proposed assistance may proceed.
- A separate preparer recording a cash/bank/mobile-money manual disbursement instruction or an in-kind delivery instruction.
- A verified outcome, receipt/evidence reference and beneficiary acknowledgement or documented exception.
- Accounting-owned recognition, approval, posting and reconciliation through an explicitly reviewed integration.

The first release does **not** include automated provider payouts, branch delegation, children/family records, clinical or counselling records, safeguarding reports, general-purpose case search, or AI access to welfare data. No automatic payment or journal posting is authorized by a welfare approval.

## 2. Actor and capability model

These are proposed capability groups, not existing Staging roles or grants. Implementation must map them to a church-scoped assignment mechanism after verifying the current role/permission schema. Do not add a `profiles.role` value, infer entitlement from a job title, or treat the presence of a navigation link as authorization.

| Actor / capability group | Permitted projection and actions | Explicitly denied |
|---|---|---|
| Requester / beneficiary | Submit own request to the church derived from their authenticated active profile; view safe receipt/status; provide requested information; withdraw an eligible open request; acknowledge delivery | Other cases, staff notes, assessor reasoning, approver commentary, internal routing, finance evidence for another person |
| Intake coordinator | View minimum queue metadata; perform triage; request more information using approved neutral messages; assign eligible workers | Full private narrative by default; assessment notes; approve own/created cases; payment execution |
| Assigned assessor / case worker | View the exact currently assigned case and only private details needed for assessment; record structured checklist, recommendation and reason code | Unassigned cases, other churches, finance execution, approval of own assessment, continued access after reassignment/revocation |
| Welfare coordinator | Manage eligibility of worker roster and assignments; view queue metadata and workflow state; reassign with reason and audit | Unrestricted case narratives; financial approval; direct Accounting writes |
| Welfare approver | Review the minimum decision packet: category, policy result, requested/proposed support, relevant funding reference and redacted/limited evidence | Unnecessary narrative, sensitive supporting documents, own request, own-created case, own assessment/recommendation, own disbursement preparation or submission |
| Disbursement preparer | Prepare the approved delivery instruction and attach the required financial evidence reference | Approval of the same instruction, changing approved amount/fund/payee without a new approval |
| Delivery operator | Record the actual manual delivery outcome, reference and evidence; record beneficiary acknowledgement/exception | Re-authorize the amount, edit the approval decision, create or post a journal |
| Accounting roles | Use existing Accounting permissions and screens for the minimum financial fields, approved funding reference, evidence and transaction status; perform the Accounting workflow explicitly granted to their existing role | Welfare narrative, private assessment notes, sensitive attachments, automatic case access by virtue of Finance role |
| Auditor / authorized reviewer | Read permitted immutable case or financial audit metadata under an approved, scoped capability | Editing historical decisions or reading private narrative by default |
| Church Admin | Manage church configuration and approved coordinator appointments only where a separate explicit capability allows | Blanket access to every case narrative or approval because they administer the church |
| Platform Super Admin | Existing platform administration only | Routine welfare case content, attachment access or approval bypass |
| Unassigned, inactive, blocked, revoked or other-church user | No access | All case, assessment, assignment, approval and disbursement data |

### 2.1 Proposed capability catalogue

Use a minimal, independently reviewed church-scoped capability set. The following keys are illustrative only and must not be seeded until reconciled with the actual permission catalogue and role-assignment UI:

- `benevolence.policy.manage` — configure intake, approved categories and coordinator eligibility.
- `benevolence.queue.read` — read queue metadata only.
- `benevolence.case.intake` — submit a request for the authenticated requester.
- `benevolence.case.assigned.read` — read a currently assigned case and permitted private details.
- `benevolence.case.assign` — assign/reassign workers with a reason.
- `benevolence.assessment.record` — record structured assessment on an active assignment.
- `benevolence.assessment.submit` — submit an assessment/recommendation for decision.
- `benevolence.decision.review` — make an independent welfare decision.
- `benevolence.disbursement.prepare` — prepare a delivery instruction against an approved decision.
- `benevolence.disbursement.record` — record a verified delivery result and evidence.
- `benevolence.audit.read` — read the audit projection permitted by policy.
- `benevolence.report.read` — read aggregate/minimized reporting, not case narratives.

These are not substitutes for Accounting permissions. A person may have `accounting.journals.create` without any right to read welfare cases, and a welfare assessor may have no Accounting permission at all. Keep the two authorization domains separate.

## 3. Logical data contract

The current source inventory does not authorize physical table names. The initial schema review should preserve these separate responsibilities, even if the final names or columns differ:

| Logical record | Minimum contents | Confidentiality |
|---|---|---|
| Case index | Opaque case ID/reference, church ID, requester/beneficiary reference, approved category, current state, timestamps | Restricted queue projection |
| Private case detail | Minimum explanation and necessary contact preference; no general-purpose notes | Highly restricted; assignment-scoped |
| Consent snapshot | Notice ID/version, exact notice text or immutable version reference, purpose, acceptance actor and timestamp | Private; immutable |
| Assessment | Structured criteria, outcome, limited recommendation, assessor and timestamps | Assigned team only |
| Assignment history | Worker, assigner, reason code, effective interval, revocation actor/time | Restricted |
| Decision history | Decision, approved support ceiling/type, reviewer, decision time and reason code | Restricted; append-only |
| Funding reservation reference | Church, Accounting fund/budget reference, amount/currency and reservation state | Finance projection; no second ledger |
| Disbursement instruction | Approved decision reference, delivery type, payee token/reference, amount/currency or in-kind item quantities, preparer and idempotency key | Restricted financial projection |
| Disbursement event | Manual/provider reference, status change, evidence reference, actor, time, failure/reversal reason code | Restricted financial audit |
| Beneficiary acknowledgement | Acknowledgement state, timestamp or documented exception | Requester/assigned team as policy allows |
| Audit event | Actor, action, object ID, church scope, timestamp, correlation/idempotency reference and safe reason code | Append-only; no narrative copy |

### 3.1 Identity and beneficiary minimization

- Derive member requester identity and church scope from the authenticated, active, unblocked profile on the server. Reject or ignore browser-supplied requester and church identifiers.
- A non-member beneficiary must not be silently added to `profiles` or issued an Auth account. Define a minimal separate beneficiary reference before allowing assisted intake; avoid duplicating national IDs, full identity documents or unnecessary contact details.
- Do not collect health diagnoses, medical records, children's details, banking credentials, mobile-money PINs, passwords or OTPs in the first release.
- Store only the evidence required to demonstrate the assistance decision and delivery. Prefer structured categories and reason codes to unrestricted narrative.

### 3.2 Private attachment boundary

Use a dedicated private welfare bucket/path after a separate storage-policy review. It must not reuse the general `documents` bucket or event-photo bucket. Every upload/download must re-authorize church, case, current assignment, role and sensitivity on the server. Short-lived signed links are issued only after authorization. Test guessed paths, changed object IDs, expired links, revoked assignment, reassignment, cross-church access and unauthorized file types/sizes. No public URLs or attachment contents in notifications, Realtime payloads, analytics or audit text.

## 4. Workflow state machines

The server owns every transition. Browser updates of `status`, `church_id`, `approved_by`, `amount`, `fund_id` or `disbursement_status` must never be accepted as authority.

### 4.1 Case lifecycle

Proposed states:

`submitted → triage → assessment → awaiting_decision → approved | declined | more_information`

Then:

- `more_information → submitted` only after the requester supplies the requested information and the server records the resubmission.
- `approved → fulfilment` only after a distinct approved delivery instruction exists.
- `fulfilment → closed` only after all instructions are in terminal states and acknowledgement or a documented exception is recorded.
- `submitted | triage | assessment | awaiting_decision → withdrawn` only where policy permits and no irreversible delivery has occurred.
- A declined/withdrawn case cannot be silently reopened; any reconsideration creates a new linked review event or a new case according to approved policy.

Every transition records prior state, next state, authenticated actor, server timestamp, reason code and correlation ID. No delete/reinsert lifecycle shortcut.

### 4.2 Disbursement lifecycle

Keep approval and delivery separate. A proposed manual/in-kind lifecycle is:

`draft → awaiting_approval → approved → ready_for_delivery → submitted_or_issued → pending | completed | failed | reversed`

Rules:

- Any amount, currency, beneficiary/payee, fund or delivery-type change after approval invalidates the old approval and returns the instruction to review.
- A Pending bank/mobile-money/provider result is not a completed delivery and must never close the case.
- Repeated submit/retry requests reuse the same idempotency key and cannot create a second instruction or duplicate payout.
- A verified failure is not a reversal; a reversal references the original completed event and records a compensating event without deleting history.
- For in-kind support, record the item/quantity, issue date, responsible operator and beneficiary acknowledgement or exception. Do not mark goods delivered based only on approval.
- First release uses manual verified references only. Provider automation is a later separately approved tranche.

## 5. Maker-checker and approval policy

Minimum independent actor checks, enforced in transactional server/database logic:

1. A beneficiary/requester cannot approve their own request.
2. The original case creator/intake actor cannot approve the resulting assistance decision.
3. The assessor/recommender cannot approve their own recommendation.
4. The disbursement preparer cannot approve that instruction.
5. The approver cannot be the actor who executes or records the delivery where the approved policy requires independent delivery verification.
6. No approval is valid for a changed amount, currency, payee, fund, delivery type or evidence set; the changed instruction requires a fresh decision.
7. Concurrent decisions use row locking or an equivalent conditional transition so only one valid decision is committed.
8. Every denial, return, rejection and approval records a bounded reason/reason code; no silent overwrite of a previous decision.

Do not invent financial thresholds in code. The product/church policy must decide single vs dual approval, amount bands, emergency handling, conflicts of interest, substitute approvers and what happens when a church has too few eligible people. A one-person exception must not be labelled independent maker-checker. Until a policy is approved, fail closed rather than auto-approving.

## 6. Accounting integration contract

Accounting remains the system of record for funds, budgets, journals, posting, reconciliation and reversals. Benevolence is the operational source of the request and delivery evidence, not a second ledger.

### 6.1 Existing Staging facts that constrain the integration

The read-only Staging inventory recorded on 18 December 2026 found:

- RLS-enabled Accounting tables for funds, budgets, budget lines, allocations, approvals, journals, journal lines and source events.
- Church-scoped read permissions such as `accounting.funds.read`, `accounting.budgets.read` and `accounting.journals.read`; authenticated users do not have direct INSERT/UPDATE/DELETE on the inspected Accounting tables.
- Existing permissioned RPCs for budget creation/submission/approval and journal creation/approval/posting.
- `accounting_create_journal` creates a **manual draft journal**; approval and posting remain separate transitions.
- `accounting_source_events.source_type` is constrained to `pesapal_transaction`; its event types and source reference are payment/ticket-specific. It references `public.transactions`.
- The current journal/source-event shapes do not establish an approved welfare source identity or welfare posting path.

Consequently, do not insert welfare activity into `accounting_source_events`, fabricate a `transactions` row, label a welfare item as Pesapal, directly alter a journal, or call the existing manual-journal function as if it were a complete welfare integration.

### 6.2 Required Accounting-owned boundary

Before W5 implementation, perform a fresh source/migration inventory and agree a contract with the Accounting owner. The resulting Accounting-owned server operation must:

- Accept an opaque welfare disbursement reference and idempotency key, not trust client-supplied church/amount/fund/approval claims.
- Resolve and revalidate the source case, approved decision, disbursement instruction, actual delivery evidence and church scope on the server.
- Reject unapproved, changed, pending, failed, duplicated, reversed or cross-church instructions.
- Recheck the authenticated actor's relevant Accounting permissions and maker-checker restrictions.
- Use approved church account mappings, fiscal period, fund/budget controls and currency/precision. Do not infer an expense account or budget mapping from the welfare category.
- Create an Accounting-owned source/integration reference with a uniqueness constraint; it is a source bridge, not a cashbook or balance ledger.
- Create only the permitted Accounting draft/approval work item. Journal approval and posting remain separate Accounting actions and use the existing maker-checker rules.
- Record a stable link back to the welfare source and the Accounting outcome without copying private case narrative into the ledger.
- Handle corrections/reversals through Accounting-owned compensating events; never rewrite a posted journal or erase the originating welfare delivery evidence.

The concrete physical design (new Accounting source type vs a narrow Accounting-owned bridge and RPC) is deliberately left open until the current multicurrency/accounting branch and live Staging provenance are reconciled. No existing Accounting source table is assumed to support welfare.

## 7. Consent, retention and operational readiness

Before intake is enabled, the church must approve the notice wording, purpose, recipients, minimum fields, response expectations, correction/withdrawal route, retention class and escalation contact. Store the exact accepted version per case; later policy changes do not rewrite earlier consent.

Define independent retention classes for private case details, private files, assignment/assessment material, approval/disbursement evidence and minimum financial audit references. Financial retention does not justify retaining the full welfare narrative. Deletion/anonymization must preserve only the minimum audit and Accounting evidence required by the approved schedule.

Intake defaults **off**. It may become active only after:

- Approved consent and retention configuration exists.
- At least one eligible coordinator/assessor route is valid.
- A separate trusted retention worker/scheduler is configured and its successful heartbeat is fresh.
- Upload/download policies and revocation behavior are verified.
- All required RLS, RPC, cross-church and runtime tests pass.
- Privacy Notice, Terms and church-facing explanation have been reviewed and accepted.
- Exact-head Preview browser acceptance is complete.

If the retention worker stops, required policy is missing, or authorization data cannot be verified, new sensitive intake must fail closed. Do not copy Pastoral Care's policy values or scheduler configuration without a welfare-specific review.

## 8. Acceptance test contract

Use disposable PostgreSQL 17 fixtures and synthetic identities; do not use real church members, donor records or production financial data.

| Area | Required cases |
|---|---|
| Identity/scope | Unauthenticated, inactive, blocked, deleted, foreign-church requester; browser attempts to forge church/requester ID; reject branch ID |
| Requester privacy | Own safe status only; no other case; no notes, decisions or private attachments; withdrawal eligibility |
| Assignment | Assigned assessor sees only active assignments; same-church unassigned worker denied; other church denied; revocation/reassignment removes access immediately |
| Coordinator | Queue projection has no narrative; assignment changes require capability and reason; Church Admin does not receive blanket narrative access |
| Finance projection | Finance roles see only approved amount, currency, permitted beneficiary/payee reference, fund/budget reference, evidence reference and status; no narrative, assessment notes or private file metadata |
| Maker-checker | Requester, creator, assessor, recommendation author and preparer cannot approve; concurrent approvals produce exactly one state transition; changed terms invalidate approval |
| Disbursement | Duplicate submit, retry, provider Pending, confirmed completion, failure, reversal, evidence mismatch and beneficiary-acknowledgement exception |
| Storage | Cross-church, guessed path, wrong case, expired link, revoked assignment, altered object ID and prohibited file type denied |
| Accounting | No direct table writes; duplicate idempotency key returns same source result; no Pesapal impersonation; only draft created; separate Accounting approval/post; reversal is traceable |
| Audit/retention | Append-only decision and access trail; no narrative in logs; consent snapshot; withdrawal; expiry; scheduler outage blocks intake; successful purge and recovery |
| Administrative boundary | Platform Super Admin and generic Church Admin get no case-PII bypass; role changes and church membership loss revoke access |

Add explicit assertions that no welfare content appears in public church views, member search, generic notifications, chat, Realtime, analytics, ordinary exports or BelieversMeet AI help content.

## 9. Delivery tranches and gates

| Tranche | Deliverable | Exit gate |
|---|---|---|
| W0 | This blueprint and source/permission verification | Product policy decisions and verified source dependencies |
| W1 | Private schema, RLS, consent snapshot, narrow RPCs, audit and isolated PostgreSQL 17 fixture | Direct table access denied; all role/cross-church/assignment tests pass; intake remains disabled |
| W2 | Member intake, safe receipt, triage, assignment and assessment | Privacy review, consent and retention tests, browser role acceptance |
| W3 | Funding reference, approval request and independent maker-checker | Concurrent approval and Accounting budget-control tests |
| W4 | Manual/in-kind disbursement register and evidence | Idempotency, pending/failure/reversal, proof-of-delivery and access tests |
| W5 | Accounting-owned source bridge and ledger workflow | Ledger parity, draft/approval/post boundaries and no sensitive narrative leakage |
| W6 | Optional provider automation | Separate provider sandbox, secret, webhook, cost, reconciliation and rollout approval |

No tranche automatically authorizes the next. In particular, a passing W1 fixture is not permission to apply a migration to shared Staging.

## 10. Decisions required before code-bearing W1

The following are explicit product/policy decisions, not values for the developer to guess:

1. **Eligibility:** members only for initial intake, or member plus an assisted non-member beneficiary reference? Recommended engineering default: member-only intake until the non-member identity/consent model is reviewed.
2. **Assistance categories:** approve a small structured list (for example food/basic needs, emergency practical support, education support, medical-cost assistance without collecting diagnoses, and transport). Exclude clinical narratives and children-specific case data from the first release.
3. **Approval thresholds:** single/dual approver bands, conflict rules, emergency route and the single-operator case.
4. **Funding policy:** whether each request must reserve an approved budget/fund amount before approval and which existing Accounting object provides that control.
5. **Delivery modes:** manual bank/mobile-money reference and in-kind items only for phase one; no automatic payout API.
6. **Retention and consent:** locally reviewed notice, separate retention classes, withdrawal rules and records that must remain for accounting/legal audit.
7. **Operational ownership:** who acts as Welfare Coordinator and who can be assigned as assessor; do not grant access to Pastor, Deacon, Volunteer or Church Admin by default.
8. **Evidence and acknowledgement:** minimum receipt/evidence standard and acceptable exception when the beneficiary cannot acknowledge delivery.

Until these decisions are approved, W1 may implement only schema/runtime tests in an isolated disposable database; it must not enable intake or collect data.

## 11. Source references

- `docs/BENEVOLENCE_AND_BELIEVERSMEET_AI_ARCHITECTURE.md` — architecture contract and read-only Staging source inventory, 18 December 2026.
- `docs/BENEVOLENCE_W2_POLICY_PROPOSAL.md` — proposed operating-policy defaults for W2; product-owner and church/controller approval is still required.
- PR #48, `docs/P2_PASTORAL_CARE_FAMILY_SAFEGUARDING_DESIGN.md` — Pastoral Care candidate boundary and separate P2C welfare/Accounting requirements. It remains separate and unmerged.
- PR #36, `docs/accounting-permissions-acceptance-audit-20261214.md` — six-role Accounting model, maker-checker and journal/budget/reconciliation controls.
- PR #58 — product roadmap, How It Works and Terms of Use updates; documentation-only Draft.

**Guiding rule:** welfare decisions protect dignity; delivery evidence proves what happened; Accounting owns the ledger; no role or AI assistant gets more sensitive access than its task requires.
