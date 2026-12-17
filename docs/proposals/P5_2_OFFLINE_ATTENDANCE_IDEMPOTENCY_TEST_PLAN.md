# P5.2 candidate validation results

## Isolated environment
Neon project: BelieversMeet-Accounting-Clean-Replay (PostgreSQL 17). Temporary child branch: `p5-offline-attendance-idempotency-test-20261217`. The branch is separate from Supabase Staging and Production. Test fixtures were inserted into empty auth.users, profiles and churches tables. The two private authorization helpers were stubbed to match their confirmed Staging signatures and representative active-member/church-admin checks. These tests validate candidate RPC logic, not the full live helper implementations.

## Live Staging read-only verification
- Staging was ACTIVE_HEALTHY.
- Re-read attendance table columns, unique key, check constraints, audit action constraint, RPC bodies, function owners/grants and helper definitions.
- Confirmed `private.can_manage_attendance(uuid,uuid,text)` and `private.attendance_profile_in_session(uuid,uuid)` exist with SECURITY DEFINER and fixed empty search path.
- Confirmed `attendance_marked` is accepted by the audit action check.
- Confirmed no collision for the proposed receipt table or RPC names.
- Staging was not modified.

## Functional assertions executed successfully
The candidate receipt table and RPC were installed only on the temporary Neon child branch. A PL/pgSQL assertion block completed without exception:
1. First valid delivery inserted one attendance row, one audit event and one completed receipt.
2. Exact retry returned `already_applied`; attendance and audit counts remained unchanged.
3. Reusing the operation UUID with changed status returned `conflict / operation_id_reused`.
4. Reusing the operation UUID from a different actor returned `conflict / operation_id_reused`.
5. Existing attendance returned `conflict / attendance_already_exists`; the prior status was not overwritten.
6. Inactive target member was rejected.
7. Actor deactivation before sync was rejected by authorization helper.
8. Expected church tampering was rejected.
9. Valid offline operation created before session close synced within the post-close grace period.
10. Operation outside sync grace was rejected.
11. Cancelled session was rejected.
12. Injected audit insert failure caused attendance insert and receipt to roll back.
13. Receipt RLS was enabled and direct receipt-table SELECT/INSERT privileges were absent for authenticated, anon and service_role.
14. RPC execute privilege was granted to authenticated and absent for anon/service_role.

## Parallel retry probe
Two identical same-payload calls were dispatched in parallel through separate Neon tool requests using the same operation UUID. Request A returned `applied`; request B returned `already_applied` with the original result and same attendance record ID. This is a successful parallel retry probe, not a high-contention stress test with a deterministic start barrier.

## Hardening now in the source candidate
- Client timestamp maximum age is capped at 24 hours, in addition to the check-in window and five-minute future-clock tolerance.
- Current open/close audit sequence must match the live session state. A currently open session cannot have a later close event than its latest open; a closed session must have a valid later close event. The offline action must fall inside that lifecycle (with five-minute tolerance).
- These two hardening edits have been added to the repository candidate. They still need to be rerun on the Neon child branch before this version can be marked fully tested.

## Not yet tested / not claimed
- Re-execution after the timestamp/lifecycle hardening edits.
- Full live Staging helper implementations in the isolated fixture.
- High-contention concurrency stress with a deterministic barrier.
- Browser IndexedDB queue, service-worker sync or browser acceptance.
- Preview deployment or canonical alias update.
- Any Staging or Production writes.

## Release position
Candidate SQL and tests remain under `docs/proposals`, not active migrations. Do not apply to Staging until the revised candidate passes isolated tests, the schema provenance is reviewed, and explicit approval is given. Never apply to Production.
