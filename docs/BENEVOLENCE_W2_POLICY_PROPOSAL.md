# Benevolence W2 — Operating Policy Proposal

**Date:** 18 December 2026  
**Status:** Product-owner-approved initial product defaults (18 December 2026). This approval does not constitute a church controller's adoption, local legal advice, an approved member notice, a retention schedule, or permission to enable live intake.  
**Dependencies:** W0 architecture and implementation blueprint; W1 private-schema candidate and PostgreSQL 17 tests.

## 1. Recommended first-release policy

The first release should remain deliberately narrow: one approved church, church-scoped access, adult authenticated members applying for themselves, and practical assistance only. Do not build a general-purpose social services case-management system in the first release.

| Decision | Recommended first-release default | Reason / gate |
|---|---|---|
| Eligibility | Active, unblocked, authenticated member of the same approved church; self-request only | Avoid unverified third-party identity and consent. Assisted/non-member and child/guardian routes need separate design and review. |
| Church scope | One approved church; no branch identifier | No branch model was found in the 18 Dec 2026 Staging inventory. |
| Intake channels | Authenticated member-facing self-service form only | No anonymous public form, staff-assisted intake, staff-created case or request on another person's behalf in W2. |
| Case categories | Fixed list in section 2; no unrestricted category | Minimize data and produce consistent reporting. |
| Attachments | Off in the first intake release | Avoid collecting identity, medical, child or financial documents before dedicated private Storage and retention are reviewed. |
| Private narrative | Optional, short, purpose-limited summary with a warning not to enter diagnoses, passwords, PINs, OTPs, child details or unrelated private records | Structured fields first; the existing W1 5,000-character ceiling is a test-candidate constraint, not an approved product field limit. |
| Staff roles | Church Admin appoints church-scoped Coordinator and Assessor capabilities through an audited server-side workflow | No `profiles.role` changes and no reuse of Finance roles. Church Admin manages appointments but does not receive case narrative access merely by being Church Admin. |
| W2 decision boundary | Assigned Assessor records a structured, non-binding recommendation only | W2 does not approve, decline or promise assistance. Any later welfare decision belongs to a separate independently authorized Welfare Approver workflow. |
| Later financial control | A separate Accounting financial authorization for any future monetary assistance instruction | This is a later tranche, not W2. Financial reviewers must see a minimized finance projection only, never case narratives or assessment notes. |
| Later funding | Any future approved fund and budget mapping must be validated by an Accounting-owned server operation | This is outside W2. No second ledger, guessed account mapping or direct client writes. Do not claim a budget reservation until an atomic Accounting reservation contract exists. |
| Delivery | Manual, verifiable delivery only; no automated provider payout | Bank/mobile-money/cash references or in-kind issue evidence are recorded only after an approved instruction exists. No PINs, OTPs or payment secrets. |
| AI | No Benevolence data in BelieversMeet AI, model prompts, retrieval, help catalogue, analytics or generic logs | Product-help AI remains isolated from welfare and Pastoral Care records. |
| Launch | Intake disabled until privacy, retention, roles, financial controls, storage policy and browser acceptance are approved | A passing W1 test is not a launch approval. |

## 2. Fixed assistance categories

Recommended first-release categories:

1. **Food and basic household needs** — essential food or household necessities.
2. **Emergency practical support** — time-sensitive, non-clinical practical needs such as essential household repairs or temporary transport.
3. **Education-related costs** — fees, required learning materials or transport, without collecting student names, school records or children's case narratives.
4. **Medical-cost assistance** — a contribution toward a stated cost only; do not collect diagnosis, medical history, clinical notes, prescription details or medical files in W2.
5. **Transport assistance** — essential travel connected to an approved practical need.
6. **Bereavement and funeral practical costs** — limited practical support, without collecting unnecessary family details or certificates in the first release.

Do not include counselling, safeguarding disclosures, clinical case management, child-specific assistance, emergency-service dispatch, loans, recurring benefits administration, unrestricted grants or a free-text “other” category in the first release. A request outside the list should be referred through the church's existing confidential offline process until a separately reviewed category is added.

## 3. Roles and separation of duties

These are capability definitions for the planned complete workflow, not existing roles or live grants. W2 implements only Coordinator and Assessor appointments plus Church Admin appointment management. Welfare approval, financial approval, preparation, delivery and audit powers remain later work.

| Role | What it may do | What it must not do |
|---|---|---|
| Benevolence Coordinator | Maintain the eligible worker roster, view minimal queue metadata, route and reassign cases with a reason | Read every narrative by default, approve own cases, prepare or deliver money |
| Intake Officer (optional) | Verify that required intake fields and consent are present; send neutral requests for missing information | Assess, approve, or access unassigned cases |
| Assigned Assessor | Read only the active assigned case details; record a structured assessment and recommendation | Approve own recommendation, prepare or deliver the disbursement |
| Welfare Approver | Independently approve, decline or return the minimum decision packet | Approve own request, own case creation or own assessment; prepare or deliver the same instruction |
| Financial Approver | Use existing Accounting authorization to approve monetary funding from a minimized finance projection | Read welfare narrative, assessment notes, private attachments or unrelated case details |
| Disbursement Preparer | Prepare a delivery instruction only after welfare and financial approvals are valid | Approve the instruction or change approved amount, currency, payee or fund without a fresh approval |
| Delivery Recorder | Record verified cash/bank/mobile-money reference or in-kind issue evidence and acknowledgement/exception | Alter the decision or approved instruction |
| Auditor | Read the minimum case metadata and immutable audit trail explicitly authorized for review | Edit prior decisions or obtain narrative access merely because they are an auditor |
| Church Admin | Appoint/revoke Benevolence capabilities and manage church-level configuration through a separate audited permission | Automatically read case narratives or make welfare/financial decisions |
| Platform Super Admin | Perform existing platform administration | Routine access to welfare case details, evidence or approvals |

A user may hold more than one capability for legitimate operational reasons, but the transaction-level conflict checks must prevent incompatible actions on the same case. A requester's own case, a case created by the actor, or a case where the actor declares a conflict must be reassigned. Role labels, navigation visibility and browser-supplied claims are never authorization.

## 4. Approval and conflict policy

Recommended initial pilot:

- **Later welfare gate (not W2):** an assigned assessor submits a recommendation; a different authorized Welfare Approver makes the welfare decision.
- **Later financial gate (not W2):** every monetary assistance instruction receives separate Accounting authorization using the existing church financial control model. The Accounting reviewer sees amount, currency, fund/budget reference, permitted payee reference, evidence reference and status only.
- **Later in-kind gate (not W2):** any future welfare approval is followed by an independent stock/custodian release and recorded proof of issue.
- **Later delivery gate (not W2):** the preparer and delivery recorder are separate people. The welfare or financial approver does not record completion of the same instruction.
- **Changes:** any change to amount, currency, beneficiary/payee, funding source or delivery method invalidates the prior approval and requires a new approval.
- **No one-person exception:** if a church cannot appoint independent eligible people, the digital approval workflow remains unavailable for that church. Do not describe a one-person process as maker-checker.
- **Urgency:** an urgent flag may change queue priority, but never bypass consent, authorization, funding verification or independent approval. Emergencies requiring immediate professional or public services are outside this workflow.

Do not hard-code monetary thresholds yet. The existing Accounting approval-rule source and the church's authority policy must be reconciled before any amount band is introduced. For the initial pilot, the separate financial approval applies to every monetary assistance instruction, not only those above a guessed threshold.

## 5. Funding and Accounting policy

Accounting remains the system of record for funds, budgets, actuals, journals, posting, reconciliation and reversals.

Before a monetary instruction can move to preparation:

1. The church must have an active approved fund and an explicit welfare expense/account mapping.
2. The proposed amount and currency must be checked by an Accounting-owned server operation against the relevant budget and approval controls.
3. The operation must reject closed/locked periods, inactive funds, insufficient budget authority, cross-church references and an unapproved or changed welfare decision.
4. A source reference and idempotency key must prevent duplicate accounting work.
5. Journal creation, approval, posting and reversal stay inside the Accounting-owned workflow.

The current Staging source contract inspected for W0 constrains `accounting_source_events.source_type` to `pesapal_transaction` and ties it to payment/ticket flows. Do not reuse it, invent a `transactions` row, or call the manual journal RPC as a welfare integration. The current evidence does not establish an atomic budget-reservation RPC for Benevolence. Until that exact source contract is found or implemented and tested, W3 funding approval is blocked rather than simulated.

## 6. Delivery policy

For the initial pilot, use manual verified delivery only:

- Bank transfer, mobile-money transfer or cash handled by an authorized church representative, recorded with a limited transaction/reference identifier and delivery result.
- In-kind goods, recorded with item/quantity, custodian, issue time and beneficiary acknowledgement or exception.
- A provider response of Pending is not proof of delivery. The case stays open until the result is verified.
- Retries use the same idempotency identity and must not create a second instruction or duplicate delivery.
- A reversal/correction is a new traceable event; never delete or rewrite completed delivery evidence.
- Do not collect mobile-money PINs, OTPs, bank login credentials, card security codes or payment-provider secrets in any Benevolence form.

Any automatic payout integration is a separate later tranche with provider, webhook, security, reconciliation, secret-management and rollout approval.

## 7. Consent, notice and privacy policy

Before intake is enabled, the member must receive a feature-specific explanation covering:

- the church responsible for considering the request and the role of BelieversMeet as the service provider;
- the exact purpose and limited categories of information collected;
- which assigned welfare roles can see case details and what the Financial Approver sees instead;
- whether a field or supporting proof is required or optional and what happens if it is not supplied;
- the route to request access, correction, withdrawal or a review of an access decision;
- the applicable retention classes, key contact and complaint route;
- the fact that the data is not used for BelieversMeet AI, general AI training or unrelated church analytics.

Store the exact notice/version and affirmative acceptance with the request. Do not treat general Terms acceptance, account creation, church membership or a generic checkbox as consent to a welfare case. A withdrawal request must be handled according to the applicable lawful basis and any necessary financial/audit recordkeeping; withdrawal must not silently erase lawful immutable evidence.

The Privacy Notice must describe the feature and information categories before real collection. The Terms must explain that the church makes the assistance decision and that platform tools do not promise funding or assistance. Both require qualified local legal review and church-controller responsibility review before launch.

## 8. Retention recommendation

Do **not** copy Pastoral Care retention values or invent a single number of days for all welfare records. Recommend separate retention classes for:

- private request explanation and assessment notes;
- consent snapshots and assignment/access history;
- approval decision metadata;
- delivery proof and minimized financial references;
- Accounting records, which remain subject to the Accounting controller's applicable recordkeeping schedule.

Each church must provide an approved schedule and lawful purpose for each class, and the platform must enforce the approved schedule. Until that schedule, notice and a tested trusted purge process exist, intake remains disabled. When the private case-purpose expires, delete or de-identify narrative and attachments independently from the minimum financial/audit reference that must lawfully remain. Retention-worker failure or stale heartbeat must fail closed for new intake.

## 9. W2 implementation boundary and acceptance gates

Once the product owner approves this proposal and the church-facing notice/policy is reviewed, W2 may implement:

1. Member-only, authenticated intake for the member's own approved church, with fixed categories and no attachment upload.
2. A safe member receipt/status view that reveals no internal notes, assignee identity or approval commentary.
3. A coordinator queue with minimum metadata only.
4. Assignment and reassignment with immediate access revocation and reason-coded audit.
5. An assigned assessor workspace with structured assessment fields and restricted private detail.
6. Consent-version capture and safe, neutral request-for-information messages.

W2 must **not** implement approval, financial reservation, payout, journal posting, file uploads, AI lookup or live intake activation. Those remain later tranches and separate approvals.

Required W2 tests include requester-only receipt, forged church/requester identifiers, inactive/blocked membership, cross-church access, coordinator narrative denial, unassigned assessor denial, assignment revocation, account/role loss, consent version mismatch, injection/XSS-safe rendering, no private content in notifications/Realtime/logs/exports/AI, and retention scheduler fail-closed behavior.

## 10. Product-owner decisions still required

This is the proposed default set for review. The product owner has adopted the W2 defaults above. The following implementation and governance gates still require confirmation by each participating church/controller and qualified local review where applicable:

1. Each church must designate the Church Admin(s) authorized to appoint and revoke its Coordinator and Assessor capabilities.
2. Each church/controller must approve the feature-specific member notice, lawful purpose, access/contact route and responsibility allocation after qualified local legal review.
3. Each church/controller must adopt a retention schedule for each data class; no universal retention period is assumed.
4. Before any later approval/disbursement tranche, each church must confirm independent staffing for Welfare Approver, Financial Approver, preparer and delivery recorder roles.
5. Any later manual delivery proof and authority policy must be approved before that later tranche is designed for rollout.

The product-owner decision is recorded, but these church/controller and legal/operational gates remain outstanding. No live W2 intake or shared Staging migration is authorized by this document.
