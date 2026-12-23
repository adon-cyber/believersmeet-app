# BelieversMeet Event Ticket Multi-Currency

**Status:** Staging migration applied; Preview and browser acceptance remain in progress  
**Database target:** BelieversMeet-Staging only (applied 22 December 2026)  
**Production:** No changes

## Product rule

Event ticket currency is selected per event and is independent of the church's subscription billing currency. A church may price a ticket in any current ISO currency supported by BelieversMeet and enabled in that church's own Accounting currency settings. Changing a subscription currency must not change an event's ticket currency.

Each event retains its published price and currency. Each ticket order snapshots the exact amount, ISO currency code and minor-unit exponent when the order is created. Future currency-catalogue or church-setting changes must not silently reprice a published event or existing order.


## Event draft workflow

Church administrators can save an event privately before all publication details are ready. Drafts are held in the private `private.event_drafts` store, separate from `public.events`; they are not returned by attendee-facing event listings, cannot accept registrations, and cannot create ticket orders or payment attempts. Authorised administrators can list, edit, delete and later publish drafts. Publishing runs the existing secure event-creation validation, including the selected Accounting currency and ISO minor-unit precision. A successful publish creates the public event and removes its private draft. A failed publish leaves the draft available for correction.

The Event Draft schema migration `20261222091102_event_drafts_workflow.sql` has been applied to BelieversMeet-Staging after explicit approval on 22 December 2026. Supabase records version `20261222091102`. It has not been applied to Production.

## Accounting rule

The event ticket's source currency may differ from the church's functional Accounting currency. Paid ticket checkout requires the current currency to remain enabled for that church, a complete event-ticket deferred-revenue mapping, an open accounting period, and an approved exchange rate for the church-local business date when conversion is necessary.

Accounting source-event and payment-time snapshots preserve the original ticket currency and amount. The resulting journal is expressed in the church's configured functional currency; ticket pricing does not change the church's functional currency.

## Payment rule

Church event-ticket revenue continues to use the receiving church's own Pesapal merchant and its own settlement destination. It must not be routed through BelieversMeet's platform subscription merchant.

A separate per-church Pesapal currency capability is required for online ticket checkout. An ISO catalogue entry or Accounting currency enablement is not evidence that a particular church merchant can collect online in that currency.

A Super Admin must record the written Pesapal confirmation reference for the specific church merchant using the audited capability controls. The server then verifies:
- the receiving church is approved and has its own configured Pesapal merchant credentials;
- the event-ticket currency is current and platform-supported in the ISO catalogue;
- the church has enabled the currency in Accounting;
- the Super Admin-verified Pesapal merchant capability remains enabled;
- the ticket price precision and Accounting/FX readiness checks pass.

The capability is checked before Pesapal authentication, transaction attachment or order submission. A missing, disabled or unreadable capability blocks online checkout and fails closed. Existing event prices and ticket records remain intact. A church may use its separately supported, audited manual/offline ticket-payment workflow where enabled.

## Super Admin governance

The private capability ledger records church ID, ISO currency, enablement state, confirmation reference, verifying Super Admin, timestamp and change reason. A private before/after audit table records enable and disable decisions. API roles have no direct table access. Only the Super Admin RPC can change capabilities; only the trusted server service role can check eligibility for checkout.

Disabling a merchant capability blocks new online ticket checkout for that church/currency but does not alter a saved event price, an existing ticket order, another church's capability, church donation settings or platform subscription pricing.

## Current limitations and release gates

- The shared Staging database currently has a functional-currency/accounting implementation that supports UGX/USD as functional currencies. Native ticket currencies may be broader, subject to the approved FX and functional-currency controls.
- KES, TZS, USD or another currency must not be enabled for a church merchant merely because it exists in the ISO catalogue or because the church has enabled it in Accounting.
- Do not enable a merchant currency without written confirmation for that actual church Pesapal merchant, including API 3 acceptance, supported payment methods and settlement arrangements.
- Migration `supabase/migrations/20261222092730_event_ticket_pesapal_currency_capabilities.sql` was applied to BelieversMeet-Staging only on 22 December 2026. Supabase recorded ledger version `20261222092730`; the repository filename is aligned to that exact version. No church currency capability rows were seeded or enabled. Production was not changed.
- Required acceptance includes PostgreSQL 17 migration/runtime tests for draft privacy, two-church isolation, incomplete saves, failed-publish preservation, successful publication and deletion; JavaScript syntax/regression checks; Preview Save Draft/My Drafts/edit/delete/publish browser checks; event price display; verified and blocked merchant currency checkout; manual/offline approval; paid-ticket verification; accounting capture; attendee registration and check-in.
- Do not merge this draft or deploy to Production until the remaining exact-head CI and authenticated browser acceptance gates pass and a separate release approval is recorded. Do not enable an individual church currency without that church merchant's written Pesapal confirmation.

## Merchant verification communications

A private Merchant Verification Communication Centre is being developed for direct Super Admin ↔ Church Admin requests concerning the receiving church's own Pesapal merchant. An authorised Super Admin may open one active request for a church/currency. Active Church Admins of that approved church receive an in-app notification and can reply in Church Dashboard with written Pesapal confirmation and permitted PDF/image evidence. Messages and files are limited to the conversation participants; review status and changes are audited.

Never attach Pesapal credentials, passwords, one-time codes or other secrets. Evidence acceptance is not a currency activation. The existing separate Super Admin capability control still requires the written provider reference and must be used as a distinct audited action before event-ticket checkout can be allowed. This communication workflow is a source-only Draft until its PostgreSQL 17 tests, two-role Preview acceptance and explicit Staging migration approval are complete.
