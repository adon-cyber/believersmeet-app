# Event Ticket Refund Authorization — Staging Permission Audit

**Audit date:** 24 December 2026 (Africa/Kampala)  
**Status:** Read-only authorization audit and design recommendation; no runtime or database change  
**Source baseline:** `preview/full-feature-acceptance-20261218` at `c7a0a5341f2de05a923cde19da6e53e4cfa83a89`  
**Staging:** Read-only inspection only  
**Production:** Not accessed or changed

## 1. Executive finding

Staging has a functioning church-scoped financial-role catalogue and a server-side permission helper, but it has **no event-ticket refund permission, request ledger, approval decision workflow, provider-refund function, or refund settlement record**.

The existing role model should be extended rather than bypassed. A user's event-management authority, church-admin status, financial read access, or platform role must not by itself authorize a refund or provider call. A refund must be a separate, audited financial action with an independent human decision and a trusted server-side execution boundary.

This document supplements the cancellation/refund architecture design. It does not decide the church's refund policy or assign new permissions in Staging.

## 2. Read-only Staging findings

### 2.1 Existing financial roles

Staging currently contains these active system roles:

| Role | Existing authority relevant to a future refund workflow |
|---|---|
| Finance Administrator | Broad accounting configuration and oversight; currently has approval permissions for eligible expenses, supplier bills and budgets. A later Staging role-management hardening removes the ability for this role to assign/revoke financial staff roles. |
| Treasurer | Treasury oversight; can manage reconciliations and approve eligible expenses, bills and budgets. |
| Accountant | Can prepare accounting records, create/submit expense requests, manage supplier bills, and create/post/reverse journals. It has no general expense/bill/budget approval permission. |
| Financial Approver | Has specific independent approval permissions for expenses, bills, budgets, journals, exchange rates, FX valuation and reconciliations. |
| Financial Viewer | Read-only financial information and reports. |
| Budget Manager | Prepares, revises, monitors and submits budgets; does not have budget-approval permission. |

The role catalogue contains no refund-specific permission key. In particular, there is no `accounting.event_ticket_refunds.read`, `accounting.event_ticket_refunds.request`, `accounting.event_ticket_refunds.approve`, or `accounting.event_ticket_refunds.execute` permission in Staging.

The current aggregate assignment counts observed in Staging were: Finance Administrator 2, Budget Manager 1, Financial Viewer 1; Accountant, Financial Approver and Treasurer 0. These are aggregate counts only and are not used as authorization evidence. Test coverage for a future refund flow must use dedicated fixtures rather than assume an approval-role assignment exists.

### 2.2 Existing permission enforcement

The Staging function `public.has_church_financial_permission(uuid,text)` returns true only when all of the following hold:

- the caller is authenticated;
- the requested church ID is not null and matches the caller's profile church;
- the profile is active and not blocked;
- the church is approved;
- the user has an unrevoked assignment to an active financial role; and
- that role is mapped to the exact requested permission key.

The helper is `SECURITY DEFINER` with an empty search path. Its execute ACL is granted to authenticated users; the function itself performs the church/profile/assignment checks. The companion `public.assert_church_accounting_permission(uuid,text)` repeats the eligibility check and raises an authorization error when it fails.

This is the correct existing authorization boundary to reuse for church-scoped Finance review actions. Do not replace it with a client-side role-name check.

### 2.3 Existing event-ticket boundaries

The live Staging policy on `public.event_ticket_orders` permits a buyer to read their own order or an event manager to read an order for an event they manage. That is a read boundary; it is not refund authorization.

The existing `public.event_ticket_process_verified_transaction(uuid)` RPC is `SECURITY DEFINER`, has an empty search path, checks the request role is `service_role`, and is executable only by `service_role` and the database owner. It processes verified payment completion/failure/reversal. It is not a merchant refund endpoint.

Provider reversal and merchant refund must remain distinct. A provider reversal is evidence that the payment was reversed by the payment provider; it must not be represented as a Finance-approved refund.

### 2.4 Refund objects absent from Staging

The read-only inventory found no refund tables, refund functions or refund-related RLS policies. It also found no private provider-confirmation table. The latter is proposed in PR #118 and remains unmerged/unapplied; therefore the deployed source and Staging database do not yet provide the private confirmation-code prerequisite for a future Pesapal refund call.

The Guest / Manual Payment private foundation is also absent from Staging. Any future manual-refund lane must be designed separately and must not assume those manual-payment objects are already installed.

## 3. Proposed authorization model for review

The following is a proposed design, not an approved role assignment.

| Actor | May initiate a request? | May approve/reject? | May execute Pesapal refund? |
|---|---:|---:|---:|
| Ticket purchaser | Request refund for their own eligible completed order | No | No |
| Authorized event manager | May submit an administrative request for an event ticket, with reason and evidence | No, including for events they manage | No |
| Accountant | May view the approved financial evidence and prepare the accounting treatment if separately authorized | No by default | No |
| Financial Approver | May approve/reject only with a dedicated refund-approval permission and only when independent from requester/submitter | Yes, subject to approved limits and policy | No direct browser/API execution |
| Treasurer | Potential delegated reviewer only if explicitly granted the same dedicated permission and limits by policy | Not automatic from existing expense/bill/budget permissions | No direct browser/API execution |
| Finance Administrator | May have oversight/audit visibility; existing broad finance approvals do not automatically confer refund authority | Not automatic; require an explicit policy decision | No direct browser/API execution |
| Financial Viewer / Budget Manager | Read access only as explicitly scoped | No | No |
| Trusted server integration | No human decision authority | No | Executes only an already-approved, eligible and idempotently claimed request |

### 3.1 Permission vocabulary

Use the existing church-scoped financial-role mechanism for Finance actions. Proposed keys for discussion:

- `accounting.event_ticket_refunds.read` — view permitted refund requests and outcomes.
- `accounting.event_ticket_refunds.approve` — approve or reject an eligible request.
- `accounting.event_ticket_refunds.audit.read` — view the protected decision/provider audit trail.

Do **not** add a human `execute` permission that lets a browser call Pesapal directly. Provider execution must remain a trusted server operation gated by a previously recorded independent approval. The request action itself should be authorized separately through verified buyer ownership or scoped event-management rules, not by granting every Finance role a broad refund-create permission.

Role-to-permission assignments remain a product/control-owner decision. The suggested conservative starting point is to evaluate `financial_approver` for the approval permission first, and treat Treasurer delegation as optional and explicit. Do not automatically map it to every Finance Administrator or Treasurer merely because those roles can approve expenses, bills or budgets.

### 3.2 Maker-checker and scope invariants

The database and trusted server must enforce all of the following; hiding buttons is insufficient:

1. Requester, original submitter, and final approver identities are recorded separately.
2. A requester/submitter cannot approve, return, reject or execute their own request, even if they hold multiple financial roles.
3. A user with multiple role assignments cannot bypass separation of duties by switching roles.
4. The buyer can request only against their own completed ticket order. An event manager's administrative request must be scoped to an event they are currently authorized to manage and include a mandatory reason.
5. Event management, Church Admin status, platform Super Admin status, Financial Viewer access and ordinary transaction-read access do not bypass the dedicated refund decision permission.
6. Church, event, order, transaction, purchaser, original amount and original currency are revalidated server-side and locked consistently during approval/execution.
7. Approval is immutable and versioned. Material changes to amount, destination, payment or evidence invalidate the prior approval and require a new decision.
8. A provider request is claimed idempotently. Ambiguous timeouts/network failures enter manual review; they must not trigger an automatic second refund request.

## 4. Provider constraints that affect authorization

Pesapal's current API 3.0 documentation specifies that RefundRequest requires the original payment's `confirmation_code`, refund amount, initiating username and remarks. It accepts only completed payments; does not permit a refund greater than the original amount; allows partial or full card refunds but only full refunds for mobile-money payments; processes in the original currency; and permits only one refund request per payment.

A Pesapal response with status `200` means the provider accepted the request, not that the customer has received the money. The merchant must approve the refund. Therefore, an application state such as `refund_completed` must never be set from the initial RefundRequest response alone.

Official references:
- [Pesapal API 3.0 — Refund Request](https://developer.pesapal.com/api/refund/)
- [Pesapal API 3.0 — Get transaction status](https://developer.pesapal.com/api/transaction-status/)

## 5. Ledger and lifecycle requirements

Keep four separate records/concepts:

1. **Original payment:** preserve the original transaction, Pesapal tracking ID, confirmation code in private storage, original currency and amount.
2. **Refund request:** immutable reference to the original order/payment, requester, requested amount/currency, reason, evidence and submitted timestamp.
3. **Decision history:** append-only approval/rejection events, actor identity, timestamp, decision reason, amount snapshot and maker-checker validation.
4. **Provider/manual settlement attempt:** idempotency key, attempt number, trusted execution actor, request/response metadata with secrets and confirmation codes redacted, provider acceptance and independently confirmed final outcome.

A useful lifecycle is: `REQUESTED` → `APPROVED` or `REJECTED` → `SUBMISSION_PENDING` → `AWAITING_PROVIDER_OR_MERCHANT_CONFIRMATION` → `COMPLETED`, `FAILED` or `MANUAL_REVIEW`.

The exact states and terminal evidence should be finalized only after confirming how Pesapal communicates final refund completion. The initial acceptance response is not final evidence.

Do not revoke an issued ticket merely because a refund was requested, approved or accepted by Pesapal. Ticket revocation should occur only at the product-defined point supported by independently verified refund completion. Do not delete or overwrite the original payment evidence.

## 6. Product decisions still required

No policy choice is made by this audit. Before implementation, the owner must decide:

- who may initiate a request (buyer, event manager, Church Admin, or more than one);
- refund eligibility window and allowed reasons;
- whether V1 is full-refund-only or permits partial card refunds;
- whether service fees, payment fees or other deductions are refundable;
- whether event cancellation by the organizer has different rules from buyer-initiated refunds;
- whether offline/manual reimbursements are in V1 or a later lane;
- whether Treasurer is a delegated approver alongside Financial Approver, and the amount limits for each;
- what provider evidence constitutes final confirmation, and the escalation process when that evidence is unavailable.

## 7. Acceptance gates for the future implementation

- Unit and PostgreSQL tests cover role mapping, inactive/blocked users, unapproved churches, revoked assignments, cross-church attempts, buyer ownership and event-manager scope.
- Maker-checker tests include one user holding multiple roles and prove the requester cannot approve their own request.
- No direct table writes or client-callable provider execution are granted to anon/authenticated.
- Only the trusted server can read the private confirmation code and submit the provider request; the code is never returned to the browser or written to application logs.
- Tests cover Pesapal eligibility, original-currency preservation, card/mobile-money amount rules, one-refund-per-payment and idempotency under concurrent requests.
- A provider response accepted by Pesapal remains pending until independent final settlement evidence is recorded.
- Ticket status and attendee records change only under the approved lifecycle; the original payment transaction remains intact.
- Accounting recognition/reversal is handled through a separate, balanced and auditable accounting workflow.
- No Staging migration or live provider call occurs until a separate rollout approval. Production remains untouched.

## 8. Scope and provenance

This audit used read-only Staging catalog, function-definition, role-mapping and RLS-policy queries, plus source review of the financial-role migration and role-management hardening on the deployed Preview baseline. No customer payment, refund, role assignment, user profile or church financial record was changed.

PR #118's private Pesapal confirmation-code persistence remains a separate unmerged prerequisite. PR #105's Guest / Manual Payment foundation remains a separate unmerged prerequisite for any manual-payment extension. This audit does not merge either dependency, modify their branches, or assert that they are deployed.

**Release status:** Draft review material only. No refund implementation, database migration, Staging write, Production change, Vercel deployment, Preview alias change or PR merge.
