# P5.2 candidate validation results

## Environments and boundaries

- Live schema review: Supabase **BelieversMeet-Staging**, project `namosoubpvwbspuczzqj`, read-only.
- Isolated runtime: Neon **BelieversMeet-Accounting-Clean-Replay**, PostgreSQL 17, child branch `p5-offline-attendance-idempotency-test-20261217`.
- The Neon parent was an empty replay fixture for auth users, profiles and churches. Only the child branch received test DDL and fixture data.
- Test helpers `private.can_manage_attendance` and `private.attendance_profile_in_session` were stubbed to mirror the confirmed Staging signatures and representative active/church/role checks. This proves candidate RPC behavior against those interfaces; it is not a substitute for testing the exact full Staging helper implementations.
- No Staging or Production database write was performed.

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

## Parallel retry probe

Two identical same-payload requests were sent in parallel through separate Neon tool requests. A test wrapper acquired the same transaction-scoped operation advisory lock and held it for two seconds before invoking the RPC, forcing the second request to contend on that lock. The observed results were one `applied` and one `already_applied` carrying the original result and same attendance record ID. A follow-up count query confirmed exactly one attendance row, one attendance audit event and one completed receipt for the operation. This validates one deterministic concurrent retry scenario; broader high-contention stress with multiple repeated races remains advisable.

## Additional design details in the current candidate

- Client timestamp must be inside the server-configured check-in window with five-minute tolerance.
- Server sync is bounded to 15 minutes after the configured check-in close.
- Client timestamp is capped at 24 hours old and no more than five minutes in the future.
- Current session state must agree with the latest open/close audit sequence. A closed session is syncable only when the offline action belongs to its audited open lifecycle; an open session cannot have a later close event than its latest open.
- Actor permission and target eligibility are rechecked at sync time.
- Existing attendance is never corrected or overwritten by this endpoint.
- Receipt, attendance row and audit event commit atomically.

## Remaining gates

1. Repeat deterministic lock-contention under more iterations and varied actor/payload schedules.
2. Validate against full current Staging helper definitions in an isolated replay that reproduces those dependencies.
3. Client IndexedDB queue implementation and tests; no client queue is enabled yet.
4. Browser offline/online acceptance and installation tests.
5. A final migration/provenance review and explicit approval before any Staging application.

## Release position

Candidate SQL and test material remain in `docs/proposals`, outside active `supabase/migrations`. No Supabase Staging change, Production change, Vercel deployment or canonical Preview alias change occurred. Do not apply to Staging until all remaining gates are met and approval is given. Production remains excluded.
