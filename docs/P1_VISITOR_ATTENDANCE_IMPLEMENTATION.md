# P1 — Visitor Management and Smart Attendance

**Status:** Kickoff and repository audit documented; implementation not yet deployed  
**Date:** 16 December 2026 (Africa/Kampala)  
**Repository:** `adon-cyber/believersmeet-app`  
**Working branch:** `work/p1-visitor-attendance-20261216`  
**Parent review head:** `9a7cc2aa288714d7edfad0ac6168d3d94e7c611e`  
**Parent PR:** [PR #46 — integrated BelieversMeet experience](https://github.com/adon-cyber/believersmeet-app/pull/46)

## 1. Purpose

Build one connected church journey:

**Visitor capture → Welcome and follow-up → Return visit → Service/event participation → Membership decision**

A visitor must be recordable without creating a Supabase Auth account. Becoming a member later must link the visitor history to the verified member identity without creating a second account or losing the visit history.

This work extends Events, Profiles, Membership, Groups and Volunteer capabilities. It does not replace event registration, paid ticket fulfilment, the event-ticket check-in ledger or the existing member join flow.

## 2. Repository audit at kickoff

The audit was performed against integrated review commit `9a7cc2aa288714d7edfad0ac6168d3d94e7c611e` (PR #46 head). The recursive Git tree was complete (not truncated).

### Existing foundations to reuse

| Area | Existing source | P1 treatment |
|---|---|---|
| Events and event registration | `events.html`, `js/admin-events.js`, `public.events`, `public.event_registrations` | Reuse event identity and registration context where appropriate. Do not repurpose ticket purchases/registrations as a general visitor CRM. |
| Paid/free event admission | `private.event_checkins`, `public.event_ticket_check_in(uuid,text)`, migration `20261208141907_secure_event_ticket_checkin.sql` | Preserve as the authoritative one-time ticket admission ledger. Do not duplicate or weaken it. |
| Volunteer coordination | `volunteer.html`, `public.volunteer_roster`, volunteer signup/summary RPCs and security migration `20261106190000_secure_volunteer_roster_access.sql` | Reuse for future volunteer participation links; volunteer signup is not service attendance. |
| Member identity and church joining | `join-church.html`, `public.profiles`, verified-email and join-code flow | Preserve one Auth identity and verified membership linking. Visitor capture must not create profiles or Auth users by default. |
| Church public information | `public-church.html`, `js/public-church.js` | Reuse approved public church discovery and public-safe church identity. Do not expose visitor/contact records publicly. |
| Church service/location metadata | `20260816180000_add_church_visit_columns_to_profiles.sql` | This migration adds church service-time, address and map fields. It is not a visitor register or attendance ledger. |

### Gaps confirmed by the repository inventory

The recursive tree contains no dedicated visitor-management or service-attendance HTML page, frontend module, visitor/attendance-specific migration filename, or visitor/attendance regression test. Existing event-ticket check-in is specific to a paid ticket or separately issued free-event coupon and requires the event manager permission path. It does not record ordinary Sunday service attendance, visitor follow-up or a visitor-to-member journey.

This is a source-tree audit, not a claim that every live Staging object has been inspected. Before proposing SQL, compare the complete Staging schema and migration ledger against this source baseline.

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

## 6. Delivery slices

1. **P1-A — Evidence and access contract:** finish table/RPC/role discovery; define data dictionary, ownership, retention and allowed/denied test cases.
2. **P1-B — Visitor data foundation:** draft migration, RLS, constrained RPCs/intake endpoint and SQL runtime tests. Test on an isolated database first.
3. **P1-C — Visitor workspace:** church-scoped visitor list, profile, capture, assignment and follow-up timeline.
4. **P1-D — Service schedules and sessions:** schedules, timezone-safe session creation and session management.
5. **P1-E — Attendance check-in:** protected QR/manual check-in, duplicate protection, audit trail and correction controls.
6. **P1-F — Member linking:** verified membership linking, history preservation and duplicate-link prevention.
7. **P1-G — Reports and integration:** attendance/follow-up reporting, member navigation and complete general Preview integration.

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
- P1 has not been merged into the general Preview branch, deployed to Vercel, applied to Staging or released to Production.
- Do not apply a proposed P1 migration to shared Staging until the complete Staging schema/ledger comparison, backup/recovery plan, role matrix and migration dependency review have been completed and separately authorised.
- Production remains excluded.

**Next engineering task:** complete P1-A by inspecting the live Staging table/function/RLS/grant definitions for `profiles`, church-role assignments, `events`, `event_registrations` and volunteer/member relationships; then publish the approved visitor/attendance data dictionary and permission matrix before writing executable SQL.
