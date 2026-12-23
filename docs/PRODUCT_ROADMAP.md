# BelieversMeet Product Roadmap

**Updated:** 21 December 2026 (Africa/Kampala) — multi-month church subscription term work added to the Pesapal-only billing review branch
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


**P0.11 Event coupon, admission and payment reconciliation (18 December 2026):**
- Draft PR #54 adds member and guest paid-ticket journeys, Finance-Approver-controlled manual payment recording, and separate private guest check-in storage. Free coupons remain zero-value admissions and are not inserted into the financial transaction ledger.
- The Events reconciliation view now distinguishes free coupons issued/redeemed/unused, paid tickets issued, completed event-ticket transactions by method/currency, paid orders not yet issued, pending manual approvals, member/guest paid check-ins, free-coupon check-ins and accounting review items.
- The PostgreSQL 17 disposable contract now exercises real member paid-ticket check-in, guest paid-ticket check-in, one-time free-coupon redemption, repeat-scan idempotency and mixed paid/pending/issued totals. This is an isolated fixture only; it does not certify the live Staging schema or trigger a database rollout.
- **Release status: Draft / not deployed.** PR #54 remains open and unmerged. Migration `20261217180000_add_event_guest_manual_payment_workflow.sql` has not been applied to Supabase Staging or Production. Preview browser acceptance, role-account acceptance and an approved migration rollout remain outstanding. Manual refund/reversal remains explicitly out of scope pending a separate audited workflow.

## Integrated Preview acceptance — 18 December 2026

- Dedicated Preview acceptance branch: `preview/full-feature-acceptance-20261218`.
- Integrated source commit at initial Preview build: `fc8258d3938cb14bd2a47daa3e29161b691c416c`. This brings together P1 visitor/attendance, P2.1 Pastoral Care, P5.1 PWA shell, P5.2 offline idempotency, P5.3 IndexedDB queue, plus the existing PR #52 member OTP hand-off and PR #54 event reconciliation work.
- Vercel Preview build: **READY** at `https://believersmeet-4k844ynlh-adoniakasango-3522s-projects.vercel.app`; branch alias `https://believersmeet-app-git-previ-163698-adoniakasango-3522s-projects.vercel.app`. This is a dedicated feature-acceptance Preview, not the general shared Preview alias.
- Exact integrated-commit GitHub checks: JavaScript syntax workflow **passed** and Church Registration OTP challenge PostgreSQL workflow **passed**. Prior PR exact-head isolated PostgreSQL/CI evidence remains recorded in the individual PRs; none of this substitutes for browser/mobile acceptance.
- Read-only BelieversMeet-Staging inspection on 18 December: base Attendance tables and online RPCs are present; `attendance_sync_first_mark` and private `church_attendance_sync_receipts` are present with RLS enabled; migration version `20261217164838` is recorded.
- The initial inspection found no P1 Visitor Management tables, retention-control objects or visitor Edge Function. P1 was subsequently rolled out to Staging in migration `20261218083549`; the visitor tables now have RLS, required RPCs are installed, the visitor retention job is active, and `church-visitor-intake` is ACTIVE at version 1. Pastoral Care tables/RPCs and its separate retention-scheduler state remain absent, so Pastoral Care intake is still blocked pending its own review and rollout.
- Pastoral Care intake must remain fail-closed until the trusted retention scheduler is installed, attested and has a successful heartbeat within the required 48-hour window. No pastoral request data or visitor personal data has been created by this work.
- P5.3 IndexedDB attendance queue remains opt-in and default-off. Its controlled test flag does not grant authorization. Only the first-time manual attendance mark is supported offline; QR/self-check-in, visitor totals, session changes, corrections and financial writes remain online-only.
- PR #54 event guest/manual-payment migration remains un-applied to Staging; its isolated PostgreSQL contract is not a live payment test. No real payment was initiated.
- **Browser/mobile acceptance remains outstanding** for full member/Church Admin/Pastor/Finance roles, attendance online/offline/reconnection, OTP, events, responsive navigation and PWA behavior. Vercel build readiness is not evidence of functional acceptance.
- The approved P1 rollout changed BelieversMeet-Staging only. Production, the general Preview alias and Vercel environment settings were not changed. Pastoral Care and event-payment database migrations remain un-applied and require separate review/approval.

**Acceptance discipline:** keep the dedicated Preview as the test target, record pass/fail evidence for each workflow, and promote to the general Preview only after backend prerequisites and browser/mobile acceptance are complete.



### P1 Staging rollout record — 18 December 2026

- Staging project: `namosoubpvwbspuczzqj` (BelieversMeet-Staging).
- Applied migration: `20261218083549_p1_visitor_attendance_reporting_forward_rollout`, with source committed as `supabase/migrations/20261218083549_p1_visitor_attendance_reporting_forward_rollout.sql`.
- Included the timezone-local attendance session generator, visitor-management foundation, attendance aggregate report, visitor and assigned-worker aggregate reports, export audit functions/table, and immutable cancelled-session mutation guards.
- Post-apply verification: attendance report and visitor register/report RPCs present; visitor submit/config RPCs present; visitor and export audit tables have RLS; browser roles have no direct SELECT on private visitor records; service role alone can execute the private intake submission RPC; anon can read only the public church intake configuration; public reporting/visitor register RPCs are not granted to anon; SECURITY DEFINER RPCs use an empty search_path. A read-only Staging smoke test under an authorized Church Admin claim successfully called `get_church_attendance_report`, `get_church_visitors` and `get_church_visitor_intake_settings` and rolled back the session. Attendance returned an aggregate row of zero counts; the visitor register returned zero rows; retention readiness was true while intake remained disabled.
- Retention: `believersmeet-church-visitor-retention` active at `15 23 * * *` (23:15 UTC / 02:15 Kampala); initial sweep successful at rollout with zero rows processed. No visitor personal data was created.
- Edge Function: `church-visitor-intake` ACTIVE version 2, `verify_jwt=false` because it is a public consent endpoint; it validates request origin, consent, bounded payload, numeric Content-Length, HMAC IP fingerprint and delegates to the service-role-only database RPC. A double-escaped digit check found in version 1 was corrected before browser acceptance. A regression assertion prevents recurrence. The active allowlist includes Staging, the general Preview and the dedicated feature-acceptance Preview.
- Migration provenance: this combined P1 forward migration was created after the already-applied P5.2 version `20261217164838`. Earlier P1 source migrations remain in the repository as candidate/source history, and the repository has an existing source-only migration backlog. Do not run a broad `supabase db push` until migration provenance is reconciled; do not replay older candidate files.
- P2 Pastoral Care remains not deployed: its policy/request/assignment tables and its independent 48-hour retention-scheduler state are absent. P0.11 event guest/manual-payment migration remains not deployed. Their separate gates are unchanged.


- Exact-head acceptance after Edge Function version 2: P1 Visitor Management PostgreSQL runtime workflow #156 passed, including Deno type-check, reporting/visitor static checks, full Node regression suite and isolated PostgreSQL 17 visitor, timezone and attendance check-in fixtures. The same integrated head passed P2 Pastoral Care security/runtime, Staging JavaScript syntax/regression and Church Registration OTP PostgreSQL checks.


### How It Works and Attendance usability update — 18 December 2026

- Expanded `system-flow.html` with practical guidance for recurring church-local Attendance schedules, QR self-check-in, attendance roster statuses and correction reasons, anonymous visitor headcounts, optional offline first-mark storage and reconnect synchronization, consent-based visitor intake/follow-up, and assignment-scoped Pastoral Care.
- Clarified the product boundaries: anonymous attendance headcounts are not identifiable visitor records; visitor follow-up is separate from Pastoral Care; member service QR check-in is separate from event ticket admission; offline queues remain pending until server confirmation.
- Attendance's Upcoming Sessions and Recent Sessions now use separate native `details/summary` dropdown groups rather than rendering all session cards in one long list. Both groups start collapsed, show the number of sessions, retain their expanded/collapsed state across refreshes, order Upcoming chronologically and Recent newest-first, and automatically expand the selected session's group.
- Existing role-gated session selection, roster actions, open/close controls, QR issuance, reporting and offline queue wiring are preserved. Attendance JavaScript asset cache key updated.
- Added static regression coverage for the How It Works guidance and a dedicated `tests/attendance-session-dropdown.static.test.cjs` file covering collapsed defaults, state preservation, ordering, session selection and actions.
- These are source/UI/documentation changes on `preview/full-feature-acceptance-20261218`. They do not change Staging schema, Pastoral Care rollout status, event payment rollout, the general Preview alias or Production. Browser/mobile visual acceptance remains open.


### Super Admin profile verification workflow — 18 December 2026

- Applied migration `20261218094850_super_admin_profile_verification_workflow.sql` on BelieversMeet-Staging for the allowlist-controlled Super Admin identity/profile-verification workflow. It creates private audit and transaction-scoped authorization tables, a protected verifier/list RPC pair, and a trigger that prevents direct browser-role changes to `profiles.is_verified` / `verification_type` outside the audited RPC.
- Verification eligibility requires a confirmed Auth email, approved church membership, active unblocked profile, non-platform-admin target and no self-verification. Each verification decision requires an approved method and a 10–500 character reason; sensitive ID numbers, passwords and document details must not be recorded. Re-verification with the same method is idempotent; revocation resets the method to `none` and is audited.
- Super Admin → Platform User Directory now has a Profile Verification column that displays eligibility reasons, approved method controls and explicit verify/revoke actions. The migration is installed in Staging; a fresh Vercel Preview deployment is still required before browser acceptance.
- Visitors & Follow-Up now disables an empty worker picker and explains that a Super Admin must verify an active, email-confirmed member of the same approved church. Verification does not unblock an account or alter its role.
- Exact-head workflow on source commit `c76c479f6321a73b80a215bf407c4d05449e5772`: profile-verification UI/static + full repository regression + isolated PostgreSQL 17 security/audit contract **passed**; P1 Visitor Management/Attendance PostgreSQL runtime, P2 Pastoral Care two-church security/runtime, Church Registration OTP PostgreSQL and JavaScript syntax/regression **passed**. Dedicated Preview deployment was READY on this same source.
- **Staging database rollout complete.** Migration `20261218094850` is recorded in the live Staging ledger. No existing profiles were changed or auto-verified; each profile requires an individual Super Admin decision. Production and the general Preview alias remain untouched.


### Super Admin profile verification — Staging rollout record, 18 December 2026

- The exact SQL originally reviewed as `20261218130000_super_admin_profile_verification_workflow.sql` was applied once to BelieversMeet-Staging. The Supabase migration API recorded the execution timestamp as version `20261218094850`; repository source and runtime fixtures have been aligned to `supabase/migrations/20261218094850_super_admin_profile_verification_workflow.sql` so future migration tooling will recognise the applied version and not replay it.
- The Super Admin Platform User Directory includes profile verification status, eligibility reasons, approved evidence methods, reason-required verify/revoke controls and a separate Profile Verification Audit History.
- Verification requires a confirmed Auth email, approved church, active/unblocked profile, non-platform-admin target and a Super Admin decision. Approved methods are in-person identity check, official ID sighted (never store the ID number), church leadership confirmation and phone identity check.
- Every change is recorded in the private audit table with actor, target, old/new status, old/new method, timestamp and reason. Only the allowlisted Super Admin can invoke the RPCs or read audit history; direct profile updates are rejected by a one-use transaction authorization guard.
- Visitor Follow-Up empty-worker guidance explains that a Super Admin must verify an eligible same-church member, then the Church Admin should refresh. One blocked Amen Miracle account remains ineligible until separately unblocked.
- Post-apply read-only checks confirmed five eligible unverified Amen Miracle profiles, one blocked ineligible profile, zero verified profiles and zero audit/authorization rows. The Super Admin read-only listing RPC worked; a Church Admin was denied from listing, reading audit history and invoking the verification mutation RPC. No profile was modified.
- **Remaining release gate:** Vercel daily build-rate limiting prevented a fresh Preview deployment of the updated Super Admin UI. The Staging database is ready; do not claim browser acceptance until a Preview build containing the cache-busted Super Admin script and audit panel is READY. Production remains excluded.



### Branded Pesapal checkout and Church Admin subscription self-service — 18 December 2026

- Added a BelieversMeet-branded `payment-checkout.html` with a secure Pesapal API 3 iframe, pending/result states and an in-app callback. Before a subscription iframe is opened, the signed-in Church Admin's own checkout attempt is loaded through `get_my_subscription_checkout_attempt`; the server-saved invoice, amount, currency, interval, period start/end and Pesapal tracking ID are verified and shown in the page. The external “open payment in a new tab” link was removed. The provider's payment form remains hosted by Pesapal, while the customer stays in the BelieversMeet checkout shell. Pesapal's `PARENT_WINDOW` callback returns to the same BelieversMeet domain; a browser return alone is never treated as proof of payment.
- Added Church Admin `subscriptions.html` and `js/subscriptions.js` to display current subscription/trial status, active member count, current access end date, approved monthly/annual estimate, annual 20% discount, invoice history and payment history. The original self-service prepayment behaviour described in this draft is superseded by the 20 December invoice-issuer review work below: a Church Admin saves the frequency for the next cycle, BelieversMeet issues the invoice when due, and payment is allowed only against an already-issued invoice.
- Added server-side platform Pesapal checkout `api/subscription-checkout.js`, server-to-server verification `api/subscription-verify.js` and a separate `api/pesapal-subscription-ipn.js`. The subscription route uses the platform Pesapal merchant credentials, independent from a church's donation/event merchant/accounting records. It registers and validates a subscription-specific IPN endpoint.
- New forward-only migration candidate: `supabase/migrations/20261218110000_church_subscription_checkout_and_renewal.sql`. It adds an idempotent private attempt ledger, Church Admin scoped overview/attempt RPCs, server-only provider claim/finalize/fail/settle RPCs, price/membership calculation and transaction settlement. The browser cannot submit an amount, currency, member count or period; all are calculated and snapshotted by the database.
- Payment integrity: a pending, failed, ambiguous or reversed payment does not shorten, replace or extend current access. Only Pesapal `COMPLETED` confirmed by GetTransactionStatus, with matching reference/tracking/amount/currency, marks payment and invoice paid and advances the stored end date. Duplicate callbacks are idempotent; ambiguous submission is placed into review and the page warns the user not to pay twice.
- Trial prepayment: an annual/monthly invoice can be prepaid during a trial, with its start set after `trial_ends_at`. The remaining trial remains valid. The entitlement helper is updated to honour the future paid period automatically once it starts. The helper remains private/server-only. Internal test subscriptions cannot be billed.
- Other Pesapal payment UX: giving and event-ticket checkout now use the shared branded checkout shell. Their existing callback/verification/accounting paths remain separate. Donation/event API callback/IPN URLs retain explicit configuration when set and have a safe same-deployment Preview/Production hostname fallback so a Preview branch does not point back to an unrelated Preview branch.
- Navigation: active Church Admins receive a Subscriptions & Billing item in the shared workspace navigation, whether the church plan is trial, active or expired; the expired-subscription page and Church Dashboard trial banner also link directly to Subscriptions & Billing. The page explicitly explains early prepayment while an existing plan remains active.
- Automated acceptance passed on isolated PostgreSQL 17: subscription pricing/annual 20% discount, active-plan early prepayment, same-request idempotency, pending status leaves the current term untouched, verified completion extends through the invoice period, failed payment leaves trial status/dates untouched, trial prepayment preserves remaining trial and transitions to the prepaid period automatically. Static checkout contract and full 470-test repository suite passed. Integrated P1, P2, profile verification, OTP and JavaScript workflows also passed.
- **Release gate:** migration `20261218110000` remains source-only. No subscription schema, invoice, payment, church entitlement or live Pesapal setting has been changed on BelieversMeet-Staging; no live charge was initiated. Do not apply this migration until a fresh Vercel Preview of the exact source is READY and the branded checkout is browser-tested with Pesapal Sandbox. Production remains excluded.


### Embedded subscription checkout polish — 18 December 2026

- The shared checkout no longer offers an “Open payment in a new tab” provider link. Subscription checkout remains in the BelieversMeet-branded `payment-checkout.html` shell with the Pesapal payment form embedded.
- Before showing the subscription iframe, the checkout shell calls the Church Admin-scoped `get_my_subscription_checkout_attempt` RPC and verifies the provider tracking ID against the saved server attempt. It displays invoice number, amount/currency, monthly/annual interval and the exact pre-paid period start/end returned by the server.
- A payment cannot be embedded if the attempt is not in the server-confirmed `ready` state, if the attempt belongs to another Church Admin, or if the tracking ID differs. Already-completed attempts are displayed as paid rather than offering a second charge.
- The Subscriptions & Billing page now explicitly tells active churches that they can pay ahead; the new period is scheduled after the currently paid/trial period so early renewal does not remove current access.
- Static assertions added for the invoice summary, attempt ownership/tracking verification, in-app iframe path, absence of the external provider tab link and active-term advance-renewal copy. No real Pesapal payment was initiated.


- Multi-admin billing handoff hardening: any active, unblocked Church Admin belonging to the same approved church can resume and verify that church's existing invoice checkout. The original invoice creator is retained for audit/event attribution, but does not own or lock the church's subscription invoice. A different church's Admin remains denied. PostgreSQL 17 runtime fixture includes both same-church handoff and cross-church isolation assertions.



### Subscription invoice automation and platform collection owner — 20 December 2026

**Review branch:** `work/subscription-billing-issuer-receiver-20261220` (draft review only; no shared Staging or Production rollout is authorised).

- The billing responsibility model is now explicit: the BelieversMeet platform owns invoice issuance; the Church Admin chooses the frequency for the next billing cycle and pays an invoice only after it has been issued. The Church Admin checkout RPC rejects a missing invoice ID and cannot create an invoice, choose an amount or start a payment without an invoice.
- The database scheduler is designed to issue due subscription invoices every 15 minutes. At church approval, the approved currency, monthly base fee, 100-member allowance, additional active-member rate and pricing version are saved on the subscription. The scheduler calculates renewal invoices from that saved subscription snapshot and the current active-member count, snapshots the invoice period/price/grace terms, updates the subscription to the past-due billing state while the invoice is outstanding, and avoids a second invoice while an open one exists. Annual billing applies the 20% discount. Future catalogue edits apply to future approvals only; existing subscription snapshots and issued invoices are preserved.
- Church Admins may save a 1-, 2-, 3-, 6- or 12-month billing term for the next cycle. The 20% discount applies only to the 12-month term; shorter terms use the saved monthly subscription price multiplied by the selected number of months. Saving the term cannot create an invoice or payment, and an outstanding invoice must be resolved before changing the term.
- Expired or past-due Church Admins may still sign in and access Subscriptions & Billing. The login/auth guard directs them to billing and restricts the ordinary Church Admin workspace while the account lacks subscription entitlement. The billing page remains the recovery route.
- The platform's designated Super Admin account is surfaced in the Super Admin billing panel as the collection owner. Invoice-issued notifications and server-verified payment receipts are written to that Super Admin's in-app notifications. Subscription proceeds settle through the BelieversMeet Pesapal merchant profile; personal bank/mobile-money payout details are configured in that merchant profile, not copied from a Church Admin or exposed in the dashboard.
- The checkout API now receives the church name and country from the server-side privileged claim RPC instead of performing a direct service-role read against the restricted church table. This addresses the observed pre-provider error `The church billing identity could not be loaded`. The related failed, non-submitted payment/attempt records are preserved; the migration candidate voids only the specific premature invoice when no Pesapal order or completed payment exists.
- New migration candidate: `20261220160000_subscription_invoice_automation_and_super_admin_receipts.sql`. Added static contract tests and a PostgreSQL 17 runtime fixture to the subscription workflow CI.
- **Release gates:** current-head CI must pass the complete static and PostgreSQL 17 contracts; review the SQL against the live Staging trigger/grant baseline; obtain explicit approval before applying the forward-only migration to Staging; then perform Church Admin expired-login, invoice issuance, branded Pesapal Sandbox checkout and Super Admin notification acceptance on a fresh exact-SHA Preview. No Staging migration was applied, no Pesapal charge was submitted and Production remains untouched.


### Private Pesapal merchant verification communication centre — 22 December 2026

**Branch:** `work/merchant-verification-comms-20261222` (Draft implementation; not applied to shared Staging)

- Add one private conversation per church and ticket currency between the allowlisted BelieversMeet Super Admin and active Church Admins of that approved church.
- Super Admin creates the request from Event Pesapal Currency Capabilities. The Church Admin receives an in-app notification, opens the private thread in Church Dashboard, replies and may attach up to five PDF/JPEG/PNG/WebP evidence files (10 MB each).
- Keep messages, evidence metadata, per-user read markers and before/after review audit records in private database tables. Store evidence bytes in a private Storage bucket; only thread participants can read and only an uploader can remove an unattached upload.
- Review states: awaiting Church Admin, awaiting Super Admin, under review, evidence accepted, changes requested, rejected and closed. Active duplicate requests for the same church/currency are prevented.
- Evidence acceptance records the written Pesapal confirmation reference and review decision only. It never changes `private.church_pesapal_currency_capabilities`; checkout remains blocked until the separate audited Super Admin currency-capability action is completed.
- **Release gates:** disposable PostgreSQL 17 runtime tests, JS syntax/static contracts, exact-commit Preview deployment and browser acceptance under both a Super Admin and the correct Church Admin, including cross-church isolation, file upload/read authorization, notifications, read status and evidence acceptance without checkout enablement. Keep as Draft until exact Staging migration approval. Production is excluded.


### Platform UX and workflow upgrade — 22 December 2026

**Branch:** \`work/platform-ux-workflow-upgrade-20261222\` (Draft; Staging rollout not yet approved)

- Activate BelieversMeet AI as an authenticated, server-side Responses API assistant for product navigation and feature guidance. The app sends the question and limited recent conversation turns only; no private church/member records are attached. Use a server-side API key, response storage disabled, and a daily per-user quota. Configure the provider key in Vercel only after the Preview deployment is available and reviewed.
- Restore shared Light / Dark / System theme selection in the workspace shell, persisted as a user preference.
- Restrict Church Dashboard navigation and direct page access to active Church Admin accounts; keep BelieversMeet Super Admin in the separate platform workspace; Super Admin accounts do not enter the Church Leadership Dashboard.
- Add listen-before-send voice previews for Direct and Group Chat; edit own plain-text general messages after delivery with a server-authorized RPC. Voice/file payloads and Finance inquiries remain immutable.
- Allow appointed Group Leaders to participate in their group's chat without granting group editing or membership administration.
- Archive expired volunteer slots and reject new signup at the UI and database layer.
- Allow Church Admin assignment of an active same-church Pastor, Deacon or Usher to create assignment-scoped visitor-worker verification; do not change global \`profiles.is_verified\`.
- Remove Prayer Request from the Feed post composer and retain the dedicated Prayer Wall as the submission point.
- Hide programme date badges when no valid date exists; show “Date to be announced” in the programme details.
- Add subtle calendar-aware seasonal workspace ambience for Christmas, New Year, Easter, Lent and Pentecost, respecting reduced-motion settings.
- Improve Accounting field, label, table and form visibility using an explicit blue/white palette and high-contrast dark-mode surfaces rather than gray panels.
- **Release gates:** run JavaScript syntax/static checks, disposable PostgreSQL 17 migration/runtime tests, AI endpoint contract tests, exact-head Preview deployment and role-specific browser acceptance. Keep the PR Draft until explicit Staging approval; Production is excluded.


### Role access and ministry operations hardening — 22 December 2026

**Branch:** `work/role-access-ministry-operations-20261222` (Draft implementation; migration not applied to shared Staging)

- Restrict the Church Leadership Dashboard to active, unblocked Church Admin accounts (including the legacy `admin` alias). Finance roles continue through Accounting permissions; platform Super Admin remains in the separate platform administration workspace.
- Allow an appointed group creator, group leader or group administrator to enter and participate in their own church's group chat, including message read/write, voice-message storage and attachment access. Cross-church access remains denied; ordinary membership rules are unchanged.
- Allow a Church Admin to assign consented visitor follow-up to active, unblocked Pastors, Deacons and Ushers in the same church without changing their account-wide `profiles.is_verified` flag. Access remains restricted to visitor records currently assigned to that worker.
- Automatically archive dated volunteer slots after their event date passes in Africa/Kampala local time. A trigger, daily cron job (where pg_cron is available), public roster policies, signup policy and summary RPC all enforce the expiry; managers may retain the archived roster for history.
- **Release gates:** disposable PostgreSQL 17 runtime tests for role isolation, group chat/voice access, visitor assignment boundaries and expired signup rejection; static navigation/UI/AI Help checks; exact-head Preview and browser acceptance under Church Admin, group leader, Finance, Pastor, Deacon, Usher and ordinary member accounts. Apply to Staging only after explicit migration approval; Production remains excluded.


### Consolidated platform and ministry integration — 22 December 2026

**Integration branch:** `work/platform-improvements-integration-20261222` (candidate only; no shared database rollout)

- Combines the AI, appearance, chat and UX work from PR #84 with the role/ministry security work from PR #85, retaining the merchant verification foundation from PR #83.
- Keeps the forward-only migration order: role/ministry authorization (14:00), platform UX workflow (15:00), then integration consistency hardening (16:00).
- Uses one canonical group-chat authorization decision for message, roster, voice and attachment access; keeps archived volunteer slots unavailable for new signups.
- PRs #84 and #85 remain open and unchanged as source workstreams. Their candidate migrations have not been applied to Staging or Production.
- Release gates: exact-head static and PostgreSQL 17 workflows, sequential-migration runtime acceptance, fresh Vercel Preview, role-by-role browser acceptance and separate explicit Staging approval. Production remains excluded.


### Subscription country/currency database enforcement — 21 December 2026

- The current Staging subscription catalogue is UGX 30,000 + UGX 150 per additional active member (enabled); KES 1,500 + KES 3 (disabled); TZS 40,000 + TZS 150 (disabled); and USD 9.99 + USD 0.05 (disabled). The first 100 active members are included. KES, TZS and USD must remain disabled until the BelieversMeet platform Pesapal merchant's API 3/live country, methods and settlement support are confirmed in writing.
- Read-only Staging audit found four church rows and no currency/country mismatches: one legacy null-country/UGX row and three UG/UGX rows. The current country/currency CHECK still allows other two-letter country codes to use USD, even though the registration UI blocks the “Other country” path.
- Branch `work/subscription-country-currency-guard-20261221` contains forward migration `20261221170000_subscription_country_currency_enforcement.sql`. It removes the USD catch-all, permits only UG/UGX, KE/KES and TZ/TZS, retains null-country/UGX only for legacy compatibility, and installs a private SECURITY INVOKER trigger for server-side validation. PostgreSQL 17 runtime coverage checks valid pairs, mismatches, unsupported countries, USD catch-all rejection, updates and helper privileges.
- The migration is source-only: it has not been applied to Staging. Run the branch CI and complete code review first; apply to Staging only after the owner explicitly authorises the rollout and the agreed Staging backup/restore preflight is complete. Production remains untouched.
- Regional activation remains a separate release gate: obtain actual platform-merchant Pesapal API 3/live written confirmation, test KES and TZS Sandbox/live-compatible payment methods and settlement, then record the reviewed reference through Super Admin and complete exact-SHA Preview and Staging browser/payment/reconciliation acceptance. No FX-converted prices or automatic USD fallback.
- Existing subscription fee/currency snapshots, the 60-day trial, annual-only 20% discount, five billing terms, invoice-only checkout, independent provider verification and platform/church merchant separation remain unchanged. The current Terms of Use already says billing is limited to explicitly configured and verified country/currency combinations and that “Other country” does not automatically assign USD; review the public guidance again when a market is actually enabled.
