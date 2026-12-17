# BelieversMeet Deployment Queue

**Updated:** 16 December 2026 (Africa/Kampala) — full integrated Preview deployed; How It Works, Public Church, guest Giving and Giving History fix included; manual acceptance open
**Repository:** `adon-cyber/believersmeet-app`
**Purpose:** Maintain an exact release and deployment record. This queue does not itself authorise merging, database rollout, alias reassignment or Production release.

## 1. Deployment policy

1. **One general shared Preview link.** The user wants the familiar general Preview URL to remain the single place for reviewing the integrated BelieversMeet application. Do not substitute branch-specific deployment URLs as the canonical link.
2. **Exact SHA only.** Before each source update is published, verify the branch, exact commit SHA and required GitHub Actions results for that same SHA.
3. **Publish each authorised integrated update.** After exact-SHA checks pass and Vercel reports a normal Preview deployment as READY, deliberately reassign the general Preview alias to that deployment. This is the user's requested incremental Preview workflow; it does not mean that the review branch has merged into Git `staging`.
4. **No automatic alias changes.** The deployment monitor may report readiness, but only an explicitly authorised release action changes the general Preview alias. No Preview is promoted to Production.
5. **Controlled backend rollout.** Apply only explicitly reviewed Staging migrations and Edge Function updates, record the exact ledger version and verify RLS/grants. Do not use deployment automation to change backend state or run payment test writes against shared Staging.
6. **Keep known blockers visible.** Passing CI and a READY Preview do not prove browser acceptance, provider Sandbox lifecycle acceptance or Production release approval.
7. **Production remains separate.** Production resources, configuration, aliases and deployments are out of scope for this queue.


## 2. Vercel capacity and current deployment state

The shared general Preview now serves the latest integrated PR #46 source, including How It Works, Public Church, guest Giving and the Giving History RLS correction.

- **Canonical general Preview URL:** `https://believersmeet-app-git-staging-adoniakasango-3522s-projects.vercel.app/`
- **Integrated review branch:** `preview/chat-profile-superadmin-integration-20261216`
- **Exact source SHA:** `5d0e400bb8e5c72f687a23baeaf9a3840e5ae7de`
- **Vercel deployment:** `dpl_AuJekQtagXmiRnZbygxyyLSQhQLw`
- **Unique deployment URL:** `https://believersmeet-4egcxsa8a-adoniakasango-3522s-projects.vercel.app`
- **Deployment status:** **READY**, target `null` (normal Preview, not Production).
- The general Preview alias was reassigned to this exact-SHA READY deployment and verified through Vercel. Use the general alias above for all shared reviews; the unique deployment URL and branch alias are not substitutes.
- Git branch `staging` was not merged or changed. PR #46 remains open, draft and unmerged.

The three required GitHub Actions workflows passed on exact SHA `5d0e400bb8e5c72f687a23baeaf9a3840e5ae7de`:
- Chat/Profile/Super Admin integration: run `49861869515` — **success**.
- Staging JavaScript syntax and repository regression: run `49861869589` — **344 tests passed, 0 failed**.
- Church Registration OTP challenge SQL runtime: run `49861869624` — **success**.

The latest integrated Preview includes:
- Existing application foundation and integrated Chat/Profile/Super Admin/navigation, Admin/Accounting/Budgeting visual updates.
- Church Admin registration OTP challenge source and the already-applied Staging challenge migration/Edge Function.
- Pesapal donation idempotency, bounded provider requests, IPN/verification and event-ticket checkout capability/timeout work.
- Giving History member-read RLS correction and the dedicated owner-read regression.
- Refreshed `system-flow.html` (How It Works), including public discovery, verified onboarding, membership approval, member participation, guest/member giving and role-based administration.
- Homepage desktop and mobile navigation to both How It Works and Find a Church; Public Church return navigation to Home and How It Works.
- `public-church.html` and `js/public-church.js` approved public directory/profile functionality, retained on safe display views.
- Guest Giving UX from PR #44, selectively integrated without replacing the newer idempotent checkout RPC or server-side provider verification.

The Preview's branch-scoped Pesapal configuration remains:
- `PESAPAL_IPN_URL` at the stable branch Preview alias `/api/pesapal-ipn`;
- `PESAPAL_CALLBACK_URL` at the same alias `/giving.html`;
- `PESAPAL_EVENT_CALLBACK_URL` at the same alias `/event-payment-success.html`;
- Preview-only `EVENT_TICKET_CHECKOUT_ENABLED=true` and `EVENT_TICKET_ACCOUNTING_READY=true`.

Payment credentials and `PESAPAL_ENV` remain Vercel secrets and are not copied into this document. The variable names/scopes are not a confirmation that a live payment cycle was tested. Verify Sandbox mode before provider acceptance.

Production remains separate. The alias `believersmeet-app.vercel.app` was verified to remain on deployment `dpl_7pF7U6GaxxxDHkpcNQSaD4EuCDcC`; no Production deployment or alias change was made. The general Preview alias will be reassigned after each further user-authorised integrated source update only when exact-SHA CI and a READY Preview build are verified.

## 2A. Giving History member-read correction — 16 December 2026

**Finding:** `giving-history.html` reads `public.transactions` for the current Auth user using `user_id = state.user.id`. Pesapal checkout was already creating transaction rows through the private idempotent checkout RPC; the Staging RLS policy set contained only `transactions_church_admin_read`, so ordinary members could not read their own rows. Read-only Staging checks found 16 Pesapal transactions (15 linked to member users and one guest row) and zero rows in the legacy `donations` table. An authenticated-role simulation before the repair returned zero visible rows.

**Correction:** Staging migration `20261216172750_giving_history_member_read_policy` adds the SELECT policy `transactions_member_read_own`, with the predicate `user_id = (SELECT auth.uid())`. The existing church-admin SELECT policy is retained. No browser INSERT/UPDATE/DELETE grant is added; guest and other members' transactions remain outside the member's visibility.

**Verification:** after applying the migration, a simulated authenticated non-admin member could read one owned transaction and one row total; the same role still had no INSERT, UPDATE or DELETE privilege. The Staging migration ledger records version `20261216172750`. Regression is green on exact commit `5d0e400bb8e5c72f687a23baeaf9a3840e5ae7de` (344 tests passed, 0 failed). The latest general Preview deployment `dpl_AuJekQtagXmiRnZbygxyyLSQhQLw` includes this fix and is READY. A signed-in browser refresh, history display, receipt printing and payment-status check remain required.

## 2B. Public Church, How It Works and guest Giving integration — 16 December 2026

- `system-flow.html` (How It Works), `public-church.html` (approved church directory/profile) and `js/public-church.js` are explicitly included in PR #46's integrated source and in the current READY general Preview.
- How It Works is updated to reflect the present product: public church discovery and visit planning, verified account creation, church membership/approval, member participation, messaging/media, volunteer/ministry participation, guest/member giving, payment-status guidance and role-based administration. The retired Singles Corner wording is removed.
- Homepage desktop navigation and mobile Explore menu expose both How It Works and Find a Church. Public Church provides direct Home and How It Works navigation. The existing safe public-directory view queries and published-only profile data are retained.
- Guest-giving UX from PR #44 is selectively integrated into PR #46: no-account guest disclosure, selected church preselection, receiving-church wording, separate Pesapal versus direct bank/mobile transfer guidance and a clean standalone guest return from Pesapal. The newer idempotent donation reservation RPC, server-side verification and current transaction ownership logic are preserved.
- Added `docs/public-guest-giving-journey.md`, `tests/public-guest-giving-journey.static.test.cjs` and `tests/how-it-works-public-church.static.test.cjs`.
- Exact-SHA CI on `5d0e400bb8e5c72f687a23baeaf9a3840e5ae7de` passed: all three required workflows succeeded; the JavaScript suite reported **344 passed, 0 failed**. READY Preview `dpl_AuJekQtagXmiRnZbygxyyLSQhQLw` is assigned to the general Preview alias and verified.
- Manual browser acceptance remains open for desktop/mobile navigation, public directory load and selected church profiles, guest checkout callback, signed-in member giving destination, direct-transfer versus Pesapal wording and actual provider Sandbox payment statuses. No real charge has been made as part of this source integration.

## 3. Active review candidates

| PR | Workstream | Current branch / head | Base | Latest verified checks | Queue decision |
|---|---|---|---|---|---|
| #46 | Integrated BelieversMeet experience: discovery, community, giving and governance | `preview/chat-profile-superadmin-integration-20261216` / `5d0e400bb8e5c72f687a23baeaf9a3840e5ae7de` | `staging` | **All 3 required workflows passed on exact SHA**: Chat/Profile/Super Admin integration, Staging JavaScript regression (**344/344**), and PostgreSQL 17 Church Admin OTP challenge runtime. READY Preview `dpl_AuJekQtagXmiRnZbygxyyLSQhQLw` is the current general Preview target. Contains How It Works, Public Church, guest Giving, Giving History RLS repair, Chat/Profile/Super Admin, Admin/Accounting/Budgeting UI, OTP and Pesapal integration. | Integrated review candidate is live on general Preview. PR remains open/draft/unmerged. Browser, email/OTP and Pesapal Sandbox lifecycle acceptance remain open. Volunteer/invitation migrations remain excluded until their separate prerequisite/schema review. |
| #36 | Accounting permissions/workflow acceptance audit plus live role-change refresh | `work/accounting-permissions-acceptance-audit-20261214` / `a7d7df288e6e6215a5a3f323d9cbd447b7a0e669` | `work/accounting-multicurrency-source-recovery-20261214` | Run #1018: **384/384** tests, zero failures, on exact head | Remains in Accounting stack (#34 → #35 → #36). New source-only migration `20261216153000_accounting_financial_role_realtime_refresh.sql` privately notifies the affected member on role grant/revoke and reloads Accounting permissions. Migration is **not applied to Staging**. No automatic deployment; six-role/two-account browser acceptance and stack integration remain manual. |
| #38 | Church event invitation inbox and timezone-aware volunteers | `work/church-invitations-volunteer-20261215` / `9b7ca97f6894dc8db52ae3b2e11662ddbd664f5c` | `staging-preview/pesapal-idempotency-e2e-20261215` | Run #891: **324/324** tests passed on this head | Dedicated branch `preview/event-invitations-volunteer-acceptance-20261216` exists for a controlled **visual/page-load-only** Preview when capacity allows. Candidate invitation/timezone/volunteer schema is absent from shared Staging; volunteer writes remain feature-gated. Never perform invitation, timezone or volunteer functional writes against shared Staging. Manual deployment/acceptance only. |
| #40 | Event-ticket Pesapal request timeouts | `work/pesapal-event-ticket-network-timeouts-20261215` / `fc69e5f65fa5cc2243e2cc9e3f3c7a2fea25466e` | `staging-preview/pesapal-idempotency-e2e-20261215` | Run #1004: **300/300** tests passed on exact head; workflow triggers cover staging-preview/preview PR bases | Manual acceptance workstream. Integrate its accepted changes, together with the existing donation/event-ticket Pesapal checkout, verification and IPN work, into the single integrated Staging candidate. Do not publish this branch as the canonical general link. |

All four PRs are open and draft as of this snapshot. Recheck the live PR status and SHA before every action; this document is not a substitute for current repository state.

## 4. Integrated release / deployment monitor policy

The previous PR #46-only automatic Preview rule is withdrawn. The user wants the next shared release link to be the general Staging URL with all agreed integrated changes—including Pesapal—rather than a standalone feature Preview. The existing monitor remains monitor-only. User-authorised manual releases may publish each exact-SHA integrated Preview and reassign the general Preview alias after its required workflows pass and Vercel reports READY; this does not merge the review branch into Git `staging`.

No automated deployment is authorised by this section. For each manual general Preview refresh, record the exact integrated review-branch SHA, required checks, READY Preview and verified alias. Before a final Git `staging` merge or Production release is scheduled, the queue must also identify:
- the exact integrated `staging` branch SHA;
- the merged/accepted scope, including PR #46 and the Pesapal work represented by PR #40 and the preceding donation/event checkout/IPN fixes;
- all required workflows passing on that exact integrated SHA;
- the approved migration and Edge Function rollout order;
- the branch/target-specific Vercel environment-variable inventory and callback/IPN URLs; and
- the completed Pesapal Sandbox and browser acceptance record.

The monitor may report Vercel quota availability and current integrated-release readiness. It must not create a one-off Preview deployment, assign or change the general Preview alias, merge PRs, modify branches, change environment variables, apply migrations, deploy Edge Functions or touch Production. A user-authorised manual release action may create the exact-commit Preview and assign the general alias after CI and READY checks.

The earlier PR #46 Preview error—`PESAPAL_IPN_URL` missing during `giving.html` initialization—was caused by branch-scope mismatch. The integrated Preview branch must receive its own `PESAPAL_IPN_URL`, `PESAPAL_CALLBACK_URL` and `PESAPAL_EVENT_CALLBACK_URL`, all pointing to that branch's stable Preview alias. The final general Staging branch continues to use its existing Staging-scoped values. Do not expose Pesapal secret values or copy callback URLs between different deployment origins.


## 5. Git Staging merge and Production release gates

The general Preview URL is the canonical shared review link and may be reassigned after each user-authorised integrated source update once exact-SHA CI passes and a normal Preview deployment is READY. This incremental Preview update is separate from merging the review branch into Git `staging` and separate from any Production release. The Git `staging` merge and Production release still require their own release gates. The Preview alias is never a substitute for:

1. The agreed application workstreams are deliberately integrated into the `staging` branch in dependency order. This must include the current Chat/Profile/Super Admin/OTP package and the full Pesapal donation and event-ticket checkout, verification, IPN, idempotency and timeout work (including PR #40 or its accepted successor). Other dependent workstreams are included when they are part of the signed-off release scope.
2. CI passes on the final integrated `staging` SHA.
3. Database migration provenance, backup, dependency order, RLS/grants, rollback and data-impact checks are reviewed. No candidate migrations are applied automatically.
4. P0 security and payment gates are accepted. Pesapal Sandbox acceptance covers pending, completed, failed, reversed, duplicate IPN and timeout/retry behaviour for donations and event tickets. Accounting role and maker-checker acceptance is recorded where included in the release scope; feature flags remain correctly scoped.
5. Vercel environment inventory confirms the required Pesapal configuration is present in the correct Staging deployment scope: `PESAPAL_IPN_URL`, `PESAPAL_CALLBACK_URL`, `PESAPAL_EVENT_CALLBACK_URL`, `PESAPAL_ENV`, `PESAPAL_CONSUMER_KEY` and `PESAPAL_CONSUMER_SECRET`. Verify names, scopes and non-empty configuration without printing secret values. Callback and IPN endpoints must match the final general Staging origin.
6. A deliberate Staging-target deployment is authorised for that final integrated SHA, and the general Staging alias is then assigned to it as the canonical shared link. Record its URL, exact SHA and post-deployment smoke tests.

Production is never part of this queue. Production release requires a separate release candidate, approval and rollback plan.


## 6. Queue maintenance

Whenever a PR, branch head, workflow result, migration state, Preview deployment or acceptance gate changes, update this file and the release-readiness register. Keep completed items with their deployed SHA and acceptance evidence rather than deleting the history.
