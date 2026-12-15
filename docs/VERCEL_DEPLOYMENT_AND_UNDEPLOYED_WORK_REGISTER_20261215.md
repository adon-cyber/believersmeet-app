# BelieversMeet — Vercel Deployment and Undeployed Work Register

**Audit date:** 15 December 2026 (UTC)  
**Repository:** `adon-cyber/believersmeet-app`  
**Vercel project:** `believersmeet-app`  
**Vercel project ID:** `prj_3To323LfYDXJHcdh5IUbcuSlo0PM`  
**Vercel team plan:** Hobby  
**Purpose:** One place to see what is live, what has a READY Preview, what is only in Git/Staging, and why the remaining work has not reached a current Vercel deployment.

> **Important distinction:** A READY Vercel Preview is not the public Production site. A PR merged into the Git `staging` branch is not a Production release. A Staging Supabase migration or Edge Function deployment also does not mean the matching website code has been deployed to Vercel Production.

## 1. Executive status

| Release area | Verified position on 15 December 2026 |
|---|---|
| Vercel Production | Last READY Production deployment is from **21 November 2026**, branch `main`, commit `c582755f2c921d5d12001f829d71cf43c2916fa0`. |
| Public Production alias | `https://believersmeet-app.vercel.app` |
| Latest Staging Preview base | READY Preview from `staging-preview/pesapal-idempotency-e2e-20261215`, commit `a20d0b779c28a0d19536849b711b3f7b5d70e36c`, built 15 December at 09:50 UTC. |
| Profile / governance Preview | READY Preview from `preview/growth-referral-chat-governance-20261213`, commit `f37bdaad5a2f43366bddd30a66850a355c296d74`, built 14 December at 08:32 UTC. This commit matches the current PR #32 head. |
| Invitations / volunteer Preview | READY Preview from `preview/pr38-browser-acceptance-20261215`, commit `24cebd3e3a5f4297ae801dd0b0450c9f54077440`, built 15 December at 13:38 UTC. This is **older than current PR #38 head** `9b7ca97f6894dc8db52ae3b2e11662ddbd664f5c`. |
| Current open draft PRs | PRs #28, #30, #32–#40 remain open and draft. None of these is a Production release. |
| Deployment constraint | Vercel's Hobby daily deployment API limit has been reached. Vercel returned `api-deployments-free-per-day` / `build-rate-limit` errors stating more than 100 deployments and a 24-hour retry window. |
| Production safety | No Production deployment, merge to `main`, Production Supabase migration, or Production configuration change was part of this audit. |

The Production deployment record is deployment `dpl_7pF7U6GaxxxDHkpcNQSaD4EuCDcC`, state READY, created **21 November 2026 13:37:27 UTC**, target `production`. Its alias is `believersmeet-app.vercel.app`. The other recent Production records returned by Vercel point to the same commit. No later Production-target deployment appeared in the current project deployment history.

## 2. READY Preview deployments that are available as reference points

These deployments are useful, but they must be used only for the exact commit listed.

| Preview purpose | Branch and commit | Vercel deployment | What it means |
|---|---|---|---|
| Staging Preview base | `staging-preview/pesapal-idempotency-e2e-20261215` — `a20d0b779c28a0d19536849b711b3f7b5d70e36c` | [Open Preview](https://believersmeet-cvjc0vyo2-adoniakasango-3522s-projects.vercel.app) · `dpl_5bA664X8FA4nuqsdpUAEKv6Kac3E` | READY base used by the later event-ticket recovery and payment work. It does not include the separate heads of PRs #37, #38, #39 or #40. |
| Profile, chat, governance and Accounting workspace | `preview/growth-referral-chat-governance-20261213` — `f37bdaad5a2f43366bddd30a66850a355c296d74` | [Open Preview](https://believersmeet-fndnl65jd-adoniakasango-3522s-projects.vercel.app) · `dpl_Ast5V5PVUiBNLm3NMcHaocyvqarp` | READY and aligned to current PR #32 head. It is a Preview, not Production. Email/push delivery prerequisites and real browser acceptance remain outstanding. |
| Event invitation / volunteer page inspection | `preview/pr38-browser-acceptance-20261215` — `24cebd3e3a5f4297ae801dd0b0450c9f54077440` | [Open Preview](https://believersmeet-482azhd08-adoniakasango-3522s-projects.vercel.app) · `dpl_BfM99hbJfBbnjF1rgftVjaZvtZUW` | READY, but behind current PR #38 head. Page-load/visual inspection only; shared Staging lacks the invitation/timezone schema package and volunteer atomic signup is disabled. |

Preview URLs may be protected by the Vercel team's Preview SSO policy. A URL being READY does not certify its Supabase backend or feature flags.

## 3. Open draft PRs — Vercel deployment status

Statuses below compare each current PR head SHA with Vercel deployment records. “No READY deployment” means the current PR head has not been verified in a READY Preview. A CANCELED work-branch deployment is not a successful Preview.

| PR | Workstream | Current branch / head SHA | Vercel status on current head | Outstanding before it can be called Preview-ready |
|---|---|---|---|---|
| [#28](https://github.com/adon-cyber/believersmeet-app/pull/28) | Shared spacing and responsive layout across 28 screens | `work/ui-space-management-20261210` · `0a407809a994586464bba333b2a2c1d820de9d67` | **Current head unverified.** PR text reports an earlier READY Preview on `preview/ui-space-management-20261210`, but Vercel returned no deployment record for this exact head and the old URL no longer resolved in the current deployment lookup. | Recreate/verify a Preview from the exact PR head, then complete desktop and mobile visual acceptance. |
| [#30](https://github.com/adon-cyber/believersmeet-app/pull/30) | Unified branding, Privacy Notice, Join Church/password rules, Admin/Accounting polish, receipts and printable coupons | `work/unified-brand-privacy-notice-20261211` · `635bae638500ac58ac3e30223701558f703dbc9d` | **Partially Previewed historically; latest head not deployed.** Earlier UI/receipt commits had READY Preview references. The final receiving-church receipt/coupon-print tranche records a daily-quota block; Vercel has no deployment for this current head. | Build a Preview for the exact current head after quota recovery. Review the final Privacy Notice details and perform receipt/coupon print checks. Do not treat older Preview URLs as proof of the final coupon changes. |
| [#32](https://github.com/adon-cyber/believersmeet-app/pull/32) | Church Status, cross-church profiles/connections, message replies, Super Admin governance, Accounting UI and notification foundation | `work/church-status-profile-friend-requests-20261212` · `f37bdaad5a2f43366bddd30a66850a355c296d74` | **READY Preview for exact current head.** Deployment `dpl_Ast5V5PVUiBNLm3NMcHaocyvqarp`. **Not Production.** | Complete authenticated two-account browser acceptance. Verify sender/VAPID configuration, email provider setup, browser device permissions, scheduling and real notification delivery; these are not proven by a READY build. |
| [#33](https://github.com/adon-cyber/believersmeet-app/pull/33) | Single Super Admin navigation and light Control Center refresh | `work/super-admin-single-nav-polish-20261212` · `d1b325a751047a5acd2d2e604d0dd03fc30f08b4` | **No deployment for current head.** PR record says the daily deployment quota prevented creation of a Preview. | Create a dedicated Preview only after the quota allows it; test Super Admin-only navigation, protected roles and responsive layout. |
| [#34](https://github.com/adon-cyber/believersmeet-app/pull/34) | Guided native multicurrency setup UI | `work/accounting-multicurrency-setup-ui-20261214` · `ce6299cb42353df06fb11523c7745e4a508cddd1` | **CANCELED**, no READY Preview. Vercel has a canceled record for this exact head. | Run the complete regression suite, review the setup/approval flows, then build a dedicated Preview. The native multicurrency feature gate remains off until church-supplied accounts, fund mappings and approved rates are configured. |
| [#35](https://github.com/adon-cyber/believersmeet-app/pull/35) | Recover native multicurrency Staging source and dependency-ordered migration package | `work/accounting-multicurrency-source-recovery-20261214` · `0f052e9a6fa1ff7f60c9292d38ad644bb50e8fe1` | **No READY deployment for current head.** Older work-branch deployment attempts were CANCELED; the exact current SHA has no Vercel deployment record. | Build a dedicated Preview and complete the Accounting browser acceptance. The recovery record distinguishes disposable Neon reconstruction from Supabase Staging; do not assume that recovered migrations were automatically applied to Staging. |
| [#36](https://github.com/adon-cyber/believersmeet-app/pull/36) | Accounting permissions, six-role matrix, maker-checker and period reopening | `work/accounting-permissions-acceptance-audit-20261214` · `bbd2233b8e2502bf1359353d7ddfb1952276489b` | **CANCELED**, no READY Preview for current head. The Staging Accounting rollout is recorded as complete, but the matching app/browser Preview is not. | Build a dedicated Preview and run browser acceptance for all six roles, Finance Team assignment/revocation, approvals, period reopening, session refresh and two-church isolation. |
| [#37](https://github.com/adon-cyber/believersmeet-app/pull/37) | Audited giving-category mapping editor and FX entry direction defaults | `work/event-invitation-inbox-volunteer-20261215` · `01e44186013139ad92ec14673fe55ed626888b12` | **CANCELED**, no READY Preview for current head. | Deploy the exact head to a dedicated Preview, test authorized mapping editing and FX pair defaults. No giving mapping or historical exchange rate has been changed by this PR; Finance must choose actual accounts, funds and authoritative rates. |
| [#38](https://github.com/adon-cyber/believersmeet-app/pull/38) | Church-to-church event invitation inbox and timezone-aware volunteer scheduling | `work/church-invitations-volunteer-20261215` · `9b7ca97f6894dc8db52ae3b2e11662ddbd664f5c` | **Older READY Preview only.** READY deployment is at `24cebd3e3a5f4297ae801dd0b0450c9f54077440`; no Vercel deployment exists for current head `9b7ca97f...`. | First build a Preview from the exact current head. Separately prepare and approve the missing Staging database rollout: `event_church_invitations`, invitation activity, timezone audit/column and related RPCs are not in shared Staging. Volunteer atomic signup reports disabled. Do not submit invitation responses, save timezones or create volunteer shifts against shared Staging yet. |
| [#39](https://github.com/adon-cyber/believersmeet-app/pull/39) | Event-ticket SQL recovery archive and migration-history evidence | `work/event-ticket-recovery-evidence-20261215` · `4732f0ce040328e380ef45209608e7ed19feead8` | Latest deployment attempt is **CANCELED**. **This PR is documentation/recovery evidence only**, with archived SQL kept outside `supabase/migrations`; a website deployment is not required for the archive to be useful. | Review the recovery evidence. The five-version Staging metadata repair is complete and verified; no SQL was replayed. Keep the PR draft until wider migration-history review is complete. |
| [#40](https://github.com/adon-cyber/believersmeet-app/pull/40) | Event-ticket Pesapal checkout/IPN network timeout hardening | `work/pesapal-event-ticket-network-timeouts-20261215` · `75607397e34a47d436328c364285e3786bc136a6` | **No deployment for current head.** An earlier commit on this work branch has a CANCELED deployment record; the PR head itself has no Vercel deployment. | Run CI on a workflow that includes the Staging Preview PR base, build a Preview from this exact head, then run the Pesapal Sandbox/browser lifecycle. Five source-level assertions passed; no provider E2E test has yet run. |

### What “CANCELED” means here

The repository's Vercel Ignore Build Step deliberately skips `work/*` branches. The project history and PR #36/#38 notes identify those canceled work-branch deployments as an intentional skip (the Ignored Build Step returns exit code 0), not proof that the application code failed its build. A `work/*` branch should not be treated as a READY Preview.

The daily deployment API limit is a separate blocker. Vercel returned `api-deployments-free-per-day` / `build-rate-limit` errors on 15 December after more than 100 deployments, with a 24-hour retry window. This affects eligible Preview attempts too. The Vercel team is on the Hobby plan; no paid upgrade or project setting change has been made.

## 4. Merged into Staging after the last Production deployment

The following PRs are merged into the Git `staging` branch, but they are **not in the currently deployed Production commit** because Vercel Production still points to the 21 November `main` commit above. Preview availability varies by feature/commit; these entries must not be read as proof that every item has a current READY Preview.

| PR | Merged Staging work |
|---|---|
| [#3](https://github.com/adon-cyber/believersmeet-app/pull/3) | Trial Balance migrations and behavior test |
| [#9](https://github.com/adon-cyber/believersmeet-app/pull/9) | Separate Pesapal INVALID from FAILED status |
| [#10](https://github.com/adon-cyber/believersmeet-app/pull/10) | Bounded event payment verification and clearer status UX |
| [#12](https://github.com/adon-cyber/believersmeet-app/pull/12) | Public Church, Giving, Terms, Pastor/Deacon leadership and related Staging consolidation |
| [#13](https://github.com/adon-cyber/believersmeet-app/pull/13) | Harden one-to-one and group video calling |
| [#15](https://github.com/adon-cyber/believersmeet-app/pull/15) | Singles Corner UI integration and reconciled migrations (later shut down by #22/#23) |
| [#16](https://github.com/adon-cyber/believersmeet-app/pull/16) | Event Finance readiness, private coupons and ticket status |
| [#17](https://github.com/adon-cyber/believersmeet-app/pull/17) | Free-event registration confirmation |
| [#18](https://github.com/adon-cyber/believersmeet-app/pull/18) | Public church directory view security |
| [#19](https://github.com/adon-cyber/believersmeet-app/pull/19) | Final Staging system review and leadership report |
| [#20](https://github.com/adon-cyber/believersmeet-app/pull/20) | Secure shared `updated_at` trigger search path |
| [#21](https://github.com/adon-cyber/believersmeet-app/pull/21) | Staging review count/warning reconciliation |
| [#22](https://github.com/adon-cyber/believersmeet-app/pull/22) and [#23](https://github.com/adon-cyber/believersmeet-app/pull/23) | Remove Singles Corner from Staging workspace and synchronize its shutdown migration |
| [#24](https://github.com/adon-cyber/believersmeet-app/pull/24) | Match one-to-one call UI with group meetings |
| [#25](https://github.com/adon-cyber/believersmeet-app/pull/25) | Staging release readiness, Privacy Notice and database performance cleanup |
| [#26](https://github.com/adon-cyber/believersmeet-app/pull/26) and [#27](https://github.com/adon-cyber/believersmeet-app/pull/27) | Church registration, Super Admin approval, document/evidence review and role-assignment fixes |
| [#29](https://github.com/adon-cyber/believersmeet-app/pull/29) | GPS, Admin workspace UI, announcements and leadership |
| [#31](https://github.com/adon-cyber/believersmeet-app/pull/31) | Church-owned identity and branded event admission passes |

**Release implication:** these are Staging changes, not a Production deployment. The Singles Corner removal (#22/#23) is intentional and must remain in place; do not reintroduce it by selecting an older branch or preview.

## 5. Main deployment blockers and prerequisites

1. **Vercel daily quota:** the Hobby team exceeded the daily deployment API limit on 15 December. Wait for the quota window to recover before requesting another eligible Preview; do not pay to bypass the limit.
2. **Work-branch ignore rule:** `work/*` is intentionally skipped by Vercel. Use a dedicated `preview/*` or agreed `staging-preview/*` branch only for an approved Preview build. Do not change the Ignore Build Step just to make every work branch deploy.
3. **Preview branch must match the PR head:** a READY Preview on an older commit does not validate later commits. This applies especially to PRs #30 and #38.
4. **Preview backend readiness:** PR #38's new invitation/timezone structures are not present in shared Staging and volunteer atomic signup is disabled. A successful page load alone is not feature acceptance.
5. **Accounting readiness:** the native multicurrency feature gate remains off until church-supplied monetary accounts, fund mappings and independently approved rates are configured. The Accounting UI still needs role-based browser acceptance.
6. **Notification delivery:** PR #32's dispatcher/configuration code exists in Staging, but sender/provider configuration, VAPID secrets, device-consent validation, scheduling and real two-account delivery acceptance remain gates.
7. **Pesapal ticket lifecycle:** a fresh Preview and real Sandbox/browser checks are still needed for checkout creation, provider submission, Pending Payment, final verification, accounting journal posting, ticket fulfilment, duplicate callbacks, retry/reversal and attendee/check-in consistency.
8. **CI coverage:** PR #40 received no GitHub Actions run because the workflow on its base `staging-preview` branch was scoped to `staging` events. Ensure the validation workflow covers the intended Preview review branch before treating the PR as fully CI-validated.

## 6. Safe next sequence

1. Keep Production and `main` unchanged while the Staging/Preview package is finalized.
2. Review the READY Preview at the exact commit required for each test; do not test against an older Preview as though it contained current code.
3. After Vercel quota recovers, create/update only the dedicated Preview refs needed for the highest-priority browser tests. Avoid generating a Preview for every documentation/test commit.
4. Resolve the missing Staging schema prerequisites for church invitations/timezones through a separate reviewed database rollout before testing those writes.
5. Complete Accounting role/browser acceptance and verify real church multicurrency setup prerequisites while keeping the native multicurrency feature gate off until ready.
6. Complete the Pesapal Sandbox lifecycle, then recheck donation and ticket paths without using real payment details or submitting duplicate charges.
7. Only after Staging browser acceptance, migration/source reconciliation, CI and release review should any Production release be planned. Production release requires a separate explicit approval.

## 7. Safety boundaries

- No Production deployment or Production database change was made during this audit.
- No Vercel deployment was created by this documentation task.
- No Git branch was merged, no feature flag was enabled and no additional Supabase migration was applied.
- The five event-ticket migration-history entries recorded in PR #39 were a metadata-only repair in BelieversMeet-Staging; no historical SQL was replayed and no `db push` was used.
- This document is a point-in-time register. Update it whenever a PR head changes, a Preview becomes READY, a Staging migration is applied, or a Production deployment is approved.

---
## 8. Where this register is maintained

This register is committed at `docs/VERCEL_DEPLOYMENT_AND_UNDEPLOYED_WORK_REGISTER_20261215.md` in draft documentation PR [#41](https://github.com/adon-cyber/believersmeet-app/pull/41), branch `work/vercel-deployment-register-20261215`. Its documentation commit has no Vercel deployment record, as expected for this documentation-only `work/*` branch.

**Last checked:** 15 December 2026.  
**Primary reference:** Vercel deployment history for `believersmeet-app` and GitHub PRs #3, #9–#41.
