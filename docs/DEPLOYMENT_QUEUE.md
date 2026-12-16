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
| #46 | Chat media, profile connections, Super Admin workspace and shared integration | `preview/chat-profile-superadmin-integration-20261216`; latest fully CI-checked PR head at this snapshot: `d8937c16a79c2eddfd9ef8c123b33d3569f3a5d3` | `staging` | Run #157: 79/79 focused tests; run #995: 287/287 repository-wide checks on the same SHA | **Preview eligible when quota clears**, subject to rechecking the live PR head and exact-SHA CI. Documentation commits may advance the head; the condition-watch automation always reads the live head and will not deploy this recorded SHA blindly. |
| #36 | Accounting permissions/workflow acceptance audit | `work/accounting-permissions-acceptance-audit-20261214` / `8f0393b9b1121117cc1ceb1f7d3f3d37502ca053` | `work/accounting-multicurrency-source-recovery-20261214` | Runs #972/#973 passed 383 tests on this head | Remains in its Accounting stack (#34 → #35 → #36). No automatic deployment. Complete six-role browser acceptance and review the stack integration first. |
| #38 | Church event invitation inbox and timezone-aware volunteers | `work/church-invitations-volunteer-20261215` / `9b7ca97f6894dc8db52ae3b2e11662ddbd664f5c` | `staging-preview/pesapal-idempotency-e2e-20261215` | Run #891 passed 324 tests on this head | Preview for visual/page-load review only after explicit queue review. Candidate invitation/timezone/volunteer schema is absent from shared Staging; volunteer writes remain feature-gated. Do not run functional writes against shared Staging. |
| #40 | Event-ticket Pesapal request timeouts | `work/pesapal-event-ticket-network-timeouts-20261215` / `75607397e34a47d436328c364285e3786bc136a6` | `staging-preview/pesapal-idempotency-e2e-20261215` | No GitHub Actions run for this PR/base; source-level assertions reported 5/5 | No automatic deployment. Add/enable appropriate CI coverage, then run Pesapal Sandbox lifecycle acceptance on an eligible Preview. No live payment. |

All four PRs are open and draft as of this snapshot. Recheck the live PR status and SHA before every action; this document is not a substitute for current repository state.

## 4. Automatic deployment rule — PR #46 only

The scheduled condition-watch task may create one **Preview** deployment when all of the following are true:

- PR #46 remains open and targets `staging`.
- The current PR head is still on `preview/chat-profile-superadmin-integration-20261216`.
- The focused Chat/Profile/Super Admin regression workflow and the repository-wide JavaScript/payment regression workflow both completed successfully for the exact current head SHA.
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
