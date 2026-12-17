# P5.2 validation and Staging application record

Approval received from the project owner on 2026-12-17 to apply this migration to BelieversMeet-Staging only. Production remains excluded. The active migration is `supabase/migrations/20261217164838_p5_2_offline_attendance_sync_idempotency.sql`.

## Environments and boundaries

- Live schema review: Supabase **BelieversMeet-Staging**, project `namosoubpvwbspuczzqj`. Pre-application inspection was read-only; the approved migration application is recorded below.
- Isolated runtime: Neon **BelieversMeet-Accounting-Clean-Replay**, PostgreSQL 17, child branch `p5-offline-attendance-idempotency-test-20261217`.
- The Neon parent was an empty replay fixture for auth users, profiles and churches. Only the child branch received test DDL and fixture data.
- Test helpers `private.can_manage_attendance` and `private.attendance_profile_in_session` were stubbed to mirror the confirmed Staging signatures and representative active/church/role checks. This proves candidate RPC behavior against those interfaces; it is not a substitute for testing the exact full Staging helper implementations.
- Before approval, Staging inspection was read-only. After approval, only the P5.2 migration described below was applied to Staging. No Production database write was performed.

## Live Staging read-only verification

- Project status: ACTIVE_HEALTHY.
- Confirmed attendance table columns, unique key `(session_id, profile_id)`, session state/window constraints and audit action constraint.
- Confirmed exact RPC definitions and grants for current mark, self-check-in, visitor-count and session-status operations.
- Confirmed `private.can_manage_attendance(uuid,uuid,text)` and `private.attendance_profile_in_session(uuid,uuid)` are SECURITY DEFINER helpers with fixed empty search path.
- Confirmed the candidate receipt table and RPC names were absent before implementation.
- The private attendance tables have RLS enabled and no direct end-user policies in the inspected policy catalog.

## Candidate behavior tested on Neon child branch

The candidate receipt table, RPC, privileges and minimal schema-compatible fixtures were installed on the disposable Neon child branch only. Assertion blocks completed without exception.

| Check | Result |
|---|---|
| First valid request inserts one attendance row, audit event and receipt | PASS |
| Exact same operation UUID and payload returns stored original result | PASS |
| Exact replay does not duplicate attendance or audit rows | PASS |
| Same UUID with altered payload conflicts | PASS |
| Same UUID from another actor conflicts | PASS |
| Existing attendance row conflicts and is not overwritten | PASS |
| Inactive target is rejected | PASS |
| Actor deactivation before sync is rejected | PASS |
| Expected church tampering is rejected | PASS |
| Valid offline action syncs after session close within grace | PASS |
| Request outside post-close grace is rejected | PASS |
| Cancelled session is rejected | PASS |
| Injected audit insert failure rolls attendance and receipt back | PASS |
| Receipt table RLS and direct privilege restrictions | PASS |
| RPC execute limited to authenticated (not anon/service_role) | PASS |
| 24-hour maximum age on client timestamp | PASS |
| More than five minutes of future clock skew | PASS |
| Inconsistent latest open/close audit lifecycle | PASS |
| Valid current-session operation still applies after added hardening | PASS |


## Follow-on tests using current Staging authorization logic

After the initial core RPC suite, the two private helper stubs were replaced by the current Staging helper definitions and their public helper/entitlement logic. These assertions also completed without exception:
- Active, unblocked `church_admin` with approved church and exempt subscription entitlement successfully marked a first-time member.
- Blocked manager was rejected.
- Blocked target member was rejected.
- Active Pastor could mark church-service attendance through the Pastor-specific permission path.
- Small-group leader could mark an approved small-group member.
- Cross-church group reference was rejected.
- Suspended church subscription denied attendance management.
- Exact operation replay still returned `already_applied`; altered-payload replay still returned conflict.

The isolated entitlement fixture tested `exempt` and `suspended` states. It did not attempt to exhaustively validate every subscription billing state; this is a focused attendance authorization replay.

## Parallel retry probe

Four independent same-payload operation IDs were tested using separate Neon tool requests. A test wrapper acquired the same transaction-scoped operation advisory lock and held it for two seconds before invoking the RPC, forcing the paired request to contend on that lock. Each of the four pairs returned one `applied` and one `already_applied` with the same original attendance record ID. Follow-up count queries confirmed exactly four attendance rows, four attendance audit events and four completed receipts—one of each per operation. This validates four deterministic contention pairs; broader high-contention stress with larger volumes and varied actor/payload schedules remains advisable.

## Additional design details in the current candidate

- Client timestamp must be inside the server-configured check-in window with five-minute tolerance.
- Server sync is bounded to 15 minutes after the configured check-in close.
- Client timestamp is capped at 24 hours old and no more than five minutes in the future.
- Current session state must agree with the latest open/close audit sequence. A closed session is syncable only when the offline action belongs to its audited open lifecycle; an open session cannot have a later close event than its latest open.
- Actor permission and target eligibility are rechecked at sync time.
- Existing attendance is never corrected or overwritten by this endpoint.
- Receipt, attendance row and audit event commit atomically.


## Follow-on subscription entitlement coverage

Using the current Staging `private.church_has_subscription_entitlement` function body in the isolated Neon fixture, both its return value and the actual `private.can_manage_attendance` authorization path were asserted. All passed:
- Trial with a current trial window: allowed.
- Expired trial: denied.
- Active subscription with a current period: allowed.
- Expired active period: denied.
- Past-due subscription with an unpaid issued invoice and valid grace snapshot: allowed.
- Past-due invoice whose grace has expired: denied.
- Outstanding invoice marked paid: denied (fails closed).
- Malformed invoice grace snapshot: denied (fails closed).

The fixture returned to the exempt state and removed its invoice data after the assertions.

## Mixed concurrency coverage

Additional deterministic two-request races used separate operation IDs and actor contexts:
- Same session and same target member, with two active Church Admin actors: exactly one attendance row; one request returned `applied`, the other `conflict / attendance_already_exists`; two receipts were retained, one per operation.
- Same session but two different eligible target members, again using two active Church Admin actors: both returned `applied`; final counts were two attendance rows, two audit events and two receipts.

One attempted mixed-race pair targeted the dedicated member used by the injected audit-failure trigger. The expected trigger exception caused rollback for that request; the successful and conflict outcomes were queried separately. The clean mixed-race assertions above used different targets and completed successfully.


### Cross-actor same-operation race

Two different active Church Admin actors concurrently submitted the exact same operation UUID, session, target and payload. One received `applied`; the other received `conflict / operation_id_reused`. Final counts were exactly one attendance row, one attendance audit event and one receipt. This verifies that the operation receipt is actor-bound under concurrent contention, not only under sequential replay.


## Higher-volume retry contention batch

A separate batch created ten isolated sessions and submitted ten distinct operation IDs twice each, with all 20 requests dispatched concurrently. Attendance statuses were varied across `present`, `late`, `excused` and `absent`; target profile UUIDs were alternated. Each pair used the same immutable operation payload and was forced to contend on the transaction-scoped operation advisory lock by the two-second test wrapper.

Results:
- 10 first deliveries returned `applied`.
- 10 matching retries returned `already_applied`.
- Each pair referred to the same original attendance record ID.
- Final counts for the batch: 10 attendance rows, 10 attendance audit events, 10 applied receipts; no duplicate writes.

This is a deterministic 10-pair/20-request concurrency batch in the isolated Neon fixture, not a production-scale throughput or soak test.

## Ownership and least-privilege review

Live Staging inspection confirmed the `private` and `extensions` schemas are owned by `postgres`, the existing private attendance tables are owned by `postgres`, and both authorization helpers are owned by `postgres`. Staging has `pgcrypto` 1.3 installed in `extensions`; `extensions.digest(bytea,text)` and `pg_catalog.hashtextextended(text,bigint)` resolve. Therefore the candidate explicitly assigns the receipt table and SECURITY DEFINER RPC to `postgres`.

The same owner statements were applied in the isolated Neon child branch and verified. A post-ownership RPC request successfully applied an attendance mark. The Neon replay fixture had initially created its helper tables under `neondb_owner`, unlike live Staging; the isolated harness therefore added temporary schema/table grants for `postgres` to reproduce the Staging owner execution context. Those grants were made only in the disposable Neon branch, not in Supabase Staging.

After owner alignment, the fixture verified: receipt RLS enabled; authenticated can execute the RPC; anon and service_role cannot execute it; authenticated cannot directly SELECT the receipt table. The candidate contains no blanket schema privilege changes.


## Final authorization edge cases

Two additional negative-path assertions were executed using the current Staging authorization and subscription-entitlement function bodies in the isolated Neon fixture:
- Downgrading the manager's role from `church_admin` to `member` before synchronization caused the queued attendance operation to return `rejected / not_authorized`.
- A past-due subscription with one valid grace-period invoice and a second expired outstanding invoice failed closed; attendance management was also denied. This verifies that one valid invoice cannot mask a separate expired invoice.

The test restored the manager role and subscription fixture state and removed its temporary invoice rows after the assertions.

## BelieversMeet-Staging application — 2026-12-17

The project owner approved P5.2 for Staging only. Supabase `apply_migration` completed successfully against project `namosoubpvwbspuczzqj` (BelieversMeet-Staging). Supabase recorded:

- Migration version: `20261217164838`
- Migration name: `20261217180000_p5_2_offline_attendance_sync_idempotency`
- Repository migration file: `supabase/migrations/20261217164838_p5_2_offline_attendance_sync_idempotency.sql`

Post-application verification passed:
- Receipt table and RPC exist; both are owned by `postgres`.
- Receipt table RLS is enabled and has no direct policies; direct table SELECT is denied to `anon`, `authenticated`, and `service_role`.
- RPC has a fixed empty `search_path`; only `authenticated` can execute it. `anon` and `service_role` cannot.
- Receipt table is empty; no attendance records, audit events or production data were changed.
- Unauthenticated invocation was rejected as expected without writing a receipt.
- Project remains `ACTIVE_HEALTHY`.

Supabase Security Advisor reports two expected findings for this feature: an INFO finding because the private receipt table intentionally has RLS enabled without user-facing policies, and an authenticated SECURITY DEFINER warning because this protected RPC is intentionally callable by signed-in users. The function's fixed search path, postgres ownership, auth.uid() requirement, manager authorization helper, roster check and scoped time/lifecycle checks are intentional safeguards. The advisor did not report this function as anonymously executable. Existing unrelated advisor findings remain outside this migration's scope.

No Vercel deployment or Preview alias update was performed. Production remains untouched.

## Remaining gates

1. Expand lock-contention stress beyond the deterministic 10-pair/20-request batch, including varied actor and payload schedules.
2. Client IndexedDB queue implementation and tests; no client queue is enabled yet.
3. Browser offline/online acceptance and PWA installation tests.
4. CI and end-to-end Preview acceptance once Vercel's daily build-rate limit clears.

The P5.2 database migration itself is applied on Staging. No further P5.2 DDL is pending.

## Release position

The active P5.2 migration is tracked in `supabase/migrations/20261217164838_p5_2_offline_attendance_sync_idempotency.sql`; test evidence remains in this proposal document. Supabase Staging contains the applied schema change. Production, Vercel deployment and canonical Preview alias remain unchanged. Production remains excluded.
