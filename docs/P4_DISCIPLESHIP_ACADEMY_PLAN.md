# P4 — Discipleship Academy: Product and Architecture Plan

**Status:** Proposed foundation; documentation-only planning artifact  
**Roadmap position:** P4, after P3.1 Governance, P3.2 Inter-Branch Collaboration and P3.3 Network Intelligence  
**Planning base:** P3 candidate commit `3718c35a9d47a32a3dd936bb37e5e13145d983f6`  
**Release rule:** This document does not authorize a database migration, Edge Function deployment, Vercel deployment, Staging alias change, or Production change.

## 1. Product outcome

Build a church-owned learning and formation workspace that helps a member move through clear, voluntary discipleship journeys:

- New believer foundations.
- Baptism preparation.
- Bible study and Scripture learning.
- Christian life and spiritual formation courses.
- Ministry preparation and service training.
- Ongoing small-group or cohort learning.
- Mentorship, milestones and completion certificates.

The member experience should make the next step understandable without turning faith into a score, competition or surveillance system. Churches should be able to guide and support people while members retain control of their own learning activity and private reflections.

## 2. Reuse what BelieversMeet already has

P4 should extend the existing platform rather than introduce duplicate identity or community systems.

| Existing capability | P4 integration |
| --- | --- |
| Profiles and explicit organization/branch memberships | Identify eligible learners and enforce branch boundaries. |
| Active branch context | Keep branch-owned learning administration and enrolment in the selected branch. |
| Small Groups and group membership | Optionally associate a learning cohort with an existing group; do not create a second group-membership system. |
| Attendance schedules and sessions | Optionally link facilitated sessions to existing attendance; do not copy attendance records into course progress. |
| Sermons and sermon notes | Link lessons to existing sermon/media records and Scripture references. Do not copy media files or assume reuse rights. |
| Bible reference viewer | Reuse Scripture-reference links; lesson text and translations must respect their source licensing. |
| Governance and branch role lifecycle | Use explicit, branch-scoped delegation and auditable role changes. |

There is no existing Discipleship Academy, course catalogue, course-enrolment or lesson-progress implementation in the inspected P3 candidate tree. Existing sermons, sermon notes, Bible-reference viewing and small groups are integration points, not a completed LMS.

## 3. Tenancy and content ownership

The model must work for both an independent church and a multi-branch organization.

1. Every learning programme and learner record must have an authoritative organization/branch scope. For branch delivery and personal progress, the branch is the security boundary.
2. An organization may maintain reusable curriculum templates for its approved branches. A branch chooses which version to publish and deliver.
3. Shared curriculum does **not** make learner records, mentor relationships, assessment attempts or personal reflections visible across branches.
4. Independent churches continue to operate through their single primary branch. They should not need to understand network administration to run a discipleship pathway.
5. Moving a member's primary-branch pointer must not silently move, expose or revive their explicit learning enrolment or role in another branch. Branch membership and account eligibility must be revalidated by the server.

Proposed content hierarchy:

`Organization curriculum template → Branch-published course version → Branch cohort (optional) → Member enrolment → Lesson progress`

An organization-level template is reusable teaching material. Cohorts, enrolments and learner progress are branch-owned.

## 4. Roles and permissions

Do not infer permission from a hidden button or a legacy profile role. Every write and sensitive read must be authorized server-side against current account eligibility, explicit membership, exact branch scope and current role assignment.

Proposed permission model:

| Actor | Allowed capability |
| --- | --- |
| Organization Owner | Manage organization curriculum templates and approved sharing to mapped branches; no automatic access to individual learner progress. |
| Organization Administrator | Administer curriculum only where explicitly delegated for the relevant branch; no implicit cross-branch learner access. |
| Branch Admin | Configure the branch Academy, delegate approved learning responsibilities and view branch-level operational summaries. |
| Discipleship Coordinator | Manage branch pathways, published course versions, cohorts and learner support within the assigned branch. |
| Facilitator | Manage only assigned cohorts/sessions and the minimum learner progress needed to facilitate them. |
| Mentor | See only the mentees explicitly assigned to them, and only the information each learner has agreed to share. |
| Member / Learner | Browse available branch pathways, enrol where allowed, view and update their own progress, and control optional sharing. |
| Auditor | Read permitted governance evidence; no default access to personal learning content or private reflections. |

P3.1 currently supports a limited branch role catalogue. P4 must introduce any new role code or capability in a separate, reviewed migration with grant, suspend, reactivate and revoke semantics, reason capture, audit evidence and explicit branch scope. Do not broaden the existing `can_manage_church_content` permission to stand in for discipleship permissions.

## 5. Privacy, consent and safeguarding

Learning progress and mentorship can reveal sensitive personal beliefs, struggles and life circumstances. Default to data minimization.

- Learners can see their own enrolment, lesson completion, assessments and earned certificates.
- Course facilitators get only cohort-level information required to administer the course.
- Mentors see assigned learner progress only after an explicit, revocable learner consent. Consent records must capture scope, version, timestamp and revocation.
- Private reflections and prayer/pastoral notes are not part of the facilitator or mentor dashboard. The initial release should not build a free-text spiritual diary or copy pastoral-care records into the Academy.
- Pastoral Care cases, counselling information and benevolence records remain separate systems with their own access and retention policies.
- No maturity score, spiritual ranking, attendance-based faith score, leader leaderboard or automated judgement of a person's faith.
- Do not include children/minors in the first release. A future youth pathway requires a separately reviewed safeguarding, guardian-consent and access-control design.
- Data retention, export, deletion and consent withdrawal must be defined before sensitive mentor or assessment data is enabled.

## 6. Proposed functional model

The initial schema design should evaluate the following private, branch-scoped entities. Names are conceptual until the migration review.

- **Curriculum templates:** organization-owned reusable programme/course definitions and immutable versions.
- **Branch publications:** the approved course version a branch makes available, including local title, schedule and publication status.
- **Pathways:** ordered course recommendations for journeys such as New Believer or Baptism Preparation. A pathway guides; it does not automatically enrol or label a member.
- **Courses, modules and lessons:** ordered learning units, with structured text, approved media references, Scripture references and lesson completion criteria.
- **Cohorts:** optional facilitated groups connected to existing Small Groups by reference, not by duplicating group membership.
- **Enrolments:** one member's participation in a specific branch publication/version, with explicit lifecycle states.
- **Lesson progress:** member-owned completion state and timestamps; idempotent writes and auditable corrections.
- **Assessments:** optional course knowledge checks with transparent answer rules and limited attempts; no psychological or spiritual profiling.
- **Milestones and certificates:** issued only against a defined, immutable course-version completion rule. Certificates must be revocable/correctable with an audit trail.
- **Mentor assignments and consent:** separate assignment, acceptance and consent lifecycle; revoke access immediately when assignment or consent ends.
- **Audit events:** record administrative actions and material state changes without copying lesson text, reflections or unnecessary personal data.

Use private schema tables or another explicitly justified secure pattern. Browser clients must not receive direct table grants for sensitive learner data. Prefer narrow authenticated RPCs that re-check authorization on every call; use safe search paths, explicit execute grants and tests for anonymous/authenticated/service roles.

## 7. Delivery tranches

### P4.0 — Foundation and authorization
- Confirm existing schema relationships and canonical branch membership helpers.
- Design course/template versioning, branch publication and learner enrolment state transitions.
- Add narrowly scoped role/capability definitions and immutable audit events.
- Build PostgreSQL 17 tests for cross-branch isolation, role revocation, blocked/deactivated accounts, consent withdrawal and RPC grants.
- No member-facing release until security tests pass.

### P4.1 — Member learning journey
- Member Academy landing page.
- Browse branch-approved pathways and courses.
- Voluntary enrolment and clear withdrawal.
- Course/module/lesson navigation and own-progress display.
- Link to existing sermons and Scripture references.
- Resume learning across sessions; safe empty, error and offline states.

### P4.2 — Church curriculum and cohort administration
- Draft, review, publish, archive and version courses.
- Branch selection and branch-level course availability.
- Cohort scheduling and facilitator assignment.
- Optional links to existing Small Groups and attendance sessions.
- Aggregate operational reports only; no cross-branch personal learner report by default.

### P4.3 — Mentorship, assessments and certificates
- Opt-in mentor matching and revocable learner consent.
- Assignment-scoped mentor workspace with minimal learner data.
- Course knowledge checks and transparent completion criteria.
- Verifiable certificates and correction/revocation audit trail.
- Safeguarding and retention review before activation.

### Later enhancement — AI-assisted study
Consider AI lesson summaries, discussion questions and study-guide drafts only after the Academy data boundary and content rights are established. AI must use only material the church is entitled to process, avoid private mentor/reflection content by default, cite source lessons/Scripture references, and keep human review before publishing. AI must not score faith, infer spiritual maturity or decide pastoral interventions.

## 8. Acceptance and regression gates

P4 must include both static contract tests and PostgreSQL 17 runtime tests.

1. A member in Branch A cannot read, update, infer or enumerate Branch B enrolments, progress, assessments, mentor assignments or certificates, even when both branches share a curriculum template.
2. An organization owner can manage authorized templates but cannot read individual learner records solely by being an owner.
3. A branch coordinator's authority is limited to the exact active branch and is removed immediately on role suspension/revocation, branch departure, account block or deactivation.
4. A facilitator can access only assigned cohorts and the minimum learner fields necessary for that role.
5. A mentor can access only accepted assignments and consented fields; consent withdrawal or assignment closure immediately removes access.
6. Learners can access only their own progress and can withdraw from an enrolment without deleting the church's immutable administrative audit evidence.
7. Course version changes do not silently change the content or completion rules for existing enrolments.
8. Retried lesson-completion requests are idempotent; concurrent completion updates cannot create duplicate progress records or certificates.
9. RLS, RPC execute grants, function search paths, audit redaction, migration replay and rollback/forward-recovery expectations are tested.
10. Existing groups, attendance, sermons, branch context, pastoral-care permissions and membership workflows regressions remain green.

## 9. Explicitly out of scope for P4 initial release

- Church website builder and custom domains (P5).
- Facilities and resource booking (P6).
- Sermon transcription and media intelligence (P7).
- Benevolence/outreach case management (P8).
- Advanced network AI analytics (P9).
- Marketplace, inventory and merchandise sales.
- Payment-gated courses or paid certificates.
- Cross-branch individual learner ranking or consolidated personal progress.
- Youth/minor enrolment before a dedicated safeguarding design.

## 10. Release and environment controls

This work begins on a separate development branch based on the P3 candidate. The P3 candidate itself remains draft and unmerged. All P4 migrations are source candidates only until their dependency chain is reconciled with the Staging migration ledger and PostgreSQL 17 replay tests pass.

No Staging migration is authorized by this plan. No Production credentials or project may be used. No deployment or alias is changed by this documentation-only tranche.

## 11. Next engineering decision

Before schema implementation, confirm the canonical source and signatures for:
- active branch membership and account eligibility helpers;
- branch role delegation and role lifecycle;
- organization-to-branch mapping and approved branch state;
- existing group/cohort linkage and attendance RPCs;
- course content and media storage permissions.

Then design P4.0 SQL against those exact helpers. Do not create parallel membership checks or guess role semantics.
