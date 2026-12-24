# Accounting Expenses & Supplier Bills — Release-Gap Audit

**Audit date:** 24 December 2026  
**Audited branch:** `work/accounting-budget-workflow-acceptance-20261224`  
**Audited head:** `f07be046518b4bb5bb9eec61183f91ee51fb3645`  
**Status:** Source audit only; no application workflow or database migration added by this document.

## Executive finding

The current Accounting release does **not** contain an operational expense-request or supplier-bill workflow. It contains posted-ledger expense reporting and journal approval. These are different capabilities and must not be presented as if staff can submit expense claims or Accounts Payable can process supplier invoices.

The checked-in role seed contains permission keys for expenses and supplier bills, but the later role-description recovery migration explicitly says those workspaces are not part of the current Accounting release. Treat those permission keys as dormant legacy/planned capabilities. They are not evidence that a secure workflow exists.

**Recommendation:** Keep expenses and supplier bills out of the current release until each has its own data model, server-authoritative lifecycle RPCs, payment controls, audit history, UI, and disposable PostgreSQL acceptance coverage.

## What exists today

| Area | Source evidence | What it actually does |
|---|---|---|
| Expense dashboard metric | `accounting.html`; `js/accounting.js` | Calculates expense-account movement from posted ledger journal lines for the dashboard period. It is not an expense-claim register. |
| Pending approvals metric | `accounting.html`; `js/accounting.js` | Counts submitted journals requiring approval. The UI labels these as submitted journals. It is not an approval inbox for expense claims or supplier bills. |
| Journal lifecycle | `supabase/migrations/20261121100000_accounting_double_entry_journals.sql`; `js/accounting-journals.js` | Provides journal draft, submission, independent approval where required, posting and reversal controls. |
| Journal approval threshold | `js/accounting-admin-ui.js` | Configures the journal approval threshold. It is not a bill/expense approval limit and must not silently be reused for those workflows. |
| Expense/bill permission vocabulary | `supabase/migrations/20261120110000_church_financial_roles_permissions.sql` | Seeds permission keys such as `accounting.expenses.create/submit/approve` and `accounting.bills.manage/approve`. Permission rows alone do not create tables, RPCs, RLS policies, payment controls or UI workflows. |
| Current-release boundary | `supabase/migrations/20261222143300_accounting_advanced_role_permissions_recovery.sql` | Updates Accountant and Treasurer descriptions to state that expense and supplier-bill workspaces are not part of the current Accounting release. |

The current Accounting page loads the administration, journal, budget, reconciliation, exchange-rate, FX valuation and reporting modules. No dedicated expense-request or supplier-bill workspace/module was found in the inspected page and script inventory. No dedicated expense/bill workflow migration was found in the inspected Accounting migration set.

## Security and permission findings

1. The base role seed grants dormant expense/bill permission keys to multiple roles. For example, Finance Administrator and Accountant have expense preparation keys; Accountant has bill-management; Financial Approver and Treasurer have approval keys; Financial Viewer has read keys. This is a permission vocabulary, not a complete authorization design.
2. The current release description migration explicitly excludes the Accountant and Treasurer expense/bill workspaces. Do not reverse that boundary merely by exposing a page or checking one of the old permission keys.
3. Finance Administrator has both preparation/management and approval permissions in the original seed. Any future database workflow must prevent the original creator and submitter from reviewing their own item, even where a user holds multiple roles.
4. The existing journal threshold is scoped to journal submission. Expense and bill approval limits need separately defined, server-enforced rules and must not be inferred from the journal setting.
5. Financial Viewer must remain read-only. Budget Manager must not acquire expense or bill approval by implication. Church membership, active profile state, approved-church status, assignment state and church scope must be checked on the server, not just in navigation or button visibility.

## Separate workflows are required

### A. Expense request / reimbursement

An expense request represents a person asking the church to authorize or reimburse a cost. It is not the same record as a supplier invoice.

The first implementation should distinguish at least:
- Draft, submitted, returned, resubmitted, rejected, approved, paid/settled and cancelled states.
- Requester, payee/claimant, purpose, incurred date, native currency, amount, receipt evidence, expense account, fund and optional department.
- A reasoned, immutable decision history with creator, submitter, reviewer and settlement identities.
- A material-change rule: changing amount, payee, account, fund or supporting evidence after review must invalidate the prior approval and require resubmission.

Approval must not silently create a paid transaction. Reimbursement/settlement must be a separate controlled action and must not exceed the approved outstanding amount.

### B. Supplier bill / accounts payable

A supplier bill represents an invoice issued by an external supplier. It needs separate supplier and invoice identity and a separate payment schedule.

The first implementation should distinguish at least:
- Draft, submitted, returned, resubmitted, rejected, approved, partially paid, paid, voided and cancelled states.
- Supplier identity, supplier invoice/reference number, invoice date, due date, native currency, invoice lines, supporting invoice document and payment terms.
- Each bill line's eligible account, fund and optional department, validated against the same church.
- Duplicate supplier invoice protection within a church/supplier scope.
- Payment records with references, dates, payment method, currency, amount and actor identities.
- Partial-payment support, outstanding balance calculation and hard prevention of overpayment.
- A void/reversal route for posted activity; never silently edit or delete a posted bill/payment.

A bill approval is **not** a payment instruction. Approval, payment preparation, payment authorization and ledger posting are separate controls.

## Recommended V1 control model

This is a design proposal to guide the next implementation tranche; it does not change permissions or assert a final finance policy.

| Capability | Proposed responsibility | Required boundary |
|---|---|---|
| Prepare expense request / supplier bill | Accountant or explicitly authorized Finance Administrator | Church-scoped create/manage permission; draft-only edits. |
| Submit for review | The preparer/requester | Submitter identity recorded by the database; submitted item becomes immutable except through return. |
| Review / approve / return / reject | Financial Approver or Treasurer, and Finance Administrator only where explicitly authorized | Reviewer must differ from both original creator and submitter; reason required for return/rejection; decisions append to immutable history. |
| Prepare settlement | Authorized finance operator under a separate permission | Only approved outstanding items; no self-authorization. |
| Authorize settlement | Independent authorized approver under a separate payment permission | Must differ from payment preparer and from the expense/bill creator and reviewer where required by policy. |
| Post ledger impact | Existing journal posting workflow | Use standard double-entry journals, open-period checks, currency precision and independent approval rules; preserve the source-document link. |
| View | Financial Viewer and other read-authorized roles | Read-only, church-scoped RLS and server-side authorization. |

Before implementation, ratify whether Finance Administrator may approve items they did not create, whether Treasurer and Financial Approver are interchangeable approvers, and which role may prepare and release payments. Do not grant payment authority merely because a role can approve a bill.

## Accounting, currency and payment invariants

- Keep expense requests and supplier bills as source documents; do not write directly to ledger tables from browser code.
- Approved source documents must flow through audited server-side posting/settlement operations and the existing double-entry journal lifecycle.
- Recognition policy must be explicit. For supplier bills, determine whether V1 approval creates an accounts-payable journal or whether posting is a separate step. Payment should debit the payable control account and credit the selected cash/bank account; avoid double-recognizing the expense.
- For reimbursements, decide whether approval recognizes an accrued reimbursement payable or whether recognition occurs at payment. Do not mix both treatments.
- Preserve native bill/request currency and currency precision. Use the existing currency catalogue and approved-rate workflows for functional-currency reporting; never assume two decimal places or convert using a browser-supplied rate.
- Require an open accounting period for ledger posting. A historical invoice date must not bypass period-close controls.
- Budget-vs-actual must continue to derive actuals only from posted/reversed journals. A request or approved bill must not appear as a posted actual before its defined recognition/posting event.
- Do not automatically use Pesapal for supplier or staff disbursements. Church supplier payments are a distinct outgoing-payment capability; use supported/manual bank or cash methods unless a separately approved payout integration is designed.
- Receipt and invoice files must be private, church-scoped, access-checked and audited. Do not place financial documents in public storage.

## Required acceptance suite before release

A future expense/bill implementation should not be considered ready until disposable PostgreSQL 17 tests prove:

1. Role allow/deny matrix for Finance Administrator, Accountant, Financial Approver, Treasurer, Budget Manager and Financial Viewer.
2. Same-church access only; deny cross-church IDs, inactive/blocked users, inactive assignments and unapproved churches.
3. Creator and submitter cannot approve, return or reject their own item, including multi-role users.
4. Submission freezes material fields; return permits correction; resubmission creates a new reviewable state and retains complete history.
5. Duplicate supplier invoice detection and safe concurrency behavior.
6. Approval cannot create a payment or mark a document settled.
7. Payment preparation/approval separation, partial payment, exact outstanding-balance calculation, overpayment rejection, duplicate/idempotent payment protection and independent payment release.
8. Currency precision, native-currency preservation, approved FX-rate snapshot and no use of browser-calculated totals as authority.
9. Posting to a closed period is rejected; posting creates balanced journal lines with the correct account, fund, department and source-document reference.
10. Reversal/void handling preserves posted history and does not silently delete ledger impact.
11. Budget-vs-actual only changes when the appropriate journal is posted/reversed.
12. Audit records preserve actor, role, action, reason, source document and relevant before/after state; the complete test fixture ends with `ROLLBACK`.

Static tests should also prove that no client-side-only permission gate is treated as authorization and that the dashboard's existing expense metric remains clearly identified as posted ledger activity.

## Safe implementation sequence

1. Ratify the business rules and approval matrix in this document.
2. Implement the expense-request data model and RPC lifecycle in an isolated branch; add private attachment access and PostgreSQL acceptance tests.
3. Implement supplier/vendor master and supplier-bill/AP lifecycle in a separate branch or clearly isolated tranche.
4. Add settlement preparation and independent authorization only after the role/payment policy is approved.
5. Integrate journal posting using the existing journal lifecycle, then reconcile reports and budget-vs-actual behavior.
6. Add UI modules only after the RPC contract and tests are green.
7. Require exact-head CI and fresh Vercel Preview/browser acceptance before release review.

## Scope and safety

This audit adds documentation only. It does not add tables, RPCs, permission grants/revocations, RLS policies, UI, or payment behavior. No Staging or Production database was read or written for this audit, and no migration, deployment, alias change or merge is authorized by it.
