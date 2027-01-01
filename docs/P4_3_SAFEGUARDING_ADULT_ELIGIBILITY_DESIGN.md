# P4.3 Safeguarding — Adult Eligibility Gate

## Status and scope

This document defines the safeguarding boundary for the first P4.3 release of Discipleship Academy.

The initial P4.3 release is adult-only. Mentorship, course knowledge assessments and new course certificate issuance require a current adult-eligibility verification record for the exact organization and branch in which the learner participates. An unverified or revoked member is denied even when their general church membership remains active.

Youth/minor mentorship, assessments and certificates are out of scope for this release. They must not be enabled through configuration or role assignment. A future youth experience requires a separately reviewed safeguarding model, guardian-consent lifecycle, age-appropriate permissions, escalation/reporting processes and privacy/retention requirements before implementation.

## Verification model

A member requests verification separately for each approved branch where they want to use P4.3 features.

Two different people with active `branch_admin` assignments in that exact branch must independently attest to adult eligibility:
1. The first Branch Admin records the initial attestation.
2. A second, different Branch Admin records the final attestation.
3. The requester cannot approve their own request.
4. A reviewer cannot provide both attestations.
5. Either reviewer may reject the request.
6. An active Branch Admin may revoke a verified record for that branch.

The review screen asks each Branch Admin to confirm that they have independently checked the member using the church's approved in-person or otherwise trusted verification process. The attestations are the application's auditable decision; the underlying external evidence is not uploaded or retained by BelieversMeet.

## Data minimization

BelieversMeet stores only:
- The subject profile reference and exact organization/branch.
- The request/review lifecycle status.
- The identities of the two Branch Admin reviewers.
- Decision timestamps and append-only verification event evidence.

BelieversMeet does not collect or store a date of birth, identity-document number, identity-document image, identity file, or guardian-document data for this adult-only gate. The UI must not invite members to upload identity material or send it through chat or pastoral notes.

Verification data is private to the server-side safeguarding workflow. Browser roles receive only the member's own status or the minimal branch review queue. The review queue does not return the subject's internal user ID.

## Enforcement and revocation

The database is the final enforcement layer. Triggers reject:
- Proposed, accepted or active mentorship assignments unless both participants have current verified-adult status in the exact branch.
- Assessment attempt insert/update unless the learner is verified in the exact branch.
- New or updated issued certificates unless the learner is verified in the exact branch.

P4.3 read RPCs and mentor/learner candidate lists also require current verified-adult status. Hiding a page or link is not treated as authorization.

A verification revocation:
- Immediately removes the branch-specific verified-adult status.
- Closes any proposed, accepted or active mentorship assignments involving the member in that branch.
- Appends a consent-revocation event for active mentorship relationships and an audit event for each closed assignment.
- Blocks new mentorship, assessment and certificate activity until a new request completes both independent reviews.

Re-verification never silently restores an old mentorship or its revoked consent. A new proposal, mentor acceptance and fresh learner consent are required.

Certificates lawfully issued while the member held verified-adult status remain historical records. Adult-verification revocation alone does not retroactively change their public validity. Certificate fraud or correction remains governed by the separately audited certificate-revocation workflow.

## Acceptance requirements

The disposable PostgreSQL 17 replay must prove:
- A member can request verification only for an active exact branch membership.
- One Branch Admin cannot complete both review stages.
- The requester cannot review their own request.
- A second distinct active Branch Admin can complete verification.
- Verified status does not carry to another branch.
- Unverified members are denied mentorship, assessments and new certificate issuance at the database layer.
- Two verified members can establish a valid mentorship only after normal acceptance and consent.
- Assessment, certificate and mentorship read RPCs fail closed when adult verification is absent or revoked.
- Revocation closes active mentorship and appends consent/audit evidence.
- Re-verification does not reinstate old mentorship access or consent.
- Browser roles cannot read private verification tables or mutate verification events.

## Release controls

This is a candidate migration only. It must be applied after the complete M2/P3/P4.0–P4.3-C migration chain has been reconciled against the Staging migration history. It is not authorization to apply migrations, deploy the application, or alter Staging or Production.
