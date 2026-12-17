# P1 — Visitor Management and Smart Attendance

**Status (17 December 2026):** P1-A through P1-G candidate source is committed on `work/p1-visitor-attendance-20261216` in stacked draft PR #47. Exact-head GitHub Actions run #101 passed on `311e6184420d38e6dbf210ea1b660d3a1919e589`: attendance timezone static checks, P1-E check-in static checks, P1-G reporting/export static checks, P1-B/P1-C visitor backend/UI static checks, the complete Node regression suite, visitor PostgreSQL 17 runtime, timezone PostgreSQL 17 runtime, and attendance check-in PostgreSQL 17 runtime. Staging JavaScript syntax run #1164 passed on the same SHA. Public visitor intake now allows only the verified Staging origin and current general Preview origin. Read-only Staging preflight found 105 migration records (latest `20261216172750`), no P1 migration versions, no visitor/report-audit tables, no visitor retention cron job and no `church-visitor-intake` Edge Function. Existing attendance foundations and required helper dependencies are present. The general Preview remains READY on PR #46 parent SHA `9a7cc2aa288714d7edfad0ac6168d3d94e7c611e`; PR #47's `work/*` deployment is intentionally cancelled by Vercel Ignore Build Step. Integrated P1 browser acceptance remains open. No P1 migration or Edge Function has been applied/deployed to shared Staging or Production.
**Date:** 17 December 2026 (Africa/Kampala)
**Repository:** `adon-cyber/believersmeet-app`  
**Working branch:** `work/p1-visitor-attendance-20261216`  
**Parent review head:** `9a7cc2aa288714d7edfad0ac6168d3d94e7c611e`  
**Parent PR:** [PR #46 — integrated BelieversMeet experience](https://github.com/adon-cyber/believersmeet-app/pull/46)

## 1. Purpose

Build one connected church journey:

**Visitor capture → Welcome and follow-up → Return visit → Service/event participation → Membership decision**

A visitor must be recordable without creating a Supabase Auth account. Becoming a member later must link the visitor history to the verified member identity without creating a second account or losing the visit history.

This work extends Events, Profiles, Membership, Groups and Volunteer capabilities. It does not replace event registration, paid ticket fulfilment, the event-ticket check-in ledger or the existing member join flow.

## 2. Repository and live Staging audit

The source-tree audit was performed against integrated review commit `9a7cc2aa288714d7edfad0ac6168d3d94e7c611e` (PR #46 head). The recursive Git tree was complete, not truncated. The project was separately inspected through read-only metadata queries against **BelieversMeet-Staging** (`namosoubpvwbspuczzqj`, PostgreSQL 17.11).

### Existing foundations to reuse

| Area | Existing source/state | P1 treatment |
|---|---|---|
| Events and event registration | `events.html`, `js/admin-events.js`, `public.events`, `public.event_registrations` | Reuse event context where appropriate. Do not repurpose ticket purchases or registrations as a visitor CRM. |
| Paid/free event admission | `private.event_checkins`, `public.event_ticket_check_in(uuid,text)`, migration `20261208141907_secure_event_ticket_checkin.sql` | Preserve as the authoritative event-ticket admission ledger. It is not Sunday service attendance. |
| Service and group attendance database | Four Staging private tables: `church_attendance_schedules`, `church_attendance_sessions`, `church_attendance_records`, `church_attendance_audit_log` | Reuse the existing schema and protected RPCs. Do not create duplicate attendance tables. |
| Attendance migration provenance | Live ledger versions `20261213182044_church_service_and_group_attendance` and `20261213183930_harden_attendance_group_scope` | The original 40,005-character applied base SQL is archived outside migrations in PR #42 evidence at `docs/archived-attendance/20261213182044_church_service_and_group_attendance_original.sql.disabled`, MD5 `53148d59d422bf5a0c54247db019c6a7`. The live hardening SQL is an exact content match to PR #32 file `20261213220000_harden_attendance_group_scope.sql`, but the migration version differs. Never replay either source or assign a mismatched migration version. |
| Attendance UI source | `attendance.html` and `js/attendance.js` exist on the separate PR #32 work branch (`work/church-status-profile-friend-requests-20261212`), not in integrated PR #46 source head | Recover and review these existing files, adapt them to the current shared navigation, and test them before integration. PR #32 is a draft source branch, not evidence that the UI is deployed on the general Preview. |
| Existing attendance RPC API | Eleven public authenticated-only RPCs: create/expand schedule, list sessions/groups, load roster, mark attendance, issue/use QR code, change session state, set aggregate visitor count, and read personal history. Three private helpers enforce manager, member-roster and session-generation checks. | Keep all browser access on the reviewed RPC contract. Do not grant direct client access to private attendance tables. Review SECURITY DEFINER bodies whenever they are changed. |
| Volunteer coordination | `volunteer.html`, `public.volunteer_roster`, signup/summary RPCs and security migration `20261106190000_secure_volunteer_roster_access.sql` | Reuse for serving assignments. Volunteer signup is not attendance. |
| Member identity and church joining | `join-church.html`, `public.profiles`, verified-email and join-code flow | Preserve one Auth identity and verified membership linking. Visitor capture must not create Auth users or member profiles by default. |
| Church public information | `public-church.html`, `js/public-church.js` | Reuse approved public church discovery and public-safe church identity. Do not expose visitor contact/follow-up records publicly. |

### Live attendance security observations

- All four `private.church_attendance_*` tables are RLS-enabled. The focused live catalogue query found no direct table grants for `anon`, `authenticated`, `service_role` or `PUBLIC`, and no row policies.
- The eleven public attendance RPCs were recorded with EXECUTE for `authenticated` and not `anon`; private helper ACLs were restricted to the database owner. All inspected functions are `SECURITY DEFINER` with an empty search path, so their internal authorization logic is a critical security boundary.
- The live manager helper verifies the service/group type and group ownership before administrator shortcuts. It requires active, unblocked profiles, approved churches and subscription entitlement for church-scoped management; pastors can manage church services and assigned group leadership can manage its own group.
- Member roster and QR self-check-in are restricted to active, unblocked members in the relevant church/group. Check-in codes are random, stored as hashes, expire at the check-in close, and duplicate check-in is idempotent. Manual attendance changes are audited and corrections require a reason.
- The database records visitors only as an anonymous integer `visitor_count` on a service session. It does not provide individual visitor identities, consent records, assigned follow-up or a return-visit history.

### Confirmed P1 gaps

The integrated PR #46 source tree did not include the Attendance page/module, even though the Staging attendance database layer is already applied. The original UI files were recovered from PR #32's draft branch and are now committed to this P1 branch as `attendance.html` and `js/attendance.js`. The shared active-member workspace navigation now links to Attendance & Check-In, and `system-flow.html` links to the page while explaining that member QR check-in is separate from event ticket admission. The initial recovery slice adds `tests/p1-attendance-ui-integration.static.test.cjs`. It restores the existing UI; it does not claim visitor CRM functionality or browser acceptance. The main product gap remains extending the aggregate-only visitor count into a consent-aware, church-scoped visitor register and follow-up journey.

No visitor-specific table or visitor CRM RPC was found in the focused Staging catalogue. Do not treat the existing connection-request follow-up log or pastoral-care request tables as a visitor CRM without a separate purpose/access review. The profile migration `20260816180000_add_church_visit_columns_to_profiles.sql` adds church service-time and location metadata; it is not a visitor register.

The audit did not inspect visitor/member row data. No Staging schema, data, migration ledger, setting, function, or Production resource was changed.

### Related Staging workflows — useful patterns, not the visitor CRM

The read-only visitor-related catalogue review also found these existing workflows:

- `public.conversion_requests` stores a person's name, phone, optional email, optional prayer request, church, category, contact details and consent fields. Its public INSERT policy requires an approved church, explicit `consent_given = true` and pending status. Its current categories are conversion/prayer-guidance requests, not ordinary first-time visitor or welcome follow-up.
- `public.church_request_assignments`, `public.church_request_routes` and `private.church_request_followup_log` implement routed, assigned leadership follow-up. The existing follow-up RPCs accept only `new_believer` and `prayer_guidance`, require an active/unblocked Pastor or Deacon who owns the assignment, and recheck the consent and request category. Route setup is Church Admin-controlled and selects eligible Pastors/Deacons.
- Prayer requests and counselling appointments have their own privacy and pastoral access rules. Visitor details must not be added to those records or made visible through their queues.

These workflows prove that consent, church routing, assigned access and follow-up history patterns already exist. They are not a safe substitute for a visitor register: their purpose, data fields and role boundaries are different. P1 should create separate visitor-specific records and RPCs, while reusing tested design patterns rather than broadening the existing conversion or pastoral-care categories.

### Visitor permission model proposed for P1 design

- Anonymous intake: a small, rate-limited server endpoint for one approved church; no direct anonymous table SELECT or INSERT/UPDATE/DELETE grants. It validates church approval, consent and input bounds, and writes through a trusted server-side path.
- Church Admin: may manage visitor records and assignments only inside the administrator's own approved church, using a dedicated visitor-specific helper that explicitly requires the same-church active `church_admin` profile. Do not call `can_manage_church_content()` by itself: its live definition also grants a Super Admin shortcut, which is intentionally excluded from routine visitor PII access.
- Assigned follow-up worker: an active, unblocked profile linked to the same approved church receives access only to the visitor record(s) specifically assigned to them. Assignment is an explicit, audited delegation, not a blanket read permission. Removing the assignment, blocking the user or ending church membership removes that access.
- Unassigned members and members of other churches: no visitor contact or follow-up access.
- Super Admin: no routine visitor PII browsing by default.
- The first release can support explicit assignments to suitable active church members (including a welcome-team volunteer) without inventing a new broad profile role. A later dedicated Visitor Coordinator permission may be considered only if the church's non-financial permission framework is expanded and reviewed.
- A visitor who declines contact consent remains an anonymous attendance count. Contact details are collected only for a stated follow-up purpose, not marketing or unrelated pastoral notes.
- Membership conversion must use verified Auth identity and a human-confirmed, audited link. Name/email similarity alone must never merge identities.
- Define a church-approved retention period, consent withdrawal process and data deletion/anonymization policy before public intake is activated. This audit does not choose an unapproved retention duration.



## 3. Product scope

### P1.1 Visitor capture

- Capture a visitor through a public church QR/link, authorised staff entry or an event-originated handoff.
- Require only a name and a practical contact method when follow-up is requested; allow the church-approved privacy choice to determine whether contact details are collected.
- Record church ownership, first-visit date, capture source, consent choice/time and the staff member who created a staff-assisted record.
- Do not create an Auth user or member profile merely because a visitor record exists.
- Do not collect counselling notes, welfare details, children's data, health information or unrelated sensitive data in the visitor record.

### P1.2 Welcome and follow-up

- Assign a follow-up owner who is authorised for that church.
- Track due date, contact attempt, outcome and next action.
- Keep a minimal activity history. General visitor follow-up must not become a place to store pastoral/counselling case notes.
- Restrict each visitor and follow-up to the owning church and authorised staff/assignees.
- Provide overdue and unassigned queues to users with the appropriate supervisory permission.

### P1.3 Return visits and attendance

- Distinguish a service schedule from an actual service session.
- Support recurring schedules and one-off sessions, with explicit church timezone handling.
- Record service attendance separately from ticket admission.
- Support member, visitor and guest attendance without forcing a visitor to register an account.
- Provide a protected manual check-in and correction path with reason, actor and timestamp.
- Use non-predictable, time-bounded QR/check-in credentials. A QR scan must not grant broad directory or visitor access.
- Keep event ticket admission in `private.event_checkins`; any future combined reports must derive event admission from that ledger rather than inserting duplicate ticket check-ins.

### P1.4 Membership conversion

- Offer an explicit conversion/link action only after the person completes the existing verified member registration and church-join process.
- Verify same-person linkage using an authorised, auditable confirmation step; do not match and merge people automatically on name, phone or email similarity alone.
- Preserve original visitor and visit history while linking it to the canonical member profile.
- Record who linked the records and when. Provide a controlled correction/unlink process if a mistaken link is found.

### P1.5 Reporting

- Report first-time visitors, return visits, follow-up due/overdue/completed and visitor-to-member outcomes.
- Report service attendance by session, service, ministry and permitted member/visitor/guest category.
- Define report period, timezone, church scope and counting method.
- Exclude contact details and private follow-up content from general analytics exports.

## 4. Initial data model direction — not approved SQL

The implementation should be designed around separate, church-owned records. Candidate concepts (final table names and columns require schema/RLS review):

1. **Visitor record:** church scope, display name, optional contact details, capture source, consent metadata, first/last visit metadata and optional linked member profile.
2. **Visitor follow-up/activity:** visitor reference, assigned user, due date, status, contact method, minimal outcome and audit timestamps.
3. **Service schedule:** church scope, recurrence/configuration and IANA timezone.
4. **Service session:** one dated occurrence of a schedule or a one-off service; session state and creator.
5. **Attendance record:** session, visitor/member/guest subject, check-in method, timestamp, recorder and correction/audit linkage.

Design constraints:
- Each record has an explicit church owner. Cross-church reads and writes are denied unless a separately specified platform-level action is required.
- Public visitor intake must not receive direct table SELECT or unrestricted INSERT privileges. Prefer a server-validated, rate-limited intake endpoint/RPC with strict input validation and abuse controls; the browser never receives a service-role key.
- Authenticated staff access is enforced by RLS and scoped server-side RPCs, not merely by hiding buttons.
- Use the existing canonical church-role/permission helpers after inspecting their live definitions. Do not invent a parallel role catalogue or hard-code a new list of administrator UUIDs.
- Avoid storing unnecessary personal data. Consent, purpose, retention and deletion/export handling must be defined before rollout.
- Use unique/idempotent check-in keys and transaction-safe RPCs to prevent duplicate attendance under retries or simultaneous scans.
- Corrections are auditable; do not silently overwrite the original attendance event.
- Keep visitor follow-up distinct from restricted pastoral care/counselling and child safeguarding records.
- Use the church's valid IANA timezone. Never infer or silently assign a timezone to a church that has none.

No migration, table, policy, function, Edge Function, Staging setting or Production resource was changed during this kickoff audit.

## 5. Security and privacy acceptance matrix

| Actor | Intended access | Must be denied |
|---|---|---|
| Anonymous visitor | Submit a minimal visitor/visit request to one approved church intake endpoint | Read visitor lists, search contacts, alter another submission, enumerate visitor IDs |
| Member | View their own permitted member/attendance information | Read another visitor's contact details or follow-up notes |
| Assigned follow-up worker | View/update only visitors assigned to them within their church | Browse another church, reassign outside authority, view pastoral/counselling case notes |
| Church visitor supervisor / authorised administrator | Manage visitors and assignments within the church permission scope | Access another church's records or bypass consent/retention rules |
| Service check-in worker | Check attendance for assigned/authorised sessions | Edit service schedules, change historic attendance without a reason, check into unrelated churches |
| Super Admin | Platform-level oversight only where an explicit audited use case is approved | Routine browsing of visitor contact data or pastoral follow-up content by default |

The exact role-to-action mapping must be derived from the current Staging role catalogue and approved before migration design.

## 5A. Visitor model design document

The detailed proposed data dictionary, consent/intake contract, permission matrix, membership-linking rules, retention safeguards and acceptance tests are now recorded in [`docs/P1_VISITOR_DATA_MODEL.md`](P1_VISITOR_DATA_MODEL.md).

The design uses a separate private visitor profile, visit-history, assignment, follow-up activity and audit model. It deliberately does not extend the four existing attendance tables with visitor PII and does not repurpose conversion requests, prayer requests, counselling appointments or the current Pastor/Deacon follow-up log.

The design is not ready for executable migration authoring until the open decisions in that document are resolved: consent wording/version, retention and withdrawal procedure, church opt-in behaviour, assignment scope, event entry point and missing church timezone handling. No retention duration or new broad role has been invented.

## 5B. Current implementation progress

The current feature branch now contains the visitor backend and the first usable workflow:

- **P1-A Attendance recovery:** existing Staging service/group Attendance UI restored, with navigation and How It Works entry. The attendance database is reused; no duplicate attendance tables are created.
- **P1-B Visitor foundation:** separate private visitor/visit/assignment/follow-up/audit tables, consent-bound staff and public intake RPCs, same-church RLS/access helpers, verified member-linking RPC and service-only intake Edge Function are implemented in the candidate migration/source.
- **Retention gate:** native `pg_cron` schedule `believersmeet-church-visitor-retention` runs daily at 23:15 GMT (02:15 Africa/Kampala). The migration registers the job and performs an initial sweep. A heartbeat older than 36 hours blocks both public and staff-assisted identifiable intake and prevents Church Admin opt-in. The workspace displays last-run health.
- **P1-C Visitor workspace:** Church Admin settings, consented staff capture, church-scoped register, verified worker assignments, follow-up worker view, contact/activity workflow, return visits, consent withdrawal, public welcome form and QR code are implemented. Public Church shows the welcome CTA only when the church opts in.
- **P1-F Membership linking:** the backend and Church Admin member picker require an active, verified, email-confirmed same-church member; platform-admin allowlist accounts, Church Admin accounts, duplicate links and cross-church targets are excluded. Linking requires a human-confirmation reason and preserves the visitor/visit history. The normal link RPC is idempotent for the same linked member and refuses to overwrite a different existing link; a separate reasoned, audited correction/unlink workflow remains deferred.
- **P1-G reporting:** aggregate-only attendance, Church Admin visitor and assigned-worker reports, explicit church-timezone period boundaries, and CSV export gated by server-side metadata audit are implemented. The export audit stores no report contents or visitor PII. The CI workflow now runs the visitor backend/UI static tests and full Node suite as well as the PostgreSQL 17 fixtures. Integrated Preview/browser acceptance, actual downloads, role checks and post-deploy operational checks remain release gates.

All above changes are committed to the isolated P1 branch only. The candidate migration and Edge Function have not been applied/deployed to Staging or Production.

## 6. Delivery slices

1. **P1-A — Attendance recovery and visitor access contract:** the existing UI recovery slice is committed on this branch, including navigation, How It Works and a focused static regression test. Remaining P1-A work is exact-integrated-Preview browser acceptance and final role-based usability review; the visitor-specific schema, RPC, role and retention preflight is now recorded below. The attendance database foundation already exists in Staging; do not create duplicates.
2. **P1-B — Visitor data foundation:** candidate private tables, RLS, consent-bound RPCs, service intake endpoint, exact Staging/Preview origin allowlist, retention scheduler and isolated PostgreSQL runtime coverage are implemented on the feature branch. Keep Staging unchanged until exact-head checks, schema reconciliation and a separately approved rollout.
3. **P1-C — Visitor workspace:** first Church Admin register, consent settings, staff capture, assigned follow-up view, QR/public welcome entry point and return-visit actions are implemented on the feature branch; complete browser acceptance and polish.
4. **P1-D — Schedule-local date correctness:** the timezone confirmation UI is implemented and the confirmed `CURRENT_DATE` generation-window defect has a CLI-generated forward-only candidate migration, `20261216195226_fix_attendance_schedule_local_date_window.sql`. Its 4 static regression checks and isolated PostgreSQL 17 runtime tests passed in Actions run #58, including timezone direction, recurrence/window boundaries, DST conversion and preservation of function security metadata. The migration remains unapplied to shared Staging and Production.
5. **P1-E — Attendance check-in:** the restored attendance workspace supports protected QR issuance/self-check-in, manual marking/correction, anonymous visitor counts, duplicate handling and audit history. Browser reason validation and QR-flow static acceptance passed; the isolated PostgreSQL 17 check-in fixture also passed in Actions run #58. Exact integrated Preview/two-account browser acceptance remains outstanding.
6. **P1-F — Member linking:** the verified-member picker and link RPC are implemented; finish two-account browser acceptance and link correction/unlink review.
7. **P1-G — Aggregate reports and exports:** candidate aggregate-only RPCs are implemented for authorised attendance sessions, Church Admin visitor/follow-up totals and the signed-in worker's own assignment workload. `attendance.html` and `visitors.html` now contain report panels using `js/p1-reporting.js`; users select the church IANA time zone for date boundaries. Aggregate CSV downloads are offered only after the matching export-audit RPC succeeds. The audit stores report type, church, actor, period and row count without export contents or visitor PII. P1-G static tests passed 14/14 and all visitor/attendance PostgreSQL 17 reporting/export-audit fixtures passed in Actions run #101; the visitor backend/UI static suites and full Node regression suite also passed on the same exact head. Two-account browser acceptance and actual download UX testing on the integrated Preview remain.

Each slice requires focused static/runtime tests, role-based allow/deny tests and documentation. The general Preview alias must only be refreshed after the exact integrated commit passes required CI and a matching Preview deployment is READY. A feature-branch URL is not a substitute for the general Preview.

## 7. First acceptance scenarios

- Anonymous visitor submission succeeds only for an approved church and only with valid, rate-limited input.
- Anonymous visitor cannot SELECT, enumerate, update or delete visitor records.
- Church A staff cannot read or modify Church B visitors, follow-ups, sessions or attendance.
- An unassigned worker cannot access visitor contact/follow-up details.
- An assigned worker cannot reassign or access records outside their scope.
- A duplicate or simultaneous check-in creates one attendance event only.
- A replayed, expired, malformed or wrong-church QR credential is rejected.
- A manual correction requires permission and a reason and preserves the original audit evidence.
- A visitor can return multiple times without creating multiple identities.
- A verified member can be linked to the correct visitor history without creating another Auth user.
- A rejected or incorrect link can be corrected through a logged process.
- Event-ticket check-in and payment states remain unchanged by service attendance work.
- Mobile capture/check-in remains usable on a slower connection; offline queueing is deferred to P5 unless a safe, bounded requirement is approved earlier.

## 8. Current status and safety

- Kickoff audit is based on the integrated PR #46 review head listed above.
- PR #46 is open/draft and targets `staging`; this P1 work is kept on its own branch to avoid silently expanding the integrated P0 change set.
- The current parent head's three reported CI workflows completed successfully: Staging JavaScript syntax, BelieversMeet Chat/Profile/Super Admin integration, and Church Registration OTP challenge SQL tests.
- P1-A Attendance UI recovery, P1-B visitor database/API foundation, P1-C visitor management workspace, P1-D schedule-local date correction, P1-E attendance check-in, P1-F verified membership linking and P1-G aggregate reporting/export are committed as candidate source on `work/p1-visitor-attendance-20261216`. GitHub Actions run #58 passed on commit `ad9d591e9c2199e4e6bbb138c9c2cf2f4fe612c3`: attendance timezone static checks, P1-E check-in static acceptance, visitor-management PostgreSQL runtime, attendance timezone PostgreSQL runtime and attendance check-in PostgreSQL runtime all completed successfully. The complete Node regression suite passed in GitHub Actions run #101 on the exact current head; the user's local full suite previously passed 386/386 before the final origin-allowlist regression was added. P1-C includes the Church Admin visitor register, assigned-worker-only follow-up view, opt-in settings, staff-assisted capture, return-visit recording, immediate consent withdrawal, public welcome form, church QR code and an opt-in-only Public Church CTA. P1-F includes the verified same-church member picker, identity-confirmation reason and duplicate/cross-church/platform-admin protections. A native daily retention schedule and 36-hour fail-closed intake health gate are included. All P1 code remains branch-only; the candidate migration and Edge Function have not been applied/deployed to shared Staging. PR #47 remains a stacked draft against the PR #46 review branch. Exact integrated Preview and browser acceptance are still required.
- P1 has not been merged into the general Preview branch or deployed to Vercel; no P1 candidate migration or Edge Function has been applied/deployed to shared Staging or Production.
- Exact-head validation: GitHub Actions run #101 passed all workflow steps on `311e6184420d38e6dbf210ea1b660d3a1919e589`. It ran timezone static checks, P1-E check-in static checks, P1-G reporting static checks, visitor backend/UI static checks, the full Node suite and all three isolated PostgreSQL 17 runtime fixtures. Staging JavaScript syntax run #1164 also passed on this SHA. These results validate source contracts and disposable fixtures; they do not establish live Staging migration/deployment or browser acceptance.
- The general Preview alias currently resolves to the parent PR #46 review deployment at SHA `9a7cc2aa288714d7edfad0ac6168d3d94e7c611e` and is READY at `https://believersmeet-app-git-previ-8d5d84-adoniakasango-3522s-projects.vercel.app`; it does not include PR #47. Vercel intentionally cancels `work/*` refs through the Ignore Build Step rule. Do not bypass it; PR #47 must be integrated into the approved parent Preview branch after its backend prerequisites are approved and ready.
- Do not apply a proposed P1 migration to shared Staging until the complete Staging schema/ledger comparison, backup/recovery plan, role matrix and migration dependency review have been completed and separately authorised.
- Production remains excluded.

**Next engineering task:** finish the complete P1 migration dependency review, backup/restore plan and three-actor permission matrix. The read-only Staging preflight confirms the existing attendance schema, authorization helpers, core profile/church/event columns and `pg_cron` signatures needed by the candidate source are present; it also confirms that no P1 objects or visitor Edge Function have been deployed. The full Staging reconciliation and recovery plan must still be completed before requesting separate approval to apply the six candidate P1 migrations and deploy `church-visitor-intake` to Staging. Once the backend is approved and ready, integrate PR #47 into the approved Preview branch and perform Church Admin, assigned-worker and unassigned-member browser acceptance, actual CSV download/audit checks, timezone-boundary tests and mobile review. Do not apply candidate migrations or deploy the Edge Function without separate Staging approval.

## 17 December 2026 — withdrawal-note privacy hardening

The consent-withdrawal RPC now clears free-text `operational_note` values for that visitor immediately, in addition to clearing contact details and revoking active assignments. Controlled action metadata and the audit event remain; the visitor's free-text follow-up narrative is not retained after withdrawal. The isolated PostgreSQL runtime test asserts this behavior. This is candidate source in PR #47 and has not been applied to shared Staging or Production.


## 17 December 2026 follow-up hardening

- Attendance manual member marks and anonymous visitor-count changes are now rejected by the database when the session status is `cancelled`. The forward-only candidate migration is `20261217100000_reject_cancelled_attendance_mutations.sql`; the isolated PostgreSQL 17 runtime fixture verifies that rejected calls do not change attendance records, visitor counts or audit history.
- Public visitor intake enforces the 4 KB request-body limit while streaming bytes. It checks a declared `Content-Length` early, caps the actual stream when the header is absent or inaccurate, cancels an oversized stream and rejects invalid UTF-8/JSON before invoking the service RPC.
- The public welcome form retains the same idempotency UUID while the outcome of a submission is uncertain. A retry therefore cannot create a second visitor record just because the original response was lost; a fresh key is created only after the server confirms receipt.
- The P1 workflow now installs the committed Deno/npm dependency graph in frozen mode and runs `deno check --frozen --lock=deno.lock` against the visitor-intake Edge Function, in addition to static Node checks, the full repository Node regression suite and isolated PostgreSQL 17 runtime fixtures.
- CI run #129 passed on commit `b9178b48b802f496dba91ae04dacb03076e50269`, including the Deno type-check, complete Node regression suite, visitor-management PostgreSQL runtime, attendance timezone runtime and attendance check-in PostgreSQL runtime.

These remain candidate changes on draft PR #47. They have not been applied to shared Supabase Staging or Production, the Edge Function has not been deployed, and browser/mobile acceptance on the general Preview remains a release gate.

## 17 December 2026 — fresh-project retention scheduling fix

The pg_cron named-job removal call now checks cron.job for an existing job owned by the current migration user before calling cron.unschedule. This avoids a fresh-install failure: real cron.unschedule(job_name) raises an error when the named job is absent. The isolated PostgreSQL fixture now mirrors that real missing-job error and current-user ownership filter, so the no-existing-job migration path is exercised instead of silently returning false.



## 17 December 2026 — assigned-worker privilege revalidation

Assigned visitor access is now rechecked against the profile's current verification and role on every privileged RPC. A worker who is later unverified or changed to a `super_admin` role can no longer read assigned visitor contacts, record follow-up, process consent withdrawal or read their worker report, even when the profile is not present in the platform-admin allowlist. The isolated PostgreSQL runtime suite now simulates both profile changes after an assignment has already been created.
