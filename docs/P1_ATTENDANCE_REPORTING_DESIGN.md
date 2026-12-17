# P1-G — Attendance and Visitor Reporting Design

**Status (17 December 2026):** P1-G aggregate attendance, Church Admin visitor and assigned-worker reporting RPCs, responsive report panels and aggregate CSV export are implemented as candidate source on the P1 branch. GitHub Actions run #101 passed on exact commit `311e6184420d38e6dbf210ea1b660d3a1919e589`: P1-G static tests 14/14, visitor backend/UI static checks, full Node regression suite, and visitor/attendance PostgreSQL 17 runtime/export-audit fixtures. Staging JavaScript syntax run #1164 also passed on that SHA. Visitor intake CORS is restricted to the exact Staging and current general Preview origins. The reports use explicit church IANA time-zone selection and return no visitor contact details. No shared Staging or Production changes.
**Date:** 17 December 2026 (Africa/Kampala)
**Repository:** `adon-cyber/believersmeet-app`
**Branch / PR:** `work/p1-visitor-attendance-20261216` / [PR #47](https://github.com/adon-cyber/believersmeet-app/pull/47)
**Validation baseline:** commit `ad9d591e9c2199e4e6bbb138c9c2cf2f4fe612c3`; GitHub Actions run #58 passed the visitor, timezone and attendance check-in PostgreSQL 17 runtime suites. This document does not imply that reporting exists.

## 1. Goal and non-goals

Give an approved church a clear view of participation and newcomer follow-up without exposing visitor contact details unnecessarily, changing the existing attendance ledger, or creating duplicate reporting data.

P1-G covers:
- Service and small-group participation summaries.
- Anonymous visitor totals recorded against service sessions.
- Consented visitor intake, identified visit frequency and return-visit activity.
- Follow-up assignment workload, due/overdue work and recorded outcomes.
- Controlled, church-scoped CSV export of aggregate results.

P1-G does not introduce financial reporting, event-ticket admission reporting, pastoral/counselling case analytics, children's data, cross-church comparison, or unrestricted visitor contact exports. Event registration and ticket admission remain separate from service attendance.

## 2. Existing source contracts to reuse

### 2.1 Attendance

The existing `public.attendance_list_sessions(p_church_id, p_from, p_to)` RPC already returns manager-scoped session rows with:
- Session identity/type/title and start/end timestamps.
- Church/group scope and group name.
- Anonymous `visitor_count`.
- `expected_count`, `present_count`, `late_count`, `excused_count` and `absent_count`.

It checks `private.can_manage_attendance` for each session, validates a maximum reporting window of 180 days and returns at most 250 sessions. It is suitable for a bounded session detail view, but a new database-side aggregate is preferable for complete totals across more than 250 sessions.

The current `expected_count` is calculated from profiles who are active and not blocked when the report is queried. It is not a frozen historical roster snapshot. Therefore:
- Show raw attendance status counts as the authoritative first-release metrics.
- Do not label a percentage calculated from the current roster as a historical attendance rate.
- A future rate may be shown only after a stable session roster denominator is captured, or when clearly labelled as an estimate based on the current eligible roster.

Anonymous `visitor_count` must stay separate from member attendance. It must never be added to present/late member counts or treated as identified visitor profiles.

### 2.2 Visitor management

The candidate visitor foundation migration is `supabase/migrations/20261216190000_church_visitor_management_foundation.sql`. Its private entities include:
- `private.church_visitors` — consented contact profile, church scope, capture source, consent/withdrawal and retention state, optional verified member link.
- `private.church_visitor_visits` — service, event-attributed or other identified visit events.
- `private.church_visitor_assignments` — one active assignment per visitor, assignee, due date and lifecycle status.
- `private.church_visitor_followup_log` — operational follow-up action, method, outcome, next date and bounded note.
- `private.church_visitor_audit_log` — lifecycle audit events without raw contact details.

Existing `public.get_church_visitors` is Church Admin-scoped but returns names and contact details as well as visit/assignment summary fields. `public.get_my_assigned_church_visitors` returns contact details for records assigned to the signed-in worker. These are register/work-queue contracts, not analytics APIs.

Do not download these PII-bearing lists to the browser and calculate church-wide charts there. New report RPCs must aggregate inside PostgreSQL and return only approved aggregate columns.

## 3. Proposed report surfaces

### A. Attendance overview — Church Admin and authorised attendance managers

Date range and optional session type (church service / small group), restricted to sessions the caller is permitted to manage.

Show:
- Number of sessions in the selected period.
- Total present, late, excused and absent member marks.
- Anonymous visitor count, displayed separately.
- Per-session rows with date/time, type, group, session status and the same raw counts.
- Optional grouping by week or month, provided buckets use the selected church-local reporting timezone.

For mixed permissions, return only sessions that pass the existing session-level `private.can_manage_attendance` check. Do not let a Church Admin or group leader use an arbitrary church ID to widen scope.

### B. Visitor and follow-up overview — Church Admin only

Use the dedicated visitor manager helper, `private.can_manage_church_visitors(p_church_id)`, which excludes routine Super Admin visitor-PII access.

Show aggregate-only values:
- Consented visitor profiles created in the selected period.
- Identified visits recorded in the period, grouped by visit type (service, event-attributed, other).
- Returning-visitor activity: distinct consented visitor profiles with at least one visit in the period and at least one earlier visit before the period.
- Current active assignments, completed assignments and declined assignments.
- Active assignments overdue at report time.
- Follow-up actions recorded in the period, grouped by controlled action/outcome.
- Verified-member links completed in the period.
- Consent withdrawals and retention anonymisations recorded in the period, where the surviving audit/event data supports the count.

The report must not return visitor IDs, names, phone numbers, email addresses, notes, assignment IDs or member identities.

### C. My follow-up workload — assigned worker

A separate aggregate-only view for the signed-in assignee:
- Their currently active assignments.
- Their active assignments due in the selected window.
- Their overdue active assignments.
- Their completed/declined actions during the selected period.
- Their own follow-up action counts by controlled outcome.

The query must apply the same active, unblocked, same-church, current-assignment rule as `private.can_access_assigned_church_visitor`. It must not return the church-wide visitor register or other workers' workload.

## 4. Proposed RPC boundary

Implement read-only `SECURITY DEFINER` functions with an empty search path and explicit ownership/ACL review. Suggested contracts (final signatures are subject to source review):

1. `public.get_church_attendance_report(p_church_id uuid, p_from timestamptz, p_to timestamptz, p_session_type text DEFAULT NULL)`
   - Returns aggregate session/status totals and bounded time buckets.
   - Uses `private.can_manage_attendance` and returns only permitted session scopes.
2. `public.get_church_visitor_report(p_from timestamptz, p_to timestamptz, p_bucket text DEFAULT 'month')`
   - Derives the church from `auth.uid()`; never accepts a caller-selected church ID.
   - Requires `private.can_manage_church_visitors`.
   - Returns aggregate-only intake, visits, return visits, assignment, follow-up, link, withdrawal and retention counts.
3. `public.get_my_visitor_followup_report(p_from timestamptz, p_to timestamptz, p_bucket text DEFAULT 'month')`
   - Derives the assignee from `auth.uid()`.
   - Counts only the caller's current eligible assignments and own follow-up activity.
   - Never returns contact information or per-visitor rows.

All signatures must validate non-null, ordered date boundaries and a maximum 180-day window for the initial release. Use half-open intervals `[p_from, p_to)` so adjacent windows neither overlap nor omit boundary events. The UI should convert selected church-local calendar dates into explicit timezone-aware instants; do not infer a missing church timezone from the browser or server default.

The functions must reject invalid bucket names and unsupported session types. Aggregate queries should be computed in PostgreSQL, not by reading private tables in the browser.

## 5. Metric definitions

| Metric | Definition |
|---|---|
| Sessions | Distinct eligible attendance sessions whose `starts_at` is in the selected interval |
| Present / Late / Excused / Absent | Count of attendance records by stored status; do not infer status from QR scans or visitor counts |
| Anonymous visitors | Sum of `church_attendance_sessions.visitor_count` for eligible sessions; no identities are available |
| Consented visitor profiles | Visitor profiles with `created_at` in the interval; report withdrawn/anonymised counts separately where supported |
| Identified visits | Visit rows whose `visited_at` is in the interval, grouped by `visit_type` |
| Returning visitor activity | Distinct visitor profiles with a visit in the interval and an earlier visit before `p_from`; not a count of anonymous visitors |
| Active assignments | Assignments currently in `active` status at query time |
| Overdue assignments | Active assignments with non-null `due_at` earlier than the report's captured `as_of` time |
| Follow-up outcomes | Follow-up log rows recorded in the interval, grouped only by controlled `action_type` and `outcome` |
| Member links | Visitor link events/audit entries in the interval; never return linked profile identity |

Capture one `as_of` timestamp per report call for overdue/current-state calculations. Historical assignment state must not be reconstructed from a current status column and presented as if it were a full historical snapshot.

## 6. Permissions and privacy

| Actor | Attendance aggregates | Visitor aggregate report | Identifiable visitor register |
|---|---|---|---|
| Anonymous visitor | No | No | No |
| Ordinary member | Own personal history only | No | No |
| Assigned follow-up worker | Only sessions independently authorised by attendance rules | Only their own follow-up workload | Only currently assigned records through the existing assigned-worker RPC |
| Church Admin | Sessions allowed by attendance manager check | Own church only | Own church through visitor manager RPC |
| Pastor / Group Leader / Group Admin | Only their authorised service/group session scope | No church-wide visitor metrics | No church-wide visitor register |
| Super Admin | Only where existing attendance permissions allow | No routine visitor PII or visitor-report bypass | No routine visitor PII access |

Visitor report RPCs must not reuse `public.can_manage_church_content` by itself because its Super Admin shortcut is intentionally excluded from the visitor-contact permission model. Do not grant direct SELECT on private attendance or visitor tables to browser roles.

Operational notes, email, phone, display names, profile IDs, visitor IDs and assignment IDs are prohibited in aggregate report payloads. Do not include prayer, counselling, welfare, safeguarding, children's or medical information.

## 7. Export rules

First release:
- Provide CSV export for aggregate attendance and aggregate visitor/follow-up summaries only.
- The downloaded rows must be exactly the authorised report result; do not create a second client-side query with wider scope.
- Include report title, church, selected date interval, timezone, generated-at timestamp and metric definitions.
- Log export actor, church, report type, interval and row count in an appropriate non-PII audit event.
- Do not include raw visitor contact details in aggregate exports.

A separate contact-list export is **not** part of P1-G by default. Any later request for names, phone numbers or emails must define a purpose, require an explicit Church Admin permission and reason, restrict the output to that church, and record a dedicated audit event. Assigned workers must not export a church-wide contact list.

## 8. Acceptance and runtime test plan

### Static/source checks
1. Aggregate RPCs return only documented aggregate columns and never select visitor PII into browser-facing output.
2. Every function uses SECURITY DEFINER with empty search_path, explicit owner and reviewed grants.
3. No anon, PUBLIC or service_role browser grant; authenticated execution is granted only where required.
4. Visitor aggregates call the visitor-specific manager/assignment helpers; attendance aggregates call session-level attendance permission checks.
5. UI uses RPCs only and never queries `private.church_visitor_*` or `private.church_attendance_*` tables directly.
6. CSV export consumes the exact report RPC result and records a scoped audit event.

### Disposable PostgreSQL 17 runtime checks
1. Two churches: Church A cannot see or aggregate Church B attendance/visitor/follow-up data.
2. Church Admin sees its own aggregate totals but no PII in the report result.
3. Super Admin allowlist membership does not grant visitor report or visitor contact access.
4. Assigned worker sees only their own assignment workload; unassigned member and other worker see no workload or detail leakage.
5. Attendance managers see only the sessions their existing role/group scope permits.
6. Present, late, excused, absent and anonymous visitor totals match seeded records exactly.
7. Date-window start/end boundaries, timezone conversion and empty periods return deterministic results.
8. Repeat-visit counts distinguish a visitor returning from a first visit and do not count anonymous visitors as identified visitors.
9. Active, completed, declined, overdue, withdrawn and anonymised records are counted according to the definitions above.
10. Retention/withdrawal paths do not restore or disclose cleared contact details through reporting.
11. Zero eligible members returns raw counts and a null/unavailable attendance rate; do not divide by zero or present a misleading percentage.
12. Invalid date ranges, ranges over 180 days, invalid buckets and invalid session types are rejected.
13. Aggregate CSV export contains no PII and its audit event records the requesting actor and scope.

## 9. Delivery sequence and release boundary

1. Review this metric dictionary and role contract against the final P1 source branch and any accepted business changes.
2. **Completed on the candidate branch:** added `supabase/migrations/20261217083000_add_church_attendance_reporting_rpc.sql` and `supabase/migrations/20261217083100_add_church_visitor_reporting_rpcs.sql`. These add attendance, Church Admin visitor and assigned-worker aggregate RPCs without returning visitor PII or changing existing table structure.
3. **Completed in isolated CI:** `tests/p1-reporting.static.test.cjs` passed 6/6. The PostgreSQL 17 visitor fixture verified totals, return visits, assignment isolation, cross-church separation, withdrawal/retention counting and RPC security. The PostgreSQL 17 attendance fixture verified totals, anonymous-vs-member separation, church/session scope, empty periods, 180-day bounds and RPC security. GitHub Actions run #74 passed on exact commit `2e214449ad95b9c3ab8128dee03f88e393ddbe4e`.
4. **Completed on the candidate branch:** added report panels to `attendance.html` and `visitors.html`, with shared client `js/p1-reporting.js`. Date boundaries are generated from an explicitly entered church IANA time zone. The client calls only the scoped aggregate/report and export-audit RPCs; it does not query private attendance/visitor tables or download visitor contact fields.
5. **Completed in isolated CI:** the P1-G static suite passed 14/14. GitHub Actions run #101 passed visitor and attendance PostgreSQL 17 report fixtures, including aggregate totals, church/session scope, assignment isolation, withdrawn/retention filters, and export-audit persistence/security. Export audit records contain only scope metadata, actor, period, row count and report type—not CSV contents or PII.
6. **Remaining:** integrate the candidate only after the separately approved Staging backend rollout is ready; then perform role-based browser acceptance for Church Admin, assigned worker and unassigned member on the approved integrated Preview. Verify actual CSV downloads, successful/failed audit behavior and church-local period boundaries in browser/mobile use.
7. Complete Staging schema/ledger reconciliation, backup/recovery planning and a separately approved rollout before any shared Staging migration or Edge Function deployment.

PR #47 remains draft/branch-only. Vercel's `work/*` Ignore Build Step must not be bypassed. No migration, function, data or setting is applied to shared Staging or Production by this design. Production remains excluded.
