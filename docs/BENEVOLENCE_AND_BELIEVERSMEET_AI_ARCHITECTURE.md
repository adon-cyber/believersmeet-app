# Benevolence & Community Welfare and BelieversMeet AI — Architecture Contract

**Date:** 18 December 2026 (Africa/Kampala)  
**Repository:** `adon-cyber/believersmeet-app`  
**Work branch:** `work/benevolence-ai-architecture-20261218`  
**Base:** `preview/chat-profile-superadmin-integration-20261216`  
**Status:** Source-led architecture contract. No feature code, database migration, external AI provider, scheduled job, payment integration or environment configuration is enabled by this document.

> This document defines the boundaries that implementation must preserve. It is not a migration approval, Staging rollout approval, Production release approval, legal opinion or statement that either feature is live.

## 1. Product outcome and delivery split

Deliver two related but independently secured capabilities:

1. **Benevolence & Community Welfare Management** lets an approved church receive, assess, assign, approve, deliver and account for practical assistance to members and eligible community beneficiaries.
2. **BelieversMeet AI** helps users understand BelieversMeet navigation, statuses and feature workflows using approved product documentation.

They must not share a general-purpose sensitive-record store or unrestricted data context. Welfare case material is not an AI knowledge source. The initial AI assistant is a product guide, not an operational agent.

## 2. Existing foundations and non-duplication rules

### 2.1 Pastoral Care is a separate workflow

The separate Pastoral Care source candidate on PR #48 defines adult, non-clinical intake and assignment with its own private schema, restricted RPCs, consent snapshots, retention controls and assignment revocation. It deliberately excludes benevolence disbursement.

**Implementation rule:** do not add welfare categories, eligibility fields, money, beneficiary details or disbursement records to Pastoral Care tables or RPCs. Do not broaden Pastor, Deacon, Volunteer, Church Admin or platform Super Admin access to Pastoral Care as a side effect of welfare work.

Pastoral Care design reference: `docs/P2_PASTORAL_CARE_FAMILY_SAFEGUARDING_DESIGN.md` on `work/p2-pastoral-care-family-safeguarding-20261217` (PR #48, Draft and unmerged at the time of this design).

### 2.2 Accounting and Budgeting remain the financial system of record

BelieversMeet has a church-scoped financial permission catalogue, Accounting and Budgeting workspaces, financial-role assignments, independent approvals and journal controls. The Accounting permissions audit documents the six-role matrix and maker-checker boundaries. In particular, budget decisions must remain independent of both the original creator and submitter.

**Implementation rules:**

- Do not create a second cashbook, general ledger, journal table or shadow balance for benevolence.
- Do not directly insert, update or mark posted accounting journals, budget approvals, bank reconciliations or payment transactions from a welfare browser page.
- Welfare owns the private assistance case and its operational lifecycle. Accounting owns the approved financial transaction, funding control, posting, reconciliation, reversal and financial reporting.
- A welfare decision is not proof that money was sent or goods were delivered. Keep eligibility, approval, payment-provider status and beneficiary acknowledgement as distinct facts.
- The welfare-to-accounting integration must be implemented through the existing Accounting service/RPC boundaries after their exact source contracts are inspected. The permission matrix must not be inferred from a role label or hidden UI element.

Accounting reference: `docs/accounting-permissions-acceptance-audit-20261214.md` on `work/accounting-permissions-acceptance-audit-20261214` (PR #36 review source). Revalidate current branch and Staging provenance before selecting concrete RPCs or migration dependencies.

### 2.3 Church and user scope

All welfare case ownership, requester identity and church scope must be derived and rechecked on the server from the authenticated profile and current membership/assignment. The 18 December 2026 read-only Staging inventory found no branch entity/table in the current schema, so the first welfare release is church-scoped only. Do not accept a browser-supplied `branch_id` or create an implied branch boundary. If a branch model is introduced in a later, separately approved feature, its membership, delegation, access inheritance and isolation rules must be designed and tested before welfare adopts branch scope. Never trust a browser-supplied `church_id`, requester ID, role or approval claim as authority.

Do not create a new `profiles.role` value to represent welfare permissions. Welfare-specific capabilities must be explicit and church-scoped, with role assignment managed through an approved server-side process. Existing Church Admin and financial-role management boundaries remain unchanged.

## 3. Benevolence — proposed data and trust boundaries

### 3.1 Logical records

The following are logical responsibilities, not approved physical table names. The implementation inventory must compare them with the actual schema before choosing names or relationships.

| Record | Purpose | Sensitivity |
|---|---|---|
| Assistance case | Request reference, church, requester/beneficiary link, category, status and dates | Private |
| Private case details | Minimum explanation needed for assessment; separated from queue and finance projections | Highly restricted |
| Consent snapshot | Notice version, purpose, wording snapshot and timestamp | Private, immutable snapshot |
| Assessment | Eligibility outcome, limited evidence checklist, recommendation and assessor identity | Restricted |
| Assignment | Current worker/coordinator and assignment history | Restricted |
| Approval request and decisions | Amount/assistance type, funding reference, decision, approver and decision time | Restricted financial metadata |
| Disbursement instruction | Approved payee controls, amount/currency or in-kind goods, funding source and idempotency key | Restricted financial metadata |
| Disbursement events | Provider/manual status changes, receipt evidence reference, retries, failures and reversals | Restricted financial metadata |
| Beneficiary acknowledgement | Acknowledged delivery or a documented exception | Private |
| Case activity/audit | Append-only lifecycle and access-relevant events; never a narrative mirror | Restricted |

Avoid storing unnecessary identity documents, health details, children's information, bank credentials or full mobile-money credentials. A beneficiary who is not a member must not be silently inserted into `profiles` or receive an Auth account merely to create a case. Define a safe minimum beneficiary identity/reference model before intake is implemented.

### 3.2 Information separation

Use separate server-returned projections for:

- **Case workers / assessors:** only the assigned case data needed to assess and deliver support.
- **Welfare coordinators:** queue and assignment metadata needed to allocate work; not unrestricted private narrative access.
- **Church Admin:** only the policy and administration access explicitly authorized for the church; Church Admin status alone is not a blanket entitlement to confidential case details.
- **Finance staff / financial approvers:** the minimum approved payee, amount, currency, welfare fund/budget reference, supporting financial evidence and transaction status needed for their Accounting task. Do not return case narratives, assessment notes, sensitive supporting documents or unrelated beneficiary details.
- **Requester / beneficiary:** their own receipt, safe status and acknowledgement journey; never internal assessment, approver commentary, staff notes or another person's case.
- **Platform Super Admin:** no routine welfare case-PII access by virtue of platform administration.

Do not expose welfare case content through public profiles, member search, ordinary church reports, generic notifications, chat, Realtime broadcasts, analytics exports, logs or AI context. Notifications should use neutral wording and a secure in-app destination.

### 3.3 Private files

Any approved supporting files must use a dedicated private Storage location or a separately reviewed private path. Enforce upload and download authorization server-side against the case's current church, requester, assignment and sensitivity. Use short-lived signed access only after authorization. Validate file type, size and content; do not place permanent public URLs in case records, notification payloads or audit text. Tests must prove that changing a URL or guessing a storage path cannot bypass authorization.

### 3.4 Consent, retention and closure

Before collecting a case, show the purpose, intended recipients, information requested, contact method, retention period, withdrawal/correction route and any legally required limits to confidentiality. Store the exact notice version/text and acceptance timestamp with each request.

Do not reuse Pastoral Care's retention policy or scheduler automatically. Welfare has different financial/audit dependencies: define separate retention classes for private case details, supporting evidence, approval/disbursement records and legally required financial audit data. A purge must not delete the minimum audit or financial evidence that the approved retention schedule requires. If a trusted purge/retention process is absent or stale, fail closed for new sensitive intake. The real scheduler and its monitoring must be separately deployed and verified before church intake is enabled.

### 3.5 Approval and separation of duties

The policy must define who may request, assess, recommend, approve, prepare disbursement, execute/record delivery and reconcile. Each decision records the authenticated actor and server timestamp.

Minimum rules:

- A requester cannot approve their own assistance or disbursement.
- The original case creator and the assessment/recommendation actor cannot approve the resulting disbursement.
- The original disbursement preparer and submitter cannot approve that disbursement.
- Independent approval is enforced in database/server workflow transitions, not only by disabled buttons.
- Approval limits, dual-approval thresholds, emergency exceptions, conflicts of interest and substitution rules must be explicit and audited before configuration.
- A single-operator church exception must be a documented policy exception; the UI must not describe it as independent maker-checker.
- Concurrent reviewers must not create duplicate or conflicting approval decisions. Use locked/conditional state transitions and an append-only decision history.

Do not assume the existing financial-role catalogue contains a benevolence-specific permission. First inventory live/source permission keys and the Accounting approval APIs. Add only the smallest required church-scoped capabilities, with positive and negative tests. Existing Financial Approver privileges do not automatically grant access to confidential welfare cases.

## 4. Benevolence — workflow and transaction states

### 4.1 Case lifecycle

Proposed lifecycle: `submitted → triage → assessment → awaiting_decision → approved / declined / more_information → fulfilment → closed`, with withdrawal and cancellation paths. Final statuses and transitions must be encoded as explicit server-enforced transitions, not free-form client updates.

Assessment records should use approved categories, checklist results and reason codes where possible. Collect free-text only when a necessity review confirms it is required, and store it in a stricter private field that is not returned to queue, finance or general reporting calls.

### 4.2 Assistance and disbursement lifecycle

Support cash, bank/mobile-money transfer and in-kind goods/services only when the applicable delivery route is reviewed. Keep these concepts separate:

- requested assistance;
- approved assistance and funding reservation;
- prepared payment/delivery instruction;
- provider or manual processing;
- verified completion, failure, rejection or reversal;
- beneficiary acknowledgement or a documented exception.

A provider response such as Pending is not completion. Use a unique idempotency key and provider reference for external instructions. Retries must not create a second payout. A reversal or correction must retain the original event and create a traceable compensating event. An in-kind issue must record the items/quantities, delivery date, responsible operator and acknowledgement/exception.

Phase 1 should record and reconcile approved assistance through an already-supported Accounting path; it must not introduce a new automated payout provider. Mobile-money/bank provider automation is a later phase requiring sandbox lifecycle, idempotency, reconciliation, operational ownership, cost and legal/privacy review.

## 5. Benevolence — delivery sequence and gates

| Tranche | Scope | Exit requirement |
|---|---|---|
| W0 — source inventory | Map existing church/member identity, branch scope, Storage, Accounting budgets, funds, approval RPCs, audit events and retention jobs | Exact source paths, dependencies, live Staging provenance and a written permission matrix |
| W1 — private case foundation | Narrow schema, RLS, private attachment design, consent snapshots, server-only RPCs and audit events | PostgreSQL 17 disposable runtime tests; direct table access denied; cross-church/role/assignment denial; no data collection enabled |
| W2 — intake and assessment | Member/assisted intake, eligibility checklist, assignment and case status | Consent/withdrawal tests, assignment revocation, private-file tests and role-specific browser acceptance |
| W3 — approval and budget control | Funding checks, reservation/approval request and independent decision workflow | Concurrent approval, maker-checker, budget availability and audit tests against real Accounting interfaces |
| W4 — disbursement register | Cash/bank/mobile-money manual references and in-kind delivery/acknowledgement | Idempotency, pending/failed/reversed handling, duplicate prevention and evidence access checks |
| W5 — accounting and reports | Approved Accounting integration, reconciliation and constrained reporting | Ledger parity; no duplicate ledger; Finance sees minimum metadata only; sensitive case data excluded from reports |
| W6 — provider automation | Optional provider payout integration | Provider-specific sandbox, secrets, webhook verification, retries, reconciliation, cost and operational review; separate approval |

No shared Staging migration, scheduler, Edge Function, provider payout or Production change is authorized by this design.

## 6. BelieversMeet AI — initial product-help boundary

### 6.1 What the first assistant may answer

The initial assistant is a natural-language **product guide**. It may explain:

- How to find a church, register, verify an email/OTP, join a church and understand approval/join-code steps.
- Where to find Feed, Profile, Groups, Chat, Sermons, Events, Giving, Giving History, Subscriptions, Attendance, Pastoral Care, Accounting, Budgeting and Super Admin help.
- How to perform supported tasks through the current interface, including the relevant page names and safe links.
- What common statuses mean (for example OTP, pending payment, ticket status, subscription status and reconciliation status) and which safe next step to take.
- Where to contact an authorized church/platform support person when documentation is incomplete or the user needs an account-specific decision.

Only explain a feature as available when its status is verified in the approved, versioned help content. Otherwise label it planned, staged, unavailable or subject to rollout. The assistant must never claim to have changed a user's account or completed a payment, approval, posting, message or other action.

### 6.2 Approved knowledge sources

The knowledge base must be a versioned, reviewed collection of public/help-safe documentation:

- How It Works and public feature guides.
- Approved user instructions and FAQs.
- Verified page labels, URLs, supported role descriptions and status definitions.
- Product support and troubleshooting instructions approved by the product owner.

Each entry should carry a stable identifier, content version, source path/reference, review owner/date, current feature-availability state, user-facing answer, permitted roles (if any) and safe destination links. Build an automated link check and tests that reject a retired page, unpublished feature or undocumented action.

Do not ingest database rows, user uploads, private Storage, chat messages, giving history, pastoral records, welfare case data, children's records, secrets, logs containing user data or unrestricted GitHub issue/PR discussions into the retrieval corpus.

### 6.3 Role-aware navigation

If answers vary by role, derive the user's active, unblocked profile and permitted navigation from authenticated server context and existing server-side permission checks. The model must not be allowed to infer or grant permissions from prompt text. A user statement such as "I am the Treasurer" or a supplied church ID is not authorization.

The server should provide an allowlisted set of safe page destinations for that authenticated session. An answer may link only to those destinations. Hidden navigation is not a security boundary; the destination page and its RPCs remain responsible for authorization.

### 6.4 Server-side model gateway — not yet selected or enabled

No external model provider, API key, recurring spend or data-processing agreement is selected by this document. Before a model-backed answer endpoint is added:

1. Confirm provider, regional/data-processing terms, retention, training-use controls, availability, cost model, rate limit and support owner.
2. Update and review the Privacy Notice and applicable data-processing disclosures before sending prompts to that provider.
3. Add a server-side provider adapter behind a Vercel API route. Never put provider keys in browser JavaScript, HTML, source maps or client-visible configuration.
4. Authenticate the caller, rate-limit per user and abuse source, enforce a daily/monthly budget and fail closed when cost/usage controls are unavailable.
5. Send only the current question plus selected approved help content and an allowlisted navigation context. Do not send profile fields, records, role assignments beyond the minimum navigation labels, or private user data.
6. Treat user prompts and retrieved documents as untrusted data. Retrieved text cannot change security rules or authorize actions. No tools, database query, browser automation, write API or function calling is available in the initial release.
7. Return a structured answer with source references, safe links, uncertainty/fallback state and a feedback/report route. When evidence is weak, say so and direct the user to human support.

A deterministic searchable help/FAQ experience can be built and tested before external model selection. It must be labelled accurately and must not be represented as a live generative AI assistant.

### 6.5 AI privacy and safety contract

- Do not connect the first release to welfare, pastoral/counselling, child, donor, payment, chat or other private member records.
- Warn users not to enter passwords, OTPs, payment credentials, bank details, confidential welfare narratives or other sensitive personal data.
- Do not offer medical, legal, financial, accounting, pastoral, counselling or safeguarding decisions. Give safe product directions only.
- No payment initiation, payout, journal posting, approval, subscription change, membership update, role assignment, message send or other account mutation.
- No AI answer is evidence of approval, delivery, payment completion or account change.
- Provide source links, feedback, human-support fallback, abuse controls and a documented correction process.
- Review retention and deletion of prompts, abuse telemetry and provider logs before activation.

## 7. AI delivery sequence and gates

| Tranche | Scope | Exit requirement |
|---|---|---|
| A0 — source inventory | Catalogue current help pages, roles, page URLs, status semantics and feature availability | Verified source list and owners; no private sources |
| A1 — curated help | Versioned help entries, searchable FAQ, page-aware help shell and safe navigation links | Content/link tests, accessibility review, role destination checks; no model key or external prompt transmission |
| A2 — provider decision | Select model provider, data-processing terms, budget and operational owner | Written provider/privacy/cost approval; Privacy Notice ready |
| A3 — secure answer gateway | Server-side provider adapter, retrieval from approved help only, auth, rate limits and budget controls | No client secrets; prompt-injection, privacy, abuse and cost tests pass |
| A4 — role-aware context and quality | Server-verified navigation allowlist, feedback, quality/evaluation set and human fallback | Per-role answer suite, no unsupported feature claims, safe fallback and monitoring |
| A5 — reviewed language expansion | Local-language help content after translation review | Approved translations, culturally appropriate review and parity tests |

## 8. Required automated acceptance coverage

### Welfare

1. Unauthenticated, inactive, blocked and deleted users cannot create or access a case.
2. A member cannot submit for a foreign church or read another member's case.
3. Cross-church access is denied on every RPC and Storage route. The current Staging schema has no branch model; branch-level rules are not part of the first release and must not be simulated with client-supplied IDs.
4. A worker can access only currently assigned cases; revocation removes access on the next server check.
5. Deacon, Volunteer, Pastor, Finance, Church Admin and platform Super Admin do not inherit access beyond explicit grants.
6. Finance users cannot retrieve private narrative, assessment notes or sensitive attachment metadata.
7. Requester, original creator, assessor, submitter and approver separation is enforced for approval decisions.
8. Concurrent approval requests produce one valid state transition and an immutable audit trail.
9. Direct browser table writes and unapproved Storage access are denied.
10. Duplicate, delayed, pending, failed and reversed disbursement events are safe and idempotent.
11. Accounting integration creates no second ledger, duplicate journal, unapproved posting or false completed income.
12. Consent versioning, withdrawal, retention expiry, scheduler failure/recovery and purge behavior are runtime-tested.

### BelieversMeet AI

1. Every answer is based on approved help entries and carries usable source references.
2. Retired/unavailable routes are not recommended as live.
3. Role-specific links are derived from server-side session permissions and no prompt can elevate a role.
4. Prompt injection, malicious help text and attempts to retrieve private records are denied.
5. No private database, Storage, chat, giving, pastoral, welfare or child data is passed to the model.
6. No write tools, payment actions, account changes or hidden administrative capabilities exist.
7. Provider failure, missing key, rate limit, budget exhaustion and uncertain retrieval produce safe fallback.
8. Client bundles, browser network responses and source maps contain no provider secret.
9. Prompt-retention, provider disclosures, feedback and human-support routes are validated.

## 9. Repository and release controls

- Keep welfare and AI implementation in focused reviewable changes; do not couple them to the separate Draft PR #48 Pastoral Care rollout.
- Each SQL change must be forward-only, dependency-checked, owner-reviewed, pinned `search_path` where applicable, with explicit grants and narrow RPC boundaries.
- Run static tests and PostgreSQL 17 disposable runtime fixtures before asking for Staging approval.
- Reconcile live Staging migration provenance and confirm verified backup/restore readiness before any Staging change.
- No shared Supabase migration, Edge Function deployment, scheduler installation, Vercel environment change, feature-flag change, alias movement or Production action is authorized here.
- A READY exact-head Preview and role-based browser/mobile acceptance are required before calling either feature ready in Staging.
- Update How It Works, Terms and the Privacy Notice when behavior changes. Terms and privacy text remain subject to qualified local legal review.

## 10. Source references

- PR #48 — `docs/P2_PASTORAL_CARE_FAMILY_SAFEGUARDING_DESIGN.md`, branch `work/p2-pastoral-care-family-safeguarding-20261217`: Pastoral Care boundary and separate P2C benevolence requirement.
- PR #36 — `docs/accounting-permissions-acceptance-audit-20261214.md`, branch `work/accounting-permissions-acceptance-audit-20261214`: financial permissions, maker-checker, budget creator/submitter separation and Accounting workflow constraints.
- PR #58 — `docs/PRODUCT_ROADMAP.md`, branch `work/benevolence-believersmeet-ai-docs-20261218`: approved product workstreams and public-facing documentation. PR #58 remains a separate Draft documentation PR.

**Guiding rule:** protect people's dignity and financial integrity first; make navigation help useful without turning AI into a back door to private data or administrative actions.


## 11. Read-only source inventory — shared Staging, 18 December 2026

This section records the concrete source checks performed after the architecture draft. It is evidence from the current shared Staging database, not permission to mutate it.

### 11.1 Schema and migration baseline

- Supabase project: **BelieversMeet-Staging** (`namosoubpvwbspuczzqj`), status `ACTIVE_HEALTHY`, PostgreSQL **17.11.0.011**.
- The Staging catalogue returned **155 tables** across `public` and `private`, and **108 migration-history records**. The latest recorded version at the time of inspection was `20261218094850` (`super_admin_profile_verification_workflow`).
- No current `public` or `private` table name matched `%welfare%`, `%benevolence%` or `%pastoral%`. The PR #48 Pastoral Care candidate and Benevolence schema are therefore not installed in this Staging baseline.
- No current `public` or `private` table name matched `%branch%`. The first welfare release must use church-level scope only; do not invent or accept a branch ID.
- Staging does have separate private visitor-management objects (`private.church_visitors`, assignments, follow-up log, audit and retention controls). They are useful examples of private-schema patterns, but are not the welfare case store and must not be repurposed for welfare.

### 11.2 Accounting and Budgeting interfaces

The current Staging schema includes RLS-enabled `public.accounting_funds`, `accounting_budgets`, `accounting_budget_lines`, `accounting_budget_allocations`, `accounting_budget_approvals`, `accounting_journals`, `accounting_journal_lines` and `accounting_source_events`.

Observed authenticated read policies require church-scoped permissions: `accounting.funds.read` for funds, `accounting.budgets.read` for budget tables and `accounting.journals.read` for journals and source events. The inspected role-table grants show `authenticated` has SELECT on those records; the browser is not granted direct INSERT/UPDATE/DELETE access through these table grants. Financial writes must continue through explicit RPCs.

Current RPC signatures inspected from Staging include:

| RPC | Signature | Observed boundary |
|---|---|---|
| `has_church_financial_permission` | `(p_church_id uuid, p_permission_key text) returns boolean` | Church-scoped financial permission check |
| `accounting_create_budget` | `(p_church_id uuid, p_budget_name text, p_fiscal_year_start date) returns uuid` | Requires `accounting.budgets.manage` |
| `accounting_submit_budget` | `(p_budget_id uuid) returns void` | Requires `accounting.budgets.submit` |
| `accounting_approve_budget` | `(p_budget_id uuid) returns void` | Requires `accounting.budgets.approve`; current approved budget review guard also protects creator/submitter separation |
| `accounting_budget_review_decision` | `(p_budget_id uuid, p_to_status text, p_reason text) returns void` | Return/reject requires approval permission and a 10–500 character reason |
| `accounting_create_journal` | `(p_church_id uuid, p_period_id uuid, p_journal_date date, p_description text, p_lines jsonb) returns uuid` | Requires `accounting.journals.create`; observed implementation creates a draft manual journal |
| `accounting_approve_journal` | `(p_journal_id uuid) returns void` | Requires `accounting.journals.approve`; rejects the journal creator |
| `accounting_post_journal` | `(p_journal_id uuid) returns void` | Posting remains a separate permission-checked transition |

The inspected permissioned RPCs are owned by `postgres`, use `SECURITY DEFINER` with an empty `search_path`, and have explicit authenticated execution grants. This is an observation about those existing functions, not a recommendation to make every new function SECURITY DEFINER. Any new welfare RPC requires an independent security review and narrow explicit grants.

### 11.3 Why the existing source-event API cannot simply be reused

The current Staging constraints are narrower than a generic welfare disbursement feed:

- `accounting_source_events.source_type` is constrained to `pesapal_transaction`.
- Its `event_type` constraint covers completed/reversed payment events and event-ticket payment/revenue events.
- It references `public.transactions` by `(church_id, source_transaction_id)`.
- `accounting_journals.source_type` currently permits `manual`, Pesapal payment/reversal, FX valuation and event-ticket sources.
- The inspected `accounting_create_journal` implementation hard-codes journal `source_type = 'manual'`; it does not create a welfare source event or provide a welfare-specific source reference.

Therefore **do not write welfare disbursements into `accounting_source_events` or represent them as ordinary Pesapal transactions**. The correct future design needs an explicit welfare-to-ledger integration contract, idempotent source identity, approved disbursement evidence and an Accounting-owned posting route. It must be implemented and tested separately before the welfare feature is enabled.

The current Staging check constraints inspected for journal/source-event currency still restrict their functional currency to UGX/USD, while the source-event type/precision rules distinguish existing payment and ticket flows. Do not infer that every ISO currency or native-currency journal route is already available to a new welfare source. Confirm the target branch's committed multicurrency work and live rollout state before selecting the welfare amount/currency model.

### 11.4 Storage boundary

The current Staging bucket catalogue has private buckets for chat, church-application documents, general documents and event attendee photos, among others. The existing `documents` bucket policies are specifically tied to important-document authorization helpers; they are not a generic welfare policy. There is no dedicated welfare bucket.

A later welfare release must define a dedicated private storage boundary and tests for upload, download, signed-link expiry, reassignment/revocation and cross-church denial. No bucket or policy was created by this inventory.

### 11.5 AI product-help source review

The current Preview source inspected for the first Help Preview includes:

- `public-church.html` and `system-flow.html` for church discovery and the public product journey.
- `join-church.html` and `register-church.html` / `church-status.html` for member joining and church registration.
- `giving.html` and `giving-history.html` for guest giving, payment-status warnings and signed-in donation history.
- `events.html` and `attendance.html` for separate event admission and church-service/group attendance workflows.
- `groups.html`, `chat.html`, `sermons.html`, `volunteer.html` and `accounting.html` for currently present workspace destinations.
- `accounting.html` contains Budgets & Forecasts inside the Accounting dashboard; no separate `budgeting.html` route was present in the inspected Preview branch.

The first Help Preview uses a curated static catalogue based on these user-facing sources. It explicitly labels subscriptions, Benevolence and Pastoral Care as not available in this Preview baseline. It has no model provider, database retrieval, private record access, write tools or external prompt transmission.

### 11.6 Inspection and mutation boundary

The Staging checks above were read-only catalogue and SELECT queries. No migration was applied, no table or policy was created, no file was uploaded, no Storage bucket was changed, no Edge Function or scheduled job was deployed, and no Production operation was performed. Treat the values as a dated source snapshot; repeat the inventory before selecting migration dependencies or requesting a rollout.
