# BelieversMeet Deployment Queue

**Updated:** 16 December 2026 (Africa/Kampala) — integrated source Preview READY; OTP rollout verified; browser/Sandbox acceptance open
**Repository:** `adon-cyber/believersmeet-app`
**Purpose:** Maintain an exact release and deployment record. This queue does not itself authorise merging, database rollout, alias reassignment or Production release.

## 1. Deployment policy

1. **One general Staging link for the integrated product.** The user explicitly requested on 16 December 2026 that the next shared link be the familiar general Staging URL with the integrated application and Pesapal—not a collection of partial feature-branch URLs. Individual Preview links may be used for internal workstream review only; they must never be presented as the canonical all-features link.
2. **Exact SHA only.** Before any deployment, read the current source branch and exact SHA and verify the required GitHub Actions checks passed for that same SHA.
3. **No partial release promotion.** Do not point the general Staging alias at PR #46 alone, a payment-only branch, or any other incomplete workstream. Wait for one integrated release candidate on `staging` containing the approved combined scope, especially the Chat/Profile/Super Admin/OTP work and the complete Pesapal donation and event-ticket payment work.
4. **No automatic alias changes.** The general Staging alias is updated only as a deliberate release action after the integrated candidate, payment configuration and acceptance gates are verified. No individual Preview is promoted automatically.
5. **No backend rollout by deployment automation.** Do not apply Supabase migrations, deploy Edge Functions, change Auth/Storage settings, feature flags, environment variables or payment configuration. Do not run test writes against shared Staging.
6. **Keep known blockers visible.** A green CI result does not mean browser acceptance, payment Sandbox acceptance, database rollout readiness or release approval.
7. **Production remains separate.** Production resources, configuration, aliases and deployments are out of scope for this queue.


## 2. Vercel capacity and current deployment state

Vercel is accepting deployments again. A normal Preview for the current integrated PR #46 exact SHA is READY:

- Deployment: `dpl_G5t1hp4buXighFuHGfdsghSKHdGC`
- URL: `https://believersmeet-c7et8ntyr-adoniakasango-3522s-projects.vercel.app`
- Stable branch Preview alias: `believersmeet-app-git-previ-8d5d84-adoniakasango-3522s-projects.vercel.app`
- Branch: `preview/chat-profile-superadmin-integration-20261216`
- Exact source SHA: `1a916f6d61698e6ecd9d281e96d2013b91035fa6`
- State: **READY** (target null / normal Preview)

The three required PR #46 workflows all completed successfully on that exact SHA: Chat/Profile/Super Admin regression, Staging JavaScript/payment regression, and PostgreSQL 17 Church Admin OTP challenge runtime tests.

The branch-scoped Preview configuration now contains:
- `PESAPAL_IPN_URL` on the stable branch Preview alias `/api/pesapal-ipn`;
- `PESAPAL_CALLBACK_URL` on the same alias `/giving.html`;
- `PESAPAL_EVENT_CALLBACK_URL` on the same alias `/event-payment-success.html`;
- Preview-only `EVENT_TICKET_CHECKOUT_ENABLED=true` and `EVENT_TICKET_ACCOUNTING_READY=true`.

The payment credentials and `PESAPAL_ENV` remain existing Vercel secrets, not copied into this document. The variable inventory confirms those keys exist for Preview, but secret values are not read or printed. Verify the merchant is Sandbox before testing.

The general Staging alias remains unchanged and still resolves to deployment `dpl_2k2uiru1cpcsLQFGEcZvY6buLvBY`, source SHA `f5731ad958f23727101d179f632b23f75ecd0eff`. The Staging branch also has a newer separate READY build at SHA `c56312f9340277c75a2ca2aa6114f67e72340f8e`, but it does not contain this integrated PR #46 head. Do not update the general alias until the integrated release candidate and its manual acceptance gates are complete.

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

The monitor may report Vercel quota availability and current integrated-release readiness. It must not create a one-off Preview deployment, assign or change the general Staging alias, merge PRs, modify branches, change environment variables, apply migrations, deploy Edge Functions or touch Production.

The earlier PR #46 Preview error—`PESAPAL_IPN_URL` missing during `giving.html` initialization—was caused by branch-scope mismatch. The integrated Preview branch must receive its own `PESAPAL_IPN_URL`, `PESAPAL_CALLBACK_URL` and `PESAPAL_EVENT_CALLBACK_URL`, all pointing to that branch's stable Preview alias. The final general Staging branch continues to use its existing Staging-scoped values. Do not expose Pesapal secret values or copy callback URLs between different deployment origins.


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

Whenever a PR, branch head, workflow result, migration state, Preview deployment or acceptance gate changes, update this file and the release-readiness register. Keep completed items with their deployed SHA and acceptance evidence rather than deleting the history.
