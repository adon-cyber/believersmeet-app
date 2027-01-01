# P4.2-B — Facilitators, Learning Cohorts and Small Groups Integration

**Status:** Architecture and acceptance design; implementation intentionally gated on canonical Small Groups schema inspection.  
**Parent:** P4.2-A Church Curriculum Administration, branch `work/p4-2-discipleship-curriculum-administration-20270101`.  
**Release boundary:** Draft-only. No Staging or Production migration, deployment, alias change, or hosted configuration change is authorized.

## 1. Outcome

Allow a church to organize voluntary, facilitated learning cohorts around an already-published Academy course. A cohort may optionally reference an existing Small Group. BelieversMeet must not create a second group, duplicate group roster, or bypass the existing group membership lifecycle.

## 2. Non-negotiable integration rule

The existing Small Groups system remains authoritative for group identity, group leadership, branch association, and group membership. Academy cohort records may reference an existing group using its canonical identifier, but must not copy group members into an Academy-owned membership table.

Before implementation, inspect and document the exact current schema and server authorization paths for:
- group identity and branch ownership;
- active/approved group membership and its status transitions;
- group leader/administrator assignments;
- current member eligibility and branch membership;
- group archival/deletion behavior;
- attendance session identity and access, if an attendance link is included.

Do not infer table names, status values, role semantics, or authorization from UI labels. If the existing schema does not expose a safe server-side membership predicate, add or reuse a narrow server-side helper only after inspecting the canonical source.

## 3. Proposed domain model

### Learning cohort
A branch-owned cohort references:
- one active branch publication (and therefore one immutable course version);
- optionally one existing Small Group in the same organization and branch;
- cohort title, description, start/end dates, capacity (optional), and lifecycle state;
- creator and timestamps.

A cohort must not outlive an archived course publication for new participation. Existing enrolled learners retain their P4.1 course version and progress. Cohort closure must not delete enrolments or lesson progress.

### Facilitator assignment
A facilitator assignment is a separate, auditable record scoped to one cohort. It is not a new global role and does not imply access to other cohorts or branches.

A facilitator must:
- be an active, unblocked account;
- have current explicit membership in the cohort's exact organization and branch;
- be explicitly assigned by an authorized Branch Admin or Discipleship Coordinator;
- retain access only while the cohort, branch, membership, and assignment remain active.

A Small Group leader is not automatically an Academy facilitator. Group leadership may be an eligibility signal only if the canonical group role model supports it and the authorized Academy manager explicitly assigns the person.

### Voluntary participation
A member joins or leaves a cohort through their own authenticated action. The server checks:
- active member account and entitlement under current M2 rules;
- exact organization and branch membership;
- active published course version;
- if linked to a Small Group, current approved membership in that exact group.

The cohort association must not silently enrol someone in a course. Course enrolment remains the P4.1 learner-controlled action. Cohort participation and course enrolment must be linked consistently, but each lifecycle remains explicit.

If a linked group member is removed or the group is archived, group-linked cohort participation must be suspended or access-revoked immediately by server-side revalidation. Do not delete learning history. The learner may continue an existing P4.1 enrolment according to its own lifecycle, but cannot use the group-linked cohort as though group membership still existed.

## 4. Privacy and facilitator read model

- Learners can see their own cohort participation and their own course progress.
- Facilitators can see only cohorts to which they are currently assigned.
- Facilitator default view is cohort logistics and aggregate learning status.
- Facilitators do not receive private reflections, pastoral-care information, assessments beyond the minimum course facilitation requirement, or unrestricted individual lesson histories.
- Group leaders do not gain learner-progress access merely because a cohort references their Small Group.
- Branch Academy managers receive aggregate cohort counts and operational states, not learner-level progress.
- No cross-branch cohort roster, learner comparison, maturity score, ranking, or leaderboards.

If an individual-level facilitator view is later justified, it requires a separate, explicit learner-consent design and must be revocable. It is not part of this tranche.

## 5. Attendance integration

Attendance integration is optional and must reuse the existing attendance session and authorization model. Do not copy attendance marks into Academy progress, and do not treat attendance as course completion. If canonical attendance permissions cannot be safely reused, defer attendance linking rather than build a parallel attendance path.

## 6. Proposed RPC boundaries

Names are provisional until existing naming conventions and helpers are inspected:
- create/update/close a cohort as an exact-branch Academy manager;
- assign/revoke a facilitator for one cohort;
- list cohorts available to the current eligible member;
- join/leave one's own cohort;
- list assigned cohorts for the current facilitator;
- return aggregate-only cohort progress to authorized facilitators and branch managers.

All public RPCs must use `auth.uid()`, `SECURITY DEFINER`, an empty search path, strict argument validation, explicit `REVOKE` from `PUBLIC` and `anon`, and authenticated-only grants. Every call rechecks current account, organization, branch, course publication, cohort, assignment, and (when linked) canonical Small Group membership state. No caller-supplied learner identity is trusted.

## 7. Acceptance gates

PostgreSQL 17 runtime tests must prove:
1. A cohort can reference only a Small Group in the same exact organization and branch.
2. A cross-branch or cross-organization group reference is rejected.
3. Group members are not copied into a second Academy roster table.
4. A member can voluntarily join and leave a cohort; retries are safe and history is preserved.
5. A non-member cannot join a group-linked cohort.
6. Removing a member from the linked group revokes cohort access immediately, without deleting course enrolment or progress.
7. A facilitator sees only assigned cohorts and cannot access another cohort or branch.
8. Group leadership alone does not grant facilitator or learner-progress access.
9. Facilitator revocation, branch departure, account block/deactivation, group archival, and branch suspension fail closed.
10. Branch managers and facilitators receive aggregate-only progress output; no learner IDs or private lesson history leak.
11. Attendance links, if included, reuse existing authorized sessions and never mutate course progress.
12. Private table access, RPC grants, audit append-only behavior, migration replay, and existing Small Groups/Attendance regressions pass.

## 8. Implementation gate

Do not write the cohort migration until the canonical Small Groups schema and its current authorization functions have been inspected on the exact P4.2 branch dependency. Record the verified table/column names, membership status values, leader model, branch FK path, and relevant RPC signatures in the implementation PR. If the schema cannot be verified from source, stop and request the required source context rather than inventing it.
