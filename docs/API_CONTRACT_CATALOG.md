# BelieversMeet — API and Edge Function Contract Catalogue

**Source date:** 15 December 2026  
**Vercel route source baseline:** Staging commit c56312f9340277c75a2ca2aa6114f67e72340f8e.  
**Supabase Edge Function state:** live BelieversMeet-Staging project namosoubpvwbspuczzqj; versions reported at inspection time.

The API surface has two layers: Vercel Node.js HTTP routes in api/ and Supabase Deno Edge Functions under /functions/v1/. This catalogue distinguishes tracked Vercel source contracts from currently deployed Edge Function versions.

## 1. Vercel API routes

### POST /api/pesapal-checkout — donation checkout

- Authentication: optional bearer session; supports guest giving and authenticated members. If a member has a church affiliation, server rules determine the permitted receiving church.
- JSON request fields: amount, currency (defaults to UGX; currently UGX/USD), category, payer_name, payer_email, payer_phone, payer_country, church_id.
- Category allowlist in source: Tithes, Offerings, Building Fund, Missions & Outreach, Special Seed.
- Server validations: amount/currency precision, donor contact fields, valid country, receiving-church approval, merchant configuration and same-deployment callback/IPN URLs.
- Success fields: success, redirect_url, order_tracking_id, merchant_reference.
- The response creates/returns a pending checkout. It is not payment completion.

### POST /api/pesapal-verify — donation status verification

- JSON request fields: merchant_reference, order_tracking_id.
- Merchant reference format: BM-GIVE-[UUID] (case-insensitive).
- Result fields observed: success, verified, status, merchant_reference, order_tracking_id, amount, currency, payment_status_saved, accounting_capture_pending.
- Statuses remain distinct: COMPLETED, PENDING/PROCESSING, FAILED, REVERSED and INVALID/provider review. Pesapal HTTP 200 / status 500 / Pending Payment is non-terminal.

### GET or POST /api/pesapal-ipn — Pesapal notification receiver

- Authentication: provider callback endpoint; browser session is not required. The endpoint validates the notification shape and then asks Pesapal for authoritative status.
- Parameters accepted from query string or JSON body: OrderNotificationType, OrderTrackingId, OrderMerchantReference.
- Expected notification type: IPNCHANGE.
- Output fields: success, message or error.
- An IPN is a prompt to verify. The handler checks saved transaction identity, church credentials, tracking ID, merchant reference, amount and currency before accepting a status change.

### GET or POST /api/pesapal-settings — authorised church merchant setup

- Authentication: required bearer JWT, independently validated by Supabase Auth.
- GET query: church_id.
- POST JSON: church_id, action and action-specific values.
- Location action: action=update_location with latitude, longitude, location, address; coordinates must be a complete pair.
- Merchant setup action: action=save_settings (default when omitted) with pesapal_consumer_key, pesapal_consumer_secret, pesapal_env (sandbox/live). Only approved churches may configure merchant payments.
- Access: active Church Admin for the church or allowlisted Platform Super Admin as checked by the server.
- Response fields observed: success, connection_status, secret_configured, callback_url_configured, ipn_status, ipn_created and matching_ipn_count.
- Credentials are not returned in plaintext. Preview rejects a live merchant environment.

### POST /api/pesapal-event-ticket-checkout — paid ticket checkout

- Authentication: required bearer JWT; the caller is resolved with Supabase Auth and passed as user context to the checkout-order RPC.
- JSON request fields: event_id (required UUID), payer_phone (optional; profile phone fallback), payer_country (optional; defaults to UG).
- Environment gate: Vercel Preview only and EVENT_TICKET_CHECKOUT_ENABLED=true plus EVENT_TICKET_ACCOUNTING_READY=true.
- Server validations: buyer ownership, event/ticket eligibility, church merchant, amount/currency/precision snapshot, IPN/callback configuration, deferred-revenue readiness and idempotency state.
- Response fields observed: success, order_id, merchant_reference, redirect_url, amount, currency, payment_status, ticket_status, retryable, contact_finance and persistence_warning.
- A submission that may already have reached Pesapal must not be resubmitted as a new payment.

### POST /api/pesapal-event-ticket-verify — ticket verification/fulfilment

- Authentication: required bearer JWT; buyer must match the saved ticket order.
- JSON request fields: merchant_reference, order_tracking_id.
- Environment gate: Preview only and EVENT_TICKET_ACCOUNTING_READY=true. Verification can remain available for recovery even when new checkout is paused.
- Validates order/transaction ownership, ticket payment method, provider tracking ID, merchant reference, amount, currency and saved precision snapshot.
- Results include success, verified, provider payment status, ticket status and amount/currency values. Completed payments remain held if the deferred-revenue accounting result is not accepted.

### GET /api/youtube-search?q=... — YouTube Data API proxy

- Authentication: direct Vercel GET route does not require a bearer token; API key remains server-side.
- Query: q, non-empty string.
- Result: normalized video array with id, videoId, title, description, channelTitle, thumbnail, publishedAt and url.
- Errors include missing query, missing server API key, upstream failure or invalid upstream response.

## 2. Live Supabase Edge Functions

The live Staging project reported six ACTIVE functions:

| Function | Version | JWT gateway check | Method/request | Purpose |
|---|---:|---|---|---|
| member-signup | 12 | Off; function enforces origin/input/rate limits | POST JSON: fullName, email, password, joinCode, optional referralSource | Member account creation and join-code validation. |
| notification-dispatch | 2 | Off; withSupabase auth=secret | POST; optional ?limit= (clamped 1–50) | Internal outbox worker for email, digests and browser push. |
| notification-push-config | 2 | On | POST with bearer JWT; no JSON body | Returns public VAPID key to eligible active/unblocked account. |
| youtube-search | 3 | On | POST JSON: q (1–200 characters) | Authenticated search proxy to Vercel YouTube route. |
| agora-token | 2 | On | POST JSON: invitationId UUID | Issues direct-call RTC token only to a participant in an accepted invitation. |
| group-agora-token | 6 | On | POST JSON: sessionId UUID, optional mediaRole (camera or screen), screenShareId for screen mode | Checks active group-call membership and issues RTC token. |

### Edge Function contract notes

- member-signup is public by design because it creates a new account. It applies an explicit BelieversMeet origin allowlist, JSON content-type/size checks, name/email/password/join-code validation, a referral-source allowlist and HMAC-based IP rate-limit fingerprinting. The deployed Staging source currently checks for exactly eight password characters plus lower-case, upper-case, number and symbol classes; keep frontends aligned with that actual contract.
- notification-dispatch uses secret authentication, not end-user JWT authentication. It claims a bounded batch from the private delivery queue, sends configured Resend email/digest and Web Push messages, then records attempts through a completion RPC. The function being ACTIVE does not prove provider secrets are configured or that notifications have been delivered.
- notification-push-config returns only the VAPID public key; the private key is never returned to the browser.
- Direct-call Agora token lifetime is five minutes in live function source. The function verifies Auth, accepted invitation, participant identity and active/unblocked profiles.
- Group-call token lifetime is five minutes; the function checks the group session and membership, then revalidates authorization immediately before token issuance.

## 3. Server-side configuration names

Names visible in source include:
- Supabase URL and service-role configuration; preview-specific and Production-specific values remain separate.
- Pesapal IPN/callback variables and event checkout readiness flags.
- Agora AGORA_APP_ID and AGORA_APP_CERTIFICATE.
- YouTube YOUTUBE_API_KEY.
- Notification RESEND_API_KEY, NOTIFICATION_FROM_EMAIL, NOTIFICATION_APP_BASE_URL, VAPID_PUBLIC_KEY, VAPID_PRIVATE_KEY and VAPID_SUBJECT.
- Signup MEMBER_SIGNUP_RATE_LIMIT_SALT.

This catalogue documents names only, never their values. Do not place secret values in Git, this handbook, browser code, logs, test reports or screenshots.

## 4. Contract change rules

1. Find every browser/API/Edge Function caller before changing an endpoint.
2. Preserve method, auth mode, JSON field names, response fields and status semantics unless intentionally versioned with all callers updated.
3. Test missing, malformed, unauthorized, cross-church and retry/idempotency cases.
4. For payments, verify provider status and persisted records; never use a success redirect alone.
5. Keep Preview restricted to Sandbox and event-ticket gates closed until payment/accounting acceptance is recorded.
