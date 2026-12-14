# BelieversMeet Release Readiness Register

**Snapshot date:** 9 December 2026 (Africa/Kampala)  
**Repository:** adon-cyber/believersmeet-app  
**Release path:** staging → controlled Production review  
**Status:** Staging source consolidated; controlled browser acceptance and release prerequisites remain. **Not approved for Production promotion.**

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


## 9. Follow-up review — 13 December 2026: chat identity, replies, referral attribution and Super Admin governance

This section supersedes earlier status notes where the source state has changed. It records source and test status; it is not evidence of browser acceptance or migration application.

### Source branch and automated checks

- PR [#32 — Profile Identity, Messaging Replies, Super Admin Governance and Accounting UI](https://github.com/adon-cyber/believersmeet-app/pull/32) remains **open and draft**, targeting the Staging branch.
- Current PR #32 head: 959720fa984632fa41afe0e80c77b3839c124b5a.
- GitHub Actions run [49074422756](https://github.com/adon-cyber/believersmeet-app/actions/runs/49074422756) completed successfully on that exact SHA. Both the tracked-JavaScript syntax check and Node test suite (tests/*.test.cjs) passed.
- The current source includes private group-chat identity for Church Admins, authorized group rosters, direct and group message replies, voice/file reply references, Super Admin announcement and audit workflows, role/moderation audit readers, and private aggregate signup attribution.
- The homepage contains the optional “How did you hear about BelieversMeet?” section. Its selection is carried through the member and church registration forms. The signup-attribution table is private; Super Admin reporting returns aggregate counts only.
- The group-chat message renderer was corrected so an incoming message has one avatar on the left and the current user's own message has one avatar on the right. A regression test was added.
- The Super Admin page and initialization log now use “Super Admin Control Center” rather than “Developer Control Center”.
- PR [#33 — Polish Super Admin workspace and remove duplicate navigation](https://github.com/adon-cyber/believersmeet-app/pull/33) remains a separate draft. It overlaps PR #32 in super-admin.html and js/super-admin.js; do not merge it independently without reconciling those files.

### Announcement delivery and notification capabilities

- Official platform announcements are delivered in the member **Feed → Official Announcements & Church Bulletins**.
- The announcement audience can be all active users, administrators, or members of one approved church. Start and expiry times are enforced; scheduled items are not visible before start and expired items are removed from the recipient feed.
- Super Admin creation, editing, early expiry and deletion use guarded RPCs and a private audit history with actor, action and reason.
- The platform already has an in-app notification bell/dropdown, unread count, mark-as-read, realtime updates, and incoming one-to-one call invitations. Do not build a second notification inbox. A future enhancement may add user-controlled browser/mobile push and email delivery, preferences, and delivery/retry reporting.

### Current deployment and database boundary

- GitHub Staging source was observed at c56312f9340277c75a2ca2aa6114f67e72340f8e during this review.
- The latest READY Vercel deployment attached to the Staging branch serves older commit f47b56ccd491e1da605909b90d4ab656e8933c29.
- The Preview associated with PR #32 head 959720f was **CANCELED** because the project's Ignored Build Step returned exit code 0. This is a skipped deployment, not a failed application build; however, there is no fresh READY Preview for this exact SHA.
- The PR is not merged, and browser acceptance must not be claimed using an older deployment. Reconcile the Staging migration ledger before applying any source migration; the presence of a migration file in this branch does not prove that it has been applied.
- No Production merge, Production deployment, Production database migration, Production Edge Function change, or Production payment-configuration change was performed in this review.

### Privacy and Terms status

- privacy-notice.html now displays **Effective 11 December 2026 · Version 1.0** and identifies a platform privacy contact. This supersedes the earlier note that the notice itself was still visibly a draft. Its effective date does not establish counsel approval or regulatory certification.
- terms-of-use.html displays an effective date of 9 December 2026 but still describes itself as a general platform draft and says it is not legal advice. Qualified legal review and final approval remain open release gates.

### Required manual Staging acceptance for PR #32

1. Verify private Church Admin chat identity setup, names and photos for every participant, including group creators/leaders; confirm church-owned public branding is unchanged.
2. Test direct and group text replies, voice replies and file-attachment replies across two or more dummy accounts; verify quote content, sender labels, realtime rendering, and server rejection of cross-conversation reply references.
3. Test group avatar placement on both sides and responsive layout on desktop and mobile.
4. Test cross-church profile discovery and connection requests for a newly created account and an existing account; verify the server controls visibility and messaging eligibility.
5. Test Super Admin announcements for all three audiences, schedule boundaries, automatic expiry, edit/expire/delete operations, and audit history using separate recipient roles.
6. Test optional referral attribution for member and church registration, including the unanswered path and aggregate-only Super Admin reporting.
7. Test role-change, moderation and announcement audit permissions using a non-Super-Admin account.
8. Recheck the billing table's Trial Ends and Period Ends values and the Accounting workspace UI with a controlled Staging church and currency configuration.

### Product gaps identified for the roadmap

1. **Church service and small-group attendance:** the repository contains event ticket check-in, but no dedicated recurring service/group attendance workflow. Add service sessions, roster or QR check-in, attendance corrections with audit history, and church-scoped attendance reports.
2. **Visitor and member-care lifecycle:** conversion requests and the Pastor/Deacon Leadership Inbox cover important request routing, but a unified visitor/new-believer/member onboarding pipeline with consent-aware follow-up tasks, assigned owners and outcomes is still a meaningful next capability.
3. **Notification delivery expansion:** extend the existing realtime in-app notification system with optional browser/mobile push and email preferences, digests, delivery status and retry handling rather than duplicating the current inbox.
4. **Accounting workflow completion:** journal, budget, multicurrency and reporting foundations are present. The remaining work is end-to-end acceptance and closing workflow gaps, not starting another disconnected accounting foundation.

**Recommended next feature after this release candidate:** build the church service and small-group attendance module, with secure church-scoped sessions and reports, then connect attendance trends to consent-aware pastoral follow-up.


## Follow-up review — 13 December 2026: direct voice-message access

- Investigated the Inbox fallback text “Voice message unavailable for this account.” The client displays it when it cannot obtain a signed URL from the private `chat-voice-messages` bucket.
- Staging records showed valid `BMVOICE1` message metadata and matching audio objects, so the recordings had uploaded successfully. The bucket was private and the direct-message access helper returned true for both conversation participants.
- Root cause: authenticated users had EXECUTE on `private.can_access_chat_voice_direct_message(...)`, but no USAGE on the `private` schema. The Storage RLS policy therefore could not resolve its helper. A second missing permission was found while exercising the combined Storage policies: the private `can_manage_group_membership(uuid)` helper, referenced by the private group-chat photo policy, was not executable by authenticated users.
- Added and applied Staging migrations `20261213173039_grant_authenticated_private_schema_usage_for_chat_storage` and `20261213173151_grant_authenticated_execute_group_membership_storage_helper`. These grants provide schema lookup and one scoped boolean authorization helper; they do not grant access to private tables and do not make the voice bucket public.
- Verified with the `authenticated` database role that the recipient can read the exact voice object through the Storage RLS policy. The bucket remains private. Actual in-browser signed-URL generation and audio playback still require manual Preview acceptance.
- Production was not accessed or changed. Source migration files and regression coverage are committed on the PR #32 review branch; they must not be treated as applied to Production.

## Follow-up review — Public church discovery and How It Works refresh

- Updated `system-flow.html` to explain current visitor, member, church-team and leadership workflows, including message replies, personal chat identities, one-to-one/group video calls, role-based request routing, official platform announcements in Feed, events, giving and church finance tools.
- Removed the stale Singles Corner / Singles Meetup explanation from How It Works.
- Confirmed that `public-church.html` is the anonymous public directory entry point. It lists churches from the approved `church_directory` view, supports church-name and location/address filters, opens individual profiles using `public-church.html?id=...`, and can show a location map and directions from church-published address or coordinates.
- Added direct Find a Church links to the homepage navigation and hero. Updated the public directory navigation and search labels to make discovery and location lookup clearer.
- Added static regression checks and Staging manual acceptance items for this public journey.
- No database migration is required for these static guidance/navigation changes. This review does not imply they are merged into Staging or deployed to Production.

## Follow-up review — Public journey, church discovery and next feature sequence

### Work completed on the review branch
- The public guide `system-flow.html` has been rewritten to describe the current visitor, member, church-team and leadership journeys. It now explains direct/group messaging and message replies, private personal chat identities, one-to-one/group video calls, Pastor/Deacon/Finance roles, request routing, official announcements, event registration, giving and church finance tools.
- Removed the outdated Singles Corner / Singles Meetup paragraph from How It Works so the public guide does not advertise a retired feature.
- Added a direct **Find a Church** link to the homepage navigation and hero. The existing homepage Discover card remains in place as an additional entry point.
- The public directory now labels the action clearly as **Find an Approved Church**, explains name and location/address filtering, and provides clearer public-page navigation. The directory remains the public page at `public-church.html`; selecting a church opens its public profile.
- The public profile’s **Location & Map** card now explains that maps/directions use church-published address or coordinates. A map and Get Directions link appear only where those public location details are available; otherwise the page displays the missing-location message.
- The new static tests cover the public directory entry point, location search, profile map/directions contract, and the updated How It Works content.
- No database migration is required for these HTML, copy, navigation and test changes.

### Automated verification
- Code commit `5867d51f22513bcc309e57fc33a332d5ed679d80` passed GitHub Actions run [49144585170](https://github.com/adon-cyber/believersmeet-app/actions/runs/49144585170): tracked JavaScript syntax and the complete Node regression suite both succeeded.
- The immediately preceding commit had a test-authoring regex issue; that test was replaced with literal-source assertions and the corrected code commit passed. The earlier failure is superseded.
- This is automated source verification only. It does not replace anonymous browser testing of the directory and maps or real two-account acceptance of member workflows.

### Product roadmap to continue
1. **Church service and small-group attendance:** introduce recurring service/group sessions, rosters, manual and QR-assisted check-in, duplicate prevention, audited corrections, visitor attendance and church-scoped reports. Keep this separate from event ticket admission check-in.
2. **Visitor and member-care lifecycle:** build on existing public connection/conversion requests and the Pastor/Deacon Leadership Inbox with consent-aware assignment, due dates, contact attempts, outcomes and a restricted follow-up timeline. Do not create a duplicate prayer/counselling inbox or bypass existing routing.
3. **Notification delivery expansion:** extend the current in-app notification system with optional push/email preferences, digests, delivery status and retry handling.
4. **Accounting workflow completion:** complete journals, budgets, multicurrency, reconciliation and FX valuation acceptance; do not start a second accounting foundation.
5. **Release acceptance:** verify the public church search/map path, current PR #32 workflows, payment sandbox outcomes, role boundaries, billing dates, responsive layouts and legal-review status.

The attendance and visitor/member-care items are planned work, not features currently available to members. Keep them out of public feature claims until implemented and tested.

## Follow-up review — Recurring service and small-group attendance

- Added `attendance.html` and `js/attendance.js` with recurring church-service / small-group schedule creation, member roster marking, session open/close, time-limited QR-link self check-in, anonymous visitor counts and personal attendance history.
- Added the Attendance & Check-In entry to the authenticated Ministry navigation. The page itself performs its own auth check rather than using the legacy `auth-guard.js` redirect that routes normal members away from non-feed pages.
- Added `supabase/migrations/20261213190000_church_service_and_group_attendance.sql`. It creates private schedule/session/record/audit tables, RLS, no direct table grants, and allowlist/role-checked SECURITY DEFINER RPCs. The migration was applied successfully to BelieversMeet-Staging; the ledger version recorded by Supabase is `20261213182044`.
- Staging verification confirmed all four private tables have RLS enabled, no direct SELECT/INSERT for authenticated or anon, all 11 public RPCs are SECURITY DEFINER and execute only for authenticated users, and the table row counts are currently zero.
- A read-only runtime smoke test invoked each RPC through invalid/unauthenticated parameters and confirmed expected authorization/validation failures rather than runtime compilation errors.
- Event ticket admission remains separate. No `event_attendees`, event registration or ticket table is written by this module.
- Browser acceptance is still required for real Church Admin/Pastor/Deacon/group leader/member accounts, time zones, QR expiry, duplicate check-in, correction audit, anonymous visitor totals and mobile layouts. This does not authorize Production migration or deployment.


## Follow-up review — Consent-aware visitor/member-care workflow

- Extended the existing `church_request_assignments` rows with a next follow-up date, last-contact timestamp and outcome. No duplicate request or inbox table was added.
- Added a private `private.church_request_followup_log` and two authenticated RPCs: `get_my_leadership_followup_overview` and `record_my_leadership_followup`.
- Follow-up is intentionally limited to assigned `new_believer` and `prayer_guidance` conversion requests with `consent_given = true`. The caller must remain an active, unblocked Pastor or Deacon and the assignment must belong to that caller in the same approved church.
- Leadership Inbox now supports scheduling a follow-up, logging contact attempts, capturing an operational outcome, scheduling a meeting, referring to another leader, and completing or recording declined contact. Completion/declined states close and archive the existing assignment.
- Private follow-up notes are capped at 500 characters and are intended only for operational outcomes. The UI explicitly warns users not to enter prayer/counselling details. Prayer requests and counselling appointments do not receive the new panel and keep their existing privacy rules.
- Existing Church Admin handling of public church-membership requests remains unchanged. No change was made to public connection consent capture or Super Admin/Church Admin roles.
- New static regression coverage: `tests/church-connection-followup.static.test.cjs`.
- **Not yet applied to Staging or deployed in Preview** at the time of this entry. The migration must be validated, applied only to BelieversMeet-Staging, and followed by full CI and Preview verification.


### Staging database validation — follow-up migration
- Applied `20261213200000_consent_aware_connection_followup.sql` successfully to BelieversMeet-Staging project `namosoubpvwbspuczzqj`. Supabase recorded migration version `20261213183519` as `consent_aware_connection_followup`.
- Confirmed `private.church_request_followup_log` has RLS enabled and no direct SELECT or INSERT privileges for authenticated or anon browser roles.
- Confirmed `get_my_leadership_followup_overview()` and `record_my_leadership_followup(uuid,text,timestamptz,text,text,text)` are SECURITY DEFINER with an empty search path, executable by authenticated users and not executable by anon.
- Confirmed the new assignment metadata columns exist and the unauthenticated / invalid-scope runtime smoke test fails closed without SQL compilation errors.
- Existing source request rows and assignments were not modified by the migration; no follow-up entries were inserted. The Staging follow-up log is initially empty.
- Automated regression suite passed on the immediately preceding full source commit; the final UI date-validation refinement is awaiting its own final CI run.
- No Production database, branch, environment variable or deployment was changed.


### Attendance alternative schema and cross-church scope hardening
- Reviewed the newer alternative design committed as `0190e3c1ddb72dcf49b423e6f4ce2b2675f7b814`. It recreated `private.church_attendance_sessions` with an incompatible column/RPC contract and could not safely run beside the attendance schema already applied to Staging.
- Preserved that complete alternative SQL under `docs/archived-attendance/20261213213200_church_service_and_group_attendance.sql.disabled` and removed it from `supabase/migrations` so it cannot be picked up as a second conflicting migration.
- Carried its essential cross-church group-scope hardening into the active model. Both the base migration and the new `20261213220000_harden_attendance_group_scope.sql` validate session type, group_id pairing and group ownership before Church Admin or Super Admin authorization shortcuts.
- Hardened the member-eligibility helper to reject a session whose referenced group does not belong to the session's church.
- Applied the hardening migration successfully to BelieversMeet-Staging. Supabase recorded version `20261213183930` as `harden_attendance_group_scope`.
- Verified both private helper functions remain SECURITY DEFINER with an empty search path and are not directly executable by authenticated or anonymous browser roles. The null-scope runtime smoke test passed.
- Visitor check-in in the active product remains aggregate-only (no names or contact details stored in attendance). People who request contact are handled by the existing public church connection form, which requires informed consent. The archived alternative's optional visitor contact field is not active.


## Latest Staging review — 13 December 2026

### Super Admin navigation correction
- Restored the dedicated Super Admin navigation on `super-admin.html`: Control Center/Dashboard, the platform **Administration** dropdown and its own Logout action. The Super Admin page no longer loads the general workspace sidebar.
- Added the current governance destinations to that dropdown: Billing, Church Approvals, Platform Users, Growth & Referral Insights, Official Announcements, Terms & Violation Reports, Violation Register & Moderation, published Terms/Privacy pages and Audit History.
- Other signed-in workspace pages retain one role-gated **Super Admin** entry in their normal Administration section. The duplicate Platform Administration sidebar section was removed.
- The corrected navigation and complete regression suite passed GitHub Actions run **#608** on commit `6656e8353efb3af6e9f2bc6dfe50b0cb92410476` (322 tests, 0 failed).
- Dedicated Preview branch `preview/growth-referral-chat-governance-20261213` was advanced to the tested source. Vercel refused a new deployment with HTTP 402, `api-deployments-free-per-day`; the READY deployment still serves the earlier commit `320fccc8852d7aa8d16ce3a8e4f1fc6c00c42d65`. Do not use that older URL as evidence of the restored navigation.

### Notification delivery foundation repair
- Applied Staging migration `20261213193645_repair_message_notification_triggers`; the exact matching source file is checked into PR #32.
- Repaired `public.create_notification_trigger()`: it is now a `SECURITY DEFINER` trigger with an empty search path, inserts the required notification title, validates an active/unblocked recipient, and links to the direct conversation. Finance notifications preserve the Finance department route.
- Updated `public.create_group_message_notification()` to match the approved group roster: approved group members plus designated group creator, leader and group admin, provided they are active/unblocked in the same approved church. The sender is excluded.
- Both trigger functions are owned by `postgres`; execute is revoked from `PUBLIC`, `anon` and `authenticated`. No client-side notification INSERT grant or broader RLS policy was added.
- Legacy browser `window.sendNotification` is now explicitly deprecated and does not attempt a browser INSERT. The existing Church Application approve/reject/request-changes RPCs continue to write their own notification rows server-side.
- A rollback-only Staging test under the `authenticated` role verified a direct message creates one recipient notification and a group message creates notifications for the eligible group recipients, including the designated Church Admin, while excluding the sender. Direct and group links resolve to the expected page/query format. A follow-up check confirmed no test messages remained.
- GitHub Actions run **#613** passed on commit `747ad1165c6545dad79907c2ca508603468d6663`: JavaScript syntax and the full regression suite (**325 passed, 0 failed**).
- Security Advisor did not list either new trigger function as callable through the anon/authenticated API roles. After the preference/device work, it flags five new authenticated-only SECURITY DEFINER RPC wrappers under its generic authenticated-function warning; each explicitly checks `auth.uid()`, restricts its query/update to that user, uses an empty search path and is not executable by `anon`. Project-wide findings still require the existing endpoint-by-endpoint review; do not blanket grant or revoke functions.
- Still required: live two-account browser acceptance for direct text/voice/attachment and group notifications, no-duplicate behavior across reconnect/retry, and the complete notification UX. The rollback-only SQL smoke tests do not replace this browser pass.
- Email and Web Push dispatch remain disabled. The private preferences, device-subscription RPCs, idempotent outbox, attempt history and worker controls are now applied in Staging; the `notification-dispatch` Edge Function is also ACTIVE at version 1. No notification schedule exists, and the status of Edge Function provider secrets still requires direct Staging Dashboard verification. Keep one canonical in-app inbox; do not claim external delivery until providers, browser consent and scheduling are configured and accepted.



### Notification preferences and delivery queue foundation
- Applied Staging migration **`20261213194559_notification_preferences_push_devices_delivery_outbox`**. The matching migration source is checked into PR #32.
- Added private `notification_preferences`, `notification_push_subscriptions`, `notification_delivery_outbox` and `notification_delivery_attempts` tables. All four have RLS enabled, no browser policies, and no direct privileges for `anon`, `authenticated` or `service_role`.
- Added owner-scoped authenticated RPCs for getting/updating preferences, registering a push device, listing safe device metadata and revoking a device. Only hashed endpoint identifiers are used for lookup; device list results do not expose endpoint URLs or encryption keys. Registration limits an account to 10 active devices.
- Settings includes an Email Notifications selector (`off`, immediate, daily digest, weekly digest) and IANA digest timezone input. It explicitly tells users that no email is sent until provider delivery is activated. The browser does not request push permission yet.
- A rollback-only Staging transaction saved a daily digest preference and `Africa/Kampala` time zone, registered and listed a device, and confirmed a second account could neither see nor revoke that device. After a separate notification insert, the enqueue trigger produced exactly one `email_digest` and one `push` outbox row. All test changes were rolled back.
- Post-migration read-only verification confirms no preference, device, outbox or attempt rows were retained. Authenticated/anon cannot directly read the private device table or insert outbox rows.
- GitHub Actions run **#622** passed on commit `aadf4c1f0e580d1b1a9c9c58236ceca48dc4855a`: **330 tests passed, 0 failed**.
- The five new public RPC wrappers are intentionally SECURITY DEFINER so they can operate on unexposed private tables. They are callable by authenticated only, each checks `auth.uid()`, uses an empty search path and derives ownership from the session. Supabase Security Advisor reports its generic authenticated SECURITY DEFINER warning for these wrappers; no anon execution is granted.
- Still outstanding: verification/configuration of Staging Edge Function provider secrets and sender-domain identity, a public-key-only VAPID configuration path, service-worker permission/subscription and device-revocation UX, a scheduled digest/dispatch invocation, real provider delivery and two-account browser acceptance. The service-role-only database claim/settle and bounded retry controls are implemented, and the Staging Edge Function dispatcher is deployed (see the next review entry).
- Delivery is **not active**. Preferences and queued jobs are persisted, but no email or push is sent or claimed delivered until Staging provider configuration and worker acceptance pass.



### Notification delivery worker claim/retry controls
- Applied Staging migration **`20261213195405_notification_delivery_worker_claim_and_retry_controls`** and checked in the exact matching source file.
- Added `public.claim_notification_delivery_batch`, a service-role-only SECURITY DEFINER RPC with pinned empty search path. Execution is granted only to `service_role`; it does not inspect JWT claims, so the newer Supabase non-JWT secret-key flow is supported. It validates batch size, recovers five-minute stale leases, rechecks current preferences and eligible confirmed email/active device destinations, honors local digest windows, and claims rows using `FOR UPDATE SKIP LOCKED`.
- The claim RPC returns private device endpoints and key material only to the service-role worker, never to browser roles. `anon` and `authenticated` execution are revoked.
- Added `public.complete_notification_delivery`, also service-role-only and lock-token-bound. It records one attempt, rejects stale/duplicate completion, records safe provider/error metadata, and applies bounded exponential retry capped at six hours, moving jobs to failed at max attempts.
- A rollback-only Staging worker test claimed one email and one push row, completed email as sent, push as retry, wrote two attempt records and rejected a replay with the old lock token. It verified `service_role` can claim and both `anon` and `authenticated` cannot. No outbox/attempt rows were retained after rollback.
- GitHub Actions run **#626** passed on commit `14d5217dc8712bfff2987011195d8d071402a406`: **333 tests passed, 0 failed**.
- No provider request was made. The Staging Edge Function worker is deployed below; still required are verified/configured email provider/sender credentials, VAPID keys, browser service-worker permission/device UX, a cron/scheduler invocation, live retry/digest timing and two-account delivery acceptance.
- External delivery remains disabled. Queued records are not delivered records; no email or browser push is claimed sent.

- Applied Staging migration **`20261213195851_notification_worker_secret_key_compatibility`** to ensure the service-role-only RPCs work with the current Supabase secret API key model without relying on JWT claims. A rollback-only `SET ROLE service_role` test with no JWT claims successfully claimed/completed an email job; authenticated/anon execute remained false.
- Applied Staging migration **`20261213200009_notification_worker_channel_selection_and_push_cleanup`**. The new channel-aware claim RPC accepts only provider-ready channels, leaving other channel jobs queued; a worker-only revoke RPC clears expired push endpoint and key material after permanent 404/410 responses.
- A rollback-only channel test enabled both email and push, claimed only email, completed it as sent and confirmed push remained queued.
- Deployed Staging Edge Function `notification-dispatch` version 1 (ACTIVE, `verify_jwt=false`) using `@supabase/server@1.10.0` with `auth: "secret"` and `web-push@4.0.0`. It supports Resend email and VAPID Web Push, batches digest notifications per user, uses generic lock-screen content, keeps links same-origin and checks channel configuration before claiming jobs.
- GitHub Actions run **#637** passed on commit `368e666e9c8b70ad315f7ff0b0e3bbd665ab0c89`: **340 tests passed, 0 failed**.
- No provider secrets were added in this review, no scheduler was created and no provider HTTP requests were made. The function remains fail-closed and returns `not_configured` before claiming if no channel is configured. The Supabase Edge Function secret store was not inspectable through the available connector, so its current secret state must be verified directly in the BelieversMeet-Staging Dashboard before scheduling. Use Vault + pg_cron/pg_net for any schedule; never commit the Supabase secret API key.


### Late Staging notification verification — 13 December 2026
- Read-only migration-ledger inspection confirmed all five notification migrations are recorded on BelieversMeet-Staging, including the message-trigger repair, private preference/device/outbox tables, worker claim/settle controls, non-JWT secret-key compatibility and provider-channel selection.
- Confirmed the deployed `notification-dispatch` Edge Function is ACTIVE version 1 and the deployed `index.ts` is byte-identical to the checked-in branch source.
- Confirmed no notification job exists in `cron.job`; the outbox currently contains zero rows, and no external provider request was made.
- A rollback-only authenticated preference/queue smoke test saved the daily digest/Africa-Kampala selection, inserted a test notification, verified the resulting digest job remained queued when only push was offered to the worker, and rolled back all changes. Follow-up queries found zero retained test notifications, preferences or outbox rows.
- Direct browser access to the private preference, device and outbox tables remains denied. The own-preferences/device RPCs are authenticated-only; worker claim/settle functions remain service-role-only.
- The available Supabase connector does not expose the Edge Function secret store. A Vault secret-name query returned no matching notification provider names, but this is not proof of Edge Function secret absence; verify the actual Edge Function secrets in the Staging Dashboard.
- GitHub Actions run **#642** passed on code commit `a2c041f3e4dcb3980f3fa9251c16886363872e29`: **340 tests passed, 0 failed**. The subsequent PR-head commits changed only documentation; this CI result validates tracked JavaScript syntax and the static regression suite, but does not replace live browser or provider acceptance.
- The dedicated `preview/growth-referral-chat-governance-20261213` branch is synchronized to the final PR #32 source after these documentation updates. The app Preview remains subject to the Vercel daily deployment cap; do not use the older READY deployment as evidence for the current source.


### Browser push consent and authenticated key configuration — 13 December 2026
- Added `notification-push-config` as a separate BelieversMeet-Staging Edge Function. It is **ACTIVE, version 1, `verify_jwt=true`**; the deployed `index.ts` was read back and matched the checked-in source.
- The endpoint requires a valid signed-in bearer token, confirms the caller has an active, unblocked profile, and returns only the VAPID public application-server key. It does not read or return the VAPID private key. It reports `available=false` when no valid public key is configured.
- Updated Settings with explicit **Enable on this browser**, **Remove device**, and **Turn off on all devices** controls. The browser permission prompt is called only from the Enable button's click handler, never on page load. Subscription writes and removals use authenticated owner-scoped RPCs; the frontend does not access private subscription tables directly.
- Added `service-worker.js`. Notifications show generic BelieversMeet lock-screen text and navigate only to validated same-origin paths; confidential message text, prayer/counselling details and attachment data are not rendered by the service worker.
- Added regression coverage for click-to-consent ordering, authenticated public-key configuration, safe device RPC calls, generic lock-screen content and same-origin navigation. GitHub Actions run **#654** passed on application-code commit `aff629a837523285d36ec1649909fd9712b0e939`: **344 tests passed, 0 failed**. The following branch changes were documentation-only.
- No VAPID keys, Resend credentials or other notification provider secrets were added by this implementation. The available connector cannot inspect the Supabase Edge Function secret store; check the actual Staging Edge Functions → Secrets screen before enabling browser push or email. A Vault-name inventory is not conclusive evidence about Edge Function secrets.
- No real browser permission prompt, push subscription or provider delivery was exercised. The notification dispatcher remains unscheduled; read-only inspection found no notification entry in `cron.job`, the outbox had zero rows, and the rollback-only verification left no diagnostic rows.
- Remaining acceptance: verify Staging keys/provider sender configuration; use two signed-in Staging accounts and supported secure-context browsers to test opt-in/deny/revoke/remove/disable; test actual push/email, digests, unsubscribe and retries; then schedule the Staging worker using Vault-backed secret material. Do not enable delivery before these checks pass.




### Accounting workflow and native multicurrency readiness review — 13 December 2026
- Reviewed live Staging accounting settings, enabled currencies, chart of accounts, journal snapshots, budgets, reconciliation states, exchange rates, FX configuration, positions and valuation runs for the active test church.
- Authenticated Finance Administrator checks passed for account read, journal creation/posting, budget management/approval, reconciliation management, settings management, foreign-currency account setup, FX account mapping and FX valuation management.
- Role boundary review: Pastor retains financial-approver/treasurer approval duties but cannot post journals or manage the native-multicurrency feature gate. Deacon and Church Admin do not inherit Finance journal-post or FX-management permissions.
- The 2026 trial balance returned 25 rows, all balanced, with UGX 110,000 debit and credit totals. Posted/reversed journal header totals matched line totals and native-currency snapshot fields were populated.
- Three completed reconciliations exist in Staging. Two tie exactly; the third has a UGX 5,000 deposit-in-transit difference recorded in its approved detail and validated by the reconciliation approval logic. This is an explained outstanding bank item, not an unexplained variance.
- An approved budget exists and its budget-vs-actual reporting RPC is accessible to the Finance Administrator. Additional expense actuals and complete approval/browser workflow acceptance remain open.
- The active church has functional UGX and enabled UGX/USD, but no active USD monetary asset account, no independently approved USD-to-UGX closing rate for the latest open accounting period end, no valid FX gain/loss mapping for active funds and no FX valuation runs. Existing approved spot rates do not satisfy a period-end closing-rate requirement.
- Applied Staging migration **`20261213202455_accounting_native_multicurrency_feature_gate`**. Added a readiness RPC and audited enable/disable RPC requiring `accounting.settings.manage`. Enable checks require a foreign monetary asset account for every enabled foreign currency, an approved closing rate into functional currency, and valid realized/unrealized gain/loss mappings for every active fund. Disable checks block non-zero FX positions and unfinished valuation runs.
- Added the readiness card to Accounting Settings. It shows server-derived blockers and requires a reason for every gate change. No direct `accounting_settings` UPDATE grant was added; feature changes use only the protected RPC and immutable accounting audit log.
- Staging feature flag remains **disabled**. The current readiness result correctly blocks activation until the USD monetary account, closing rate and Unrestricted fund FX mappings are configured. Pastor cannot execute the Finance Administrator readiness operation.
- GitHub Actions run **#648** passed: **348 tests, 0 failures**, including the new feature gate and Settings UI checks.
- Still required: configure the USD monetary account through the existing supported RPC, add/approve a USD-to-UGX closing rate, map all four FX gain/loss accounts for each active fund, repeat readiness and then perform rollback-only USD journal, valuation, approval/posting and FX-position tests.
- No Production schema, code, Auth configuration or deployment was changed. No Staging journal, budget, reconciliation, rate, account or position data was modified by this review.

### Current release boundary
- PR #32 remains an open draft against Staging; it has not been merged.
- Attendance and consent-aware visitor/member-care follow-up are present in source and applied to BelieversMeet-Staging, but their two-account/device and role-boundary browser acceptance remains open.
- Public Church directory/search/map and revised How It Works source checks are in place; anonymous guest/mobile browser acceptance remains open.
- Payment Sandbox lifecycle, real two-account chat/voice/file playback, video-call media checks, Leadership role routing, billing-date visuals and legal review remain release gates.
- No Production code, database migration, Auth configuration, environment variable or deployment was changed in this review.
