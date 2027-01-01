# P4.3 — Mentorship, Assessments and Certificates: Product and Security Design

**Status:** Design-only candidate; no schema or application implementation in this tranche.  
**Roadmap position:** P4.3, after P4.0 security foundation, P4.1 member learning, and P4.2 administration/cohorts.  
**Planning base:** P4.2-B candidate branch `work/p4-2b-cohort-implementation-20270101`.  
**Release rule:** This document does not authorize migrations, deployments, hosted configuration changes, or Production access.

## 1. Product outcome

Add three connected but independently permissioned capabilities to the Discipleship Academy:

1. **Mentorship:** voluntary support between a learner and a named mentor, with explicit mentor acceptance and learner consent before any learning information is shared.
2. **Assessments:** transparent, low-stakes checks of course knowledge against the exact immutable course version. They must not evaluate spiritual maturity, faith, character, worthiness, or pastoral suitability.
3. **Certificates:** verifiable evidence that a learner completed a clearly defined version of a course or pathway, with a controlled correction and revocation lifecycle.

These features must preserve the Academy's existing branch boundaries, immutable course versions, voluntary enrolment, learner-owned progress and Small Groups integration.

## 2. Reuse and dependency rules

P4.3 must extend the existing Academy, not create duplicate identity or learning systems.

- Reuse explicit organization/branch membership and the shared branch context.
- Reuse P4.1 course enrolments and lesson progress.
- Reuse P4.2 curriculum versions, publications, cohorts and explicit facilitator assignments where suitable.
- Reuse P3's audited role lifecycle for any new branch responsibility. Do not assign access by editing a profile role or exposing direct role-table writes.
- Keep Small Groups membership canonical in `public.groups` and `public.group_members`; P4.3 must not create another roster.
- Keep Pastoral Care, counselling, prayer requests, benevolence and private reflections separate. No P4.3 RPC may read those domains by implication.
- Never grant organization owners, administrators, facilitators, group leaders or auditors access to an individual learner's private mentorship or assessment record merely because of their wider church role.

## 3. Mentorship: proposed lifecycle

### 3.1 Separate invitation, acceptance and learner consent

A mentorship relationship must not become active from a single administrator action.

Proposed lifecycle:

`proposed → mentor_accepted → learner_consented → active → ended | revoked | expired`

- An authorized branch Academy manager proposes a mentor and learner pairing for a specific branch.
- The proposed mentor must be an active, unblocked member of that exact branch and must explicitly accept.
- The learner receives a clear explanation of the proposed mentor, the information requested, the purpose, and the consent duration.
- The learner must explicitly consent to a named, versioned set of data scopes before the mentor can read any learning information.
- Declining, expiry, ending the assignment, mentor departure, learner departure, account block/deactivation, or branch suspension must prevent further access.
- The learner can revoke consent at any time without losing their course enrolments, progress or certificates.
- Revocation must take effect immediately at the next read/write authorization check; cached UI state is not authority.

### 3.2 Data minimization and consent scopes

The first implementation should support only a small, explicit scope such as:

- `course_summary`: course titles, publication/version, enrolment state and completion percentage for the consented branch.
- `lesson_progress_summary`: aggregate lesson completion counts for the named learner and consented course(s), not free-text notes or inferred traits.

Do **not** include private reflections, prayer requests, pastoral-care records, counselling, safeguarding cases, financial information, contact details, private group conversations or sensitive assessment answer histories in mentor scope.

Consent must bind to:
- the exact learner, mentor, organization, branch and mentorship assignment;
- a consent document/policy version;
- the exact allowed data scopes;
- granted time and optional expiry;
- a revocation timestamp and reason where supplied.

A scope expansion requires fresh learner consent. A mentor may not delegate or share the data with another person.

### 3.3 Assignment permissions

- An Academy manager can propose and end mentorship assignments only in the exact branch they administer.
- The proposed mentor must have current active membership in that exact branch.
- Mentor access is assignment-scoped; being a Branch Admin, Group Leader, facilitator, pastor or Organization Owner does not itself grant a mentor data view.
- An existing Small Group relationship may inform a manager's choice but does not imply mentor consent or access.
- Mentors see only current, accepted, learner-consented assignments. They cannot browse a branch member directory to search for unassigned mentees.
- Learners can see and revoke every active consent and can view a history of ended assignments.

## 4. Assessments: knowledge checks only

### 4.1 Assessment ownership and immutability

Assessments belong to an immutable course version. Editing the course or its assessment requires a new course version; existing learners keep the original content, scoring rules and attempt history.

Each assessment definition should specify:
- question type and bounded content;
- permitted answer format;
- answer key and scoring rule;
- pass threshold, if one is needed;
- attempt limit and cooldown/retake policy;
- whether questions are randomized from a fixed, versioned pool;
- whether feedback is shown immediately or after submission.

The first release should support a small safe question set (for example single-choice and true/false). Avoid free-text pastoral disclosures, personality tests, emotional profiling, inferred belief scales or open-ended sensitive responses.

### 4.2 What is measured

Assessments measure understanding of the published course material only.

Explicitly prohibited:
- spiritual maturity or faith scores;
- believer rankings, leaderboards or branch comparisons;
- automated judgements of salvation, commitment, holiness or pastoral suitability;
- using attendance as a proxy for faith or assessment completion;
- feeding private answer histories into network-intelligence or AI profiling.

A failed attempt is not a disciplinary event. Learners must receive clear retake rules, accessible feedback and a fair path to continue learning.

### 4.3 Assessment privacy and operations

- Only the learner can view their full answers and attempt feedback by default.
- A facilitator may see aggregate completion counts for an assigned cohort, not named answer histories.
- A branch manager may see course-level aggregates only, with small cohorts suppressed where appropriate.
- Course authors may manage versioned definitions but do not receive private answer sheets merely by owning the curriculum.
- Assessment writes must be idempotent where appropriate, rate-limited, bounded in size and protected from replay/double-submit.
- Correcting scoring logic requires a new assessment/course version and an auditable correction path; never silently overwrite a completed attempt.

## 5. Certificates: issue, verify, correct and revoke

### 5.1 Issue rules

A certificate is evidence of a defined learning achievement, not a rating of a person's faith.

A certificate may be issued only when its immutable rule is satisfied, for example:
- the exact course version was completed;
- all required lessons were marked complete by the learner;
- any required knowledge assessment met its published pass threshold.

Attendance alone is never sufficient. Mentorship participation is not a condition for a certificate. The course version and completion rule must be retained with the certificate record.

Certificates should identify:
- learner display name at issuance;
- issuing church/branch identity;
- course/pathway title and immutable version;
- completion/issue date;
- unique, unguessable verification code;
- issuer and status history.

### 5.2 Public verification privacy

The public verifier must reveal only the minimum fields necessary to confirm authenticity:
- certificate is valid, revoked, or not found;
- learner display name as printed on the certificate;
- course/pathway title;
- issuing church/branch display identity;
- issue date and version label.

It must not expose email, phone, profile ID, branch membership, learning history, assessment attempts, mentor assignment, private notes or other certificates.

- Use a cryptographically random, non-sequential verification token; never expose database IDs or user IDs.
- Prevent enumeration and abuse with rate limits, safe not-found responses and monitoring.
- Allow a learner to request a private replacement/reissue process if a certificate is lost or a displayed name needs correction.
- Public verification must not become a member search endpoint.

### 5.3 Correction and revocation

- Issued certificate rows are immutable. Corrections use a replacement/reissue or a compensating event with an audit trail.
- A certificate can be revoked only by a properly authorized branch official with a required reason.
- Revocation changes the verifier state immediately but does not delete course history or silently change the learner's progress.
- The learner receives a private notice explaining the change and an appropriate review/appeal route defined by church policy.
- The system must retain who issued, corrected, replaced or revoked the certificate and when, without exposing internal reasons publicly.

## 6. Retention, safeguarding and vulnerable learners

- Minors are out of scope for the first P4.3 implementation. Any youth/minor mentorship or assessment flow requires a separate safeguarding and guardian-consent design.
- Avoid collecting or storing private reflection or pastoral notes in the Academy.
- Define data-retention and deletion schedules for rejected/expired mentorship proposals, consent records, assessment answers, certificates and verification events before implementation.
- Keep an auditable consent and access trail without retaining unnecessary sensitive content.
- Provide a learner-facing explanation of mentor visibility, consent revocation, assessment purpose and certificate verification.
- No automated intervention, discipline, risk classification or pastoral escalation may be inferred from course progress or assessment outcomes.

## 7. Proposed schema boundaries

Names are conceptual until source inspection and migration review.

- `discipleship_mentor_assignments`: exact learner/mentor/organization/branch and lifecycle.
- `discipleship_mentor_consents`: immutable consent version, scope list, grant/revoke/expiry events.
- `discipleship_assessment_definitions`: immutable assessment blueprint attached to course version.
- `discipleship_assessment_attempts`: learner-owned versioned attempts, bounded score and state.
- `discipleship_assessment_answers`: private answer payloads with strict self/authorized access.
- `discipleship_certificates`: immutable issued achievement record, versioned completion basis and opaque verification token hash.
- `discipleship_certificate_events`: append-only issue/reissue/correct/revoke evidence.
- `discipleship_privacy_access_events`: optional minimized access evidence for mentorship reads; avoid storing viewed lesson bodies or assessment answers.

Store public verification tokens only as secure hashes where practical. Keep all new data in the private schema or an equivalently protected location. No browser direct table grants.

## 8. RPC and authorization requirements

Every public RPC must:
- derive the acting identity from `auth.uid()`;
- use `SECURITY DEFINER` and an empty search path when appropriate;
- validate current account state, explicit organization/branch membership and the exact branch's approval;
- recheck assignment, consent, publication/version, learner ownership and current role at every call;
- revoke execution from `PUBLIC` and `anon`, granting only the intended authenticated role;
- never trust a caller-supplied learner ID or consent scope as proof of permission;
- preserve immutable definitions, append-only audit history and idempotent lifecycle transitions.

The public certificate verifier is the sole intentionally unauthenticated read surface. It must accept only a non-sequential opaque token and return the minimal public response defined above.

## 9. Acceptance tests before implementation can be considered complete

PostgreSQL 17 tests must prove:

1. Proposed mentorship does not grant access before both mentor acceptance and learner consent.
2. Consent scopes are enforced field-by-field and cannot be broadened by a mentor or manager.
3. Consent revocation, expiry, mentor removal, branch departure, account blocking/deactivation and church suspension immediately remove access.
4. One mentor cannot read another mentor's assignments or unconsented learners.
5. Organization ownership and Small Group leadership do not grant mentorship access.
6. Assessment definitions are immutable and bound to an exact course version.
7. Learners can see only their own attempts and answer details; cohort facilitators/managers receive aggregate-only outputs.
8. Assessment retries are bounded and replay-safe; concurrent submissions cannot create duplicate attempts or certificates.
9. Failed assessments do not change enrolment status, church membership, group membership or pastoral records.
10. Certificates issue only from the defined completion rule and correct immutable version.
11. Verification tokens are unguessable/non-sequential; public lookup reveals only the approved minimal fields.
12. Certificate revocation/correction is audited, immediately reflected in verification, and does not delete learner course history.
13. Private table ACLs, RPC grants, function search paths, retention boundaries and existing P4.0–P4.2 regressions pass.

## 10. Delivery sequence

- **P4.3-A — Consent and mentorship foundation:** assignment lifecycle, mentor acceptance, learner consent, scoped read RPCs, immediate revocation and privacy audit.
- **P4.3-B — Knowledge assessments:** immutable assessment definitions, learner-only attempts, safe scoring, retake rules and aggregate cohort reporting.
- **P4.3-C — Certificates:** rule-based issuance, secure public verification, learner replacement requests and audited correction/revocation.

Keep these as separate implementation reviews and migrations if their schemas or risk boundaries differ. Do not bundle youth/minor features, free-text reflections, AI faith analysis, payment-gated learning or pastoral-care workflows into P4.3.

## 11. Release and environment controls

This is a design-only branch stacked on the validated P4.2-B implementation candidate. Any P4.3 implementation must use its own draft PRs, static tests and PostgreSQL 17 replay against M2 → P3 → P4.0 → P4.1 → P4.2-A → P4.2-B.

No P4.3 migration is authorized for Staging or Production. No deployment, stable alias change, hosted authentication setting, secret, or external integration change is authorized by this design.
