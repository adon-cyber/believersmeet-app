# Benevolence W2.1 — Retention Engine Implementation Candidate

**Date:** 18 December 2026 (Africa/Kampala)  
**Status:** Implemented as a forward-only migration candidate and validated in disposable PostgreSQL 17. Not merged, not applied to shared Staging or Production, no real retention periods selected, no cron/scheduler installed, and no church intake enabled.  
**Dependency chain:** PR #63 (W1/W2 foundation) → PR #64 (W2.1 governance design) → this implementation candidate.

## 1. Files

- Migration candidate: \`supabase/migrations/20261218214000_benevolence_retention_engine.sql\`.
- Runtime: the combined \`tests/benevolence-w2-workflow.runtime.sql\` applies the base W1/W2 migration and the retention engine only inside a disposable PostgreSQL 17 transaction, then rolls back.
- Static security contract: \`tests/benevolence-retention.static.test.cjs\`.
- Full workflow: \`.github/workflows/benevolence-w2-workflow-security.yml\`.

The original seven-class governance model and release gates are in \`docs/BENEVOLENCE_W2_1_RETENTION_GOVERNANCE_DESIGN.md\`.

## 2. What the candidate adds

Five private, FORCE-RLS tables:
1. Per-church, per-version record-class retention policies.
2. Immutable per-case/per-class retention snapshots.
3. Record-class-specific legal holds with actor/reason/release evidence.
4. Singleton trusted scheduler configuration and successful-run heartbeat.
5. Aggregate per-run/per-class retention audit counts without case identifiers or beneficiary information.

The seven per-case classes are case narrative, assessment, consent evidence, identity link, assignment history, case lifecycle audit and case index. Retention evidence and staff-appointment audit remain separate operational evidence and are not deleted by the per-case worker.

The W1/W2 member submission/access RPCs are replaced to require:
- a complete seven-class approved policy version;
- a configured trusted scheduler;
- a fresh successful scheduler heartbeat; and
- atomic per-class snapshots at member submission.

The retention clock starts only when a separately authorised terminal case status is written and a trustworthy \`closed_at\` timestamp is set. W2's non-binding assessment state \`awaiting_decision\` is not treated as closure.

The service-only worker is bounded to a maximum batch of 250, uses \`FOR UPDATE SKIP LOCKED\`, excludes open/unresolved cases, observes class holds, orders child classes before parent classes, and advances its heartbeat only after a successful transaction. The immutable consent/event trigger has a worker-only purge exception guarded by the trusted function owner and transaction-local marker.

## 3. No invented policy duration or automated schedule

The migration contains **no default or seeded retention duration**, and it does not schedule \`pg_cron\` or another job. The seven positive durations in the disposable runtime are synthetic test rows created inside a transaction that is rolled back. They are not proposed church defaults.

There is no church-facing policy adoption screen or policy-configuration RPC in this candidate. The only scheduler attestation RPC and purge worker are executable by \`service_role\`; there is no authenticated or anon grant. The scheduler state starts with \`is_configured = false\`. Therefore a real church cannot satisfy the new W2 intake gate yet, and intake remains closed.

A future scheduler installation, service-operation attestation and controller-facing retention-policy adoption flow are separate gates requiring environment-specific review and approval. This PR does not authorize a production scheduler.

## 4. Exact acceptance coverage

The disposable PostgreSQL 17 runtime covers:
- seven-class policy readiness and atomic case snapshots;
- no retention clock on a submitted/open case;
- a deliberately overdue open case remaining untouched;
- formal closure starting each class clock;
- a class-specific legal hold preventing only its class from purging;
- assignment history remaining until dependent narrative and assessment classes are purged;
- final case-index deletion only after all classes are expired, unheld and processed;
- aggregate case-purge audit with no case identifier;
- W1/W2 private table and RPC boundaries;
- retention tables with no direct anon/authenticated/service_role table privileges; and
- service-role-only scheduler configuration and purge-worker execution.

The test fixture's synthetic duration and expiry manipulations roll back with the complete test transaction. No shared Staging or Production database is used.

## 5. Explicit exclusions and release gates

- No shared Staging or Production migration has been applied.
- No cron job, scheduled worker deployment, scheduler attestation or real policy period has been configured.
- No church policy UI/RPC or live-intake activation is present.
- No welfare decision/approval, funding reservation, payout, Accounting entry, journal or Finance narrative access.
- No attachments/Storage, notifications, Realtime, exports or AI access to Benevolence data.
- No exact-head Vercel Preview or browser acceptance is claimed while Vercel's deployment-rate limit remains active.

Keep this candidate Draft and unapplied until database/security review, qualified local legal/controller review, backup/restore preparation and exact-head Preview/browser acceptance are complete. Production remains untouched.
