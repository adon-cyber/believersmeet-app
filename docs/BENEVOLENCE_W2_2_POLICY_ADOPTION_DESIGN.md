# Benevolence W2.2 — Church Retention Policy Adoption and Scheduler Governance

**Date:** 18 December 2026 (Africa/Kampala)  
**Status:** Design proposal only. No church retention period is selected, no seeded duration or default exists, no policy-authoring UI or RPC is deployed, no production scheduler is installed, and no church intake is enabled.  
**Dependency:** PR #65, branch work/benevolence-retention-runtime-20261218, accepted source head 66e2d52d0a5b71c09e1b9c54cca4ab7526bb121c.

## 1. Purpose

W2.1 provides the private per-class retention engine and trusted service-only purge RPC. It intentionally does not let a Church Admin, member or other client self-attest that a schedule is legally approved or that a purge scheduler is running.

W2.2 defines how a church/controller can prepare and approve its own policy, and how a separate platform operator attests the scheduler in the target environment. It must not make the platform the author of a church's retention periods.

## 2. Existing technical contract

The accepted W2.1 candidate currently has:
- private.benevolence_retention_policies for approved immutable church/version/class periods. Each row has a positive retention_days value, approved_at and an approver reference.
- private.benevolence_case_retention_snapshots for immutable case/class snapshots.
- private.benevolence_retention_scheduler_state with is_configured = false by default and a successful-run heartbeat.
- Service-role-only scheduler attestation and purge RPCs.
- W2 member intake/access functions which require a complete approved policy, a configured scheduler and a fresh successful heartbeat, while the church intake switch still defaults to false.

The current policy table is an approved-policy catalogue, not a draft form: approved_at is required. W2.2 should not insert incomplete draft rows into it or relax its approved-record contract merely to hold form edits.

## 3. Proposed separation of duties

This capability model is a proposal pending product-owner approval; it introduces no profiles.role values.

| Capability | Intended responsibility | Explicit boundary |
|---|---|---|
| Church Admin — appointments | Appoints and revokes the church-scoped policy preparer and controller approver after the church confirms their authority | Appointment management alone does not approve a schedule and never grants case-narrative access |
| Retention Policy Preparer | Creates and edits an unpublished draft version and enters each class's controller-selected period | Cannot approve or activate their own version |
| Church Controller Approver | Reviews all seven classes, legal-review evidence, notice/purpose alignment and dependency order; approves or rejects the submitted version | Must be a different active church person from the preparer; approval is not legal advice from BelieversMeet |
| Local legal reviewer | Performs qualified review under the applicable jurisdiction and the church/controller's arrangements | Need not be a BelieversMeet application role; the church supplies an auditable review reference and review date |
| Platform Retention Operator | Installs and verifies the environment-specific trusted scheduler, then attests its configuration through the service-only operation | Cannot choose church retention durations, approve church policy or view case narratives |
| Purge worker | Executes bounded, due, class-scoped retention work under the service role | Cannot decide policy, change a schedule, release a legal hold or close a case |

A Church Admin is not automatically the church's data controller or legal reviewer. The church must confirm the actual authority of each appointee. Whether only Church Admins can appoint these capabilities, or whether a separate church governance approver is also required, remains a product-owner decision.

## 4. Versioned policy authoring model

### 4.1 Draft version envelope

A future private table such as benevolence_retention_policy_versions should hold:
- church id and unique policy-version identifier;
- state (draft, submitted, approved, active, superseded or withdrawn);
- preparer profile and creation/submission timestamps;
- the exact approved notice code/version and purpose code the policy is intended to support;
- controller approver profile and approval timestamp;
- local legal-review reference and review timestamp;
- activation/effective timestamp and superseded timestamp; and
- a bounded reason/change reference.

No narrative from a welfare case belongs in a policy or policy audit record.

### 4.2 Draft class rows

A separate private draft-class table should hold exactly the seven W2.1 classes:
- case_narrative;
- assessment;
- consent_evidence;
- identity_link;
- assignment_history;
- case_lifecycle_audit; and
- case_index.

Each class has a nullable retention_days while the draft is incomplete. The preparer enters a positive whole-day value selected by the responsible church/controller after review. The UI must show an empty field, not a suggested value, sample, seed or prefilled duration. The platform must not convert a generic year/month label into a number without an explicit, reviewed rule.

The fixed lifecycle start event remains formal case closure. Drafts cannot select an earlier clock start such as submission or inactivity.

### 4.3 Publish/approval transition

On submission, the system freezes the draft for review. The controller approval RPC must recheck:
1. The actor has a current church-scoped retention_policy_approver capability and is not the preparer.
2. All seven class rows exist exactly once and each has a positive whole-day value.
3. The local legal-review reference and reviewed date are present.
4. The policy's notice version and purpose code match the church's currently approved Benevolence notice/configuration.
5. The class dependency constraints enforced by the W2.1 readiness function remain valid.
6. The target church is approved and the actor's church/profile appointment is still active and unblocked.
7. The submitted version has not been withdrawn, superseded or changed since it was reviewed.

Approval should atomically publish the seven approved rows into benevolence_retention_policies, recording the distinct controller approver and approval timestamp on every class row. The policy-version envelope is then marked approved. Activation/effective date is a separate state transition so a church can review a future version without changing the current version prematurely.

The system must never let the preparer approve their own policy or edit an approved/active version in place.

### 4.4 Change and supersession

A schedule change always creates a new version. Activation of the new version affects only cases submitted after that version becomes active. Existing benevolence_case_retention_snapshots remain unchanged.

Superseding or withdrawing an active version prevents new submissions from using that version. It does not shorten, extend or silently rewrite existing case snapshots. A one-off correction to an existing case snapshot requires a separately reviewed, reasoned and audited migration; it is not part of normal policy editing.

## 5. Scheduler installation and attestation

Scheduler deployment is not a church policy action.

The implementation should keep the W2.1 scheduler state false until a trusted operator has verified the exact environment's:
- project/environment identity;
- scheduler mechanism and job identifier;
- job owner and execution credential;
- secret reference (never store the secret itself in the database);
- configured schedule and endpoint/RPC;
- successful worker execution and committed heartbeat; and
- alerting/operations owner for missed or failed runs.

The actual scheduler technology and schedule are selected only after checking the target project's installed capabilities and operational constraints. No migration should silently install or schedule pg_cron.

The service-only attestation RPC is called after deployment verification. A successful heartbeat is written only by a successful worker transaction. A missed/failed heartbeat closes new intake; a church user cannot fix this by editing a timestamp or calling an authenticated RPC.

## 6. UI and user-facing behavior

The future policy workspace should:
- be visible only to currently appointed preparers and controller approvers in that church;
- show the seven named record classes and explain the source data and lifecycle effect of each;
- start every draft class field blank and visibly identify the unit as whole days;
- show the dependency-order validation in plain language;
- show the notice version, purpose, legal-review reference and responsible approver;
- distinguish Draft, Submitted for Review, Approved, Active, Superseded and Withdrawn;
- show who created, submitted, approved, activated, superseded or withdrew a version;
- clearly say that a schedule is not active until a controller's independent approval and the platform scheduler readiness gate both pass; and
- never expose case narratives, assessor recommendations, beneficiary lists or welfare attachments.

A preparer should not see the Approve action for their own draft. A controller approver should see only the policy information required for that decision, not case records.

## 7. Intake readiness

The church's intake switch remains false by default. A future activation operation must recheck the whole contract atomically:
- current approved/active church-controller policy version;
- all seven immutable approved class durations;
- controller approval and legal-review evidence;
- current notice version and purpose;
- trusted scheduler configuration and fresh successful heartbeat;
- approved church status and active/unblocked member rules; and
- the member submission RPC's ability to snapshot all seven classes.

No UI should offer Enable Intake while a single prerequisite is missing. Scheduler health and church policy approval are separate readiness dimensions and must be displayed separately.

## 8. Required acceptance tests before implementation can be proposed

- A draft starts with all seven duration fields absent; no platform-supplied period is present.
- Incomplete policy cannot be submitted or approved.
- Exactly seven class rows are required; duplicate, unknown or missing classes fail closed.
- A preparer cannot approve their own draft.
- An inactive, blocked or cross-church preparer/approver is denied.
- Approval without legal-review reference/date or approved notice/purpose is denied.
- A valid approval publishes seven immutable approved rows atomically.
- Failed publication rolls back the parent transition and all seven rows.
- Approved/active versions cannot be edited; changes require a new version.
- A new active version affects future cases only; existing case snapshots are unchanged.
- Withdrawal/supersession blocks future intake without rewriting existing snapshots.
- Church users cannot set scheduler state or heartbeat.
- Only the platform service operator may attest scheduler configuration after environment verification.
- A successful worker run updates the heartbeat; a failed transaction does not.
- A stale scheduler blocks new member submission.
- Preparer/approver panels expose policy metadata only and no case narrative.
- Every appointment, submission, approval, activation, supersession and withdrawal is audited without copying welfare case text.

## 9. Decisions required before W2.2 code

1. Confirm the proposed distinct Policy Preparer and Controller Approver capabilities and whether a Church Admin may appoint them.
2. Confirm the evidence the controller must record for local legal review (reference, reviewer organisation, review date and/or document reference). No legal document upload is assumed.
3. Confirm whether the controller may approve a future-effective version and whether activation requires an additional independent approver.
4. Confirm who at platform level owns scheduler installation, monitoring and incident response.

Until those decisions and qualified local legal review are complete, W2.2 remains design-only. The existing W2.1 migration candidate remains unapplied to shared Staging and Production. No real durations, scheduler or live intake are enabled.
