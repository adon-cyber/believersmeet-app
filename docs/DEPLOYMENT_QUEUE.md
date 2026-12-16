# BelieversMeet Deployment Queue

**Updated:** 16 December 2026 (Africa/Kampala)  
**Repository:** `adon-cyber/believersmeet-app`  
**Purpose:** Keep an exact, auditable list of changes waiting for Vercel deployment capacity. This queue is separate from the product roadmap and does not itself authorise merging, migration application, alias changes or Production release.

## 1. Deployment policy

1. **Preview first.** While the Vercel daily deployment API limit is blocking builds, development and CI continue. When capacity returns, create Preview deployments for eligible review candidates so they can be tested.
2. **Exact SHA only.** Before deploying, read the current PR head SHA and verify that the required GitHub Actions checks passed for that exact SHA. Do not use an older READY Preview as evidence for newer source.
3. **No duplicate builds.** If a deployment for the exact SHA already exists and is READY or still building/queued, inspect it rather than creating another.
4. **Never auto-promote.** A Preview deployment must not receive the general Staging alias. The `staging` target, alias reassignment, Production target, merge, promotion and rollback all require a separate deliberate release decision.
5. **No backend rollout by deployment automation.** Do not apply Supabase migrations, deploy Edge Functions, change Auth/Storage settings, feature flags, environment variables or payment configuration. Do not run test writes against shared Staging.
6. **Keep known blockers visible.** A green CI result does not mean browser acceptance, payment Sandbox acceptance, database rollout readiness or release approval.

## 2. Current Vercel blocker

The Vercel project `believersmeet-app` (project ID `prj_3To323LfYDXJHcdh5IUbcuSlo0PM`) rejected a fresh deployment request with HTTP 402, resource `api-deployments-free-per-day`, reporting more than 100 deployments and a 24-hour retry window. Do not bypass the quota, change billing, alter ignored-build rules or repeatedly submit deployment requests while the limit remains active.

The familiar general Staging URL currently resolves to an older deployment/source commit `f5731ad958f23727101d179f632b23f75ecd0eff`. It is not a current release-candidate URL.

## 3. Active review candidates

| PR | Workstream | Current branch / head | Base | Latest verified checks | Queue decision |
|---|---|---|---|---|---|
| #46 | Chat media, profile connections, Super Admin workspace and integrated Church Admin OTP hardening | `preview/chat-profile-superadmin-integration-20261216` / live PR head must be read at run time; code-bearing OTP challenge commit `e16d100a94d8a15001d9af0c704f26256fe58b1d` | `staging` | On code-bearing commit: run #194 **82/82** focused; run #1029 **290/290** repository-wide; run #11 **PostgreSQL 17 challenge runtime PASS** (prior-OTP rejection, valid consumption, replay, email mismatch, expiry, rate limits, table privacy and issuer grants). Documentation-only follow-ups require a new exact-head run of all checks before auto-deployment. | **Only automatic Preview candidate.** Daily condition-watch task re-reads the live PR head and requires all three workflows to pass on the exact SHA. No duplicate deployments, aliases, Staging target, merge, DB migration or Edge Function deployment. Current recent READY deployments are older SHAs and do not constitute current-head acceptance. |
| #36 | Accounting permissions/workflow acceptance audit plus live role-change refresh | `work/accounting-permissions-acceptance-audit-20261214` / `a7d7df288e6e6215a5a3f323d9cbd447b7a0e669` | `work/accounting-multicurrency-source-recovery-20261214` | Run #1018: **384/384** tests, zero failures, on exact head | Remains in Accounting stack (#34 → #35 → #36). New source-only migration `20261216153000_accounting_financial_role_realtime_refresh.sql` privately notifies the affected member on role grant/revoke and reloads Accounting permissions. Migration is **not applied to Staging**. No automatic deployment; six-role/two-account browser acceptance and stack integration remain manual. |
| #38 | Church event invitation inbox and timezone-aware volunteers | `work/church-invitations-volunteer-20261215` / `9b7ca97f6894dc8db52ae3b2e11662ddbd664f5c` | `staging-preview/pesapal-idempotency-e2e-20261215` | Run #891: **324/324** tests passed on this head | Dedicated branch `preview/event-invitations-volunteer-acceptance-20261216` exists for a controlled **visual/page-load-only** Preview when capacity allows. Candidate invitation/timezone/volunteer schema is absent from shared Staging; volunteer writes remain feature-gated. Never perform invitation, timezone or volunteer functional writes against shared Staging. Manual deployment/acceptance only. |
| #40 | Event-ticket Pesapal request timeouts | `work/pesapal-event-ticket-network-timeouts-20261215` / `fc69e5f65fa5cc2243e2cc9e3f3c7a2fea25466e` | `staging-preview/pesapal-idempotency-e2e-20261215` | Run #1004: **300/300** tests passed on exact head; workflow triggers now cover staging-preview/preview PR bases | **Manual Preview candidate when quota clears.** The PR remains on its dedicated staging-preview base. For Vercel, use a separately reviewed `preview/*` mirror/ref of the exact head only after quota availability and deployment-scope review. Then run the Pesapal Sandbox pending/completed/failed/reversed/duplicate-IPN/timeout-retry lifecycle. No live payment; do not alter checkout gates. |

All four PRs are open and draft as of this snapshot. Recheck the live PR status and SHA before every action; this document is not a substitute for current repository state.

## 4. Automatic deployment rule — PR #46 only

The scheduled condition-watch task may create one **Preview** deployment when all of the following are true:

- PR #46 remains open and targets `staging`.
- The current PR head is still on `preview/chat-profile-superadmin-integration-20261216`.
- The focused Chat/Profile/Super Admin regression workflow, the repository-wide JavaScript/payment regression workflow, and the Church Registration OTP challenge PostgreSQL runtime workflow all completed successfully for the exact current head SHA.
- No deployment for that SHA is already READY or in progress.
- Vercel accepts the deployment request.

Use the connected Vercel project above and Git source `adon-cy/believersmeet-app`, the exact PR branch and exact current head SHA. Omit the deployment target so Vercel creates a normal Preview. Verify the returned deployment points to the same SHA and report its URL and state.

If Vercel returns `api-deployments-free-per-day` / HTTP 402, do not retry within the same check; leave the queue blocked for the next daily check. If PR status, branch, required checks or source SHA cannot be verified, do not deploy. If a duplicate exact-SHA deployment exists, inspect it and report its existing state instead.

The automation must never:
- use Vercel target `staging` or `production`;
- assign or change any alias;
- merge or update a Git branch;
- change project settings, ignored build steps, billing, environment variables or secrets;
- apply Supabase migrations or deploy Supabase functions;
- claim browser acceptance or security closure from a READY build alone.

**Security note:** P0.1 remains open. The browser now requires a fresh Church Admin registration OTP, but live Staging inspection found the server RPC guard accepts any recent email OTP claim within 15 minutes rather than a server-issued, registration-bound, single-use challenge. A Preview can support controlled review, but P0.1 must not be marked accepted until that server-side challenge is implemented and tested.

## 5. General Staging release gate

The general Staging URL is a separate release milestone. It may be updated only after:

1. The relevant PRs are deliberately integrated into the `staging` branch in dependency order.
2. CI passes on the final integrated `staging` SHA.
3. Database migration provenance, backup, dependency order, RLS/grants, rollback and data-impact checks are reviewed. No candidate migrations are applied automatically.
4. P0 security and payment gates are accepted; Accounting role and maker-checker acceptance is recorded; feature flags remain correctly scoped.
5. A deliberate Staging-target deployment is authorised and its URL, exact SHA and post-deployment smoke tests are recorded.

Production is never part of this queue. Production release requires a separate release candidate, approval and rollback plan.

## 6. Queue maintenance

Whenever a PR, branch head, workflow result, migration state, Preview deployment or acceptance gate changes, update this file and the release-readiness register. Keep completed items with their deployed SHA and acceptance evidence rather than deleting the history.
