## 1. Deployment policy

1. **One general Staging link for the integrated product.** The user explicitly requested on 16 December 2026 that the next shared link be the familiar general Staging URL with the integrated application and Pesapal—not a collection of partial feature-branch URLs. Individual Preview links may be used for internal workstream review only; they must never be presented as the canonical all-features link.
2. **Exact SHA only.** Before any deployment, read the current source branch and exact SHA and verify the required GitHub Actions checks passed for that same SHA.
3. **No partial release promotion.** Do not point the general Staging alias at PR #46 alone, a payment-only branch, or any other incomplete workstream. Wait for one integrated release candidate on `staging` containing the approved combined scope, especially the Chat/Profile/Super Admin/OTP work and the complete Pesapal donation and event-ticket payment work.
4. **No automatic alias changes.** The general Staging alias is updated only as a deliberate release action after the integrated candidate, payment configuration and acceptance gates are verified. No individual Preview is promoted automatically.
5. **No backend rollout by deployment automation.** Do not apply Supabase migrations, deploy Edge Functions, change Auth/Storage settings, feature flags, environment variables or payment configuration. Do not run test writes against shared Staging.
6. **Keep known blockers visible.** A green CI result does not mean browser acceptance, payment Sandbox acceptance, database rollout readiness or release approval.
7. **Production remains separate.** Production resources, configuration, aliases and deployments are out of scope for this queue.
## 2. Current Vercel blocker

The Vercel project `believersmeet-app` (project ID `prj_3To323LfYDXJHcdh5IUbcuSlo0PM`) rejected a fresh deployment request with HTTP 402, resource `api-deployments-free-per-day`, reporting more than 100 deployments and a 24-hour retry window. Do not bypass the quota, change billing, alter ignored-build rules or repeatedly submit deployment requests while the limit remains active.

The familiar general Staging URL currently resolves to an older deployment/source commit `f5731ad958f23727101d179f632b23f75ecd0eff`. It is not a current release-candidate URL.

## 3. Active review candidates

| PR | Workstream | Current branch / head | Base | Latest verified checks | Queue decision |
|---|---|---|---|---|---|
| #46 | Chat media, profile connections, Super Admin workspace and integrated Church Admin OTP hardening | `preview/chat-profile-superadmin-integration-20261216` / live PR head must be read at run time | `staging` | Code-bearing OTP challenge tests passed on `e16d100a94d8a15001d9af0c704f26256fe58b1d`; every later head requires fresh exact-SHA checks. Dedicated Super Admin governance navigation is restored in `super-admin.html`. | Internal review source only. **Not the final general link.** Do not deploy or promote this PR alone for the shared Staging URL; include it in the integrated Staging candidate with Pesapal. |
| #36 | Accounting permissions/workflow acceptance audit plus live role-change refresh | `work/accounting-permissions-acceptance-audit-20261214` / `a7d7df288e6e6215a5a3f323d9cbd447b7a0e669` | `work/accounting-multicurrency-source-recovery-20261214` | Run #1018: **384/384** tests, zero failures, on exact head | Remains in Accounting stack (#34 → #35 → #36). New source-only migration `20261216153000_accounting_financial_role_realtime_refresh.sql` privately notifies the affected member on role grant/revoke and reloads Accounting permissions. Migration is **not applied to Staging**. No automatic deployment; six-role/two-account browser acceptance and stack integration remain manual. |
| #38 | Church event invitation inbox and timezone-aware volunteers | `work/church-invitations-volunteer-20261215` / `9b7ca97f6894dc8db52ae3b2e11662ddbd664f5c` | `staging-preview/pesapal-idempotency-e2e-20261215` | Run #891: **324/324** tests passed on this head | Dedicated branch `preview/event-invitations-volunteer-acceptance-20261216` exists for a controlled **visual/page-load-only** Preview when capacity allows. Candidate invitation/timezone/volunteer schema is absent from shared Staging; volunteer writes remain feature-gated. Never perform invitation, timezone or volunteer functional writes against shared Staging. Manual deployment/acceptance only. |
| #40 | Event-ticket Pesapal request timeouts | `work/pesapal-event-ticket-network-timeouts-20261215` / `fc69e5f65fa5cc2243e2cc9e3f3c7a2fea25466e` | `staging-preview/pesapal-idempotency-e2e-20261215` | Run #1004: **300/300** tests passed on exact head; workflow triggers cover staging-preview/preview PR bases | Manual acceptance workstream. Integrate its accepted changes, together with the existing donation/event-ticket Pesapal checkout, verification and IPN work, into the single integrated Staging candidate. Do not publish this branch as the canonical general link. |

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

The general Staging URL remains the single canonical shared link. It may be updated only once, after the complete integrated candidate is ready—not after a single PR Preview. It may be updated only after:

1. The agreed application workstreams are deliberately integrated into the `staging` branch in dependency order. This must include the current Chat/Profile/Super Admin/OTP package and the full Pesapal donation and event-ticket checkout, verification, IPN, idempotency and timeout work (including PR #40 or its accepted successor). Other dependent workstreams are included when they are part of the signed-off release scope.
2. CI passes on the final integrated `staging` SHA.
3. Database migration provenance, backup, dependency order, RLS/grants, rollback and data-impact checks are reviewed. No candidate migrations are applied automatically.
4. P0 security and payment gates are accepted. Pesapal Sandbox acceptance covers pending, completed, failed, reversed, duplicate IPN and timeout/retry behaviour for donations and event tickets. Accounting role and maker-checker acceptance is recorded where included in the release scope; feature flags remain correctly scoped.
5. Vercel environment inventory confirms the required Pesapal configuration is present in the correct Staging deployment scope: `PESAPAL_IPN_URL`, `PESAPAL_CALLBACK_URL`, `PESAPAL_EVENT_CALLBACK_URL`, `PESAPAL_ENV`, `PESAPAL_CONSUMER_KEY` and `PESAPAL_CONSUMER_SECRET`. Verify names, scopes and non-empty configuration without printing secret values. Callback and IPN endpoints must match the final general Staging origin.
6. A deliberate Staging-target deployment is authorised for that final integrated SHA, and the general Staging alias is then assigned to it as the canonical shared link. Record its URL, exact SHA and post-deployment smoke tests.

Production is never part of this queue. Production release requires a separate release candidate, approval and rollback plan.
## 6. Queue maintenance

Whenever a PR, branch head, workflow result, migration state, Preview deployment or acceptance gate changes, update this file and the release-readiness register. Keep completed items with their deployed SHA and acceptance evidence rather than deleting the history.## 4. Integrated release / deployment monitor policy

The previous PR #46-only automatic Preview rule is withdrawn. The user wants the next shared release link to be the general Staging URL with all agreed integrated changes—including Pesapal—rather than a standalone feature Preview. The existing monitor must remain paused or monitor-only until a single integrated Staging candidate is explicitly recorded.

No deployment is authorised by this section. Before a final integrated release is scheduled, the queue must identify:
- the exact integrated `staging` branch SHA;
- the merged/accepted scope, including PR #46 and the Pesapal work represented by PR #40 and the preceding donation/event checkout/IPN fixes;
- all required workflows passing on that exact integrated SHA;
- the approved migration and Edge Function rollout order;
- the branch/target-specific Vercel environment-variable inventory and callback/IPN URLs; and
- the completed Pesapal Sandbox and browser acceptance record.

The monitor may report Vercel quota availability and current integrated-release readiness. It must not create a one-off Preview deployment, assign or change the general Staging alias, merge PRs, modify branches, change environment variables, apply migrations, deploy Edge Functions or touch Production.

The error observed on the PR #46 Preview at commit `e52ec9b7f79b2a97dc0c80075255a4ee36f0d594`—`PESAPAL_IPN_URL` missing during `giving.html` initialization—is recorded as a deployment-scope mismatch. The read-only Vercel environment inventory showed the non-production IPN/callback URLs scoped to other Preview branches (including `staging` and `staging-preview/pesapal-idempotency-e2e-20261215`), not to the PR #46 branch. Do not copy branch-specific callback URLs into a different branch or expose secret values. Validate the final general Staging configuration against its own deployment origin.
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
