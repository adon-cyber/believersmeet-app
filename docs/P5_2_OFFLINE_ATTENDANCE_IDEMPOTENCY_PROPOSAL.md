# P5.2 Offline attendance idempotency proposal

Design-only. No Staging or Production changes are authorized.

Scope: first-time manager manual attendance mark only, for an eligible member in an open session. Existing attendance RPCs are not safe for delayed replay: the mark RPC upserts without a delayed-replay session window; visitor totals are absolute writes; session lifecycle is mutable; QR self-check-in uses a short-lived bearer secret.

Proposed dedicated RPC: attendance_sync_first_mark(operation_id, session_id, expected_church_id, profile_id, status, client_created_at). Actor identity must be derived from auth.uid() and trusted server-side profile mapping, never from a client actor ID.

Create a private operation receipt keyed by operation UUID and bound to actor, church, session, versioned operation type, canonical payload, terminal result and server timestamps. Enable RLS, create no browser policies, revoke direct anon/authenticated access, and allow writes only through the narrow RPC.

Atomic flow: claim/lock receipt; exact same actor/scope/type/payload returns stored result; mismatch conflicts. For a new operation, lock session, verify church, revalidate actor permission and target eligibility, require open session and server-time window/grace, reject stale/future-skewed client timestamps, and allow first-time marks only. Existing attendance row conflicts, never overwrites. Attendance row, audit event and completed receipt commit atomically. Concurrent retries serialize; lost-response retry reuses the same UUID.

Queue only operation UUID/type/version, session/church/profile UUIDs, status, client timestamp and retry state. Never store names, contact details, roster snapshots, QR secrets, auth tokens, service-role credentials or financial data. Do not replay under another user. Show saved-on-device-not-synced until server confirmation.

Tests: first delivery; exact replay; altered payload; concurrent duplicate; lost response; actor permission/status change; target eligibility change; closed/expired session; timestamp skew; existing attendance; cross-church tampering; transaction rollback; direct table access denial.

Excluded: QR/self-check-in, corrections, visitor totals, session lifecycle, schedules, giving/payments, journals/budgets.

Release gates: re-inspect Staging definitions/grants/history; check object collisions; keep executable migration out of active migrations until reviewed; test in disposable PostgreSQL including concurrency/rollback; present exact diff for approval; apply to Staging only after explicit approval. Never Production. No client queue until server authorization and idempotency tests pass.

Current state: Staging inspection was read-only. No migration, table, RPC, queue or authenticated-data cache has been implemented.