# Pesapal Event Ticket API Contract Review

Review mode: static source review; no real provider transaction or browser acceptance test was performed.

## Checkout

The reviewed event-ticket checkout API:
- authenticates the member and creates an order through `event_ticket_create_order(uuid)`;
- rechecks the order with service-role access;
- checks `accounting_event_ticket_checkout_is_ready(uuid,text,numeric)` before calling the payment provider;
- attaches the provider transaction through the service-role-only `event_ticket_attach_transaction` path;
- validates amount, currency, order-time currency precision, and duplicate-submission protection through `pesapal_submission_started_at`.

## IPN and verification

The reviewed IPN and member verification paths:
- apply bounded authentication/provider-status timeouts (12 seconds and 18 seconds respectively);
- treat the provider's exact pending response `{ "status": "500", "message": "Pending Payment" }` as pending, without changing payment status, accounting, or ticket fulfilment;
- validate merchant reference, tracking ID, amount, currency, and stored transaction linkage;
- process accounting before ticket fulfilment for completed event-ticket payments;
- return retryable server errors when accounting or fulfilment cannot complete;
- keep the donation processing path separate from event-ticket processing.

The timeout covers the provider response-body read. A timeout occurs before a transaction status update. The verify endpoint returns a retryable/unavailable response when provider status cannot be confirmed.

## Accounting outcome handling

The reviewed outcome helper accepts a completed payment only when the accounting journal was created and posted. Reversals are routed to manual review only when the accounting processor explicitly indicates `requires_review` and `automatic_reversal === false`.

## Remaining end-to-end tests

Not yet proven by a real Sandbox lifecycle:
1. successful checkout submission and provider redirect;
2. pending response followed by later completion;
3. IPN completion and accounting journal posting;
4. ticket issuance and attendee registration exactly once;
5. duplicate IPN/verify idempotency;
6. provider timeout and retry;
7. failed/cancelled payment;
8. reversal and manual-review handling;
9. donation flow regression check.

No live payment, production call, deployment, or database write was part of this static review.
