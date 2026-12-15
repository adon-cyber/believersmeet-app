# BelieversMeet — Integrations, Operations and Releases

## 1. Environments

BelieversMeet uses separate Vercel and Supabase environments.

| Environment | Application target | Database target | Purpose |
|---|---|---|---|
| Local development | Local files / local HTTP server | Explicit development configuration | Safe local feature work. |
| Vercel Preview | Vercel Preview deployment | BelieversMeet-Staging Supabase project | Staging browser and integration verification. |
| Vercel Production | Production alias/domain | Separate Production Supabase project | Public live service. |

The Staging project ref is configured as namosoubpvwbspuczzqj in the code's environment validator. The separate Production project is also explicitly checked by the server helper/build script. Actual keys and full connection strings are secrets/configuration and are intentionally not documented here.

A Vercel deployment can be called Preview even when the Git branch name is not literally staging. Always inspect VERCEL_ENV, deployed commit, environment variables and Supabase project selection.

## 2. Build and configuration

The root vercel.json runs npm run build and serves the repository root. The build script generates js/supabase-config.js using the environment-specific public Supabase URL and publishable key. It rejects unsupported deployment environments and a project URL that does not match the expected environment.

Server-side lib/supabase-admin.js separately resolves the expected Supabase target and service-role secret. It also exposes a user-context client that carries the verified user's access token to preserve auth.uid() in database operations. Do not copy Production keys into Preview or vice versa.

## 3. External services

### Pesapal
Used for donation payments and a separately gated event-ticket payment path. The server authenticates with the church's configured merchant credentials, resolves or registers the IPN URL, submits orders, validates callback/IPN configuration and verifies payment status against Pesapal. Preview is restricted to Sandbox. A provider notification is a signal to verify; it is not itself the final payment result.

Relevant environment configuration names include server-side merchant/IPN/callback settings and feature gates. Examples used by code include PESAPAL_IPN_URL, PESAPAL_CALLBACK_URL, PESAPAL_EVENT_CALLBACK_URL, EVENT_TICKET_CHECKOUT_ENABLED, EVENT_TICKET_ACCOUNTING_READY and PESAPAL_EVENT_SUPPORTED_CURRENCIES. These names are listed for orientation only; this handbook does not contain their values.

### Agora
Direct and group video calling use Agora RTC. Supabase Edge Functions validate the caller/session and return short-lived RTC tokens. The Agora App Certificate is server-only. Calls must be tested with at least two authenticated users and real remote media.

### YouTube
The YouTube Data API key is held server-side by the Vercel proxy route. The browser-side integration searches through the Supabase Edge Function/proxy route and receives a bounded result list. A missing server key or upstream API error must result in a visible unavailable/error state, not a fabricated result.

### Email
Supabase Auth sends account-verification and recovery messages. The Staging design distinguishes Church Admin OTP verification from ordinary member signup. The intended branded sender uses an authenticated BelieversMeet sending domain and a transactional SMTP provider. Sender-domain and provider DNS setup must be completed and verified in the actual provider account; do not invent DNS records or treat a template as proof of delivery. See docs/AUTH_SECURITY_AND_EMAIL_DELIVERY.md.

### Supabase Realtime and Storage
Realtime delivers authorised change notifications for supported features. Storage holds uploaded media and documents and applies bucket/object authorisation. Neither service replaces application authorisation or a privacy review.

## 4. Branch and pull-request discipline

- staging is the integration branch.
- Feature work normally begins from the current staging head and is proposed by a pull request targeting staging.
- main is the Production release branch. Do not use it as the base for ordinary Staging feature work.
- Keep work branches non-destructive and preserve unrelated local modifications.
- Do not force-push or use destructive reset/clean operations as routine repair.
- Review migrations, API contracts, tests and the full diff before merge.
- A work branch is not automatically deployable. A branch intentionally excluded by Vercel's Ignore Build Step may receive a CANCELED deployment record; inspect rules/logs before calling it a build failure.

## 5. Automated and manual verification

The Staging GitHub Actions workflow checks syntax of tracked JavaScript files with Node.js 24 and runs matching Node tests under tests/*.test.cjs. Static regression tests cover selected contracts such as church registration, approval, accounting UI, event registration/ticketing, payments, notifications, privacy and visual behavior.

The workflow is a useful regression gate, not a complete acceptance system. It does not prove:
- Correct behavior for every role in a live browser.
- Responsive layout on all screen sizes.
- Email or push delivery.
- Realtime behavior across separate accounts.
- Remote audio/video quality.
- A successful Pesapal Sandbox transaction and verified IPN.
- Accounting journals and ticket fulfilment on real Staging records.
- Data isolation through an independent penetration test.

Record the exact Vercel Preview URL, deployment identifier, commit SHA, browser/device, test accounts by role (not passwords), actions, results, errors and any database migration state.

## 6. Vercel deployment state checked 15 December 2026

The following facts were verified in Vercel deployment history during the system review:

- Latest READY Production deployment then visible: commit c582755f2c921d5d12001f829d71cf43c2916fa0, from main, created 21 November 2026. Production alias: https://believersmeet-app.vercel.app.
- READY Preview for staging-preview/pesapal-idempotency-e2e-20261215: commit a20d0b779c28a0d19536849b711b3f7b5d70e36c.
- READY Preview for the profile/chat/governance/accounting UI branch: commit f37bdaad5a2f43366bddd30a66850a355c296d74, matching PR #32 head at the time.
- A READY Preview associated with PR #38 was an older commit, 24cebd3e3a5f4297ae801dd0b0450c9f54077440, not the current PR #38 head.

A READY Preview is valid evidence only for its exact commit and environment. It is not the same as a Staging merge or Production release.

## 7. Temporary deployment-capacity constraint

On 15 December 2026, Vercel Hobby's daily deployment allowance had been exceeded. The provider returned api-deployments-free-per-day / build-rate-limit with a retry window reported as 24 hours. No paid upgrade is assumed or recommended. Continue with source review, static tests, SQL contract inspection, documentation and safe Staging read-only checks; reserve future Preview attempts for the most important current commit.

The repository intentionally skips selected work/* branches through Vercel's Ignore Build Step. A CANCELED deployment for such a branch may reflect that intentional skip. Do not disable the ignore rule just to make every work branch deploy.

## 8. Database migration operations

A migration file is an ordered change request, not proof of application. For every target environment:
1. Confirm project identity and environment before running a command.
2. Inventory local migration files and the remote migration ledger.
3. Review exact SQL, dependencies, grants, RLS, triggers, indexes, views and rollback implications.
4. Check current schema state with read-only queries where possible.
5. Back up or establish an approved rollback plan for risky changes.
6. Apply only the specifically approved migration to the intended environment.
7. Verify the resulting schema, function definitions, policies, grants and behavior.
8. Reconcile ledger history only when source SQL and live schema have been independently matched; repairing migration metadata does not execute SQL.

On 15 December 2026, a metadata-only Staging migration-ledger repair was completed for exactly five restored event-ticket migration versions: 20261129170000, 20261129180000, 20261129190000, 20261129200000 and 20261130100000. Their original SQL files were restored and hash-checked before marking the versions applied. This did not execute those migrations or change schema/data. Other historical differences, including 20261130231700, were deliberately left for individual review. Do not generalise this one approved repair into blanket permission to repair/replay migrations.

## 9. Pesapal operational handling

- The browser success/return page is informational. Verify the server-side status and saved transaction record.
- Treat pending and ambiguous responses as pending/needs-status-check; never ask a donor to pay again for the same unresolved reference.
- Treat provider INVALID separately from FAILED; route it for review.
- Verify merchant reference, tracking ID, church, amount and currency.
- For ticket checkout, do not issue a pass until the required accounting outcome is accepted.
- If a timeout occurs after provider submission may have started, the result is ambiguous. Do not resubmit automatically; first query the same reference/status and reconcile with Finance.
- Use Pesapal Sandbox for Preview acceptance. Live merchant credentials and Production payment tests require separately approved release.

## 10. Operational recovery and support

For a suspected defect:
1. Record the page, exact commit/deployment, approximate time and role used.
2. Capture the exact error and correlation/reference ID, redacting personal data and secrets.
3. Determine whether the failure is frontend, server route, Edge Function, database RPC/RLS, Storage, provider or deployment configuration.
4. Use read-only evidence first. Do not make unapproved Production edits or issue duplicate payment/checkout requests.
5. Confirm whether a transaction is pending, terminal or ambiguous before telling the user to retry.
6. Preserve the working tree and known-good backups before changing local files.
7. Document the fix, tests, environment changed and rollback/recovery route.

## 11. Production release gate

A Production release is a separate owner decision. Before it:
- Review/integrate the change into the release branch under the agreed process.
- Confirm exact Staging source and Preview deployment match.
- Pass and record required browser, role, mobile, payment, accounting and security tests.
- Reconcile database migration state and validate the result.
- Verify provider secrets, callback/IPN URLs, email sender and service configuration in the correct environment.
- Confirm a data backup and rollback strategy.
- Record release notes and known limitations.
- Obtain explicit owner authorisation for Production deployment and any Production database operation.

This handbook task is documentation-only. It does not change Vercel settings, Supabase schema/data, environment variables, branches outside the new documentation branch, or Production.