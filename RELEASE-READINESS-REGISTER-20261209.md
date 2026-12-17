# BelieversMeet Release Readiness Register

## 0. Current Staging security, product and deployment update — 16 December 2026 (refreshed after integrated Preview)

This section supersedes older status statements below wherever they differ. It separates repository source, applied Staging objects, READY Preview source and unfinished manual acceptance.

| Control | Verified state |
|---|---|
| Staging project | BelieversMeet-Staging: `namosoubpvwbspuczzqj` |
| Member signup Edge Function | Version **13** deployed; preflight-only, no Auth user creation or `email_confirm: true` |
| Member OTP browser UI | OTP-first source is in PR #46 integrated candidate. Exact-source Preview `dpl_G5t1hp4buXighFuHGfdsghSKHdGC` is READY at SHA `1a916f6d61698e6ecd9d281e96d2013b91035fa6`; real inbox/browser acceptance remains open |
| Church Admin OTP server guard | Migrations `20261216101942` and `20261216170039` are applied to BelieversMeet-Staging. Live SQL verification confirms RLS enabled, zero policies/direct API-role table grants, service-role-only issuer EXECUTE and no direct API-role execution of the private guard. Disposable PostgreSQL 17 runtime suite passed; live browser/inbox acceptance remains open |
| Church Admin OTP browser UI | PR #46 resets prior-session OTP state and invokes the deployed challenge Edge Function before signup/sign-in/resend. Exact-head Preview is READY; actual inbox/browser acceptance remains open |
| Church Admin challenge Edge Function | `church-registration-otp-challenge` deployed to BelieversMeet-Staging, ACTIVE version 1, `verify_jwt = false`; browser/inbox acceptance remains open |\n| Email templates | Confirm sign-up OTP template and custom SMTP are reported configured; existing-account **Magic link or OTP** template still needs final confirmation and real send test |
| PR #46 | Open, draft, unmerged; target `staging` |
| PR #46 current integrated head | `1a916f6d61698e6ecd9d281e96d2013b91035fa6` (Chat/Profile/Super Admin, registration-bound OTP and selected Pesapal integration; open/draft, unmerged) |
| Latest Church Admin OTP application-code state | Migration `20261216170039` applied to BelieversMeet-Staging; `church-registration-otp-challenge` ACTIVE v1; table privacy and issuer privileges verified live. Exact-head PostgreSQL 17 runtime CI passed on PR #46 SHA `1a916f6d61698e6ecd9d281e96d2013b91035fa6` |
| Latest READY Preview for PR #46 branch | Deployment `dpl_G5t1hp4buXighFuHGfdsghSKHdGC` — `https://believersmeet-c7et8ntyr-adoniakasango-3522s-projects.vercel.app`, exact SHA `1a916f6d61698e6ecd9d281e96d2013b91035fa6`; stable branch Preview alias now resolves to this deployment with the branch-scoped Pesapal callback/IPN and Preview event-ticket flags |
| PR #46 exact-head deployment | READY: `dpl_G5t1hp4buXighFuHGfdsghSKHdGC`. The deployment is a normal Preview (target null) and uses the branch's stable Preview alias. The general Staging alias remains unchanged and is not the canonical candidate yet |
| PR #46 CI | On exact integrated SHA `1a916f6d61698e6ecd9d281e96d2013b91035fa6`, all three PR workflows passed: `Chat, Profile and Super Admin regression checks`, `javascript-syntax` (including `node --test tests/*.test.cjs`), and `church-registration-otp-runtime` using PostgreSQL 17 |
| Pesapal integration source acceptance | Selected donation idempotency, donation/event-ticket checkout timeouts, status handling and capability gate are now included in PR #46. Separate hardening ref run #967 previously passed **304/304** tests; the integrated PR #46 exact-head suite also passed. Full browser/Sandbox payment lifecycle remains open. |
| PR #40 Preview | READY Preview exists at https://believersmeet-d7m0zxfi1-adoniakasango-3522s-projects.vercel.app for older commit `d297f91c9378b03e0c4796a7611aa10ff8e5b05e`; later donation-verification/settings timeout changes are not deployed there |
| PR #36 Accounting source/database audit | Staging role/RLS/grants and workflow definitions checked read-only; run #968: **383 passed, 0 failed, 0 skipped** |
| PR #36 browser Preview | Its `work/*` deployment is CANCELED by the Vercel Ignored Build Step; no Accountant or Financial Viewer Staging test assignment exists |
| Chat/Profile/Super Admin Staging migrations | All **19** migration versions in the current PR #46 chat/profile/governance list are present in the Staging ledger |
| Chat Storage | `chat-voice-messages` and `chat-attachments` buckets exist and are private; 8 MiB voice and 15 MiB attachment limits, with authenticated participant/group-scoped Storage policies |
| General Staging alias | Still unchanged; it resolves to older source SHA `f5731ad958f23727101d179f632b23f75ecd0eff`. The integrated PR #46 Preview is separate and not yet the general Staging release |
| Vercel capacity | Fresh exact-SHA deployment requests are accepted; the integrated PR #46 Preview is READY |
| Production | No Production database, Auth, Edge Function, Vercel deployment, environment variable or user-data changes were made |

### Current workstream acceptance status

**P0.1 — Identity and email verification**
- Member Edge Function v13 is deployed to Staging and remains preflight-only; it does not create Auth users or auto-confirm email.
- Migration `20261216101942` is applied. The live Auth trigger creates a basic profile with null `church_id`; church attachment occurs later through `submit_church_application`.
- PR #46 adds a server-issued Church Admin registration challenge. The browser calls `church-registration-otp-challenge` before signup, existing-account OTP sign-in and resend. The Edge Function is restricted to Staging/Preview origins, HMACs the Cloudflare client IP and uses server credentials only.
- Migration `20261216170039_bind_church_application_otp_to_registration_challenge.sql` creates a private, expiring, single-use challenge; rate-limits issuance; and requires a signed JWT OTP timestamp at/after challenge issuance before both submit/resubmit RPCs. The challenge is locked and consumed atomically. Challenge time is aligned to whole-second JWT timestamp precision.
- PostgreSQL 17 runtime CI passed on source commit `e16d100a94d8a15001d9af0c704f26256fe58b1d`: prior OTP rejected; valid current OTP accepted and consumed; replay rejected; wrong-email challenge rejected; expiry and per-email/per-IP rate limits enforced; private-table privileges and service-role-only issuer grants verified.
- The migration and Edge Function are now applied/deployed to BelieversMeet-Staging. No Production Auth/schema/function changes were made. Real inbox and browser acceptance remain outstanding.
- Source commit CI also passed #194 (**82/82** focused tests) and #1029 (**290/290** repository-wide checks). A later review-only origin allowlist restriction and workflow trigger update require exact-head checks before auto-deployment.
- Still open: both Auth email templates and real email/logo delivery; clean/already-authenticated browser cases, including prior-session OTP, wrong/expired/resend/replay rejection. The migration and Edge Function have been applied only to BelieversMeet-Staging; Production is untouched.

**P0.2 — Pesapal, Giving and payment integrity**
- Donation checkout idempotency migration `20261215094919` is recorded as applied to Staging; it was not replayed.
- The integrated PR #46 source includes bounded Pesapal requests to donation checkout, donation verification, merchant settings, event-ticket checkout and shared IPN. The timer remains active through response-body reading. Pending/invalid states and ambiguous post-submission idempotency semantics are preserved. Branch-scoped Preview IPN/donation/event callback URLs and Preview event-ticket flags are configured for the integrated PR #46 alias.
- CI run #967 passed 304 tests. The READY Preview for this workstream is behind the code/test head, so later donation verification and merchant-settings timeout changes have no matching deployment yet.
- Still open: authorised Pesapal Sandbox lifecycle acceptance for pending, completed, failed, reversed, duplicate IPN, timeout/retry and invalid/review cases. The integrated Preview is READY, but browser fetch via the available inspection channel was not available. No real charge was made.

**P0.3 — Accounting and Budgeting role acceptance**
- Staging contains six roles with expected permission counts: Finance Administrator 45, Accountant 24, Treasurer 23, Budget Manager 10, Financial Approver 22, Financial Viewer 15.
- All ten reviewed role/Accounting tables have RLS enabled. Authenticated has direct SELECT only; anon has no table privileges. Assignment/approval paths use guarded RPCs. Budget creator/submitter maker-checker guard, independent journal and reconciliation approvals, and period-end controls were confirmed from live definitions.
- Staging has six assignment rows (five active, one revoked), but no Accountant or Financial Viewer test assignment. CI run #968 passed 383 tests.
- Still open: approved disposable role identities and six-role desktop/mobile browser matrix, including Church Admin role assignment/revocation, cross-church isolation, role refresh and period-end cases.

**P0.4 — Super Admin and shared workspace navigation**
- Ordinary authenticated workspaces retain the shared expandable sidebar. Super Admin uses its own dedicated top navigation: Dashboard, Administration dropdown and Logout. The Administration dropdown provides Billing, Church Approvals, Platform Users & Roles, Announcements & Broadcasts, Terms & Violation Reports, Moderation Register, Growth & Referral Insights and Audit History.
- The generic member workspace navigation loader must not be injected into `super-admin.html`; server-side Super Admin allowlist checks remain authoritative.
- Still open: verify Super Admin/non-Super-Admin access, each governance panel, and desktop/mobile behaviour on a current READY Preview.

**Admin, Accounting and Budgeting visual redesign**
- PR #46 uses the Ocean Teal / Sea-Glass / Amber design system: deep blue-teal navigation, light sea-glass canvas, white workspace cards, amber accents, readable forms/tables, keyboard focus states and reduced-motion treatment.
- The redesign is page-scoped to Admin and Accounting; the Budgeting workspace is restyled within Accounting. It does not change accounting calculations, permission checks or posting behaviour.
- Automated visual regression tests pass. Still open: browser review of Admin, Accounting and Budgeting at desktop/mobile sizes.

**P0.5 — Chat, identity and collaboration**
- All 19 relevant chat/profile/governance migration versions listed in the PR #46 source are in the Staging migration ledger.
- Direct and group chat code includes voice messages (up to 120 seconds; 8 MiB voice files), attachments (up to 15 MiB), replies/quoted context, sender identity and cross-church profile connection flows. A UI refresh failure after a successful insert does not delete the saved message object.
- Staging voice and attachment buckets are private, have the size/MIME restrictions above and have authenticated participant/group-scoped upload/read/delete policies. Message, connection and notification tables inspected have RLS enabled.
- Still open: two-account browser validation for direct/group voice recording and playback, file upload/download, replies, profile identity, friend-request accept/reject, retry/network failure and mobile layout.

**P0.6 — Events, invited churches and volunteers**
- PR #38 current source head `9b7ca97f6894dc8db52ae3b2e11662ddbd664f5c` passed full CI run #970: **324 tests passed, 0 failed, 0 skipped**. The earlier full suite run #876 (317/317) belongs to Preview commit `24cebd3e3a5f4297ae801dd0b0450c9f54077440`, not the current PR head.
- READY visual/page-load Preview: `https://believersmeet-482azhd08-adoniakasango-3522s-projects.vercel.app`, commit `24cebd3e3a5f4297ae801dd0b0450c9f54077440`. The current `work/church-invitations-volunteer-20261215` deployment is CANCELED by the Vercel Ignore Build Step. A separate `preview/event-invitations-volunteer-acceptance-20261216` ref was created from current PR #38 source for CI; Vercel has no READY deployment for it under the daily build-rate-limit.
- Read-only Staging ledger inspection found no row for prerequisite volunteer migration `20261106190000_secure_volunteer_roster_access` or candidate migrations `20261215114500_volunteer_atomic_signup_capacity_and_shift_timing`, `20261215150000_event_church_invitation_acceptance_workflow`, and `20261215153000_church_timezone_for_serving_schedule`.
- Staging does not contain `event_church_invitations`, `event_church_invitation_activity`, `church_timezone_audit`, `churches.timezone_name` or the new invitation/timezone/atomic-capacity RPCs. The live two-argument `invite_church_to_event(uuid, uuid)` remains SECURITY DEFINER with an empty search path and authenticated-only execution, but immediately appends to `events.invited_church_ids`; the pending/acceptance inbox is not live.
- Legacy volunteer roster and signup policies remain in Staging. They permit direct own-signup INSERTs, and the current `church_volunteer_roster` view is not yet filtered by event visibility. The candidate migrations remove those permissive paths and use atomic signup/cancellation RPCs with event-scoped visibility.
- Read-only data-impact preflight: 4 events contain 6 legacy invited-church entries; no duplicate event/church pairs, self-invites, orphan IDs or non-approved target churches were found. Three volunteer slots have three signup rows; none is event-linked, and there are no missing-slot, inactive-slot or capacity anomalies.
- Timezone backfill preflight: two of three churches have one valid `Africa/Kampala` entry in `accounting_settings`; one church has no valid saved timezone. Leave its timezone unset and require its Church Admin to choose an IANA timezone before creating timed shifts.
- Proposed dependency order for a reviewed rollout: `20261106190000_secure_volunteer_roster_access` → `20261215114500_volunteer_atomic_signup_capacity_and_shift_timing` → `20261215150000_event_church_invitation_acceptance_workflow` → `20261215153000_church_timezone_for_serving_schedule`. This sequence is a review plan only, not an instruction to run or replay them.
- Read-only data impact preflight: 4 events contain 6 legacy invited-church entries, with no duplicate event/church pairs, self-invites, orphan IDs or non-approved targets. Three volunteer slots have three signup rows; none is event-linked, and no missing-slot, inactive-slot or capacity anomaly was found.
- Do not test the new invitation acceptance or atomic-capacity write workflows against shared Staging, and do not apply candidate migrations until the full dependency order, verified backup, legacy-array backfill, exact grants/RLS, rollback/recovery and explicit rollout approval are complete.
### Immediate release gates
- Do not use the older PR #46 READY Preview to accept the newer Church Admin OTP source. It predates the OTP registration change; obtain a new READY Preview for the exact current application-code SHA before browser acceptance.
- Obtain a fresh Preview after the Vercel daily deployment API limit resets; do not pay to bypass the limit or change deployment filters merely to force a build. The general Staging alias currently points to older source and is not evidence for PR #46.
- Complete the actual inbox/OTP, payment Sandbox, six-role Accounting, Super Admin, chat media/replies, events/invited-church and volunteer browser cases.
- Keep all review PRs draft/unmerged until their stated acceptance gates pass. Production remains out of scope and untouched.

**Snapshot date:** 16 December 2026 (Africa/Kampala); original audit sections below retain their historical 9 December context  
**Repository:** adon-cyber/believersmeet-app  
**Release path:** staging → controlled Production review  
**Status:** Staging source and security updates continue on PR #46; exact-SHA Preview and browser acceptance remain outstanding. **Not approved for Production promotion.**

> This register is the current source of truth for release state. It distinguishes source code, applied database migrations, Vercel deployments, external configuration, manual acceptance and Production readiness. Earlier review sections are historical unless repeated here.

## 1. Repository and environment boundary

| Item | Verified state |
|---|---|
| Staging base commit for this audit | 7893785cbeb32bcd21a405cfdf9b2d05ae29aae6 |
| Production main baseline | c582755f2c921d5d12001f829d71cf43c2916fa0 |
| Staging vs Production | Staging was 57 commits ahead, 0 behind at audit start |
| Production changes made in this audit | **None** |
| Production Supabase migrations / Edge Functions changed | **No** |
| Production Vercel deployment or environment variables changed | **No** |
| Open PRs at audit start | 0 |
| Working branch for this audit | work/release-readiness-audit-20261209 |

The Staging release line contains the current implementation of Public Church/Giving, Terms of Use, church leadership request routing, Pastor/Deacon role support, Events and ticket workflows, Finance/Accounting integration, one-to-one and group video calling, public directory view hardening, updated-at trigger hardening, and Singles Corner shutdown.

### Singles Corner removal
- Removed from the Staging app route, member navigation and browser client modules.
- Staging migration 20261209100320_disable_singles_corner_module is applied.
- All Singles RPC grants and photo Storage policies were revoked; all discovery settings are off.
- Existing data was retained: 3 profiles, 18 consent rows, 3 photo records and 3 private-bucket photo objects.
- Historical migrations remain as history. Do not delete preserved profile, consent or photo data without an approved retention/deletion decision.
- Old Preview URLs may still show Singles Corner because they are built from earlier commits.

## 2. Database state and migrations

At audit start the Staging ledger had 50 applied migrations. All 50 applied versions had matching source files; 79 repository migration files did not match the current ledger. Two additional performance migrations were then applied to Staging and their exact ledger versions added to this branch.

| Version | Name | Staging state |
|---|---|---|
| 20261209104148 | optimize_rls_initplans_and_remove_duplicate_journal_line_key | Applied |
| 20261209104214 | optimize_volunteer_signup_owner_select_policy | Applied |

These migrations:
- optimized 20 RLS policies by wrapping auth.uid() and auth.jwt() in scalar SELECT expressions without changing policy roles, commands or logical predicates;
- optimized the final volunteer_signups_own_select policy;
- removed only the redundant accounting_journal_lines_church_id_id_uq unique constraint;
- retained accounting_journal_lines_church_id_id_uk, which is referenced by reconciliation, FX valuation and reversal foreign keys.

**Post-change advisor result:** the RLS init-plan warning fell from 21 findings to 0; the duplicate Accounting journal-line index warning fell from 1 to 0. No critical Supabase findings were reported.

The repository contains 79 additional migration source files that are not in the Staging ledger. Classify them as historical, alternate, manually applied or unapplied before any replay. **Never bulk-apply the unmatched files.** Every applied migration must have a matching source file.

### Remaining Staging Supabase warnings

| Finding | Current count | Release handling |
|---|---:|---|
| Anonymous-executable SECURITY DEFINER functions | 6 | Review each function and every frontend/RPC callsite; do not blanket revoke public functions needed for directory/events. |
| Auth leaked-password protection disabled | 1 | Enable through Auth configuration after review and record the exact change. |
| Authenticated-executable SECURITY DEFINER functions | 215 | Review by business domain and permission contract; many are deliberate guarded RPCs. Do not blanket revoke. |
| Multiple permissive RLS policies | 9 | Review possible policy consolidation without changing effective access. |
| RLS enabled with no policy | 38 | Many are private/service-only or deny-all by design. Confirm grants, schemas, functions and ownership before adding any policy. |
| Unindexed foreign keys | 189 | Prioritise based on table size and query workload; no blanket index creation. |
| Unused indexes | 27 | Do not drop without workload evidence and dependency review. |

## 3. Application modules: implemented vs accepted

| Area | Source status | Still required before Production |
|---|---|---|
| Public Church directory and donor-mode Giving | Integrated into Staging | Browser acceptance for guest and signed-in donors; confirm own-church lock and published instruction display. |
| Pesapal donations | Server-side checkout/verification/IPN changes integrated | Run full Sandbox lifecycle with pending and completed responses; no live charge in this acceptance pass. |
| Church leadership board and Pastor/Deacon routing | Schema, RPCs, inbox and UI integrated | Assign real Staging dummy accounts, configure routes, submit synthetic requests and verify Pastor/Deacon/Church Admin boundaries and fallback. |
| Events Free RSVP, coupons, paid tickets, photos and check-in | Source and Staging migrations integrated | Browser-test Free RSVP confirmation/cancel, coupon issuance, photo ownership, Finance support, and one accepted + one duplicate-rejected check-in. |
| Finance inbox/contact and Accounting readiness | Integrated | Verify assigned role boundaries and ticket accounting preflight on a configured dummy church. |
| One-to-one and group video calls | Security and UI source integrated; one-to-one layout matches the group-call design in this audit branch | Test two separate Staging accounts/devices, local/remote media, permissions, expiry, decline, leave/end, token renewal and mobile layout. |
| Singles Corner | Removed and access disabled in Staging | No normal acceptance required; confirm old deployed Preview URL is retired/replaced after fresh deployment. Data retained intentionally. |
| Super Admin billing | Trial/period fields already come from the subscription dashboard RPC; helper renders a trial with no period end distinctly | This branch fixes Church Admin trial banner timezone/invalid-date handling and adds regression tests. Still validate Trial Ends/Period Ends visually on current build. |
| Privacy Notice | New draft page added on this branch | Complete legal and operational placeholders and obtain Ugandan counsel/DPO approval. Not a final policy. |

### Observed Staging operational configuration
- Subscription price catalogue currently has 1 enabled currency: UGX 30,000 monthly base + UGX 150 per additional active member. Do not enable additional currencies without approved prices and billing rules.
- 2 accounting settings rows are configured and setup-completed; 1 active event-ticket accounting mapping exists. Verify the exact mapping, rate and open period for the dummy church before checkout testing.
- 0 church direct-giving profiles are currently published; direct bank/MoMo/Airtel cards will remain hidden until authorised church data is published.
- 0 active church leadership routes and 0 request assignments are present. Church Admin fallback remains the safety default until routes are explicitly configured.
- Staging has historic call/session rows and retained Singles data; do not treat table row counts as evidence that live user tests have passed.

## 4. Vercel and environment configuration

### Deployment state
- The latest verified READY deployment attached to the Staging branch at audit start still pointed to an older commit (d22cf3eb4cd3d36b2db141f3f964ab571f16c371), not the current Staging source.
- An earlier screenshot URL came from Preview commit 6f279fe55d349f4dcf62ab31e5c20b7da4d2916f; it predates the Singles Corner shutdown and later UI updates.
- Vercel rejected new deployments with HTTP 402 / api-deployments-free-per-day and a 24-hour retry window. This blocks publication of the newest Staging source until the account limit is cleared or the plan/usage is resolved.
- A READY Preview URL is not proof that the latest Staging branch is deployed. Always record deployed commit SHA alongside URL.

### Giving and event-payment variables
- Staging Preview branch has PESAPAL_IPN_URL and PESAPAL_CALLBACK_URL configured for branch staging.
- The screenshot branch work/security-public-directory-views-20261209 had separate branch-scoped donation variables added, but the old running deployment cannot inherit changes until redeployed.
- Paid event-ticket checkout is intentionally **Preview-only** in api/pesapal-event-ticket-checkout.js and requires EVENT_TICKET_CHECKOUT_ENABLED=true, EVENT_TICKET_ACCOUNTING_READY=true, PESAPAL_IPN_URL and PESAPAL_EVENT_CALLBACK_URL. Keep this gate in place until Production accounting readiness and provider settlement behaviour are formally approved.
- Production Vercel contains entries for donation callback/IPN and core Supabase/Pesapal keys, but encrypted values were not inspected. Do not expose or copy any secret into source or browser code.

## 5. Legal and privacy release gates

The current Terms of Use remains a general draft. This audit adds a separate Privacy Notice draft and links it from public pages, Giving and onboarding surfaces. The notice deliberately leaves placeholders for:
- full legal identity and address of the platform operator;
- Data Protection Officer / privacy contact;
- controller vs processor roles for churches and platform operator;
- current processor/sub-processor inventory, processing locations and cross-border transfer safeguards;
- retention periods for account, ministry, message, payment, event, security and backup records;
- children’s data policy, PDPO registration and complaint-handling process;
- final version and effective date.

Under Uganda’s Data Protection and Privacy Act, the notice must accurately explain controller identity, purposes, recipients, retention and data-subject rights. Do not treat the placeholder document as final or claim counsel approval until obtained. Relevant review references: ULII Data Protection and Privacy Act, 2019 and applicable 2021 Regulations.

## 6. Production audit blockers

- Production Supabase project metadata reports ACTIVE_HEALTHY, but database connector SQL fails PostgreSQL authentication for postgres (earlier read-only credential also failed). This means the Production schema and migration ledger have **not** been re-audited in this session.
- Do not reset Production database passwords automatically. First establish an approved recovery path and impact plan for integrations.
- Production main remains at c582755f2c921d5d12001f829d71cf43c2916fa0. No Production app, migration, Edge Function, Vercel, Pesapal variable or user data has been changed.
- GitHub reported the Production main branch as not protected at audit start. Before promotion, enable required PR review, required CI checks and protected direct pushes with the repository owner.
- A Production release cannot be certified solely from Staging tests. Reconcile Production schema/migration parity first; review the deployment diff and environment configuration; then run a planned, approved rollout and rollback.

## 7. Required manual Staging acceptance (not yet recorded as passed)

1. **Identity and permissions:** member, Church Admin, Pastor, Deacon, Finance and Super Admin using separate dummy accounts; confirm server-side restrictions.
2. **Leadership:** configure routes for test church; submit public spiritual connection, public prayer and counselling requests; verify exact assigned recipients, audit trail, private prayer protection, Pastor-only counselling and Church Admin fallback/oversight.
3. **Giving:** guest and unaffiliated signed-in donor select approved church; affiliated member cannot redirect; run Pesapal Sandbox pending → verified completed flow; verify duplicate prevention and giving history. Never use a live card.
4. **Events:** cancel then confirm Free RSVP; issue and validate Free coupon; confirm private attendee photo ownership; verify Finance messaging; paid-ticket preflight without submitting a charge; first check-in accepted, duplicate rejected.
5. **Calling:** one-to-one invitation and group call with two devices/browsers; check remote audio/video, permission denial, decline, cancel, expiry, token renewal, reconnect, leave/end, responsive screen.
6. **Billing:** confirm Trial Ends and Period Ends values, timezone, null trial period end and invalid date handling on the fresh Staging deployment.
7. **Public UX:** Public Church → Give has no workspace sidebar; donor return navigation; Privacy Notice/Terms links accessible; mobile layouts and keyboard accessibility.
8. **Legal:** qualified Ugandan counsel and the appointed privacy contact review Terms and Privacy Notice; fill every placeholder before Production.
9. **Security:** review the remaining 6 anon and 215 authenticated SECURITY DEFINER warnings by endpoint; enable leaked-password protection after Auth policy review; review multiple permissive policies and private no-policy tables.
10. **Release:** fresh READY Vercel Preview from latest Staging SHA, verify Supabase target is Staging, check runtime logs and environment variables without exposing secrets, record deployment SHA and test evidence.

## 8. Production release decision

**Do not push to Production yet.** The main blockers are:
- fresh Staging deployment blocked by Vercel daily deployment limit;
- manual browser acceptance not yet recorded;
- Terms and Privacy Notice legal approval and placeholder completion;
- Production Supabase database authentication prevents schema/migration audit;
- remaining security warnings require endpoint-by-endpoint review;
- event-ticket checkout remains Preview-only pending Production accounting/provider release design;
- branch protection and release/rollback controls should be enabled before promotion.

### Next order of work
1. Merge this audit branch to Staging after CI passes.
2. Resolve Vercel deployment limit and publish the exact Staging SHA.
3. Complete controlled manual acceptance and record evidence.
4. Complete legal/privacy review and remaining security checks.
5. Restore a safe read-only Production DB audit path and compare schema/migrations.
6. Prepare a separate Production PR/release candidate and rollback plan.
7. Promote only after explicit owner approval.

**This register does not authorise Production deployment.**

## 8. Church registration and Super Admin approval channel — 9 December 2026

**Staging source merge:** `ae7072728337993c54f01d4d46498d9102e1f8d8`  
**Merged PR:** [#26 — Complete church registration and Super Admin approval workflow](https://github.com/adon-cyber/believersmeet-app/pull/26)  
**Staging CI:** [Run 48307363710](https://github.com/adon-cyber/believersmeet-app/actions/runs/48307363710) — passed.

### Implemented and applied to Staging

- Church registration now collects a required, reachable Church Admin contact number and saves it on the applicant profile through the server-side registration/resubmission RPC.
- Registration accepts optional church registration evidence, an authorisation/leadership letter or other supporting evidence.
- Evidence is stored in a dedicated private Storage bucket, restricted to PDF/JPG/PNG/WebP files up to 5 MB. Applicants can access only their own application evidence; Super Admin reviewers can access evidence through short-lived signed links.
- Super Admin queue now uses `list_church_applications_v2()` and displays the applicant's name, email, phone, profile state, verification flag, country/currency, latest submission time, supporting evidence and application status history.
- Super Admin can approve, reject or request changes. Rejection/request-changes feedback is required and bounded to 10–1,000 characters.
- Each decision writes an in-app notification for the applicant in the same transaction as the status change. The existing church status-history trigger records the decision/feedback transition.
- Approval preserves the existing automatic first Church Admin assignment, starts the 60-day trial and creates/updates the church subscription from the enabled price catalogue.
- The application result and applicant status APIs no longer expose the church join code before approval. The status page releases it only after the application is approved.
- The earlier church-registration pricing lookup race fix is included: the form waits for its in-flight pricing lookup rather than failing when the user proceeds quickly.
- A follow-up migration explicitly qualifies Storage object paths in the nested church lookup; live-policy inspection confirms the policy now references the uploaded object path instead of the church name.

### Staging database migrations

| Version | Migration | State |
|---|---|---|
| 20261209124600 | complete_church_application_review_workflow | Applied |
| 20261209125528 | fix_church_application_document_storage_path_scope | Applied |

Live Staging checks confirmed the new private bucket is not public, new review/document RPCs are not executable by `anon`, and the critical Supabase security advisor returned no findings. The remaining authenticated-executable SECURITY DEFINER lint warnings are expected to include guarded RPCs and still require the existing function-by-function review; no blanket grants or revocations were made.

### Remaining acceptance gates — not yet browser-passed

1. Submit a new Staging application with a valid applicant phone and an optional supporting document. Confirm the application remains pending and no join code is shown.
2. Sign in as Super Admin, open the queue, confirm applicant details and latest submission time, and open the private supporting document.
3. Request changes with meaningful feedback. Confirm the applicant receives an in-app notification and sees the exact feedback on the status page.
4. Sign back in as the applicant, attach or replace evidence, resubmit, and confirm the queue's latest submission time/history changes.
5. Approve the application. Confirm the applicant becomes the first Church Admin, the 60-day trial/subscription is created, the applicant receives an approval notification, and the join code appears only after approval.
6. Test rejection with a meaningful reason, confirm the applicant notification/status message, and verify the resubmission path.
7. Test negative permissions: a different member must not read the evidence or application details, and an authenticated non-Super-Admin must not read the Super Admin review queue or execute decisions.

### Deployment status and environment boundary

- GitHub Staging source is now at `ae7072728337993c54f01d4d46498d9102e1f8d8`.
- The latest recorded READY Vercel deployment attached to the `staging` branch still serves older commit `d22cf3eb4cd3d36b2db141f3f964ab571f16c371`.
- The latest READY branch Preview for this work served commit `0971044f9c76e2fa18b37ba868ca555816703072` and its build logs confirmed the Staging Supabase project `namosoubpvwbspuczzqj`; it is still not the exact merged Staging SHA.
- Vercel is reporting `api-deployments-free-per-day`, so the current merged Staging source has not yet been deployed as a fresh READY deployment. Do not mark the browser acceptance gates above passed using an older Preview.
- Production main, Production Supabase, Production Edge Functions, Production Vercel deployment/environment variables, Pesapal production configuration and Production user data remain untouched.
