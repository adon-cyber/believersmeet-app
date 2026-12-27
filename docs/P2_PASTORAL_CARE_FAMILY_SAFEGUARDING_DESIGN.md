# P2 — Pastoral Care, Family & Safeguarding: Design and Security Contract

**Date:** 26 December 2026 (Africa/Kampala)  
**Repository:** `adon-cyber/believersmeet-app`  
**Review branch:** `work/p2-pastoral-care-family-safeguarding-20261217`  
**Base:** Preview integration commit `7c94dcd0fc3b8ed41b591c67df36117330aee05e`  
**Status:** P2.1 database foundation and trusted retention scheduler are installed on BelieversMeet-Staging only. P2.2 appointment, reminder and restricted-note implementation plus the signed-in role-aware guide are under exact-HEAD PostgreSQL 17, security and regression testing on `preview/user-guide-pastoral-care-p2-2-20261226`. The P2.2 migration has not yet been applied to Staging. All church intake policies remain disabled; no case data has been collected; Production is untouched.

> This package extends existing Prayer Wall, Counselling, Leadership Inbox, Volunteer and Accounting workflows. The Staging rollout does not authorize a Production migration or sensitive-data collection. Safeguarding, counselling confidentiality, consent and retention must be approved before the corresponding workflow is activated.

## 1. Product outcome

Enable churches to coordinate appropriate pastoral support while keeping sensitive information private, access assignment-scoped, and actions auditable. Family and children's ministry must use verified guardian authority and dedicated safeguarding controls rather than ordinary member-directory or volunteer permissions.

The work is phased. **The first buildable slice is adult, non-clinical pastoral-care request intake and assignment.** Family/household data and child check-in/collection are later slices and remain blocked on policy decisions.

## 2. Existing foundations to reuse — do not duplicate

### Prayer Wall

- Existing `public.prayer_requests` and `public.prayer_responses` have a dedicated security migration, `20261109090000_secure_prayer_requests_and_responses.sql`.
- The migration separates ordinary member-safe request fields from contact details, keeps member submissions scoped to their own approved church, and exposes contact details through a church-moderation RPC rather than ordinary member reads.
- Private requests are not generally visible to other members. Existing assigned-leadership authorization distinguishes Pastor and Deacon access; Deacons do not receive confidential private prayer requests.
- Prayer requests and testimonies must retain their present meaning and lifecycle. Do not turn a prayer request into a welfare, counselling, medical or safeguarding case.

### Counselling appointments

- `counseling.html` submits through `submit_counseling_appointment`; it does not directly insert the appointment.
- `counseling_appointments.church_id` is derived from the authenticated member profile by the protected `set_counseling_appointment_church_scope` trigger. The browser does not choose the church.
- The current member-facing page lists the signed-in user's own appointment history.
- The established leadership model permits counselling assignment to an appointed Pastor only. A Deacon must not gain counselling access as a side effect of a new care workflow.
- Retain the appointment scheduling lifecycle. Do not copy counselling narratives into a new general-purpose care table.

### Pastor/Deacon Leadership Inbox and routing

Migration `20261209080507_church_pastor_deacon_request_routing.sql` already defines church-scoped routes, assignment snapshots, routing audit records and protected RPCs.

- The Church Admin manages eligible Pastor/Deacon routing for the approved church.
- A leader must be an active, unblocked profile in the same approved church and must have an explicit assignment to the exact request.
- A public leadership card is a display record, not proof of a person's role or authorization.
- Counselling routes are Pastor-only. Other supported categories have their own existing assignment rules.
- Profile role, church, active status and blocked status are rechecked; role loss closes affected routes/assignments.

Do not assume the existing request-type CHECK constraints or authorization helper support a new pastoral-care case category. Any extension requires a source/provenance review and dedicated regression tests.

### Volunteers and Accounting

- The Volunteer board is for serving assignments, not permission to browse counselling, welfare or safeguarding records.
- Financial disbursements must use the established Accounting/approval/ledger workflow. A pastoral worker must not directly mark an expense as paid or bypass maker-checker controls.
- Financial approvers need amounts, funding and audit evidence appropriate to their duties, not private pastoral narratives.

## 3. P2A — Adult pastoral-care intake and assignment (first implementation slice)

### Intended request categories

Start with a small, approved set of non-clinical requests:

- Hospital or home visit request.
- Bereavement support.
- Practical/community support request.
- Pastoral follow-up request.

The exact choices and user-facing consent wording must be confirmed by the church before public/member intake is enabled. Do not collect diagnoses, medical histories, counselling transcripts, child-related disclosures, detailed allegations or unrelated sensitive information in this first slice.

### Proposed journey

1. An authenticated, active member requests support from their own church. The church identifier is derived server-side from their verified profile.
2. The requester sees a clear purpose statement, the expected response channel, a privacy notice and how to withdraw or correct the request.
3. The server records the minimum request metadata and a consent snapshot. It returns a neutral receipt/reference, not internal routing details.
4. An authorized church coordinator routes the request to an eligible Pastor or explicitly permitted care worker. Assignment is recorded and audited.
5. The assigned worker sees only the cases assigned to them and only the minimum information needed for the task.
6. The requester can see their own request status and safe appointment/visit details, but not internal notes or staff-only routing data.
7. Closure records an outcome code and timestamp. Any retention/deletion process follows a church-approved schedule and records its completion without retaining the sensitive narrative.

### Data boundary

The P2.1 implementation uses a separate restricted case store rather than extending `church_request_assignments`. This avoids broadening the existing Pastor/Deacon inbox contract. The applied Staging migration chain has passed the disposable PostgreSQL 17 runtime fixture and was checked against the live Staging dependencies and migration ledger.

The first slice should use only:

- Request ID, church ID, requester ID, approved category, lifecycle status and timestamps.
- Consent wording/version and consent timestamp.
- Assignment recipient, assignment status and assignment timestamps.
- Minimal operational activity codes (for example: accepted, contact attempted, visit scheduled, completed, withdrawn).
- A reason-free closure code where possible.

Do not place sensitive narrative in notifications, Realtime payloads, search indexes, analytics, ordinary profile columns, public views, exports or AI context. A future, separately approved confidential note store must have stricter access than case metadata.

### Initial access contract

| Actor | Allowed in P2A | Must be denied |
|---|---|---|
| Requester | Submit to own approved church; view own status; withdraw own open request | Read staff notes, another person's case, staff roster or assignment audit |
| Assigned Pastor | Read and update only the exact cases currently assigned to them in their church | Browse unassigned cases or another church; retain access after role/membership/assignment revocation |
| Deacon | No counselling or confidential/private case access; any future non-sensitive serving task must be explicitly scoped | Read counselling, confidential prayer or case narratives by virtue of being a Deacon |
| Church Admin / coordinator | Manage eligible routing and minimum queue metadata needed to assign work, subject to a separately verified permission contract | Routine access to confidential counselling narratives or unrestricted pastoral notes merely because they administer the church |
| Volunteer | See only their own ordinary serving duties; a separately authorized task card may expose limited logistics if approved | Search or browse case, counselling, prayer, welfare or safeguarding records |
| Finance role | Receive approved financial transaction, amount, fund and audit information through Accounting | Read pastoral/counselling narratives or safeguarding details |
| Platform Super Admin | Platform administration through existing controls | Routine browsing of pastoral, counselling, welfare or child records |
| Unassigned/inactive/blocked/other-church user | No case access | All case and internal metadata access |

This is a default least-privilege design target. Before implementation, confirm the exact coordinator, Pastor and any care-worker roles with the product owner. Do not silently add a new profile role or rely only on hidden UI controls.


### P2.1 Staging implementation — intake remains disabled

The implementation branch contains the member/Pastor page (`pastoral-care.html` with `js/pastoral-care.js`), the Church Admin setup page (`pastoral-care-admin.html` with `js/pastoral-care-admin.js`), and the PostgreSQL 17 runtime fixture. Staging now has the versioned foundation migration `20261226063628_pastoral_care_intake_foundation.sql`, the restricted scheduler runner `20261226063641_pastoral_care_retention_scheduler_runner.sql`, and the recurring Cron registration `20261226063704_pastoral_care_retention_cron_job.sql`. These create seven RLS-enabled tables, twenty Pastoral Care functions and four triggers. They do not modify Prayer Wall, counselling appointments or the shared Leadership Inbox tables.

The candidate deliberately narrows the initial workflow:

- The only categories are home visit, bereavement support, practical support and pastoral follow-up. There is no free-text narrative field, medical history, child data or contact-detail field.
- Request church scope and requester identity are derived from the authenticated active, unblocked profile. A browser cannot nominate another church or requester.
- Only the active, unblocked Church Admin appointed to the same approved church can enable intake and manage routes; the generic platform Super Admin bypass is deliberately not inherited. Only active, unblocked same-church Pastors can be configured as recipients. Deacons, volunteers, unassigned Pastors and other-church users do not receive this case queue.
- A request records the exact consent version, notice text snapshot, accepted retention-days value and timestamp. Changing the notice or retention period requires a new consent version; closure, withdrawal, membership loss and account deletion use that request's stored retention snapshot rather than a later church policy edit. Intake is off by default; a Church Admin must explicitly configure consent text/version and a retention period before enabling it. The database refuses enablement without at least one active same-church Pastor route, and automatically disables intake if the last eligible Pastor route is lost.
- Intake also requires a trusted scheduled retention purge to be configured by a service-role-only RPC and to have completed successfully within the preceding 48 hours. Every successful purge, including an empty batch, refreshes the heartbeat. A stale heartbeat masks intake as disabled and blocks submissions. The first successful purge after a missing/stale heartbeat also disables all previously enabled church policies, requiring each Church Admin to opt in again after recovery. Disabling the scheduler immediately disables all church intake.
- The Staging database-owned Cron job is named `believersmeet-pastoral-care-retention`, runs every six hours in UTC as `postgres`, and invokes only the database-owner-only runner. The runner temporarily supplies a transaction-local service-role claim for the scheduler attestation and bounded purge, restores the previous claims, and has no EXECUTE grant for `PUBLIC`, `anon`, `authenticated` or `service_role`. No service-role key is stored in a browser, URL or GitHub secret.
- Requesters can view and withdraw only their own open requests. Assigned Pastors see only their exact current assignments and can mark them contacted or closed. Requester membership loss or deletion closes active requests; deletion anonymizes the requester reference and starts the configured retention period.
- Notifications are generic and contain no case category, request narrative or personal details. Role, church, status or block changes deactivate routes and close assignments.
- Closed/withdrawn requests receive a retention expiry. A bounded purge RPC is executable only by `service_role`; metadata-only purge events remain for audit.

The P2.1 database and scheduler have been applied to **BelieversMeet-Staging only**. The scheduler was registered as an active `pg_cron` job owned by `postgres` and scheduled as `0 */6 * * *` (00:00, 06:00, 12:00 and 18:00 UTC). Its initial run returned zero expired requests and produced a fresh heartbeat at 2026-12-26 06:37:11 UTC; the readiness function now returns true. There are currently **zero enabled church intake policies**, no configured Pastor routes and no pastoral-care case records. Production has not been changed.

The member/Pastor and Church Admin pages continue to use only the dedicated RPCs and never read or write the restricted case tables directly. Member navigation remains available when intake is enabled and the heartbeat is healthy, or when the member has their own existing requests to review/withdraw after intake has been disabled. The Pastor inbox remains assignment-scoped, and the same-church Church Admin setup remains governed by its dedicated authorization RPC. Deacons and platform Super Admin accounts do not receive these Pastoral Care links. The exact branch Preview is still required for browser/mobile acceptance; the feature must not be described as operational for members until that UI acceptance passes and an authorized Church Admin deliberately configures consent, retention and Pastor routing.

The runtime fixture creates disposable churches and profiles in PostgreSQL 17 and verifies enabled/disabled intake, consent-version matching and snapshots, same-church route constraints, Church Admin-only policy/roster access, Super Admin denial, requester isolation, Pastor-only assignment access, Deacon denial, role/membership revocation, withdrawal, closure, per-request consent/retention snapshots, required consent-version change when policy terms change, automatic intake shutdown when the final Pastor is lost, stale scheduler recovery and explicit Admin re-enable, direct-table privilege revocation and service-role retention purge. CI also checks page JavaScript syntax and member/Pastor/Admin UI boundaries. Passing these checks validates the source candidate against the isolated fixture only; it is not live Staging or browser acceptance.

## 4. P2.2 — Appointments, reminders and restricted operational notes

The P2.2 migration `20261226073500_pastoral_care_p2_2_appointments_reminders_notes.sql` has been applied to BelieversMeet-Staging. Its exact migration version is recorded in the Staging ledger. The role-aware guide and appointment UI remain a Preview/browser acceptance gate; no church intake policy has been enabled.

- Only a currently assigned, active, unblocked Pastor in the same approved church can propose or manage an appointment for that exact open request. A Pastor cannot schedule against another Pastor's assignment, and overlapping proposed/confirmed appointments for the same Pastor are rejected.
- A member can view only their own appointment, and can confirm or decline a proposed time before it starts. A proposed appointment is not treated as confirmed until the member responds.
- A confirmed appointment can be completed only at/after its scheduled start, marked no-show only after the defined 15-minute grace period, or cancelled by the currently assigned Pastor. Closing the request or assignment cancels open appointments and skips queued reminders.
- The reminder worker is database-owner-only and scheduled every 15 minutes. It creates generic in-app notifications for the active requester and currently assigned Pastor only, and only for eligible confirmed future appointments. The 24-hour and 1-hour offsets are skipped when the appointment was created too late for that reminder to be useful. Optional email/browser push is delegated to the existing notification pipeline and each recipient's notification preferences.
- Notifications never include the request category, appointment notes, request narrative, contact details or child/medical/safeguarding information. Reminder copy only tells the recipient that a Pastoral Care appointment is coming up and asks them to sign in to review details.
- Follow-up notes are limited to operational types (contact attempt, visit outcome, next step) and 10–2,000 characters. Only the currently assigned active Pastor can add or read them. The requester, Deacon, Church Admin, platform Super Admin and unassigned Pastors have no note-read/write RPC. Notes are append-only; there is deliberately no edit/delete RPC.
- Appointment, reminder and note content are children of the parent request and follow its saved retention expiry. Deleting/purging the parent request cascades its child operational content. A separate metadata-only audit records event identifiers and timestamps without storing note text, request category or narrative.
- Role, church, membership, account status, block or assignment changes continue to revoke access. Keep the workflow separate from confidential counselling notes, Prayer Wall and visitor follow-up. It is not a clinical, emergency, child-safeguarding or benevolence-disbursement service.

The disposable PostgreSQL 17 fixture applies the P2.1 and P2.2 migrations in order and exercises the same-church and cross-church boundaries; member owner-only appointment visibility and response; assigned Pastor-only scheduling and note access; Deacon, Church Admin, platform Super Admin and unassigned Pastor denial; overlap prevention; appointment status time rules; generic reminders to eligible recipients only; stale-assignment and short-notice reminder suppression; metadata-only audit; retention cascade; and direct-table/worker grant denial. The P2.2 migration is installed on BelieversMeet-Staging. A read-only check on 27 December 2026 confirmed the database-owned reminder job is active every 15 minutes as postgres, with its five most recent recorded executions all succeeded. The same check found zero appointment rows, zero follow-up note rows, zero reminder rows and zero enabled church intake policies. The authenticated Preview and browser/mobile role acceptance remain outstanding.

## 5. P2C — Welfare / benevolence

Welfare and benevolence requires a distinct approval and accounting design:

- Intake and eligibility evidence are private and assignment-scoped.
- Approval, payment and reversal are recorded in the existing Accounting system, with maker-checker separation.
- Finance users see the approved financial purpose, amount, fund, payee controls and audit trail—not the full pastoral case.
- Do not create an independent cash ledger, mark a donation or payment as a disbursement, or write directly to posted journal/transaction tables.
- Define who may approve, funding thresholds, supporting evidence, conflicts of interest and retention before code is enabled.

## 6. P2D — Family relationships and children's ministry (blocked pending safeguards)

No child records, guardian contact data, health/safety fields or child check-in feature should be added to general member profiles, directories, Prayer Wall, counselling notes or ordinary volunteer rosters.

Before implementation, obtain an approved church safeguarding policy and verify applicable Uganda child-protection/privacy obligations with qualified local guidance. The implementation contract must define:

- How a parent/legal guardian is verified and how custody/authority disputes or revoked authority are handled.
- Which adult can register a child, amend a household relationship and authorize collection.
- Whether a second authorized adult / two-person check is required for a given collection scenario.
- A secure, time-bounded pickup credential; never treat a public/member attendance QR as collection authority.
- Child check-in and check-out time, location, authorized adult, operator and immutable audit history.
- How a lost device, duplicate scan, offline sync conflict, emergency and an unrecognized collector are handled.
- Minimum necessary data, access review, retention/deletion and incident reporting.
- Staff/volunteer screening and role approval required by the church policy.

Children must not appear in public church directories, general member search, public reports, donor statements, standard exports or general AI context. Do not collect allergies, medical conditions or other safety-critical details until necessity, lawful basis, authorized access and retention are explicitly approved.

## 7. Safeguarding disclosures and escalation

A safeguarding report is not an ordinary pastoral-care request. It requires its own restricted intake, trained recipients, escalation procedure, audit trail and retention policy. Do not route sensitive disclosures to general Deacon/volunteer inboxes or ordinary Church Admin notifications.

Before a safeguarding workflow is activated, the church must designate who receives reports, what happens when the designated person is implicated or unavailable, how urgent risk is escalated, and how records are preserved and accessed. The application must not promise absolute confidentiality where a safety escalation or legal reporting obligation may apply.

## 8. Security acceptance matrix

Every code-bearing P2 PR must add automated tests for both allowed and denied paths. Minimum scenarios:

1. A member can submit only for the church resolved from their authenticated profile; a browser-supplied foreign church ID is ignored or rejected.
2. A requester can read and withdraw only their own eligible request.
3. Another member in the same church cannot read a private case.
4. A user from another church cannot enumerate, read, update or infer case existence.
5. An assigned Pastor can access only the assigned case; another Pastor in the same church cannot.
6. A Deacon cannot gain access to counselling or confidential/private cases.
7. Church Admin/coordinator access is limited to the separately approved metadata/assignment operations; direct table access cannot bypass that boundary.
8. A Volunteer cannot use serving permissions to access any pastoral/counselling/welfare/safeguarding record.
9. A Financial Approver can approve only the Accounting action permitted by their role and cannot read pastoral narratives.
10. A platform Super Admin has no routine case-PII access by default.
11. Revoking an assignment, Pastor role, active status or church membership removes access on the next server authorization check; stale UI or an open browser tab cannot retain access.
12. Direct table SELECT/INSERT/UPDATE/DELETE is denied where the design requires RPC-only access; RPC EXECUTE grants are role-specific.
13. Any SECURITY DEFINER function is owner-reviewed, has an empty/pinned search_path, fully qualified object names, explicit caller authorization and narrowly scoped EXECUTE grants.
14. Internal notes, sensitive categories and child details never appear in generic notifications, Realtime broadcasts, search, exports, public views or telemetry.
15. Assignment, role change, access denial, withdrawal, closure, export and retention actions are auditable without copying sensitive narratives into the audit log.
16. Retention jobs are tested against exact eligibility boundaries and cannot delete active/held records or audit evidence required by policy.
17. A two-church PostgreSQL runtime fixture proves cross-tenant denial, and disposable users prove each role boundary.
18. Any child check-in implementation additionally proves guardian verification, authorized pickup, revoked-guardian denial, expired/duplicate pickup token rejection, complete check-in/out audit and safe offline conflict handling.

## 9. Delivery gates and sequencing

| Slice | Deliverable | Gate |
|---|---|---|
| P2.0 | This source/permission inventory and design contract | Review existing objects and agree roles, consent, retention and escalation |
| P2.1 | Adult non-clinical care intake, assignment and requester status | Disposable PostgreSQL runtime tests, direct-table denial, two-church boundary and exact-role acceptance |
| P2.2 | Appointment scheduling, reminders and restricted notes | Approved role model, notification privacy and note-retention review |
| P2.3 | Benevolence intake and Accounting integration | Approved financial policy, maker-checker, audit and reconciliation acceptance |
| P2.4 | Family/guardian relationships and child ministry | Approved safeguarding policy, verified guardian model and dedicated security acceptance |
| P2.5 | Safeguarding reporting/escalation | Designated trained recipients, exception/escalation flow and approved retention/legal review |

For every slice: source migration provenance must be checked against the actual Staging ledger; the complete candidate chain must pass on disposable PostgreSQL; exact-SHA CI must pass; Preview and browser/mobile acceptance must pass; and the release register must be updated. A passing static test or a design document is not evidence of live Staging deployment.

## 10. Explicit non-actions / safety boundary

This source package does **not**:

- Apply any P2.1 or P2.2 migration to Production, enable a church intake policy, configure Pastor routes or collect case data. P2.1 and P2.2 schema/scheduler migrations are already installed on BelieversMeet-Staging; no Staging write or migration is part of this source/UI tranche.
- Deploy Edge Functions or configure Supabase/Vercel environment variables.
- Enable any pastoral, welfare, family, child or safeguarding intake.
- Add profile roles or change assignments.
- Create child profiles, collect sensitive data or issue pickup credentials.
- Change Staging, Production, payment state, existing appointments or prayer requests.

The remaining P2.2 gates are: pass exact-head PostgreSQL 17 and full-regression CI for the current UI refinement branch; deploy it to the single approved general Preview when Vercel deployment capacity permits; and complete authenticated Member, assigned Pastor, unassigned Pastor and Church Admin browser/mobile acceptance. The P2.2 database objects and reminder scheduler are already installed on Staging, and the scheduler's recent executions are succeeding. Church intake must remain disabled until an authorized Church Admin explicitly configures that church's consent, retention and Pastor routing. No real case/appointment/note data should be created as a smoke test. Production rollout is not authorized.
