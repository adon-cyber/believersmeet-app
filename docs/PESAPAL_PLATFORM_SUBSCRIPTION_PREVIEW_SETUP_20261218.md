# BelieversMeet Platform Pesapal Subscription — Preview Setup

**Scope:** Preview only. These steps activate BelieversMeet's own Pesapal Sandbox account for church subscription billing. They do not change per-church donation credentials, Supabase Production, or any Production environment.

## Why this is separate

Church Pesapal credentials belong to the church that receives the donation. A subscription payment belongs to BelieversMeet. Reusing a church's credentials would route the money to the wrong merchant. The platform subscription adapter therefore reads only the `PESAPAL_PLATFORM_*` environment variables.

The subscription page hides Pesapal until the platform credentials, callback URL, IPN URL and registered IPN ID pass the server-side checks.

## 1. Wait for the integrated Preview deployment

The payment branch is `preview/payments-multigateway-qr-20261218` and the draft review is PR #56.

Use the stable integrated Preview hostname that BelieversMeet intends to keep as its general Preview link. Do not register an ephemeral, short-lived deployment URL as the IPN origin. The IPN URL and callback URL must use the same exact HTTPS origin.

## 2. Add Preview-only Sandbox variables in Vercel

Open the BelieversMeet Vercel project, then **Settings → Environment Variables**. Add the following with the environment selector set to **Preview only**:

| Variable | Value |
| --- | --- |
| `PESAPAL_PLATFORM_CONSUMER_KEY` | BelieversMeet platform Pesapal Sandbox Consumer Key |
| `PESAPAL_PLATFORM_CONSUMER_SECRET` | BelieversMeet platform Pesapal Sandbox Consumer Secret |
| `PESAPAL_PLATFORM_ENV` | `sandbox` |
| `PESAPAL_PLATFORM_IPN_URL` | `https://<stable-preview-host>/api/pesapal-subscription-ipn` |
| `PESAPAL_PLATFORM_CALLBACK_URL` | `https://<stable-preview-host>/subscription.html` |

Replace `<stable-preview-host>` with the actual hostname only. Do not include angle brackets, a trailing query string, or a different subdomain in either URL.

Do not paste consumer keys/secrets into GitHub, SQL, browser code, or ChatGPT. Do not set these variables in Production. Save the settings and redeploy the Preview branch so the function environment receives them.

## 3. Register the dedicated IPN from an authenticated Platform Super Admin session

Sign in to the **Preview** deployment as a Platform Super Admin and open the admin workspace. In the browser developer console, run:

```js
(async () => {
  const supabase = window.sbClient || window.supabaseClient;
  if (!supabase) throw new Error('BelieversMeet Supabase client is unavailable.');

  const { data, error } = await supabase.auth.getSession();
  if (error || !data?.session?.access_token) {
    throw new Error('Sign in as a Platform Super Admin first.');
  }

  const response = await fetch('/api/pesapal-platform-ipn-setup', {
    method: 'POST',
    headers: {
      Authorization: 'Bearer ' + data.session.access_token,
      Accept: 'application/json'
    }
  });
  const result = await response.json();
  if (!response.ok || result.success !== true || !result.ipn_id) {
    throw new Error(result.error || 'Pesapal platform IPN registration failed.');
  }

  console.log('BelieversMeet platform Pesapal IPN ID:', result.ipn_id);
  console.log('Environment:', result.environment, '| Newly registered:', result.created);
  return result.ipn_id;
})();
```

The endpoint is disabled in Production and requires the signed-in account to pass the `is_super_admin` permission check. It checks the existing registered IPN list and reuses one matching entry; it does not create a duplicate when the matching endpoint is already registered.

## 4. Save the returned IPN ID in Preview

Copy the returned ID and add it to Vercel as:

- Name: `PESAPAL_PLATFORM_IPN_ID`
- Environment: **Preview only**
- Value: the exact ID returned by the setup endpoint

Redeploy the Preview branch once more. The options endpoint will expose Pesapal on `subscription.html` only after the ID is available to the deployment.

## 5. Acceptance tests before enabling real subscriptions

Use Pesapal Sandbox only. Verify that:
- A Church Admin can create/reuse a monthly and annual invoice while a trial or paid period remains active.
- The iframe loads the platform Pesapal Sandbox checkout without using church donation merchant credentials.
- Closing the iframe leaves the payment pending and does not create another order when the same attempt is reopened.
- Callback and IPN notifications are verified through Pesapal's GetTransactionStatus endpoint.
- A mismatched merchant reference, tracking ID, amount or currency never marks the invoice paid.
- Duplicate callbacks/IPNs are idempotent.
- Pending and failed responses do not activate the subscription.
- A reversal or conflicting status after completion is flagged for finance review and does not silently downgrade the completed invoice.
- Subscription settlement changes the church payment, invoice and subscription records only; no donation transaction or giving-history entry is created.

## Current readiness

The adapter and this setup route are in source control, but no platform credentials or IPN ID have been configured yet. No real or sandbox payment has been attempted. The new payment migrations remain unapplied to shared Supabase Staging until exact live-schema reconciliation and explicit Staging rollout approval are complete. Production remains untouched.
