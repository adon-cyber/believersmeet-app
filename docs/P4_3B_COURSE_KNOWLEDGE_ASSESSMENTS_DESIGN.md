# P4.3-B — Course Knowledge Assessments: Product and Security Design

**Status:** Design candidate; implementation not yet included in this branch.  
**Parent:** P4.3-A Consent-Gated Mentorship, draft PR #186.  
**Release rule:** This document does not authorize Staging/Production migrations, deployment, or stable alias changes.

## 1. Purpose

Add low-stakes assessments that test understanding of the material in one exact immutable Academy course version. Learners should understand the assessment rules before starting, see their own results, and have a fair, transparent retake path.

An assessment is not a measure of faith, salvation, spiritual maturity, character, commitment, pastoral suitability or personal worth.

## 2. Non-negotiable boundaries

- Definitions belong to one immutable `private.discipleship_course_versions` record, never to a mutable course title or branch label.
- Existing P4.1 enrolments remain the authority for which learner may attempt the assessment.
- A branch publication can be archived while an existing learner finishes the original version, consistent with P4.1.
- Assessment attempts and answer choices are private to the learner. No mentor, facilitator, Group Leader, Branch Admin, Organization Owner or Auditor gets individual answer history by default.
- Branch managers/facilitators may receive only aggregate course/cohort results, with small groups suppressed.
- No free-text disclosures, personality tests, maturity scales, faith ranking, leaderboards or automated pastoral decisions.
- Assessment outcomes never alter membership, group approval, church status, pastoral-care data or course enrolment status by themselves.
- Minors/youth remain excluded until a separate safeguarding and guardian-consent design is approved.

## 3. Question format for the first release

Limit the first version to:
- single-choice questions with 2–5 bounded options;
- true/false questions represented as two fixed options.

Each question has a stable key, prompt, ordered choices and a server-only correct choice key. Optional feedback may be shown after submission in a later reviewed enhancement; the initial member response returns a score and pass/fail only, not the answer key.

Content validation must enforce:
- 1–30 questions per assessment;
- unique question keys;
- 2–5 unique option keys per question;
- bounded prompt and option text;
- every correct choice must exist in the question's options;
- question and answer payload size limits;
- no arbitrary HTML or executable content.

No essay/free-text answers or personally sensitive questions in the first release.

## 4. Immutable definition and version binding

A course version may have one assessment definition. Once inserted, its question text, options, answer key, threshold, and retake policy are immutable. A correction requires a new course version and a new assessment definition.

Definition metadata:
- organization and exact course-version ID;
- pass threshold from 0–100;
- maximum attempts, bounded (for example 1–10);
- question count;
- creator and creation timestamp.

The assessment's scoring rule must be deterministic. The first release should use equal question weighting and a percentage score rounded down to a whole number.

## 5. Learner attempt lifecycle

Proposed states:

`in_progress → submitted`

- A learner can start only against an active or completed enrolment owned by `auth.uid()` in the exact eligible branch.
- The assessment definition must match the immutable course version of the learner's publication.
- Start is idempotent: a retry while an attempt is already in progress returns the existing attempt rather than creating a duplicate.
- Attempt numbering is serialized under a row lock on the enrolment to prevent concurrent starts from exceeding the limit.
- A submission must provide exactly one valid option for every question; duplicate, missing, unknown question or invalid option keys are rejected.
- A submission is one-time. A replay does not rescore or overwrite existing answers.
- Attempts are capped by the definition's maximum attempt count.
- Retake policy is visible before the first attempt. A learner must never be surprised by a hidden limit.
- A failed attempt does not fail, withdraw or otherwise change the Academy enrolment.

Attempt results contain only the learner's score, pass/fail, attempt number, submission time and question count. Full answer choices remain self-only.

## 6. Access model

### Curriculum author
An active Organization Owner/Administrator who already has permission to manage the organization curriculum may create one immutable assessment definition for a course version. This does not grant any access to learner attempts or answers.

### Learner
Can read the assessment questions for their own eligible enrolment, start the assessment, submit once, and inspect only their own attempt results and answer choices.

### Mentor
The P4.3-A consent scope does not include assessment attempts or answers. A mentor must not inherit access to them from course-summary consent.

### Facilitator / Branch manager
May see aggregate counts only: learners with attempts, submitted attempts, pass counts and aggregate pass percentage for a sufficiently large cohort. No learner IDs, names, per-person score, answer choice, or attempt history.

### Public / anonymous
No assessment read, start, submit or results RPC is anonymous.

## 7. Proposed private data model

Names are conceptual until implementation and migration review.

- **Assessment definitions:** organization-scoped immutable blueprint attached to one exact immutable course version, including private answer keys and scoring policy.
- **Assessment attempts:** exact learner, branch publication, enrolment, definition, attempt number, state, score and timestamps.
- **Assessment answers:** selected option key per question for one attempt; no browser access to correct answer keys.

All tables live in the private schema, have RLS enabled, and direct grants revoked from PUBLIC, anon, authenticated and service_role. Narrow RPCs must be used for browser access.

Definitions must reject UPDATE and DELETE. Submitted attempts and their answers must also be immutable. Attempts can transition from in-progress to submitted only once. Administrative corrections require a compensating event/new immutable definition rather than rewriting a learner's result.

## 8. RPC design

Proposed authenticated RPCs:
- create an assessment definition for an exact course version (curriculum manager only);
- list assessment definition metadata for an authorized curriculum manager (no learner attempt data);
- list assessments available to the current learner's own eligible enrolments;
- get one learner's assessment questions with answer keys removed;
- start/retrieve an idempotent in-progress attempt;
- submit the complete choice set once and calculate the score server-side;
- list the caller's own assessment history;
- get aggregate results for an authorized exact branch/cohort.

Every RPC uses `auth.uid()`, rechecks current branch membership, account status, course publication and enrolment ownership, uses `SECURITY DEFINER` with an empty search path where needed, and has explicit EXECUTE grants for authenticated only. No caller-supplied learner ID is trusted.

The aggregate RPC must suppress cohorts below a documented minimum (initially 10 distinct learners) and must not return row-level data.

## 9. PostgreSQL 17 acceptance gates

1. Curriculum managers can create an assessment only for a course version within their organization.
2. A second definition for the same immutable course version is rejected.
3. Invalid JSON, duplicate questions/options, missing correct options, oversized prompts and unsupported question types are rejected.
4. Updating/deleting a definition is rejected.
5. Learners can read only a sanitized question payload; correct keys never appear in browser responses.
6. A learner cannot start an assessment for another user's enrolment or another branch's publication.
7. Concurrent start requests cannot exceed the attempt limit or create duplicate in-progress attempts.
8. Attempt submission rejects missing/duplicate/unknown questions and invalid options.
9. Scoring is deterministic and server-calculated; replay cannot mutate a submitted attempt.
10. Attempt limits are enforced, and a failed result does not alter P4.1 enrolment state.
11. Learner history and answers are self-only; mentors cannot see answers even when course-summary consent is active.
12. Managers/facilitators see aggregate-only results; cohorts below the minimum are suppressed.
13. Branch departure, account block/deactivation and church suspension immediately remove attempt access.
14. RLS, ACLs, empty search paths, audit evidence and full M2 → P3 → P4.0 → P4.1 → P4.2 → P4.3-A replay pass.

## 10. Delivery sequence

- Authoring and immutable assessment definition migration/RPC.
- Learner assessment catalogue and sanitized question read.
- Attempt start, submit, score and learner history.
- Aggregate cohort/branch reporting after the self-only flow passes security review.

Keep certificates out of this tranche; P4.3-C has its own issuance, verification, correction and revocation model.

## 11. Release and environment controls

P4.3-B must be developed in a separate draft PR stacked on P4.3-A and validated in PostgreSQL 17. Its migration remains a source candidate only until the complete M2/P3/P4 dependency chain is reconciled. No Staging or Production migration, deployment, alias change or hosted configuration change is authorized by this design.
