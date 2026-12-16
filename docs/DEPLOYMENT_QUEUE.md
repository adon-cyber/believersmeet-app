# BelieversMeet Deployment Queue

**Updated:** 16 December 2026 (Africa/Kampala) — Giving History RLS repair applied; How It Works, Public Church and guest Giving integrated; exact-SHA CI/Preview pending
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

Vercel is accepting deployments. The integrated PR #46 branch now carries the Giving History member-read RLS correction.

- **Canonical general Preview URL:** `https://believersmeet-app-git-staging-adoniakasango-3522s-projects.vercel.app/`
- **Integrated review branch:** `preview/chat-profile-superadmin-integration-20261216`
- **Giving History code-fix commit:** `afcb67b29e6e5199d65101249aa17f166c4a207d`
- **Code-fix Preview deployment:** `dpl_7MHEXMj7yrX6VFfjyTdG8fCrFjJK`, URL `https://believersmeet-bh0nfqtva-adoniakasango-3522s-projects.vercel.app`, state **READY**, target `null` (normal Preview).
- The general Preview alias was deliberately reassigned to that READY deployment and the Vercel alias lookup confirmed the mapping. The general alias is the canonical shared review link; it is manually reassigned after each user-authorised update once its exact-SHA CI and Preview build checks pass. Do not use a branch-specific URL as the general link.
- Git branch `staging` was not merged or changed by this update. PR #46 remains open and draft.

The three required workflows passed on the exact code-fix commit `afcb67b29e6e5199d65101249aa17f166c4a207d`: Chat/Profile/Super Admin regression; Staging JavaScript syntax and repository regression (**330 tests passed, 0 failed**); and PostgreSQL 17 Church Registration OTP challenge runtime.

The branch-scoped Preview configuration contains:
- `PESAPAL_IPN_URL` on the stable branch Preview alias `/api/pesapal-ipn`;
- `PESAPAL_CALLBACK_URL` on the same alias `/giving.html`;
- `PESAPAL_EVENT_CALLBACK_URL` on the same alias `/event-payment-success.html`;
- Preview-only `EVENT_TICKET_CHECKOUT_ENABLED=true` and `EVENT_TICKET_ACCOUNTING_READY=true`.

The payment credentials and `PESAPAL_ENV` remain existing Vercel secrets, not copied into this document. The variable inventory confirms those keys exist for Preview, but secret values are not read or printed. Verify the merchant is Sandbox before payment acceptance.

Production remains separate. The alias `believersmeet-app.vercel.app` was verified to remain on deployment `dpl_7pF7U6GaxxxDHkpcNQSaD4EuCDcC`; no Production deployment or alias change was made. Future documentation-only commits may generate a successor Preview build; after each such authorised update the general alias must be reverified against the latest READY exact-SHA deployment.

## 2A. Giving History member-read correction — 16 December 2026

**Finding:** `giving-history.html` reads `public.transactions` for the current Auth user using `user_id = state.user.id`. Pesapal checkout was already creating transaction rows through the private idempotent checkout RPC; the Staging RLS policy set contained only `transactions_church_admin_read`, so ordinary members could not read their own rows. Read-only Staging checks found 16 Pesapal transactions (15 linked to member users and one guest row) and zero rows in the legacy `donations` table. An authenticated-role simulation before the repair returned zero visible rows.

**Correction:** Staging migration `20261216172750_giving_history_member_read_policy` adds the SELECT policy `transactions_member_read_own`, with the predicate `user_id = (SELECT auth.uid())`. The existing church-admin SELECT policy is retained. No browser INSERT/UPDATE/DELETE grant is added; guest and other members' transactions remain outside the member's visibility.

**Verification:** after applying the migration, a simulated authenticated non-admin member could read one owned transaction and one row total; the same role still had no INSERT, UPDATE or DELETE privilege. The Staging migration ledger records version `20261216172750`. Source regression passed on exact commit `afcb67b29e6e5199d65101249aa17f166c4a207d` (330 tests, 0 failures), and READY Preview deployment `dpl_7MHEXMj7yrX6VFfjyTdG8fCrFjJK` was assigned to and verified behind the general Preview alias. A signed-in browser refresh and receipt check remain required.

## 2B. Public Church, How It Works and guest Giving integration — 16 December 2026

- The pages `system-flow.html` (How It Works), `public-church.html` (approved church directory/profile) and `js/public-church.js` are included in the integrated release. This update refreshes the How It Works page to match the current visitor, onboarding, church approval, member, giving and role-based administration flows; it removes the retired Singles Corner reference.
- Homepage desktop navigation and the compact mobile Explore menu link to both How It Works and Find a Church. Public Church now links back to Home and How It Works. Find a Church still opens the approved public directory and the directory reads safe public views.
- The guest-giving UX from PR #44 is selectively integrated into PR #46: guest no-account disclosure, public-profile church preselection, explicit receiving-church label, separate online Pesapal versus direct-transfer guidance, and a clean guest Pesapal-return presentation. The current idempotent donation reservation RPC and server-side payment verification remain intact; the older PR #44 checkout implementation is not copied over them.
- Added `docs/public-guest-giving-journey.md`, `tests/public-guest-giving-journey.static.test.cjs`, and `tests/how-it-works-public-church.static.test.cjs`. Exact-SHA regression and fresh general Preview deployment are required before accepting this scope.
- Browser acceptance remains required for desktop/mobile navigation, public directory load and church selection, guest checkout return, signed-in member routing, and direct-transfer versus Pesapal messaging.

## 3. Active review candidates

| PR | Workstream | Current branch / head | Base | Latest verified checks | Queue decision |
|---|---|---|---|---|---|
| #46 | Integrated Chat/Profile/Super Admin, Church Admin OTP and Pesapal donation/event-ticket hardening | `preview/chat-profile-superadmin-integration-20261216` / `1a916f6d61698e6ecd9d281e96d2013b91035fa6` | `staging` | **All 3 required workflows passed on exact SHA**: focused Chat/Profile/Super Admin regression, full JavaScript/payment Node tests, and PostgreSQL 17 OTP challenge runtime. Preview `dpl_G5t1hp4buXighFuHGfdsghSKHdGC` is READY. OTP migration `20261216170039` and challenge Edge Function v1 are live on Staging. Branch-scoped Pesapal callbacks/IPN and Preview-only event-ticket flags are set. | Integrated release candidate. Browser/email/OTP and Pesapal Sandbox lifecycle acceptance remain open. **Not yet the general link.** Volunteer/invitation migrations are deliberately excluded. |
| #36 | Accounting permissions/workflow acceptance audit plus live role-change refresh | `work/accounting-permissions-acceptance-audit-20261214` / `a7d7df288e6e6215a5a3f323d9cbd447b7a0e669` | `work/accounting-multicurrency-source-recovery-20261214` | Run #1018: **384/384** tests, zero failures, on exact head | Remains in Accounting stack (#34 → #35 → #36). New source-only migration `20261216153000_accounting_financial_role_realtime_refresh.sql` privately notifies the affected member on role grant/revoke and reloads Accounting permissions. Migration is **not applied to Staging**. No automatic deployment; six-role/two-account browser acceptance and stack integration remain manual. |
| #38 | Church event invitation inbox and timezone-aware volunteers | `work/church-invitations-volunteer-20261215` / `9b7ca97f6894dc8db52ae3b2e11662ddbd664f5c` | `staging-preview/pesapal-idempotency-e2e-20261215` | Run #891: **324/324** tests passed on this head | Dedicated branch `preview/event-invitations-volunteer-acceptance-20261216` exists for a controlled **visual/page-load-only** Preview when capacity allows. Candidate invitation/timezone/volunteer schema is absent from shared Staging; volunteer writes remain feature-gated. Never perform invitation, timezone or volunteer functional writes against shared Staging. Manual deployment/acceptance only. |
| #40 | Event-ticket Pesapal request timeouts | `work/pesapal-event-ticket-network-timeouts-20261215` / `fc69e5f65fa5cc2243e2cc9e3f3c7a2fea25466e` | `staging-preview/pesapal-idempotency-e2e-20261215` | Run #1004: **300/300** tests passed on exact head; workflow triggers cover staging-preview/preview PR bases | Manual acceptance workstream. Integrate its accepted changes, together with the existing donation/event-ticket Pesapal checkout, verification and IPN work, into the single integrated Staging candidate. Do not publish this branch as the canonical general link. |

All four PRs are open and draft as of this snapshot. Recheck the live PR status and SHA before every action; this document is not a substitute for current repository state.

## 4. Integrated release / deployment monitor policy

The previous PR #46-only automatic Preview rule is withdrawn. The user wants the next shared release link to be the general Staging URL with all agreed integrated changes—including Pesapal—rather than a standalone feature Preview. The existing monitor must remain paused or monitor-only until a single integrated Staging candidate is explicitly recorded.

No deployment is authorised by this section. Before a final integrated release is scheduled, the queue must identify:
- the exact integrated `staging` branch SHA;
- the merged/accepted scope, including PR #46 and the Pesapal work represented by PR #40 and the preceding donation/event checkout/IPN fixes;
- all required workflows passing on that exact integrated SHA;
- the approved migration and Edge Function rollout order;
- the branch/target-specific Vercel environment-variable inventory and callback/IPN URLs; and
- the completed Pesapal Sandbox and browser acceptance record.

The monitor may report Vercel quota availability and current integrated-release readiness. It must not create a one-off Preview deployment, assign or change the general Preview alias, merge PRs, modify branches, change environment variables, apply migrations, deploy Edge Functions or touch Production. A user-authorised manual release action may create the exact-commit Preview and assign the general alias after CI and READY checks.

The earlier PR #46 Preview error—`PESAPAL_IPN_URL` missing during `giving.html` initialization—was caused by branch-scope mismatch. The integrated Preview branch must receive its own `PESAPAL_IPN_URL`, `PESAPAL_CALLBACK_URL` and `PESAPAL_EVENT_CALLBACK_URL`, all pointing to that branch's stable Preview alias. The final general Staging branch continues to use its existing Staging-scoped values. Do not expose Pesapal secret values or copy callback URLs between different deployment origins.


## 5. General Staging release gate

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
