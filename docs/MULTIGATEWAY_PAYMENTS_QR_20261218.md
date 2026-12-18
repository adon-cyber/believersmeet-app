# BelieversMeet Multi-Gateway Payments, Embedded Checkout and QR — 18 December 2026

## Scope and release boundary

This feature branch extends the integrated BelieversMeet Preview source line. It is a Staging-first review candidate only.

- The live project checked for this work was **BelieversMeet-Staging** (namosoubpvwbspuczzqj).
- Read-only inspection found neither payment_gateway_credentials nor gateway_payment_attempts, and the two payment foundation migrations are not recorded in the Staging migration ledger.
- The candidate migrations are 20261218150000_multi_gateway_payment_qr_foundation.sql followed by 20261218160000_provider_neutral_payment_accounting.sql.
- Neither migration has been applied to Staging. No Staging data or schema, Vercel settings, aliases, or Production resources were changed during source implementation.
- No live payment or real-money test was performed.
- Additional read-only architecture inspection confirmed the current church Accounting model is explicitly tenant-scoped: `accounting_accounts`, `accounting_journals`, `accounting_journal_lines` and `accounting_source_events` require `church_id`, and their read policies use church financial permissions. `church_invoices`/`church_payments` are customer billing records; `subscription_events` is an event history, not a platform general ledger.
- Staging has `private.platform_admins` with RLS enabled and no direct `anon`/`authenticated` table privileges, plus the existing authenticated `public.is_super_admin()` SECURITY DEFINER authorization function with an empty search path. No private platform finance accounts, journals, source events or settlement tables exist.
- The current `church_payments_provider_check` still permits only `pesapal`; the pending migration is responsible for widening this to candidate providers. Do not activate provider code against Staging before the migration is reviewed and applied.

Do not enable the new payment experience until the Preview environment has its test credentials, required database migrations, provider webhook configuration, and exact-SHA browser acceptance.

## Provider decision

The target provider set is:

1. **Flutterwave** for embedded alternative checkout, platform subscriptions, Uganda mobile-money collections and card payments.
2. **MCashPay** as the preferred lower-fee Uganda provider once its merchant API verification contract is available.
3. **Pesapal** remains enabled for existing church donations and is now also implemented as a separate platform-owned subscription provider when BelieversMeet's own Sandbox/live merchant configuration is present.

Provider fees are charged per transaction, even where there is no setup or monthly fee. The provider-published fee pages are subject to change and must be reconfirmed with the merchant account before launch.

## Implemented source in this branch

### Flutterwave donations

- api/flutterwave-donation-checkout.js verifies the Supabase user if a bearer token is supplied, derives the member's linked church from the trusted profile, and otherwise validates the selected approved receiving church for guest giving.
- The server reserves a payment attempt through create_gateway_payment_attempt before returning checkout details. The amount, currency, merchant reference and payer email are hashed on the server for Flutterwave's payload checksum.
- giving.html opens Flutterwave Inline checkout in the page and submits the callback transaction ID to api/flutterwave-verify.js. The browser callback never marks a transaction paid.
- api/flutterwave-webhook.js checks the configured verif-hash and re-queries Flutterwave using its server-side secret before changing any payment state.
- The verification library compares transaction ID, merchant reference, exact amount and currency. It preserves pending states, records terminal failures, and routes donation accounting capture through the payment-gateway accounting RPC.

### Flutterwave platform subscriptions

- subscription.html provides a Church Admin subscription and billing screen, including current status, trial/period end dates, monthly or annual billing, invoice preview and embedded Flutterwave checkout.
- api/flutterwave-subscription-checkout.js requires an active, unblocked Church Admin and uses platform-level credentials. It does not use a church's donation credentials.
- The invoice is produced by create_my_subscription_invoice. The migration reuses an outstanding invoice rather than duplicating it, calculates the authoritative member count and pricing from the database, and applies the existing 20% annual discount.
- Subscription completion updates the platform-side church_payments, invoice and subscription records only after Flutterwave transaction verification. Donation and subscription references/purposes remain separate.
- The Church Admin can request an invoice while the trial or current paid period is still active; the next billing period is calculated from the existing period end, not from an arbitrary browser date.

### Platform-owned Pesapal subscriptions

- Platform billing uses only `PESAPAL_PLATFORM_CONSUMER_KEY` and `PESAPAL_PLATFORM_CONSUMER_SECRET`; it never reads or reuses a church's donation Consumer Key/Secret.
- `api/pesapal-subscription-checkout.js` authenticates the active Church Admin, creates/reuses the database-calculated subscription invoice, then reserves one Pesapal subscription payment through the provider-neutral reservation RPC.
- The merchant reference prefix is `BM-PES-SUB-`. The invoice row is locked inside the shared reservation function, and a second provider attempt is rejected while an earlier payment remains pending.
- `api/pesapal-platform-ipn-setup.js` is Preview-only and Super Admin-protected. It lists/reuses or registers the exact deployment IPN URL. It returns the IPN ID only; the ID must then be saved securely in Vercel Preview as `PESAPAL_PLATFORM_IPN_ID`.
- The order uses `redirect_mode: PARENT_WINDOW` and loads Pesapal's trusted HTTPS payment URL in a BelieversMeet modal iframe. Pesapal documents that its payment URL may be loaded inside an iframe and that the parent-window mode returns the callback into the immediate parent window.
- The callback and IPN include the order tracking ID and merchant reference, not proof of payment. Both handlers call the server-side `GetTransactionStatus` endpoint and compare the exact order reference, tracking ID, amount and currency before completing the invoice.
- Repeated callback/IPN delivery is idempotent. Pending states remain pending; a failed payment closes that attempt; reversals and conflicting status after completion are flagged for finance review without silently downgrading the completed invoice or subscription. Retryable IPN processing failures return HTTP/acknowledgement status 500 so Pesapal can retry.
- `subscription.html` asks the server which platform providers are configured and only displays enabled choices. Pesapal remains hidden until BelieversMeet's own Preview credentials, callback/IPN URLs and registered IPN ID are configured.
- The Pesapal status-check endpoint now requires a valid active Church Admin session and scopes the reference lookup to that admin's church. The page saves the order tracking ID and re-checks a saved attempt when the admin returns later, including after closing the browser while Pesapal IPN completes in the background.

### Pesapal embedded donation checkout

- api/pesapal-checkout.js continues to create and reserve Pesapal orders through the existing idempotent flow.
- The order request now sets redirect_mode to PARENT_WINDOW, as documented by Pesapal for iframe checkout.
- giving.html loads the validated Pesapal redirect URL in a BelieversMeet-branded iframe modal. Closing the modal does not mark the transaction failed or clear the stored payment attempt; the donor is directed to check the same payment reference.
- Pesapal callback and IPN processing still call the server-side transaction-status verification path. A callback URL alone is never treated as proof of payment.
- Existing Pesapal pending-response handling, bounded requests, donation idempotency, ticket-payment separation and accounting capture must remain unchanged.

### Church giving QR

The Church Dashboard can generate and download:
- A reusable church giving QR that opens the public giving page for that church.
- A prefilled giving QR with a fixed amount, currency and giving category for an offering/campaign.

The QR encodes a BelieversMeet URL; it does not contain a payment secret, mark a transaction paid, or bypass checkout. The donor reviews the details, chooses an available provider and completes the normal verified checkout.

**Important distinction:** this is a BelieversMeet checkout QR, not yet an MCash wallet-native transaction QR. Flutterwave's published regional payment-method matrix lists Uganda's options as card and Uganda mobile money; its QR channel is listed for Nigeria's NQR route, not Uganda. Native in-app QR payments must only be exposed where the provider confirms they are enabled for the merchant's Ugandan account.

## MCashPay integration gate

MCashPay is the planned second gateway, but it is deliberately **not selectable and not allowed to settle a payment yet**.

The public MCashPay site currently advertises MTN/Airtel mobile money, QR payments, a REST API and no setup fee. Its FAQ advertises transaction pricing of 2.5% for mobile money, 1.5% for bank transfers and 1% for wallet payments. The public sample only shows a request to POST https://pay.mcash.ug/v1/payments with an API key and amount/currency/payment-method/phone/reference fields.

The publicly accessible information inspected for this review does not provide the full response schema, authoritative status-verification endpoint, webhook signing/verification contract, sandbox base URL, retry/idempotency rules or QR payload/expiry semantics. The linked developer portal (docs.mcashpay.com) could not be retrieved during this review. Those details are required before implementing a safe settlement path. We must not infer a verification URL or trust a browser redirect as proof of payment.

Until MCashPay supplies its current merchant API package and sandbox credentials:
- Its option remains hidden from donor checkout.
- No payment attempt can be reserved as an MCashPay transaction by the current reservation RPC.
- The database's future-provider allowance is not an activation switch.
- Do not store merchant keys, request money, accept callback-only success, or create a live settlement record for MCashPay.

Required vendor hand-off: current API specification/OpenAPI or Postman collection; sandbox API base URL and credentials; sample create-payment and status-verification responses; webhook callback examples and signature rules; idempotency and duplicate-notification semantics; QR generation and expiry rules; supported collection/settlement currencies; merchant settlement and reversal/refund rules; confirmation of the contracting legal entity and applicable Bank of Uganda authorisation.

## Security and environment configuration

The candidate uses these server-side environment variables:
- PAYMENT_CREDENTIALS_ENCRYPTION_KEY: exactly 32 bytes, encoded as 64 hex characters or base64url. Used for AES-256-GCM encryption of church gateway secrets.
- FLUTTERWAVE_PLATFORM_PUBLIC_KEY
- FLUTTERWAVE_PLATFORM_SECRET_KEY
- FLUTTERWAVE_PLATFORM_WEBHOOK_SECRET
- PESAPAL_PLATFORM_CONSUMER_KEY
- PESAPAL_PLATFORM_CONSUMER_SECRET
- PESAPAL_PLATFORM_ENV (must be `sandbox` in Preview; Production requires `live`)
- PESAPAL_PLATFORM_IPN_URL (the exact Preview origin plus `/api/pesapal-subscription-ipn`)
- PESAPAL_PLATFORM_CALLBACK_URL (the same Preview origin plus `/subscription.html`)
- PESAPAL_PLATFORM_IPN_ID (the IPN ID returned by the protected setup endpoint and then saved in Vercel Preview)

Preview/Staging must use test/sandbox credentials only. Production credentials are neither requested nor configured by this work. Platform subscription credentials are distinct from per-church donation credentials. Secret keys and webhook secrets are never returned to the browser. Platform Pesapal checkout fails closed until the platform Consumer Key/Secret, callback/IPN URLs and registered IPN ID are present. Never use a church's Pesapal Consumer Key/Secret for a platform subscription.

Each church that uses Flutterwave must configure its own test merchant credentials through the authenticated Church Admin payment settings screen. The webhook endpoint must be registered in the relevant Flutterwave sandbox merchant account. For a Preview deployment, the webhook URL must use that exact Preview origin.

For platform Pesapal, an authorized Platform Super Admin can call `POST /api/pesapal-platform-ipn-setup` from the deployed Preview once the platform Sandbox key, secret and exact-origin callback/IPN URLs are present. The endpoint registers or reuses the matching IPN and returns only its ID. Store that ID in the Vercel Preview environment as `PESAPAL_PLATFORM_IPN_ID`; do not put platform credentials in church settings or send secrets in chat.

The complete step-by-step Vercel Preview environment and Super Admin IPN-registration procedure is in `docs/PESAPAL_PLATFORM_SUBSCRIPTION_PREVIEW_SETUP_20261218.md`.

## Required acceptance before Staging rollout

1. Run the complete repository Node regression suite, `tests/multigateway-payment-qr.static.test.cjs`, and `tests/pesapal-platform-subscription.static.test.cjs`.
2. Apply both candidate migrations to a disposable PostgreSQL 17 database and verify table RLS/grants, function ACLs, duplicate request behavior, invoice reuse, provider-specific references and the one-pending-payment-per-invoice rule for both Flutterwave and Pesapal.
3. Reconcile candidate migration definitions against live BelieversMeet-Staging columns, constraints, trigger behavior and accounting RPC contracts. Do not apply either migration if the source is not an exact additive match for the Staging schema.
4. Configure Preview-only Flutterwave test credentials and sandbox webhook. Configure BelieversMeet's own Pesapal Sandbox credentials and exact Preview callback/IPN URLs, run the Super Admin IPN setup endpoint and securely save its returned ID in Vercel Preview.
5. Browser-test signed-in members, guest donors, Church Admins, both subscription provider checkouts, pending/failed/successful checkout, duplicate callbacks/IPNs, mismatched amount/currency/reference/tracking ID, retry handling, iframe close/return, QR scanning on a second device, monthly/annual invoice creation and renewal while a trial or paid period is still active.
6. Confirm church donations post to the receiving church's transactions and giving history; both Flutterwave and Pesapal subscriptions post to platform church-payment/invoice records. Test that these streams never cross.
7. Complete MCashPay sandbox integration and independent verification tests before enabling it in donor checkout.
8. Obtain explicit Staging rollout approval before applying the migrations to the shared Staging database. Production remains out of scope.

## Known implementation gaps

- MCashPay is not yet a live provider adapter; its complete verification/webhook contract is outstanding.
- The current QR implementation opens a prefilled BelieversMeet Giving page. It is not yet a direct MCash/Flutterwave scan-to-pay request.
- Platform-owned Pesapal subscription source is now implemented as a separate adapter: dedicated platform environment variables; protected Preview IPN registration; server-side SubmitOrderRequest; PARENT_WINDOW callback; BelieversMeet iframe checkout; dedicated callback and IPN handlers; server-side GetTransactionStatus verification; exact reference/tracking ID/amount/currency checks; and invoice/payment/subscription settlement. It is not yet available in the user interface because BelieversMeet's platform Sandbox credentials and registered IPN ID have not been configured in Vercel Preview. No credential values were entered or changed during this work. The Church Admin page exposes Pesapal only when all platform settings pass server-side checks. Existing church donation Pesapal credentials and routes remain separate and unchanged.
- Flutterwave and Pesapal browser sandbox flows have not yet been accepted end-to-end. Static source tests do not replace merchant-account tests or browser acceptance.
- Subscription settlement currently records the church invoice/payment status and subscription entitlement, but does not yet post BelieversMeet subscription revenue into a separate platform finance ledger. These receipts must not be journaled into a church's Accounting module; a platform-owned revenue, processor-fee, settlement, refund and reversal accounting workflow is a pre-Production requirement.
- The platform-ledger design proposal is documented in `docs/PLATFORM_FINANCE_LEDGER_DESIGN_20261218.md`. It proposes private platform-owned journals/source events, processor-clearing and fee accounts, settlement reconciliation, deferred subscription revenue recognition, reversals, period controls and Super Admin-only access. This is a design document only; no ledger migration or tables have been created.
- The two candidate SQL migrations remain unapplied. The code must not be treated as Staging-deployed or Production-ready.

## Validation log — 18 December 2026

The following source/database defects were found and corrected during the implementation review:

- The provider-neutral accounting migration initially lacked the statement terminator after the definition of public.accounting_process_gateway_transaction. PostgreSQL would have treated the following ALTER FUNCTION statement as part of the function text. The migration now terminates the function correctly, and the static regression suite checks that boundary.
- Subscription reservation now checks for an existing pending church_payments row after locking the target invoice. A different browser/request ID cannot create a second pending provider order for the same invoice. A same-request retry still reuses its original gateway_payment_attempt. The Church Admin API returns a conflict message instructing the user not to pay again.
- The platform Pesapal subscription verify endpoint now parses standard `Authorization: Bearer ...` headers correctly; a regression assertion prevents the over-escaped parser from returning 401 for valid Church Admin sessions.
- Flutterwave's terminal failed-subscription path now clears the provider-specific localStorage request key, allowing the next checkout to receive a fresh idempotency request ID instead of reusing a closed attempt.
- The Pesapal subscription page now persists the checkout request only while the same attempt is pending; a terminal response removes the saved key without re-saving it. The Flutterwave subscription API now rejects failed/cancelled/reversed attempts as terminal, and the page clears their saved provider-specific retry key so a fresh invoice attempt can be created safely.
- Pesapal status recovery now treats a confirmed cancellation as restartable and clears the saved request key; a previously reversed attempt is explicitly flagged for finance review and remains blocked from another checkout.
- Both Flutterwave and Pesapal subscription settlement paths now apply an atomic `current_period_end` guard. A delayed duplicate callback for an older paid invoice cannot move an already-renewed church back to an earlier subscription period; the callback is accepted as already superseded when a later entitlement period is present.

### Disposable PostgreSQL 17 runtime evidence

Both candidate migrations were applied successfully on the expiring disposable Neon PostgreSQL 17 branch bm-multigateway-payment-sql-preflight-20261218, based on the BelieversMeet accounting replay baseline. This is a replay/fixture test environment, not a byte-for-byte clone of the current Supabase Staging database.

Synthetic fixture tests confirmed:

- The annual pricing calculation for 101 active approved members: UGX 361,800 subtotal, UGX 72,360 annual discount, UGX 289,440 total.
- The invoice function reused the same outstanding annual invoice when called again with a different requested billing interval; no second invoice was inserted.
- A repeated subscription reservation with the same request ID reused the exact existing payment reference.
- A different request ID was rejected while the invoice already had a pending payment; no second church_payments record was created.
- A Flutterwave donation reservation created a public.transactions row and a separate gateway_payment_attempt.
- On a verified-completion simulation, the new transaction status trigger recorded payment_completed_at. The provider-neutral accounting RPC created a payment_gateway_transaction / payment_completed source event and a balanced two-line submitted journal.
- The accounting journal-line compatibility triggers populated the required UGX functional-identity native-currency snapshots. The resulting journal passed the native-currency guard and minor-unit precision validation.
- The source-event currency trigger populated the UGX minor-unit exponent as zero.
- RLS was enabled on both new gateway tables; anon and authenticated had no table SELECT privileges. The reservation and accounting-capture RPCs were executable by service_role only, while create_my_subscription_invoice was executable by authenticated and not anon.

This disposable test did not contact Flutterwave or Pesapal, did not send any money, and did not change Supabase Staging. The temporary Neon branch is configured to expire automatically.

The platform Pesapal reservation extension was then applied to the same disposable PostgreSQL 17 branch. Synthetic fixture checks confirmed a `BM-PES-SUB-` reference, one `church_payments` row using provider `pesapal`, same-request idempotent reuse, and rejection of a second request ID while the invoice already had that pending Pesapal payment. The existing fixture's earlier pending Flutterwave payment was closed as failed inside this disposable database only to isolate the Pesapal reservation scenario.

### Vercel Hobby function-count hardening

- The first post-build deployment reached Vercel's deployment step but failed with `exceeded_serverless_functions_per_deployment`: the Hobby plan allows at most 12 serverless functions per deployment and the initial payment candidate exceeded that limit.
- The 11 new payment HTTP handlers were moved into `lib/payment-api-handlers/` and are dispatched from one serverless entry point, `api/payments.js`. Eleven exact Vercel rewrites preserve the existing public `/api/...` URLs and original query parameters.
- The branch now contains **9 API JavaScript entry points**, below the Hobby limit of 12. A static regression test checks every payment rewrite, dispatcher mapping, moved handler, relative import resolution and unchanged request/query passthrough.
- The consolidation is in source control but has not yet been exercised in a deployed Preview. Vercel's latest commit status still reports the account's daily deployment rate limit; no quota workaround was attempted.

### GitHub CI

- PR-triggered Staging JavaScript syntax/static regression workflow passed on payment branch head `94577bab75b8afd55e4961ca967a1607748585bd`: **415 tests passed, 0 failed**.
- Latest push-triggered Staging JavaScript syntax/static regression workflow passed on payment branch head `3a024e4d4ca53a74dd602baa8638fc59009c1cd1`: **416 tests passed, 0 failed**. The expanded suite covers the standard Bearer parser, correct failed-checkout retry cleanup, and monotonic subscription-period settlement for both gateways.
- Latest push- and PR-triggered Staging JavaScript syntax/static regression workflows passed on payment branch head `61e65432d45c058e79b454638cda5efec75fa88a`: **417 tests passed, 0 failed**. The expanded suite additionally verifies terminal retry cleanup for Pesapal and closed-attempt rejection on Flutterwave.
- Latest push- and PR-triggered Staging JavaScript syntax/static regression workflows passed on payment branch head `72776951bdc95ecb36d515088538444d87333355`: **418 tests passed, 0 failed**. The expanded suite also verifies Pesapal cancellation recovery and reversed-payment finance-review gating.
- The matching push-triggered JavaScript/static regression workflow also passed on that exact head. This includes the platform Pesapal, subscription recovery and API dispatcher rewrite tests.
- The separate Church Registration OTP challenge PostgreSQL workflow also passed on that exact head; it remains separate from payment runtime evidence.

### Still outstanding

- Direct schema/constraint comparison and explicit migration review against the current Supabase Staging project are still required before application. The disposable Neon replay baseline is older than the live Staging schema.
- A fresh read-only Staging preflight on 18 December confirmed: `gateway_payment_attempts` and `payment_gateway_credentials` are absent; neither candidate migration version is in `supabase_migrations.schema_migrations`; and the current `church_payments_provider_check` allows only `pesapal`. No Staging migration was applied.
- Preview-only Flutterwave platform/per-church test credentials and webhook configuration are not yet set.
- BelieversMeet platform Pesapal Sandbox credentials, callback/IPN URLs and registered Preview IPN ID are not yet configured. The new setup route has not yet been exercised against the platform merchant Sandbox.
- End-to-end browser tests and actual Flutterwave/Pesapal sandbox transaction, callback and IPN lifecycle tests remain open.
- MCashPay remains disabled pending vendor API verification/webhook/idempotency/QR documentation and sandbox access.
- The original Hobby function-count blocker is addressed in source (9 API entry points, limit 12). The latest exact-commit deployment is still absent because Vercel reports the account's daily deployment rate limit; the function consolidation has not yet been exercised in deployed Preview.

## Provider references reviewed

- MCashPay FAQ: https://pay.mcash.ug/faqs
- MCashPay public API sample: https://pay.mcash.ug/
- Flutterwave Uganda pricing: https://www.flutterwave.com/ug/pricing
- Flutterwave Uganda payment channels: https://flutterwave.com/ug/support/payment-methods/payment-channels
- Flutterwave Inline documentation: https://developer.flutterwave.com/docs/collections-inflow/inline
- Flutterwave checksum documentation: https://developer.flutterwave.com/docs/checksum
- Pesapal API 3.0 SubmitOrderRequest: https://developer.pesapal.com/how-to-integrate/e-commerce/api-30-json/submitorderrequest
