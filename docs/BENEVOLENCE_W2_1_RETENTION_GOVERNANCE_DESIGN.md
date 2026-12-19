# Benevolence W2.1 — Retention Governance and Trusted Purge Design

**Date:** 18 December 2026 (Africa/Kampala)  
**Status:** Design proposal only. No retention periods are selected, no retention worker is installed, no church intake is enabled, and no shared Staging or Production change is authorized.  
**Dependency:** PR #63, branch work/benevolence-w2-release-line-20261218, latest accepted source head c7d5db1c2a0d1f6e18f23f60bf36cd76151fd06d.

## 1. Why this tranche is required

The W1/W2 migration candidate has a church settings row with a retention policy version, approval timestamp and a retention-worker heartbeat field. The W2 intake RPC fails closed unless that configuration is complete and the heartbeat is recent.

That is only a gate. The W1/W2 candidate does **not** yet provide:
- a versioned, per-church policy for each record class;
- immutable per-case snapshots of the approved record-class schedule;
- an authoritative event that starts each retention clock;
- a trusted, bounded purge worker and scheduler attestation;
- tested class-by-class deletion/anonymisation and legal-hold behavior; or
- a trustworthy way for an authorised controller to adopt and approve the policy.

The heartbeat placeholder must not be treated as proof that a real purge worker exists. No Church Admin, Assessor, Coordinator or ordinary client may self-attest to scheduler health.

## 2. Design objectives and exclusions

The follow-on implementation must:
1. Make retention independently configurable by each church/controller and separately by record class.
2. Store no universal period, seed duration, or default retention value.
3. Snapshot the approved policy version and each class's period when the case is submitted. Later policy changes must not silently rewrite existing case snapshots.
4. Start expiry only after an authoritative case-closure event, not merely because a case was submitted or has been inactive.
5. Keep open, pending and unresolved cases out of the purge path.
6. Support class-scoped legal holds, reasoned and audited, without automatically freezing unrelated record classes.
7. Run purge work only from a trusted scheduled service path, using bounded batches, idempotent row locking and a fresh heartbeat.
8. Keep public/anon/authenticated/service_role direct table access denied; the service role may execute only the explicitly granted retention RPCs.
9. Fail closed for new intake when any church policy, notice, legal/controller approval or scheduler readiness condition is missing or stale.

This tranche does **not** approve any real retention period, provide legal advice, create an intake activation screen, turn on live intake, close cases, approve assistance, reserve money, pay beneficiaries, write Accounting journals, add file attachments or expose welfare material to BelieversMeet AI.

## 3. Record-class catalogue

The implementation should begin with explicit, separately versioned classes. This catalogue is a proposed schema contract, not a statement that any period has been legally approved.

| Class code | Source records | Intended lifecycle action |
|---|---|---|
| case_narrative | benevolence_case_private_details, benevolence_information_requests, benevolence_information_responses | Delete private explanations and linked information-exchange records after the approved class period. Delete responses before their parent request. |
| assessment | benevolence_assessments | Delete structured identity/need/urgency/recommendation fields after the separately approved assessment period. |
| consent_evidence | benevolence_consent_snapshots | Retain only for its separately approved evidential period; then purge through the trusted retention path. |
| identity_link | Requester, assessor, responder, assigner, assignee, event actor and consent-acceptor profile references in case-related rows | At the approved point, set profile references to NULL while retaining only the other classes that remain lawfully necessary. This is distinct from deleting the class record itself. |
| assignment_history | benevolence_assignments | Retain the minimum assignment lifecycle fields for its own period; remove staff identity references under identity_link rules. Do not delete an assignment while assessments or information requests still reference it. |
| case_lifecycle_audit | benevolence_case_events | Retain metadata-only event evidence for its approved period, then purge using an explicit worker-only exception to the append-only trigger. No narrative may be written into event fields. |
| case_index | benevolence_cases | Retain only the minimum church/category/status/time envelope, then delete it after every dependent class is expired and purged and no legal hold remains. |
| retention_audit | New operational records proving that a class was processed, the policy version used, outcome/count and completion time | Keep a minimal, non-narrative proof record under its own separately approved operational retention schedule. Do not retain beneficiary text or financial details here. |
| appointment_audit | benevolence_staff_appointment_events and appointment lifecycle metadata | Govern separately from the per-case schedule. These records evidence who was authorised to coordinate or assess and must not be deleted as a side effect of purging an individual case. |

### Dependency ordering

The existing schema has restrictive foreign keys between cases, assignments, assessments, information requests/responses, consent snapshots and lifecycle events. The migration must preserve those integrity constraints.

Before a parent class can be physically deleted, its dependent classes must have completed their own approved expiry. In particular:
- information responses are deleted before information requests;
- information requests and assessments are removed before their referenced assignment rows;
- consent, private details, assignments and lifecycle events are removed before the case index;
- the case index is deleted only after every required case class is purged and every relevant hold is released.

Policy validation must reject an impossible expiry order rather than silently delete an unexpired dependent class. The exact ordering constraints must be encoded and tested before the policy can be adopted.

## 4. Versioned policy and per-case snapshots

The proposed data model uses private, church-scoped records.

### 4.1 Church policy versions

A policy version contains one row for every required class:
- church id;
- policy version identifier;
- record-class code;
- positive retention period supplied by the responsible controller;
- lifecycle start event (formal case closure);
- controller approval actor and timestamp;
- local legal review reference/attestation and timestamp;
- policy effective timestamp and superseded timestamp; and
- reason/change reference.

There is no seeded or default duration. Missing class configuration makes the policy incomplete and prevents intake. A policy version becomes active only when the complete class set is present, the church/controller has approved it, the corresponding notice version is approved, and dependency ordering is valid.

### 4.2 Immutable case snapshots

When the member submits a case, the database snapshots:
- the active policy version;
- one retention period for every required record class;
- the approved notice code/version/text and purpose already captured by W2; and
- a NULL retention start/expiry timestamp while the case remains open.

A later policy version does not retroactively change an existing case. Any lawful migration of existing snapshots must be a separate, explicit, audited process and must not silently shorten a person's protection.

### 4.3 Retention clock start

The clock starts only when a separate authorised case workflow records a terminal state and a trustworthy closed_at timestamp. W2 presently has no independent welfare-decision or case-closure workflow, so this design does not pretend that a submitted non-binding assessment closes a case.

No worker may infer closure from updated_at, inactivity, a stale assignment, an old submission date or a missing profile.

## 5. Legal holds and exceptions

Holds are record-class scoped:
- a hold identifies the church, case, class, actor, reason code and timestamp;
- release requires an authorised actor, a reason and its own audit event;
- active holds block the affected class only, except where a dependent class must remain to preserve referential integrity;
- a case index cannot be deleted while any class is held or any dependency remains; and
- no informal or unlogged hold flag may be used to retain case narrative indefinitely.

A legal hold is not a general permission for Finance, a Church Admin or a platform Super Admin to read the case narrative.

## 6. Trusted scheduler and purge worker

The follow-on migration should add a private singleton scheduler-state record with:
- configured/attested state, default false;
- job identifier/name and configured schedule metadata;
- last successful completed run timestamp;
- last result counts and a bounded error code; and
- explicit service-only ownership and privileges.

The public readiness helper returns true only when the scheduler is attested and the last successful completion is fresh. Preserve the W2 fail-closed heartbeat window unless a separately approved operational policy changes it. A missed or failed run blocks new intake; it does not grant the Church Admin permission to repair or self-attest the scheduler.

The worker contract:
1. Execute only through a service-role-granted SECURITY DEFINER RPC with an empty search_path.
2. Process a bounded number of due class snapshots in one transaction.
3. Lock candidate rows using FOR UPDATE SKIP LOCKED so overlapping runs cannot process the same snapshot twice.
4. Recheck terminal status, due timestamp, class policy snapshot, all holds and dependency ordering immediately before mutation.
5. Perform only the action permitted for the selected class (delete, anonymise or final case-index removal).
6. Insert minimal retention-audit evidence without narrative or unnecessary personal identifiers.
7. Mark the snapshot processed only after the class action and audit record succeed.
8. Update the successful heartbeat only after the full worker transaction completes. An exception must not refresh the heartbeat.
9. Be idempotent: rerunning a successful or partially recovered batch must not duplicate purge effects or falsely mark a failed row complete.

A scheduled job may be installed only after the exact environment's scheduler capability, role, job ownership, schedule and successful heartbeat are verified. No schedule is selected by this design document.

### Immutable evidence controls

W1 consent snapshots and case events are append-only except for narrowly permitted identity anonymisation. A later worker must introduce a purge-only exception guarded by an internal transaction-local marker and the trusted function owner. Setting an application GUC alone must never grant a client the ability to delete evidence: direct table privileges remain revoked and only the trusted worker RPC may execute the destructive statement. PostgreSQL 17 runtime tests must prove authenticated, anon and direct service_role table operations cannot invoke this bypass.

## 7. Intake readiness

A church may only return intake_enabled = true when all of the following are simultaneously true:
- approved church and active/unblocked member eligibility checks pass;
- the church has adopted the current feature and controller policy;
- local legal review and controller approval are recorded by the trusted workflow;
- the member notice, version and purpose are present and approved;
- all required per-class retention policy rows are approved and dependency-compatible;
- the retention scheduler is configured by the trusted operator;
- a successful purge heartbeat is within the freshness window; and
- the current case submission can snapshot the complete policy atomically.

On loss of scheduler readiness, new submissions fail closed immediately. Existing assigned workers may retain only their current authorised case access while the case remains active; a scheduler failure does not create a broader access grant or automatically purge an open case.

## 8. Required tests before a migration is proposed

The PostgreSQL 17 disposable runtime must cover:
- a missing class period blocks policy activation and member intake;
- no row has a seeded duration and policy updates create a new version;
- each case snapshots all class periods and its policy version;
- later policy edits do not mutate existing case snapshots;
- an unresolved/open case is never eligible for purge, regardless of age;
- no purge starts until the authoritative closure timestamp is set;
- per-class expiry purges only its own permitted data;
- legal holds block the selected class and are audited on release;
- dependent rows are not deleted early to satisfy a parent class;
- case-index removal waits for all required classes and dependencies;
- consent/event append-only triggers allow only the tested trusted worker path;
- authenticated, anon and service_role cannot read/write private tables directly or call admin/purge configuration functions;
- only service_role can configure scheduler attestation and execute the purge worker;
- stale, disabled and failed schedulers block intake;
- successful heartbeat is written only after a completed transaction;
- concurrent worker calls do not duplicate work; and
- all fixtures, migration application and purge actions roll back in the disposable database.

Static tests must also reject literal default retention periods, accidental shared-table access, unaudited trigger bypasses, public RPC grants and any AI or Finance narrative projection.

## 9. Release boundary

This is design only. It adds no migration, no schema, no worker, no cron job, no retention duration, no church settings RPC and no live intake permission. It does not modify Pastoral Care, visitor retention or Accounting.

The next implementation PR may add a migration candidate and disposable runtime fixture only after this class model and controller/legal approval flow are reviewed. The candidate must remain unapplied to shared Staging until separate approval, backup/restore preparation and exact-head Preview/browser acceptance. Production remains untouched.
