# Notification Dispatcher (Staging)

This Edge Function processes the private notification outbox. It is intentionally **not scheduled or provider-enabled yet**.

## Authentication

The function uses `@supabase/server` with `auth: "secret"`. Supabase's platform JWT verification is disabled for this function; the wrapper validates the project's default secret API key from the `apikey` request header. Do not expose that key in the browser.

The database claim/complete/revoke RPCs grant execution only to the Postgres `service_role`. They do not rely on `auth.jwt()`, because the newer Supabase secret API keys are not JWTs.

## Staging Edge Function secrets

Configure these values in **BelieversMeet-Staging → Edge Functions → Secrets** only:

- `RESEND_API_KEY`: Resend API key for the Staging sender.
- `NOTIFICATION_FROM_EMAIL`: verified sender identity, e.g. `BelieversMeet <notifications@your-verified-domain>`.
- `NOTIFICATION_APP_BASE_URL`: HTTPS origin for the Staging app. The function only creates same-origin links.
- `VAPID_PUBLIC_KEY`: Web Push VAPID public key; this value is later exposed to the signed-in browser through an authenticated preference/config RPC.
- `VAPID_PRIVATE_KEY`: Web Push VAPID private key; keep it server-side.
- `VAPID_SUBJECT`: valid `mailto:` or HTTPS service contact for the VAPID application server.

The function checks configuration **before claiming jobs**. If email is not configured, email and digest rows remain queued. If push is not configured, push rows remain queued. Missing all providers returns HTTP 503 without consuming any queue work.

## Behaviour and safeguards

- Email uses Resend's HTTPS API; delivery payloads contain a generic message and a same-origin link, not message text, prayer/counselling content or private attachments.
- Daily and weekly digest rows for each user are grouped into one email per claimed batch.
- Push uses Web Push / VAPID. Lock-screen payloads are generic and link back to the app.
- Device endpoints returning permanent 404/410 responses are revoked and their endpoint/key material is cleared.
- Transient provider failures are settled as retry; the database applies bounded exponential backoff. Permanent provider rejections are settled as failed.
- The function returns counts only. It does not log email addresses, endpoints, keys, payloads or notification content.

## Activation gate

Before deploying or scheduling this function:
1. Configure the Staging-only secrets above and verify the sender domain with Resend.
2. Ensure the project's default Supabase secret API key exists and is not used in Vercel or browser code.
3. Add the Settings consent and browser service-worker subscription UX using the VAPID public key.
4. Deploy the function to BelieversMeet-Staging and test with two separate Staging accounts.
5. Enable `pg_net` and schedule a frequent cron invocation that sends the Supabase secret key only in the `apikey` header, preferably loaded from Vault. Do not put the key directly in a committed SQL migration.
6. Verify successful email/push, opt-out, unsubscribe, digest windows, expired devices, retry and duplicate-completion handling.

No provider request is made by merely deploying the function; a scheduler or authenticated secret-key caller is required.
