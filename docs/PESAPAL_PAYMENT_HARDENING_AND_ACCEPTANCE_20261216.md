# BelieversMeet Pesapal Integration and Acceptance — 16 December 2026

## Integrated source candidate

The payment implementation has been selectively incorporated into PR #46, alongside Chat/Profile, the restored Super Admin governance navigation and the Church Admin registration-bound OTP work. The integration includes donation idempotency, bounded provider requests, pending/reversal/invalid status handling, event-ticket checkout timeouts, a server-side event-ticket capability gate and their regression tests.

Only payment-related files are incorporated. Volunteer roster, invitation inbox, timezone workflow HTML/API and candidate volunteer/invitation migrations are excluded. Their own acceptance and database prerequisites remain separate.

## Staging database facts

- BelieversMeet-Staging already records migration `20261215094919_donation_checkout_attempt_idempotency`. The corresponding SQL source is restored into the integrated repository for provenance and future reproducibility. **Do not replay it.**
- Event-ticket order/fulfilment/deferred-revenue foundation migrations are already present in the Staging migration ledger.
- The Church Admin registration challenge migration `20261216170039_bind_church_application_otp_to_registration_challenge` is now applied to Staging, and the matching `church-registration-otp-challenge` Edge Function is ACTIVE v1 with `verify_jwt=false`. Live privilege checks verified private RLS/no direct table grants and service-role-only execution of the challenge issuer.
- Volunteer/invitation migrations remain excluded and unapplied.

## Payment protections included

- Donation checkout uses a stable request ID and private attempt ledger to prevent duplicate submissions.
- Provider timeout wrappers remain active through response-body reading. Authentication and lookup requests use bounded timeouts; provider order submission is separately bounded.
- A timeout before an order could have been submitted can be retried through the same attempt; an ambiguous timeout after submission is not silently submitted again.
- Pesapal's HTTP-200 response containing provider status `500` and message `Pending Payment` remains pending.
- `INVALID` remains distinct from `FAILED` and does not trigger ticket fulfilment or a terminal failed-payment transition.
- Verification checks the merchant reference, tracking ID, amount and currency before updating local payment state.
- Shared IPN verification timeout returns a retryable failure response and does not mutate local status.
- Paid event-ticket checkout UI obtains a no-store server capability response. The server only enables checkout on Preview and only when both `EVENT_TICKET_CHECKOUT_ENABLED` and `EVENT_TICKET_ACCOUNTING_READY` are true. Checkout also rechecks receiving-church deferred-revenue accounting readiness before contacting Pesapal.

## Vercel callback/configuration boundary

BelieversMeet-Staging has branch-scoped Preview settings for its own general Staging origin:
- `PESAPAL_IPN_URL` → `/api/pesapal-ipn`
- `PESAPAL_CALLBACK_URL` → `/giving.html`
- `PESAPAL_EVENT_CALLBACK_URL` → `/event-payment-success.html`

Those URLs must not be copied to a different Vercel Preview branch. The integrated PR #46 Preview requires its own branch-scoped IPN/callback URLs on the PR branch's stable Preview alias. The final general Staging release must use the existing Staging-scoped values on the general Staging alias.

Pesapal environment and merchant credentials remain secret Vercel variables. Their values are not recorded in this document or source. Confirm the configured merchant environment is Sandbox before any payment test.

## Acceptance still required

1. CI passes on the exact current PR #46 integration SHA, including the OTP PostgreSQL 17 runtime tests and payment regression suite.
2. A fresh Preview built from that exact SHA is READY.
3. Opening `giving.html` on that Preview no longer reports a missing `PESAPAL_IPN_URL`.
4. An authorised test member completes a controlled donation through a Pesapal Sandbox merchant.
5. Exercise pending, same-attempt retry, duplicate-click/reload, completed, failed, reversed and invalid/review states; verify no duplicate charge/transaction.
6. Verify IPN retry on provider timeout and confirm no local status mutation on that timeout.
7. Confirm event-ticket capability is returned only when the Preview flags are true and the server-side deferred-revenue preflight permits the selected church/currency.
8. Complete Church Admin OTP inbox/browser acceptance for new and existing-account flows, including stale OTP and replay rejection.

No live charge, Production deployment, Production environment-variable change or Production database operation is authorised by this document. A READY Preview and passing CI are not payment acceptance or release approval.
