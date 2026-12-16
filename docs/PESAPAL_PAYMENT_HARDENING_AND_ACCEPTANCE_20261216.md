# Pesapal Payment Hardening and Acceptance — 16 December 2026

## Source and release boundary

- Review ref: `preview/pesapal-payment-hardening-acceptance-20261216`
- Current source head: `9d8da6fdcab4bb70a553a9505828fcd02b28aca0`
- Related timeout review: PR #40, still draft and unmerged.
- Automated validation: GitHub Actions run #967 — 304 tests passed, 0 failed, 0 skipped.
- Latest READY Vercel Preview observed for this ref: `dpl_GJvW9XPMrcL9LWRoAJfKJzxfUeS7`, commit `d297f91c9378b03e0c4796a7611aa10ff8e5b05e`, URL: https://believersmeet-d7m0zxfi1-adoniakasango-3522s-projects.vercel.app.
- That Preview is behind the current source head. The later donation-verification, merchant-settings and regression-test commits do not have a matching READY deployment because Vercel returned the daily build-rate-limit status. Do not treat the earlier Preview as containing the complete current source.
- No merge, Production deployment, live Pesapal charge, environment-variable change or Supabase migration was performed in this tranche.
- The latest event-ticket checkout implementation and its network-timeout regression test were synchronized with the current PR #40 branch before run #967.

## Provider request timeouts

All provider request wrappers keep the AbortController timer active until `response.text()` has completed, not merely until response headers arrive. Timeout errors carry the `PESAPAL_TIMEOUT` code.

| Route | Provider operation | Timeout |
|---|---|---:|
| Donation checkout | Authentication | 12 seconds |
| Donation checkout | Registered IPN list | 12 seconds |
| Donation checkout | IPN registration | 15 seconds |
| Donation checkout | Donation order submission | 18 seconds |
| Donation verification | Authentication | 12 seconds |
| Donation verification | Transaction status | 18 seconds |
| Merchant settings | Authentication | 12 seconds |
| Merchant settings | Registered IPN list | 12 seconds |
| Merchant settings | IPN registration | 15 seconds |
| Event-ticket checkout | Authentication | 12 seconds |
| Event-ticket checkout | Registered IPN list | 12 seconds |
| Event-ticket checkout | IPN registration | 15 seconds |
| Event-ticket checkout | Ticket order submission | 18 seconds |
| Event-ticket verification | Authentication | 12 seconds |
| Event-ticket verification | Transaction status | 18 seconds |
| Shared IPN | Authentication | 12 seconds |
| Shared IPN | Transaction status | 18 seconds |

The shared IPN handler returns HTTP 500 when provider verification times out so Pesapal can retry. It does not alter local payment state on that timeout. Event-ticket checkout distinguishes a timeout before the one-time submission marker (safe retry) from a timeout after the marker (ambiguous; no second order submission).

## Donation idempotency and status semantics

- The private donation attempt ledger is migration `20261215094919_donation_checkout_attempt_idempotency`.
- The live BelieversMeet-Staging migration ledger already contains version `20261215094919`. It was inspected read-only; it was not replayed.
- Browser checkout keeps a stable request ID and reuses the same attempt. The server reserves the attempt and claims the submission lease before sending the order to Pesapal.
- A confirmed pre-submission failure may be retried through the same request ID. Once provider submission may have started, the attempt is finalized as ambiguous/pending and is not automatically submitted again.
- Pesapal's HTTP-200 response containing provider status `500` and message `Pending Payment` remains pending; it is not rewritten as a failure.
- `INVALID` remains distinct from `FAILED`. It is held for review and must not trigger ticket fulfilment or a local failed-payment transition.
- Verification continues to validate merchant reference, tracking ID, currency and amount before applying provider status.

## Remaining acceptance gates

1. Use an authorised Staging test member and Pesapal Sandbox merchant to complete a donation checkout. Record the reference and tracking ID without exposing credentials.
2. Test a pending provider response, recheck the same attempt, duplicate-click/reload handling, verified completion, failure, reversal and invalid/review state. Confirm no duplicate transaction or charge is created.
3. Verify IPN delivery/retry behavior and compare the saved transaction and accounting result with the provider outcome.
4. Test merchant settings with the Preview/Sandbox credentials: authentication, IPN lookup, registration recovery and error display. Do not paste credentials or App Passwords into chat or source.
5. Complete browser acceptance against a Preview built from the current source head when Vercel permits it. The READY URL above is behind the current source head and is not sufficient to certify the later verification/settings timeout changes.
6. Keep event-ticket checkout gated until the receiving church's deferred-revenue accounting readiness and both Preview release flags have been explicitly verified. Do not enable it for Production as part of this review.
7. The branch also carries event invitation and volunteer source/migration work from its parent stack. Those invitation/timezone/volunteer migrations are not present in the inspected Staging ledger; keep those write paths disabled in shared Staging until separately reviewed and approved.

## Safety

- Only Staging was inspected for the migration-ledger check.
- No new migration was applied and no existing migration was replayed.
- No test donation, event-ticket order or real Pesapal payment was submitted as part of this source/CI work.
- PR #40 remains draft; the new Preview acceptance ref is separate and does not retarget or merge any existing PR.
- Production remains untouched.
