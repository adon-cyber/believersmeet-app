# P5.2 candidate test gates

The candidate SQL is source-only under docs/proposals/sql; it is not in supabase/migrations and has not been applied to Staging.

## Live Staging read-only verification (2026-12-17)
- Project state: ACTIVE_HEALTHY.
- Confirmed attendance tables/columns and unique key (session_id, profile_id).
- Confirmed private.can_manage_attendance(uuid,uuid,text) and private.attendance_profile_in_session(uuid,uuid) exist, are SECURITY DEFINER, and have fixed empty search_path.
- Confirmed attendance_marked is accepted by the audit action check constraint.
- Confirmed receipt table/function names do not already exist.
- Confirmed existing RPC behavior and grants; no Staging DDL or writes executed.

## Proposed timing contract
- Device-created timestamp must be within the configured check-in window with a five-minute tolerance.
- Server accepts sync no earlier than five minutes before check-in opens and no later than 15 minutes after check-in closes.
- A closed session is replayable only when its audited open/close events bracket the device-created timestamp (five-minute tolerance).
- Cancelled and scheduled sessions are rejected.
- Client time is only a plausibility signal. All actual eligibility and permissions are revalidated against server state.

## Isolated test matrix
1. first delivery creates one record, one audit event, and one completed receipt;
2. exact replay returns already_applied and does not add records or audit events;
3. same operation UUID with a changed payload is rejected as conflict;
4. same operation UUID from a different actor is rejected as conflict;
5. existing attendance record is a terminal conflict and is never overwritten;
6. valid offline action is accepted when session closed after its client timestamp;
7. expired grace window, invalid lifecycle timestamps, cancelled session, wrong church, inactive target and lost manager permission are rejected;
8. audit failure rolls back record and receipt together;
9. authenticated can execute RPC but cannot directly read/write the receipt table; anon/service_role cannot execute RPC;
10. concurrent identical submissions must serialize on the operation UUID advisory lock and produce exactly one attendance/audit write.

## Evidence limitations
The test environment is an isolated Neon child branch copied from the empty BelieversMeet Accounting Clean Replay fixture; it is not Staging or Production. The harness will stub the two private attendance helpers to reproduce their verified interface and basic active/church/role checks. It can validate SQL syntax and the candidate RPC's receipt, transaction, replay, rejection and grants behavior, but it does not replace testing against the full Staging helper implementations.

A genuine two-connection duplicate-submit test is a separate step after the single-transaction behavior passes. No Preview deployment or browser acceptance is included.
