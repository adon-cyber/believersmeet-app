# Notification Dispatcher (Staging)

This Edge Function processes the private notification outbox. It is deployed to BelieversMeet-Staging and is **ACTIVE at version 1**, but it is not scheduled. External delivery is not considered activated until provider configuration, browser consent flows, scheduling and two-account acceptance are verified.

## Authentication

The function uses `@supabase/server` with `auth: "secret"`. Supabase's platform JWT verification is disabled for this function; the wrapper validates the project's default secret API key from the `apikey` request header. Do not expose that key in the browser.

The database claim/complete/revoke RPCs grant execution only to the Postgres `service_role`. They do not rely on `auth.jwt()`, because the newer Supabase secret API keys are not JWTs.

## Staging Edge Function secrets

Configure these values in **BelieversMeet-Staging → Edge Functions → Secrets** only:

- `RESEND_API_KEY`: Resend API key for the Staging sender.
- `NOTIFICATION_FROM_EMAIL`: verified sender identity, e.g. `BelieversMeet <notifications@your-verified-domain>`.
- `NOTIFICATION_APP_BASE_URL`: HTTPS origin for the Staging app. The function only creates same-origin links.
- `VAPID_PUBLIC_KEY`: Web Push VAPID public key; the signed-in Settings page receives it from the separate `notification-push-config` Edge Function. Only this public value is returned.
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

## Current Staging status

- The deployed `notification-dispatch` Edge Function is **ACTIVE, version 1**. Its deployed `index.ts` currently matches the checked-in source.
- No notification job is registered in `cron.job`; the dispatcher is not scheduled.
- The in-app inbox remains active and canonical. Settings saves email mode/time-zone preferences and now exposes explicit browser push enable/disable and owner-scoped device listing/removal controls.
- The separate `notification-push-config` Edge Function is **ACTIVE, version 1, `verify_jwt=true`**. It validates the signed-in user and active/unblocked profile, then returns only `VAPID_PUBLIC_KEY`; it never returns or reads the VAPID private key.
- The Settings page requests Notification permission only after the user presses **Enable**. If the public key is missing/invalid or the browser is unsupported, the button remains disabled and no permission prompt is shown.
- `service-worker.js` displays generic lock-screen text and accepts only same-origin navigation paths. It does not display message bodies, prayer content or attachment details.
- Provider-secret presence must be checked directly in **BelieversMeet-Staging → Edge Functions → Secrets** before activation. The available connector cannot inspect that secret store; a Vault inventory is not a substitute.

## Activation gate

Before scheduling or enabling any external delivery:
1. Configure and verify the Staging-only secrets above; verify the Resend sender domain and ensure the VAPID key pair is valid.
2. Ensure the project's default Supabase secret API key exists and is used only by a trusted server-side caller in the `apikey` header, never in Vercel browser assets or frontend JavaScript.
3. The authenticated public-key endpoint, explicit Settings consent, service-worker subscription, device listing and device-revocation UX are implemented. Configure `VAPID_PUBLIC_KEY` to enable the browser control; do not request browser permission before the user opts in.
4. Run two-account/device Staging acceptance with a deliberately controlled test queue and confirm permission denial, opt-out across devices, unsubscribe, digest windows, expired devices, retry and duplicate-completion handling.
5. Enable/verify `pg_net` and schedule a Staging-only invocation that reads the Supabase secret key from Vault. Do not put the key directly in a committed SQL migration.
6. Confirm the scheduler invokes only the ACTIVE Staging function, provider-ready channels are claimed selectively, and failed/unconfigured channels remain queued.

Deploying the function alone does not send mail or push. With no scheduled invocation, no queued job is processed automatically.
