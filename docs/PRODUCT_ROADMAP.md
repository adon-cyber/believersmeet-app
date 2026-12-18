# BelieversMeet Product Roadmap

**Updated:** 17 December 2026 (Africa/Kampala) — P1 exact-head validation, origin hardening and read-only Staging preflight refreshed
**Repository:** `adon-cyber/believersmeet-app`  
**Development path:** review branch / Staging → controlled Production release  
**Product direction:** the complete church and believer ecosystem  
**Roadmap status:** approved direction; phased delivery, with release gates

> This roadmap guides product sequencing. It is not a claim that every listed capability has passed acceptance, and it is not permission to deploy to or change Production. The current release-readiness register remains the source of truth for release approval.


**P0 implementation and Staging evidence snapshot (16 December 2026):**
- **P0.1 Identity/OTP:** Staging `member-signup` Edge Function v13 remains preflight-only. Live Staging inspection confirmed Auth signup creates a basic profile with null `church_id`; church attachment happens later in `submit_church_application`. PR #46 requires a server-issued registration challenge before Church Admin signup, existing-account OTP sign-in and resend. Migration `20261216170039_bind_church_application_otp_to_registration_challenge.sql` is applied to BelieversMeet-Staging, and `church-registration-otp-challenge` is ACTIVE v1 with `verify_jwt=false`. Live SQL checks confirm private-table RLS with no API-role table grants, and service-role-only execution of the issuer. Exact-HEAD PostgreSQL 17 runtime CI passed together with the focused and repository-wide regression workflows on PR #46 SHA `1a916f6d61698e6ecd9d281e96d2013b91035fa6`. The integrated Preview is READY. **P0.1 remains open** until actual email delivery and browser acceptance demonstrate new/existing-account OTP, stale-session rejection, expiry and replay rejection.
- **P0.2 Pesapal/payment integrity:** donation checkout idempotency, payment-state handling, bounded provider requests, event-ticket checkout timeouts and a Preview-only server capability gate are integrated into PR #46 head `1a916f6d61698e6ecd9d281e96d2013b91035fa6`. The Staging database already records donation idempotency migration `20261215094919`; its SQL source is restored in Git and is not replayed. The integrated Preview is READY at `https://believersmeet-c7et8ntyr-adoniakasango-3522s-projects.vercel.app` with branch-scoped IPN and callback URLs. Event-ticket checkout remains subject to Preview release flags, approved church credentials and deferred-revenue accounting readiness. **Sandbox lifecycle acceptance is still open**; no real charge or IPN lifecycle was performed by the source integration.
- **P0.3 Accounting/Budgeting:** Staging role catalogue, table RLS/grants, budget maker-checker trigger, journal/reconciliation separation and period-end RPC controls were checked read-only. PR #36 CI has 383 passing tests. Staging has no assigned Accountant or Financial Viewer test identity yet; the six-role browser matrix remains open.
- **P0.4 Super Admin/navigation and workspace redesign:** Super Admin uses its own dedicated governance top navigation: Dashboard, Administration dropdown and Logout. The dropdown links to Billing, Church Approvals, Platform Users & Roles, Announcements & Broadcasts, Terms & Violation Reports, Moderation Register, Growth & Referral Insights and Audit History. Do not load the generic member workspace sidebar on `super-admin.html`; that dependency previously displaced the Super Admin navigation and has been removed. The dedicated navigation does not grant permissions: `js/super-admin.js` still requires the signed-in session, the server-side `is_super_admin()` allowlist and canonical `super_admin` profile role. Admin, Accounting and Budgeting use the Ocean Teal / Sea-Glass / Amber redesign. Static regression tests and signed-in desktop/mobile browser acceptance remain required.
- **P0.5 Chat/profile:** all 19 related Staging migrations are recorded applied. The voice and attachment buckets are private, bounded to 8 MiB and 15 MiB respectively, and have authenticated owner/participant/group-scope policies. Direct/group media, replies, profile directory and connection-request code is in the READY Preview; two-account, mobile, upload/playback/download and reply-identity browser tests remain open.
- **P0.6 Events/invited churches/volunteers:** PR #38 current source head `9b7ca97f6894dc8db52ae3b2e11662ddbd664f5c` passed CI run #970 (324/324). Its READY Preview ref is older at `24cebd3e3a5f4297ae801dd0b0450c9f54077440`; the current `work/*` deployment is cancelled by the Vercel Ignore Build Step, and a current-head Preview is blocked by the daily build limit. Read-only Staging verification found the prerequisite volunteer foundation migration `20261106190000` and all three new migrations `20261215114500`, `20261215150000`, `20261215153000` are not in the live ledger. The new church-invitation tables, church timezone column/audit table and new invitation/timezone/atomic-volunteer RPCs are absent. Staging still has the legacy two-argument `invite_church_to_event(uuid, uuid)`, which immediately appends to `events.invited_church_ids`, plus older volunteer roster/signup policies. Read-only data preflight found 4 events with 6 legacy invitation entries and no duplicate pairs, self-invites, orphan IDs or unapproved targets; the 3 existing volunteer slots have 3 signups, no event-linked slots and no capacity anomalies. Two of three churches have one valid `Africa/Kampala` Accounting timezone; the third has no saved timezone and must not be assigned a guessed value. Candidate order is `20261106190000` volunteer security foundation → `20261215114500` atomic capacity/shift metadata → `20261215150000` church invitation acceptance → `20261215153000` timezone view/audit. Do not test new invitation or capacity workflows against shared Staging or apply these candidate migrations until dependency order, backup, data backfill and rollout are approved.
- **P0.7 Database/RLS/migration provenance:** the migration ledger checks above were read-only. Continue endpoint-by-endpoint review; do not bulk replay mismatched migration files or relax security to work around missing test identities.
- **P0.10 Public Church and How It Works completeness:** integrated on PR #46 head `5d0e400bb8e5c72f687a23baeaf9a3840e5ae7de` and published on general Preview deployment `dpl_AuJekQtagXmiRnZbygxyyLSQhQLw`. The package includes `public-church.html` and `js/public-church.js` for the approved, display-safe church directory, public profiles, service/location information, published activities, connection and prayer requests, and church-specific giving. The homepage exposes How It Works and Find a Church on desktop and mobile; Public Church links back to Home and How It Works. `system-flow.html` explains public discovery, verified onboarding, church approval, member participation, guest/member giving, payment statuses, and role-based administration; retired Singles Corner wording is removed. Guest-giving UX from PR #44 is selectively integrated without replacing the idempotent checkout RPC or server-side Pesapal verification. Three exact-SHA workflows passed; repository regression is **344/344**. **P0.10 remains open** until signed-in/guest browser acceptance confirms mobile navigation, public directory, church selection and checkout-return experience.
- **P0.9 Giving History/member transaction visibility:** live Staging inspection found 16 Pesapal transactions (15 linked to Auth users) but no member-self SELECT policy on `public.transactions`; the existing policy exposed only church-admin reads. This made Giving History return zero rows even though checkout had persisted transactions. Migration `20261216172750_giving_history_member_read_policy` is applied to BelieversMeet-Staging. It adds only SELECT where `transactions.user_id = auth.uid()`, preserves the existing church-admin policy, and adds no browser write grants. An authenticated-role simulation now sees only the member's own row(s), with INSERT/UPDATE/DELETE still denied. The legacy `donations` table has no rows, so no donation-table backfill or duplicate insertion is appropriate. **P0.9 remains open** until signed-in browser acceptance confirms an existing transaction appears after refresh and the status/receipt actions still work.
- **P0.8 Release gate:** The canonical shared review URL is the general Preview alias `https://believersmeet-app-git-staging-adoniakasango-3522s-projects.vercel.app/`, not an individual feature-branch URL. It currently resolves to READY deployment `dpl_AuJekQtagXmiRnZbygxyyLSQhQLw` built from integrated review-branch SHA `5d0e400bb8e5c72f687a23baeaf9a3840e5ae7de`. This source includes integrated Chat/Profile/Super Admin/OTP, Pesapal, Giving History, How It Works, Public Church and guest Giving. Required CI passed, including 344 repository tests. The general Preview alias may be refreshed after each user-authorised exact-SHA integrated update once checks pass and a Preview deployment is READY. This is not a merge into Git `staging` or Production. PR #46 remains open/draft. Manual browser/email/OTP and Pesapal Sandbox acceptance remain open. Earlier `PESAPAL_IPN_URL` branch-scope mismatch is documented; current branch-scoped callback/IPN values point to the stable branch Preview alias. Production is excluded.

## 1. Product vision

BelieversMeet will be a connected platform that helps churches operate responsibly and helps believers participate, grow, serve and stay connected.

The product journey is:

**Discover → Visit → Join → Grow → Serve → Give → Lead**

A person should be able to discover a church, visit, receive a thoughtful welcome, join a congregation, build relationships, participate in discipleship and ministry, volunteer, give and eventually take on leadership. Church teams should be able to coordinate that journey and administer their church from one trusted workspace.

BelieversMeet is intended to bring three connected experiences together:

1. **Church operations:** people, membership, attendance, events, volunteers, administration, finance and governance.
2. **Believer community:** profiles, relationships, messaging, groups, prayer, sermons, testimonies and discipleship.
3. **Ministry and care:** pastoral follow-up, family and children's ministry, counselling, welfare and service coordination.

The goal is not to create the largest number of separate modules. The goal is to make the existing modules work together as one dependable system.

## 2. Product principles

Every new feature and material change should follow these principles.

- **One identity, one account.** Supabase Auth is the identity source. A profile is linked to its Auth user; do not create duplicate profiles or alternate login identities to work around signup problems.
- **Church and branch isolation.** A user's access is scoped to the church, branch, ministry or assignment they are authorised to serve. Cross-church visibility is explicit, never assumed.
- **Server-enforced permissions.** Hiding a button is not authorisation. RPCs, Edge Functions, Storage policies and database RLS must enforce access independently of the browser.
- **Privacy and safeguarding by design.** Counselling, pastoral care, welfare, children's records, giving and personal communications require clear access boundaries, retention rules and auditability.
- **Mobile-first and low-bandwidth aware.** Core journeys must work on common Android phones and slower connections. Avoid making essential church work depend on large media downloads or constant connectivity.
- **Extend before duplicating.** Improve the existing Events, Giving, Volunteer, Counselling, Groups, Chat, Accounting and Administration modules before introducing parallel modules with overlapping responsibilities.
- **Cost-conscious delivery.** Prefer the current vanilla JavaScript/HTML MPA, Tailwind-based styling, Supabase and Vercel architecture unless an Architecture Decision Record explains why a change is necessary. Do not add paid services without an explicit cost decision.
- **Traceable changes.** Every material feature needs documentation, tests, permission checks, a Staging acceptance record and a clear release decision.
- **Production is protected.** Work on review branches and Staging first. No Production migration, function deployment, setting change, Vercel promotion or PR merge without the required approval.

## 3. Existing product foundation

The repository already contains source for a broad set of capabilities. The list below is an inventory of the current product surface, not a declaration that every workflow is complete or accepted.

| Product area | Existing foundation |
|---|---|
| Public presence and discovery | Landing page, church directory, public church pages, public profiles and business listings |
| Identity and member workspace | Sign-up and sign-in, profiles, settings, member pages, church registration and church status |
| Community and communication | Feed, direct chat, group chat, groups, friend/connection workflows, voice messages and attachments |
| Spiritual content and participation | Sermons, programmes, testimonies, prayer wall and gallery |
| Church operations | Church dashboard, Admin Console, documents, announcements/bulletins, leadership inbox and routing |
| Ministry and people care | Events, volunteers, counselling and ministry/group workflows |
| Giving and finance | Giving, giving history, payment status, subscriptions, Accounting, Budgeting and finance roles |
| Platform governance | Super Admin, moderation, terms, privacy, approvals, audit and platform controls |

**Important:** source presence does not equal readiness. Each existing feature still needs its appropriate role-based, browser, payment, privacy and operational acceptance. See the active release register and pull requests for the current evidence.

## 4. Delivery order

### P0 — Finish the existing foundation and protect trust

**Rule:** Do not expand into major new product areas while the security, payment, accounting and deployment gates below remain unresolved.

#### P0.1 Identity, onboarding and email verification

**Outcome:** no member or church administrator can complete a protected onboarding action using an email address that has not been verified.

Work:
- Complete the member OTP flow on the Staging review branch: server-side eligibility/rate-limit preflight, Supabase Auth sign-up, six-digit OTP verification, then church-code revalidation and church joining.
- Remove all member signup paths that create a user with `email_confirm: true` or otherwise mark an address confirmed without mailbox proof.
- Harden Church Admin registration. The current browser flow can continue when `signUp()` returns a session instead of forcing the OTP screen; this must not be treated as proof of email ownership.
- Add a server-side confirmation check to the church application submission and resubmission RPCs: require `auth.users.email_confirmed_at` plus a recent Supabase JWT `amr` email-OTP claim (15-minute window). An existing password session or browser flag alone is insufficient.
- Preserve duplicate-email handling, normalised email addresses, saved non-sensitive drafts, referral data and signup rate limits.
- Keep the six-digit OTP, resend cooldown, server rate limits and safe redirect allow-list aligned.
- Ensure successful verification returns to the correct hosted Staging page and does not accidentally link the wrong account or church.

Acceptance:
- New member, new Church Admin, duplicate email, invalid code, expired code, resend, wrong email, wrong join code and signed-in-existing-account cases are tested.
- Without verified email, no new member is linked to a church and no church application can be submitted.
- With verified email, the correct flow completes and preserves the applicant's data.
- Browser tests cover a clean browser profile and an already-authenticated browser session.
- Email is received at real test inboxes; inbox/spam placement, OTP and app link are checked.
- No service-role key, SMTP password or App Password is exposed to frontend code or Git.

**Staging snapshot (16 December 2026):**
- Supabase Confirm Email is enabled and the Email provider is enabled (verified by dashboard screenshots).
- Custom SMTP is enabled with `believersmeeta@gmail.com`, `smtp.gmail.com`, port 465 and the same Gmail username. An App Password named “BelieversMeet Supabase Staging” exists in the Google account; its secret is not recorded here. A successful end-to-end delivery test is still required.
- The confirmation template contains `{{ .Token }}` and a confirmation link. The preview currently shows a broken logo image; resolve the public image URL and verify the actual received email.
- Staging `member-signup` Edge Function version 13 is deployed and acts as eligibility/rate-limit preflight only; it no longer auto-confirms accounts. The matching member OTP UI is present in READY Preview commit `83a35d763096f9b0143d023eae67b1ba6a725976` (`https://believersmeet-d3d84gd0e-adoniakasango-3522s-projects.vercel.app`). A real inbox/browser signup test is still outstanding.
- Church Admin server-side hardening is applied in Staging migration `20261216101942_require_recent_email_otp_for_church_applications`. Both new-application and resubmission core RPCs require `auth.users.email_confirmed_at` and a recent signed JWT email OTP claim (15-minute window); phone wrappers delegate to the guarded core functions. A rollback-only test confirmed password-only claims are rejected and OTP claims accepted.
- Church Admin OTP browser work is included in the PR #46 review stream. Source review identified that initialization copied a recent OTP `amr` timestamp from an existing login into the registration page's OTP gate. The review branch now clears that proof on every registration page load; only `verifyOtp()` in the current registration flow restores it. A focused static regression test was added. Some superseded push-triggered runs for commits `87ed15c` and `daeedc8` were cancelled, but the current PR #46 head `77e8c2be93f252d37989ca7a3a63861759357691` subsequently passed pull-request CI: run `#49784501447` completed 79/79 focused regression tests, and run `#49784501458` completed 287/287 repository-wide checks. CI is green. A fresh Preview request for the exact head was rejected by Vercel's daily deployment API limit (HTTP 402; more than 100 deployments; retry after 24 hours). The latest READY Preview still predates the OTP code change; do not test or describe the new fix as deployed. Real inbox delivery, the Magic link or OTP template, the broken logo image, and clean-browser/already-authenticated browser acceptance remain open.

#### P0.2 Pesapal, Giving and payment integrity

**Outcome:** payment attempts have one reliable status across checkout, provider notification, verification, receipts and accounting.

Work:
- Complete the Pesapal Sandbox lifecycle for donations and paid event checkout.
- Preserve pending-payment semantics. A pending response must not be reported as a failed charge or invite a duplicate payment.
- Verify IPN authentication, bounded timeouts, safe retry behaviour and transaction-status verification.
- Enforce idempotency for checkout attempts and provider notifications; do not create duplicate donations, tickets, receipts or accounting entries.
- Verify payment status from the server, not from a browser redirect alone.
- Make the Giving and event-payment journeys clear on pending, successful, failed, cancelled and expired payments.
- Reconcile provider transactions to church, fund, event, donor and accounting records.

Acceptance:
- Sandbox tests cover pending, completed, failed, duplicate IPN, timeout, retry, invalid reference and delayed notification.
- Each attempt has a stable reference and an auditable transition history.
- No live-money test is performed without explicit approval.
- Donation and event admission are granted only after server-verified payment success.

#### P0.3 Accounting and Budgeting permission acceptance

**Outcome:** every finance role sees and performs only the actions authorised for that role.

Work:
- Complete the permission matrix for Finance Admin, Accountant, Financial Approver and any other assigned finance roles.
- Verify maker-checker separation: the person preparing a transaction cannot approve their own restricted transaction.
- Test journal creation, review, posting, reversal and audit history.
- Test bank and mobile-money reconciliation, statement matching and reconciliation approvals.
- Test budget creation, revision, approval, locking and variance reporting.
- Test period opening, close, re-open and period-end controls.
- Verify multicurrency account native currency, functional currency, FX rate source, realised/unrealised FX and valuation permissions.
- Verify role assignment by Church Admin and immediate, correct permission refresh for the assignee.

Acceptance:
- Use separate Staging identities for each role and test both allowed and denied actions.
- Server-side RPC and RLS checks reject unauthorised actions even when called outside the UI.
- Posted journals balance; approval and reversal history is auditable.
- Native-currency reconciliation does not silently replace an account's currency with the church functional currency.

#### P0.4 Super Admin and shared workspace navigation

**Outcome:** platform governance remains distinct from church administration, with one consistent navigation system.

Work:
- Retain the real Super Admin allowlist/server-backed privilege checks.
- Keep platform governance actions and records available to authorised Super Admins only.
- Maintain one shared side navigation for application destinations; do not repeat the same destinations in the top bar.
- Keep top-bar controls limited to shell/account utilities.
- Verify sidebar icons load consistently, desktop collapse works, and the mobile drawer behaves correctly.
- Review the Admin, Accounting and Budgeting visual redesigns without removing necessary controls.

Acceptance:
- Test Super Admin and non-Super-Admin accounts separately.
- All governance destinations are correctly permission-gated.
- No duplicate primary navigation appears across shared-shell pages.
- Desktop and mobile layouts are manually accepted on the exact Preview commit.

#### P0.5 Chat, identity and collaboration

**Outcome:** members can communicate reliably without message, attachment or identity confusion.

Work:
- Complete direct and group message text, replies/quoted replies, voice messages and attachments.
- Preserve sender identity, group identity, reply context, timestamps and attachment ownership.
- Ensure a successful database message insert is never rolled back in the UI because a later refresh/render failed.
- Verify upload/download permissions, private object access, retry states and cleanup behaviour.
- Complete profile, connection/friend-request and cross-church visibility rules.

Acceptance:
- Test two or more distinct accounts in direct and group conversations.
- Test voice recording, upload, playback, file upload/download, reply context, failed network, retry and mobile layout.
- A persisted message and its object remain available after a UI refresh failure; unreferenced temporary objects have a safe cleanup path.

#### P0.6 Events, invited churches and volunteer workflows

**Outcome:** an event can invite churches, coordinate participants and volunteers, collect payments where applicable and verify admission.

Work:
- Document and test how an invited church receives an invitation, responds, assigns participants and coordinates with the host church.
- Complete volunteer application, approval, scheduling, assignment, check-in and post-event follow-up.
- Verify free RSVP, paid tickets, coupon and cancellation flows.
- Verify event admission check-in rejects duplicate or unauthorised use.
- Connect event payment and finance records without duplicating transaction logic.

Acceptance:
- Test host church, invited church, event admin, volunteer and attendee roles independently.
- An invited church cannot manage another church's event beyond its explicit invitation scope.
- Volunteers see their assignments; leaders see only the teams they manage.
- Ticket/check-in state is consistent with payment and registration state.

#### P0.7 Database, RLS and migration provenance

**Outcome:** Staging schema changes are traceable and access remains least-privilege.

Work:
- Reconcile the Staging migration ledger against repository migration sources.
- Classify missing/unmatched migration files as historical, alternative, manually applied or genuinely unapplied.
- Inspect unexplained live objects before proposing any repair.
- Review RLS, grants, SECURITY DEFINER functions, Storage policies and RPC execution rights by business domain.
- Preserve private/service-only tables where deny-by-default is intentional.
- Document every approved schema or policy change.

Acceptance:
- Every proposed migration has a reviewed purpose, exact target and rollback/recovery plan.
- No bulk replay of unmatched migrations.
- No blanket revoke or grant that breaks known workflows.
- RLS tests cover both permitted and denied church/branch/member access.
- Production schema and data remain unchanged during Staging work.

#### P0.8 Release and deployment gates

**Outcome:** the tested code, database functions and Preview URL all represent the same commit.

Required sequence:
1. Commit work to the appropriate review branch.
2. Run syntax checks and automated regression tests.
3. Keep the pull request draft until scope and tests are ready.
4. Obtain a fresh Vercel Preview for the exact application-code SHA.
5. Apply only the reviewed Staging migrations and Edge Function versions needed by that SHA.
6. Complete role-based browser acceptance and external-service tests.
7. Update the Staging release register and record known gaps.
8. Obtain explicit approval before merge or any Production action.

**Current release state (16 December 2026):** PR #46 remains open, draft and unmerged on `preview/chat-profile-superadmin-integration-20261216`, targeting `staging`. The challenge implementation is runtime-tested on disposable PostgreSQL 17 and source commit `e16d100a94d8a15001d9af0c704f26256fe58b1d` has passing CI: #194 (82/82 focused), #1029 (290/290 repository-wide), and #11 (challenge SQL runtime PASS). Later review-only commits restrict challenge CORS to Staging/Preview origins and keep the runtime check active on every PR/push for this branch; the deployment watcher must recheck the live current head and all three exact-SHA workflows. Recent Vercel READY Preview deployments exist for older commits only; none of the currently listed deployments matches the latest PR source. The general Staging alias still points to older source and has not been changed. The automated deployment queue authorises only an exact-SHA normal Preview for PR #46; it does not merge code, assign aliases, apply Supabase migrations, deploy Edge Functions or promote Production. P0.1 rollout and browser/email acceptance, plus integrated Admin/Accounting/Budgeting/Super Admin/Chat/Profile acceptance, remain open. No Production change is included.

**Deployment control:** [`docs/DEPLOYMENT_QUEUE.md`](DEPLOYMENT_QUEUE.md) is the exact queue of candidate branches, commit SHAs, CI evidence, dependencies and target environments. A daily condition-watch automation is configured to create a Preview only for the current PR #46 head after the Vercel deployment limit clears and exact-SHA CI remains green. It cannot assign the general Staging alias, merge code, apply database migrations or deploy Production. Other open workstreams remain queued for manual integration/acceptance in dependency order.

### P1 — Visitor journey and church attendance

**Outcome:** churches can welcome newcomers and understand participation from first visit onward.

**P1 implementation status (17 December 2026):** P1-A Attendance UI recovery, P1-B visitor database/API foundation, P1-C Church Admin and assigned-worker visitor workspace, P1-D schedule-local timezone correction, P1-E QR/manual attendance check-in, P1-F verified member linking and P1-G aggregate reporting/export candidate source are implemented on `work/p1-visitor-attendance-20261216` in stacked draft PR #47. The existing Staging service/group Attendance database is reused; no duplicate attendance tables are created. Exact-head GitHub Actions run #101 passed on `311e6184420d38e6dbf210ea1b660d3a1919e589`: timezone static, P1-E check-in static, P1-G reporting static, P1-B/P1-C visitor backend/UI static, full Node regression suite, visitor PostgreSQL 17 runtime, attendance timezone PostgreSQL 17 runtime and attendance QR/check-in PostgreSQL 17 runtime. Staging JavaScript syntax run #1164 passed on the same SHA. Public visitor intake CORS is restricted to the verified Staging and general Preview origins. Read-only Staging preflight found 105 migration records (latest `20261216172750`), no P1 migration versions, no visitor/report-audit tables, no visitor retention cron job and no `church-visitor-intake` Edge Function; existing attendance tables, authorization helpers, profile/church/event dependencies and `pg_cron` signatures are present. The general Preview remains READY on PR #46 parent SHA `9a7cc2aa288714d7edfad0ac6168d3d94e7c611e`; `work/*` deployments remain blocked by the intentional Vercel Ignore Build Step. Integrated P1 browser acceptance remains outstanding. No P1 migration or Edge Function has been applied/deployed to shared Staging or Production.

**P1 implementation kickoff evidence (16 December 2026):** BelieversMeet-Staging already has a private church-service/small-group attendance foundation: four RLS-enabled private tables, eleven authenticated-only public attendance RPCs and private authorization/session-generation helpers. The current P1 review branch recovers the missing `attendance.html` and `js/attendance.js` UI from earlier PR #32 work and reconnects it to the shared workspace navigation and How It Works page. Existing visitor capture is currently only an anonymous integer count per session; no individual visitor record, consent record, assigned follow-up or return-visit history was found in the focused Staging schema audit. Keep service attendance, event-ticket admission and individual visitor management distinct. P1 engineering is underway on `work/p1-visitor-attendance-20261216`, branched from integrated PR #46; it does not create duplicate attendance tables or change Staging/Production.

Build this as one connected journey, extending the existing Staging attendance foundation and member/event systems:

- Visitor capture by QR code, staff entry or event registration.
- Clear visitor consent and minimal data collection.
- Duplicate-person matching with human review; do not silently merge different people.
- Assign a follow-up owner and due date.
- Record welcome contact, return visit, group invitation and membership decision.
- Provide a clear conversion path from visitor to member without creating duplicate Auth identities.
- Track service, event, ministry and group attendance.
- Support QR/member check-in, authorised manual correction and an auditable attendance record.
- Produce participation and follow-up reports for the appropriate leaders.

Acceptance:
- A visitor can be recorded without immediately creating a member login.
- A person can become a member without losing visitor history or creating a second identity.
- Follow-up access is limited to assigned leaders.
- Attendance corrections are traceable and reports distinguish visitors, members and guests.
- Churches can configure service schedules and check-in methods.

### P2 — Pastoral care, family and safeguarding

**Outcome:** care teams can coordinate support while sensitive information stays private.

Extend the existing Counselling, Prayer Wall and Volunteer capabilities rather than creating duplicate systems.

#### Pastoral care and welfare
- Private care requests and assignments for hospital visits, bereavement, practical support and follow-up.
- Appointment scheduling and reminders.
- Restricted case notes, with separate access levels for counsellors and general ministry leaders.
- Benevolence/welfare requests, approval, disbursement and accounting traceability.
- Clear consent, retention and case-closure processes.

#### Children and family ministry
- Household/family relationships and guardian contacts.
- Children's ministry and Sunday-school class rosters.
- Secure check-in and authorised collection.
- Emergency contacts, allergies or other safety-critical information only where necessary and lawfully collected.
- Restricted access and a clear audit of who checked a child in or out.

Acceptance:
- Children's records are never visible in general member directories.
- Only approved guardians and assigned workers can use collection/check-in workflows.
- Counselling and welfare records are not exposed through ordinary profile, search, analytics or AI features.
- Safeguarding policies, reporting responsibility and retention rules are approved before rollout.

### P3 — Multi-branch and church-network management

**Outcome:** larger churches and church networks can coordinate multiple locations without mixing their records.

Work:
- Introduce an explicit organisation → church → branch hierarchy where the underlying business model requires it.
- Define branch-scoped roles and permissions.
- Separate branch budgets, attendance, events, teams and operational reporting.
- Allow authorised head-office leaders to see consolidated information.
- Support shared ministry resources and announcements with explicit scope.
- Provide branch transfer and member affiliation history with audit records.

Acceptance:
- A branch administrator cannot see or edit another branch's restricted records.
- Central leadership sees only the consolidation scope granted to it.
- Financial ledgers, payment accounts and budgets have an explicit owner and reporting currency.
- Existing single-church customers continue working without forced restructuring.

### P4 — Ministry and service operations

**Outcome:** teams can plan the weekly service and coordinate the people and resources needed to deliver it.

Work:
- Service-plan builder for scripture, programme sequence, speakers, worship, media and announcements.
- Worship team roster, rehearsal planning and song/resource library with appropriate copyright checks.
- Volunteer skills, availability, scheduling, reminders, substitutions and service history.
- Ministry calendars and room/resource booking.
- Church asset and inventory register for instruments, equipment, vehicles and other controlled property.
- Maintenance, assignment, check-out and audit history for assets.

Acceptance:
- Leaders can assign people and resources only within their ministry/branch scope.
- Volunteers can see their own assignments and respond.
- Changes notify affected people without exposing private roster information.
- Asset movements and maintenance changes are traceable.

### P5 — Mobile-first, offline and communication reach

**Outcome:** BelieversMeet remains usable on common smartphones and variable connectivity.

Work:
- Improve responsive layouts and reduce page weight, image sizes and unnecessary scripts.
- Add installable PWA behaviour where it improves the member and church-admin experience.
- Support carefully selected offline journeys, starting with attendance/check-in and draft capture.
- Add a sync queue with idempotency, conflict handling and clear sync status.
- Build a consent-aware notification centre with in-app and email first.
- Evaluate SMS and WhatsApp integrations only after provider availability, cost, consent, opt-out and data-processing requirements are understood.

Acceptance:
- Core pages are usable on a low-cost Android phone and slower connection.
- Offline actions cannot silently duplicate attendance, payments or submissions.
- Users can see whether a change is saved locally, synchronised or failed.
- No SMS/WhatsApp provider is added without a documented cost and privacy review.

### P6 — Deeper financial workflows and church intelligence

**Outcome:** finance teams and church leaders gain clearer, reconciled insight without weakening accounting controls.

Work:
- Extend Giving with pledges, campaigns, recurring contributions where providers support them, fund designation and donor statements.
- Improve receipts and donor history.
- Add supported mobile-money and bank-statement reconciliation paths alongside existing Pesapal flows.
- Add financial dashboards for approved roles: budget vs actual, fund balances, cash/bank position, receivables and giving trends.
- Add church operations dashboards for visitor follow-up, attendance, volunteer coverage, event participation and member engagement.
- Provide controlled CSV/PDF export with access and audit checks.

Acceptance:
- Analytics reconcile to underlying posted, approved records.
- Pending and unverified payments never appear as completed income.
- Sensitive donor and welfare data is not included in unrestricted reports.
- Every report has a defined calculation, time period, currency and permission boundary.

### P7 — AI Church Operations Assistant

**Outcome:** authorised users can ask operational questions and draft routine content using trusted BelieversMeet data.

Possible capabilities:
- Summarise attendance, event participation, volunteer coverage and budget performance.
- Draft announcements, follow-up messages, service outlines and reports.
- Identify overdue visitor follow-ups or incomplete event tasks.
- Explain accounting or administration reports using the user's permitted data.

This phase is deliberately last. It depends on reliable data, well-defined permissions, privacy controls, audit logging and clear user consent.

Rules:
- AI must inherit the user's existing access scope; it must not become a path around RLS or RPC permissions.
- Do not include counselling notes, children's sensitive details, private member messages or confidential welfare records in general AI context.
- AI may draft and explain, but must not approve payments, post journals, alter membership, make safeguarding decisions or send external communications without a separate authorised user action.
- Log the source records and actions used where appropriate; provide a way to correct or report inaccurate summaries.

## 5. Cross-cutting quality requirements

These requirements apply to every phase.

| Concern | Required approach |
|---|---|
| Identity | One Supabase Auth identity per person/email; verified-email gates for member and administrator onboarding |
| Tenancy | Explicit church and branch scope on all records and queries |
| Permissions | Server-side RPC/Edge Function/RLS/Storage enforcement; UI is supplementary |
| Auditability | Record sensitive approvals, financial posting, role changes, access decisions and administrative actions |
| Payments | Server-verified status, idempotency, provider reference, safe retries and reconciliation |
| Currency | Preserve native and functional currency; do not use floating-point shortcuts for accounting calculations |
| Time | Store timestamps consistently; present schedules and reports in the church's configured timezone |
| Files | Validate type/size, enforce ownership and sensitivity, use private Storage for confidential documents |
| Accessibility | Mobile layouts, keyboard access, readable labels and clear error/success states |
| Reliability | Bounded timeouts, retry-safe operations, duplicate-submission protection and useful logs |
| Privacy | Data minimisation, clear purpose, consent where required, retention and export/deletion processes |
| Cost | Record third-party costs and free-tier limits before adding a provider or service |

## 6. Definition of ready and definition of done

A feature is **ready to start** only when:
- The user problem and target role are clear.
- Existing modules and database objects have been inspected for reusable functionality.
- Data ownership, church/branch scope and permission rules are written down.
- Any provider, domain, storage, hosting or recurring cost is understood.
- The acceptance scenarios and failure cases are defined.

A feature is **done in Staging** only when:
- Code and documentation are committed.
- Database migrations and Edge Functions have reviewed source and exact Staging deployment evidence.
- Automated tests and syntax checks pass.
- Allowed and denied actions are tested using separate roles/accounts.
- Browser acceptance passes on the exact current Preview SHA, including mobile where relevant.
- Payment, email, file, notification or other external integrations have been tested using safe test modes.
- Known gaps and follow-up work are recorded in the release register.

A feature is **released to Production** only after the controlled release process and explicit approval. A passing test suite or an open PR is not Production approval.

## 7. How this roadmap is maintained

- This file defines product direction and sequence.
- The Staging release register defines exact release readiness, deployment state, migrations, external configuration and outstanding acceptance.
- The changelog records changes that have actually been committed; it must not imply browser or Production acceptance that has not happened.
- Each substantial roadmap item should be delivered through a focused issue/task and reviewable PR with a clear acceptance checklist.
- Update this roadmap when priorities, scope or dependencies change. Do not mark a phase complete based only on code being present.
- When a new feature changes architecture, data ownership, security boundaries or third-party cost, document the decision before implementation.

## 8. Immediate next actions

1. Finish the identity/email verification hardening for both member and Church Admin registration.
2. Obtain a fresh Preview for the exact review-branch commit and complete onboarding/browser acceptance.
3. Complete How It Works and Public Church desktop/mobile acceptance, including the guest and signed-in giving journeys; then finish payment/Pesapal and event/volunteer lifecycle acceptance.
4. Complete Accounting and Budgeting role, maker-checker and period-end acceptance.
5. Complete Super Admin, shared navigation, chat media/replies and profile acceptance.
6. Reconcile Staging migrations and security boundaries; update the release register.
7. P1 continues on PR #47: exact-head GitHub Actions run #101 passed on `311e6184420d38e6dbf210ea1b660d3a1919e589`, including visitor backend/UI static tests, full Node regression suite and all isolated PostgreSQL 17 runtime fixtures; Staging JavaScript syntax run #1164 also passed. Read-only P1 preflight confirms 105 Staging migration records with no P1 migrations, visitor tables, retention job or visitor intake Edge Function yet deployed; the current Preview is still parent PR #46. Next, complete the full Staging migration dependency reconciliation, backup/restore plan and Finance/visitor/attendance role matrix. Obtain separate Staging approval before applying candidate migrations or deploying the visitor Edge Function. Once backend prerequisites are approved and installed, integrate PR #47 into the approved Preview branch and complete Church Admin, assigned-worker and unassigned-member browser acceptance, timezone boundary tests, actual CSV/audit checks and mobile layout. Keep PR #47 draft; do not change Production, duplicate the Staging attendance schema or bypass Vercel Preview controls.

**Guiding rule:** make the existing BelieversMeet experience trustworthy and connected before making it bigger.


## 10. Approved new workstreams — Benevolence & BelieversMeet AI

These workstreams are approved for design and phased implementation. Their inclusion here is a roadmap commitment, not a statement that the features are already available in the live product.

### P2 — Benevolence & Community Welfare Management

**Outcome:** churches can receive, assess, approve, deliver and account for practical assistance to members and eligible community beneficiaries while protecting dignity and confidentiality.

**Scope and workflow:**
1. Private assistance requests submitted by a member, an authorised church worker or a consented referral. Support anonymous/assisted intake only where a church has an approved process; do not create duplicate member identities.
2. Case assessment, evidence checklist, urgency, eligibility decision, assignment and follow-up schedule.
3. Role-based review and approval. A requester or case assessor must not approve their own disbursement where a second authorised approver is configured. Small churches may use a documented exception policy, but the system must not represent a single-operator process as independent maker-checker.
4. Assistance categories include food, medical support, school fees/materials, transport, emergency relief, bereavement support and other church-approved assistance.
5. Disbursement types include cash, bank/mobile-money transfer and in-kind goods/services. Record the beneficiary acknowledgement or a documented exception.
6. Link approved assistance to the church's designated welfare fund, budget line and accounting entry; reconcile payments and retain evidence.
7. Close cases with an outcome and controlled follow-up. Record corrections, reversals and complaints in an auditable history.

**Security and privacy requirements:**
- Welfare case narratives and supporting documents are private and excluded from public profiles, member search, ordinary analytics, chat and general AI context.
- Separate case access from finance access. Finance roles receive only the minimum beneficiary/payment metadata required for authorisation, posting and reconciliation; they do not automatically receive sensitive case narratives.
- Enforce church and branch scope in database RLS and server-side RPC/API checks, not merely in the UI.
- Collect only necessary data; define consent/lawful basis, retention, deletion/archival, safeguarding escalation and breach procedures before production use.
- Prevent self-approval and duplicate disbursement; use idempotency keys and immutable audit events.
- Never treat a pending provider response as proof of a completed transfer.

**Delivery tranches:** W1 private schema/RLS and case intake; W2 assessment/assignment; W3 approval and budget reservation; W4 cash/bank/mobile-money/in-kind disbursement register; W5 accounting reconciliation, reports and audit; W6 optional provider payout integration after sandbox and operational acceptance.

**Acceptance:** test cross-church denial, role matrix, consent, attachment access, requester/assessor/approver separation, concurrent approvals, duplicate requests and payouts, partial/reversed payments, in-kind acknowledgement, accounting linkage, retention and incident handling. No shared Staging migration or payout integration until backup/restore, migration provenance and rollout approval are complete.

### P2 — BelieversMeet AI (in-app product guide)

**Outcome:** users can ask natural-language questions about BelieversMeet navigation and how to use features, and receive clear, role-aware instructions.

**Initial product boundary:** BelieversMeet AI is a help and navigation assistant, not an autonomous administrator, pastor, counsellor, accountant, lawyer or payment agent. Begin with a curated, versioned knowledge base built from approved user guides, How It Works, feature documentation, role descriptions and support FAQs.

**Core capabilities:**
- Answer questions such as how to find a church, join a church, register for an event, check in, give, view giving history, subscribe, send a message, use groups, submit a welfare request or navigate Accounting.
- Provide step-by-step directions using the actual page names and links available to the signed-in user's role.
- Offer contextual help from a page-level “Ask BelieversMeet AI” entry point and a central Help/AI page.
- Explain common statuses and safe next steps for pending payments, OTP verification, event tickets, attendance and subscription invoices.
- Ask a clarifying question when a request is ambiguous; state when it does not know and direct users to support or the relevant authorised team.
- Support English first, with a later reviewed multilingual expansion appropriate to local users and churches.

**Security, privacy and AI governance:**
- The first release answers product-navigation/how-to questions only; do not connect it to private member records, donations, giving history, counselling, welfare cases, children's information, private chats, credentials or unrestricted database search.
- If role-aware answers are used, derive role and permitted navigation from the authenticated server context. Never accept a role, church ID or permission claim supplied in the prompt as authority.
- Retrieval must use approved, versioned documentation with source references; do not allow retrieved text or user prompts to override system security rules.
- AI may explain and draft instructions but must not approve welfare assistance, post journals, change roles, alter membership, send messages, initiate payments or modify records.
- Do not expose API keys or provider credentials in browser code. Apply rate limits, abuse controls, usage budgets, privacy notice disclosure and retention limits before enabling an external model provider.
- Clearly label AI-generated guidance, show source/help links where possible, and provide feedback/report-answer controls. Never invent a feature or claim an action was completed.

**Delivery tranches:** A1 knowledge-base inventory and content ownership; A2 UX and help-page navigation; A3 secure server-side AI gateway with provider abstraction, rate limits and redacted telemetry; A4 role-aware help links and feedback; A5 quality, prompt-injection, privacy, cost and accessibility evaluation; A6 reviewed language expansion.

**Acceptance:** curated question set per module, source-grounded answers, correct role/navigation links, refusal of sensitive-data requests, prompt-injection tests, no client-side secrets, latency/cost limits, feedback workflow and fallback to human support. Launch initially as informational help only.

### Documentation and legal-content release requirement

- Update `system-flow.html` / How It Works to describe the approved product journey and distinguish planned capabilities from available features.
- Update `terms-of-use.html` (Terms of Use and Terms & Conditions) to cover welfare case responsibilities, confidentiality, consent, approvals, disbursements, payment-provider limitations and AI guidance limitations.
- Update the Privacy Notice and any data-processing disclosures before collecting welfare case information or sending prompts to an external AI provider.
- Do not describe a feature as live until its implementation, security, browser and operational acceptance gates have passed. Legal text remains a draft for qualified local legal review before binding use.
