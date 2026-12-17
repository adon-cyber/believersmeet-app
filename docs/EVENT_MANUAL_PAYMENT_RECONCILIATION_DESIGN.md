# Event payments, coupons, guest tickets and check-in reconciliation

## Approved product scope

Support both existing BelieversMeet members and walk-in guests/non-members for paid events. A guest receives an event-only attendee identity and ticket; the system must never create a fake BelieversMeet member profile or Auth account.

Existing member ticketing remains intact. A paid order may be linked either to a real member (`buyer_user_id`) or to a private guest-attendee record. These identities are mutually exclusive for one order.

## Findings from the deployed Preview source and Staging schema

- `public.event_ticket_check_in` currently accepts a paid ticket only when its linked transaction has `payment_type = 'event_ticket'`, `status = 'COMPLETED'`, and `payment_method = 'pesapal'`.
- `public.event_ticket_process_verified_transaction` also rejects non-Pesapal event-ticket transactions.
- `public.accounting_process_event_ticket_transaction` is service-role-only and rejects non-Pesapal transactions. Its source-event model currently restricts `accounting_source_events.source_type` to `pesapal_transaction`.
- `event_ticket_orders.buyer_user_id` is currently NOT NULL and references `auth.users`. `event_ticket_sync_registration` joins a real profile and creates member-linked registration/attendee rows.
- `event_registrations.profile_id` is NOT NULL and references `profiles`; `event_attendees.user_id` references `auth.users`. Those existing member tables must not be filled with fabricated user/profile IDs for guests.
- Free-event coupons are a separate zero-value admission path. They do not create financial transactions and must never be counted as paid revenue.

## Identity and order model

### Existing members

- Preserve the current member checkout and ticket workflow.
- Member orders remain linked to the authenticated member and must match that member's profile, event, church, amount, currency and transaction.
- Manual payments can be recorded against an existing member ticket order by an authorized event manager/finance operator.

### Walk-in guests and non-members

- Add a private guest-attendee table linked one-to-one to an event ticket order. Store only the event-specific attendee name and the minimum contact details needed for the ticket/receipt (email and/or phone); do not create `profiles` or `auth.users` rows.
- Permit a ticket order to have either a real `buyer_user_id` or a guest-attendee relation, never both and never neither for an issued paid ticket.
- Guest order creation must be performed by an authorized event manager, validate the event is paid and open for registration, snapshot the event price/currency precision, and bind church/event IDs on the server.
- Use a distinct order-based guest reference (for example `BM-GUEST-TKT-<order UUID>`). Existing member references remain unchanged.
- Store guest contact information in a non-exposed schema with RLS/privileges closed to direct client table access. Attendee lookup and receipt views must use narrow authorized RPCs.
- Guest check-in uses a separate private check-in record keyed by the ticket order; do not relax `event_registrations.profile_id` or `event_attendees.user_id` just to accommodate guests.

## Manual payment workflow

Supported initial methods: cash, mobile money, bank transfer, cheque, POS/card and other (with a required method description). The method list must be explicit and validated server-side.

1. An event manager or an operator with the church's event-payment record permission selects an existing member order or creates a guest order at the venue.
2. The operator records the actual amount, currency (must match the immutable order), payment method, payment date, payer/contact details, receipt/reference and optional private evidence. The server derives the payable amount and church/event from the order; the browser cannot set trusted totals or church IDs.
3. The payment remains `PENDING` / `awaiting_approval`. It must not count as collected revenue, issue a paid ticket, or permit check-in.
4. An independently assigned Finance Approver confirms receipt. The same user who recorded the payment is prohibited from approving it, even when that user holds multiple roles.
5. On approval, one transaction atomically completes the event-ticket transaction, marks the payment approval record approved, updates the order, issues the ticket (member registration or guest ticket path), and records an append-only audit event. Replays must be idempotent.
6. The completed transaction enters the event-ticket accounting workflow as a manual payment source event, distinct from the existing Pesapal source type. The existing deferred-revenue mapping and recognition controls remain in force.
7. Failed, rejected, disputed, refunded or reversed manual payments use explicit audited transitions. They must never be represented as Pesapal provider results or silently reactivate a revoked ticket.

## Maker-checker permissions

Use the existing church financial role assignment and `has_church_financial_permission` model, adding explicit permission keys such as `events.payments.record` and `events.payments.approve`. The server RPC must enforce these permissions and active church membership; hiding buttons is not an authorization control.

- Event managers may create guest orders and enter the event/attendee details within their event scope.
- Payment capture may be performed by an event manager or a user assigned `events.payments.record`.
- Approval requires `events.payments.approve` and an active assigned financial role.
- Approver must differ from the original recorder; the database enforces this invariant.
- Finance Administrator and Financial Approver are expected approver roles; Accountant may record. Treasurer's exact assignment should be mapped explicitly in the permission catalogue rather than inferred from the display name.
- Super Admin may review authorized exceptions but does not silently substitute for the church's payment approver.

## Accounting controls

- Add an explicit manual event-ticket source type/event vocabulary rather than weakening the source-event allowlist or pretending manual money was paid through Pesapal.
- Manual payment approval time is the authoritative completion/effective timestamp, with the selected payment date stored separately and constrained by the church's accounting-period rules.
- Keep amount and currency tied to the immutable order-time currency precision snapshot.
- Use the existing event-ticket deferred-revenue mapping, account/fund/department validation, FX approval rules, period locks, maker-checker journal approval and source-event idempotency.
- If the accounting source event cannot be captured or the event ticket has no valid accounting mapping, do not silently report the payment as fully reconciled. Return an explicit review state and preserve a retryable audit trail.
- Manual reversals/refunds must enter a separate controlled workflow; never reuse Pesapal-only reversal timestamps or provider verifications.

## Reconciliation views and totals

The event finance summary must expose separate, reconcilable counts and values:

- Free coupons: issued, redeemed, unused (zero transaction value).
- Member paid tickets and guest paid tickets: pending approval, approved/issued, rejected, refunded/reversed.
- Completed event-ticket transaction count and value grouped by payment method and currency.
- Check-ins: member paid tickets, guest paid tickets and free-coupon admissions.
- Outstanding payment approvals and accounting source events requiring review.
- Exceptions: paid orders without a matching completed transaction; completed transactions without an issued ticket; ticket/order/transaction church, event, buyer, amount or currency mismatch; duplicate receipt/reference; duplicate check-in; and unused/revoked tickets.

Do not equate coupon count, registration count, transaction count, ticket count and attendee check-in count. They are distinct metrics with explicit reconciliation rules.

## Implementation sequence

1. Schema foundation: private guest-attendee records, guest check-ins, manual payment approval/append-only audit tables, member-or-guest order identity invariant, and explicit method/source vocabularies.
2. Database RPCs: authorized venue order creation, manual payment submission, maker-checker approval/rejection, guest/member fulfillment, guest/member ticket lookup and one-time check-in.
3. Accounting integration: manual event-ticket source events using existing deferred-revenue mapping, approval and period controls, and manual refund/reversal review.
4. UI integration: event registration/check-in screens, event finance dashboard, member ticket and guest receipt presentation, approval inbox, method breakdown and exception reporting.
5. Acceptance: runtime database tests for each payment method, maker-checker separation, duplicate/replay races, guest/member separation, check-in, refunds/reversals, accounting mapping/period failures, reconciliation totals, RLS and unauthorized direct table access.
6. Preview browser acceptance on the canonical general Preview deployment only after CI passes and Vercel build quota allows a normal deployment. No Production promotion.

## Safety and non-goals

- No guest Auth account or member profile is created.
- No free coupon is converted into a paid transaction.
- No pending/manual self-attested payment can issue a paid ticket.
- No client-provided amount, currency, event ID, church ID or approver ID is trusted.
- No direct browser access to private guest PII or approval/audit tables.
- No weakening of existing Pesapal IPN, status verification, idempotency, accounting or reversal protections.
- No Staging schema changes have been made for this workstream; Production remains untouched.
## Detailed acceptance matrix

### Identity and registration

- A current member can use the existing ticket order and remains linked to the correct `buyer_user_id` and profile.
- An authorized event manager can create a paid guest ticket order without an Auth user or profile.
- Guest order creation rejects a missing attendee name, malformed optional contacts, an event outside the manager's scope, a free/legacy-unpriced event, an ended event, and a price/currency precision mismatch.
- A paid order cannot be issued when it has both member and guest identities, or neither identity.
- Guest PII cannot be selected directly by `anon` or `authenticated`; authorized guest lookup returns only the necessary attendee fields.

### Manual payment and maker-checker

- Every allowed method (cash, mobile money, bank transfer, cheque, POS/card, other) can be recorded with a method-appropriate reference; `other` requires a description.
- An amount or currency differing from the immutable order snapshot is rejected.
- Entry produces `awaiting_approval`; the paid transaction is not completed, the ticket is not issued, the attendee is not check-in eligible, and collected revenue does not increment.
- The maker cannot approve their own payment, including when assigned multiple roles.
- A user without the explicit approval permission cannot approve, even if they can manage the event or record payments.
- A Finance Approver with active church scope can approve a payment recorded by another user.
- Duplicate approve requests are idempotent and return the original approval; conflicting replay or changed payload is rejected.
- Rejection records approver, time and reason; a rejected attempt cannot be reissued by editing its payment fields.
- Every state transition has an append-only audit record and actor attribution.

### Fulfillment and check-in

- Approved member payment issues the existing member ticket/registration without creating duplicates.
- Approved guest payment issues one guest ticket without creating a member profile or `event_registrations` row.
- A pending/rejected/reversed manual payment cannot pass paid-ticket check-in.
- A guest ticket can be found by its order-based guest reference and by authorized attendee search.
- Guest check-in is recorded once in the guest check-in ledger; repeated scan/entry returns `already_checked_in`.
- Member tickets continue to use their existing ticket reference and check-in record.
- Free coupons remain zero-value admissions and do not require or create a transaction.

### Accounting and reconciliation

- An approved manual payment creates one manual source event using the approval timestamp and explicit method; it is never labelled Pesapal.
- A completed manual payment with no event-ticket mapping, missing FX rate, closed accounting period, invalid amount precision or incomplete setup returns an explicit accounting review state; it is not silently treated as fully reconciled.
- Accounting retry is idempotent and does not create duplicate source events or journals.
- A manual refund/reversal requires the separate authorized workflow and preserves immutable original payment evidence.
- Dashboard paid-transaction value reconciles to completed event-ticket transactions by currency and method.
- Free coupon issued/redeemed counts reconcile independently and contribute zero financial value.
- Ticket issuance, transaction completion, and member/guest/free admission check-ins are separately counted; exception rows identify mismatches.

### Security and operations

- Direct table access to private guest and approval data is denied to browser roles.
- RPCs enforce event scope, church scope, active profiles, financial permissions and maker-checker separation server-side.
- Client-supplied church IDs, trusted order prices, approver IDs, transaction status, and payment-completion timestamps are ignored or rejected.
- Existing Pesapal checkout/IPN/verification, idempotency, reversal and accounting behavior remains covered by regression tests.
- Full runtime tests pass on an isolated test database before any Staging migration is applied.
- Browser acceptance covers desk/mobile attendee capture, finance approval, member/guest lookup and one-time check-in.
### Initial permission catalogue mapping

Seed these explicit keys in `church_financial_role_permissions` and enforce them through `has_church_financial_permission`:

| Permission key | Assigned roles | Intended actions |
| --- | --- | --- |
| `events.payments.record` | Accountant, Finance Administrator | Record a manual payment against a valid ticket order; cannot approve their own record. |
| `events.payments.approve` | Finance Administrator, Financial Approver, Treasurer | Independently approve or reject another operator's recorded payment. |

Event managers retain only the event-scoped ability to create a guest ticket/order and prepare attendee details. A manager who is not assigned a financial permission cannot approve payment. Finance Administrator's possession of both permissions does not waive maker-checker separation. Budget Manager and Financial Viewer receive neither permission by default.

### Proposed event UI sequence

- **At the venue:** Event staff choose `Member` or `Guest`. Member path searches/validates a real member; guest path captures event-only attendee name and contact. The screen shows the event price and currency as read-only.
- **Record payment:** Operator chooses the payment method, enters its reference/receipt and paid date, and attaches optional evidence. The UI clearly labels the record `Awaiting finance approval` and does not print a valid admission ticket yet.
- **Finance inbox:** Assigned Finance Approver sees the attendee, event, amount, method, recorded-by user, reference and evidence. Approve/Reject actions require a reason where appropriate. The maker sees the status but no approval control for their own entry.
- **After approval:** A paid ticket reference is issued and can be printed/shared. It identifies a member ticket or a guest ticket explicitly; guest details remain private.
- **Check-in:** Event staff can search by name, permitted contact, ticket reference or receipt reference. The server validates completed status and writes one check-in only.
- **Finance dashboard:** Show separate totals for pending approvals, approved manual receipts by method, Pesapal receipts, coupons, tickets issued and check-ins, plus a variance list.

These are design targets until implementation, CI, isolated runtime database tests and browser acceptance are complete.