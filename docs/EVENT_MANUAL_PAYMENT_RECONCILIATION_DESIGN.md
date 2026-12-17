# Event payments, coupons and check-in reconciliation

## Findings from the deployed Preview source and Staging schema

- `public.event_ticket_check_in` currently accepts a paid ticket only when its linked transaction has `payment_type = 'event_ticket'`, `status = 'COMPLETED'`, and `payment_method = 'pesapal'`.
- `public.event_ticket_process_verified_transaction` also rejects non-Pesapal event-ticket transactions.
- `public.accounting_process_event_ticket_transaction` is service-role-only and rejects non-Pesapal transactions. Its source-event model currently restricts `accounting_source_events.source_type` to `pesapal_transaction`.
- Therefore, simply removing the Pesapal check from the check-in function would be unsafe: a manually entered transaction would not pass ticket fulfillment and would not enter the event-ticket accounting workflow.
- Free-event coupons are intentionally a different admission path: they are issued only for events configured as Free, have zero amount, and do not create a financial transaction. Their issuance/redemption totals must reconcile to free registrations and check-ins, not to payment totals.

## Required workflow for non-Pesapal payment methods

1. A paid event attendee has a valid event-ticket order with a fixed amount, currency and ISO minor-unit snapshot.
2. An authorized event/finance user records the external payment method (for example cash, mobile money, bank transfer, cheque, POS/card, or other), payer details, payment date, amount, and a reference/receipt number. Evidence may be attached where the method supports it.
3. The record remains pending and does not issue a ticket until an authorized independent Finance Approver confirms receipt. The maker cannot approve their own entry.
4. Approval atomically creates or completes the linked `event_ticket` transaction, updates the order, writes an immutable audit record, and runs the ticket fulfillment path. Duplicate submissions/approvals must be idempotent.
5. The approved transaction is captured by a non-Pesapal event-ticket accounting source event and the existing deferred-revenue mapping workflow. Missing mappings, closed periods, or unsupported currency precision must fail closed or enter an explicit review state; they must not silently issue a ticket while omitting the ledger event.
6. Reversal/refund of a manually recorded payment is a separate authorized workflow. It must not be represented as a provider reversal or allow a completed ticket to be silently reactivated.

## Reconciliation views

The event finance summary should show separate, clearly labelled measures:

- Free coupons issued, redeemed, and unused (no transaction value).
- Paid ticket orders and paid tickets issued.
- Completed event-ticket transaction count and value, grouped by payment method and currency.
- Manual payment entries awaiting Finance approval.
- Attendees checked in, with paid-ticket and free-coupon admissions distinguished.
- Exceptions: completed transactions without issued tickets, issued paid tickets without matching completed transactions, duplicate/invalid coupon attempts, and accounting source events requiring review.

## Security and accounting acceptance

- Only event managers may record payments for events they manage, and only assigned Finance Approvers may approve them.
- Maker-checker separation is enforced in the database RPC, not only in the UI.
- The server derives event, church, ticket amount, currency and order from the selected order; clients cannot supply trusted amounts or church IDs.
- A payment is not completed from a user-entered status alone. Approval must capture the verifier, timestamp, method, receipt/reference, and immutable audit metadata.
- The transaction, order, registration/ticket issuance, accounting source event, and audit outcome must be atomic or recoverable through an idempotent retry.
- The check-in RPC accepts a paid ticket only when its order and completed transaction match on event, church, buyer, reference, amount, currency and payment method allowlist.
- No free coupon is converted into a payment transaction, and no paid event receives a free coupon as a workaround.

## Scope question before implementation

The current `event_ticket_orders.buyer_user_id` column is NOT NULL and references `auth.users`. Should the new manual-payment workflow cover only signed-in BelieversMeet members who already have an event-ticket order, or must event staff also be able to register and take payment from guests/non-members? Guest support changes the order/attendee identity model and should be designed explicitly rather than bypassed with fake member accounts.

## Release safety

- Read-only investigation only; no Staging schema changes were made for this workstream.
- Production remains untouched.
- Keep this implementation behind a feature flag until the payment, approval, accounting and reconciliation acceptance tests pass.