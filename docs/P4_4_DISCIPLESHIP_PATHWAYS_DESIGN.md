# P4.4 — Discipleship Pathways and Learning Progression

**Status:** Implementation candidate; draft PR only.  
**Parent:** P4.3-C Certificates, Verification and Revocation.  
**Release rule:** No Staging/Production migration, deployment, merge or stable-alias change is authorized by this tranche.

## Product purpose

A pathway is an organization-authored, branch-published sequence of existing Academy courses. It gives a learner a guided progression through related learning rather than replacing the course system. A pathway milestone points to one exact immutable course version and the exact publication of that course in the selected branch.

## Authoring and versioning

- Organization Owners and Administrators assemble pathways from 2–20 active course versions.
- Each pathway version is an immutable ordered snapshot with a title, summary and milestone titles.
- Creating a revision appends a new version. Earlier pathway versions and their milestones remain unchanged.
- A step cannot repeat a course version within the same pathway version.
- The authoring workflow does not copy lesson content, assessments, course enrolments or course certificates.

## Branch publication

- An active Branch Admin or Discipleship Coordinator publishes a pathway version to one exact approved branch.
- Publication is allowed only after every exact course version in the pathway is published and active in that branch.
- The branch publication snapshots the exact course-publication IDs. It cannot silently resolve to a newer course version.
- Publishing a newer pathway version archives the previous active publication for that pathway/branch; existing learner enrolments and history retain their original version.

## Learner progression

- A learner chooses whether to enrol in a published pathway.
- The pathway uses existing P4.1 course enrolments as its progress source; it does not create a second course enrolment for a course already completed or in progress.
- Milestones unlock in order. Every preceding milestone must be complete before the learner can start the next one.
- A course milestone is complete when its exact branch course enrolment is complete. Where that exact course version has a P4.3-B assessment, the learner's latest submitted attempt must also be passed.
- Course lessons, assessment attempts and detailed answers remain in their existing owner-only surfaces. Pathway views expose only the learner's own progress counts and milestone status.
- Existing enrolled learners can continue from an archived pathway publication. New enrolment is closed after archival.

## Pathway achievement

When every required milestone is satisfied, the pathway enrolment is marked complete and one immutable pathway-achievement snapshot is created. It records the exact learner, branch, pathway/version title and version number, and completion time.

This is a pathway-level achievement record, not a second course certificate. P4.3-C course certificate eligibility, issuance, verification and revocation remain unchanged.

## Privacy and governance

- Pathway definitions are organization scoped; publications and learner enrolments are branch scoped.
- Only organization Owners/Administrators can author pathway versions.
- Only the exact branch's active Branch Admin/Discipleship Coordinator can publish.
- Learners can read and progress only their own pathway enrolments and course progress.
- Private tables use RLS and grant no browser-role table access. RPCs use the caller's authenticated identity, SECURITY DEFINER and an empty search path.
- No facilitator, cohort leader or mentor gains pathway or course visibility by virtue of a group assignment or mentorship role.

## Acceptance gates

1. Full M2 → P3 → P4.0 → P4.1 → P4.2-A/B → P4.3-A/B/C → P4.4 PostgreSQL 17 replay passes.
2. Pathway authoring is restricted to organization Owners/Administrators and stores 2–20 unique exact course-version milestones.
3. Branch publication is restricted to the exact branch manager and requires every exact course version to be currently published in that branch.
4. Each branch publication snapshots its course-publication IDs and milestone order.
5. Learner enrolment is self-service and idempotent.
6. Learners cannot start a later milestone before all earlier milestones are completed.
7. Required assessments are checked using only the latest submitted attempt; scores and answers are not exposed in pathway progress.
8. Course completion and assessment submission automatically refresh pathway progression.
9. Completion creates exactly one immutable pathway achievement without issuing another course certificate.
10. RLS, table grants, function grants, immutable snapshots, events and exact-scope foreign keys pass.
11. Learner/admin UI safely renders only permission-checked RPC results and follows the selected active branch.

## Not in scope

- Public pathway directory or public achievement verification.
- Pathway PDF certificates or re-issuing course certificates.
- Optional branches, electives, alternative routes or graph dependencies. P4.4 uses a linear required sequence; a later tranche can add controlled branching after separate design.
- Mentor, facilitator, attendance or cohort conditions for milestone completion.
- AI-generated pathways or spiritual maturity/faith scoring.
- Minors/youth pathway eligibility; safeguarding rules require separate design.

## Release controls

This candidate is isolated in its own draft PR stacked on P4.3-C. No P4.4 migration is applied to Staging or Production. No deployment, stable alias, hosted configuration or secret is changed by this work.
