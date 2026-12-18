# Benevolence W2 — Intake and Assessment Implementation Candidate

**Date:** 18 December 2026 (Africa/Kampala)  
**Status:** Product-owner defaults approved on 18 December 2026. This branch is a test-only backend/RPC candidate; it is not a migration, shared Staging rollout, live feature or Production release.  
**Dependency:** W1 private-schema candidate in PR #61, branch `work/benevolence-w1-private-schema-20261218`.  
**Branch:** `work/benevolence-w2-intake-assessment-20261218`.

## 1. Approval recorded

The product owner approved the W2 policy defaults in `docs/BENEVOLENCE_W2_POLICY_PROPOSAL.md`:

- Authenticated, active, unblocked members of an approved church can request assistance for themselves only.
- The first intake uses the six fixed approved categories; non-member, child/guardian, anonymous and staff-created requests remain outside this tranche.
- Attachments are disabled.
- A private request explanation is optional and bounded; the interface must warn users not to enter diagnoses, children's details, passwords, PINs, OTPs, bank credentials or unrelated private records.
- Church Admins explicitly appoint church-scoped Coordinators and Assessors. No `profiles.role` value is added and Accounting/Finance roles are not reused.
- Coordinators see queue metadata and the appointed assessor roster, not case narrative.
- Assessors see only cases with a current active assignment and active assessor appointment.
- Assessment is a structured, non-binding recommendation. It is not an approval, eligibility decision, funding commitment or payout instruction.
- Information requests use neutral fixed codes; staff cannot send free-text prompts in W2.
- Welfare and Finance approval, budget reservation, disbursement, Accounting writes, file uploads, AI access and live intake activation remain excluded.

Approval does not replace qualified local legal review, church/controller approval, retention design or separate Staging/Production release approval.

## 2. Backend candidate contents

The SQL under `tests/fixtures/benevolence-w2-workflow-candidate.sql` extends only the W1 test fixture and adds:

- Private church activation controls, including a default-disabled intake switch, reviewed notice version/text, policy approvals, a versioned church retention schedule reference and a retention-worker heartbeat.
- Separate private Coordinator/Assessor appointments with auditable grant/revoke actions.
- Structured assessment records with no monetary, approval or payout fields.
- Fixed-code information requests and bounded member responses.
- Authenticated RPCs for appointment management, member submission/receipt, coordinator queue/roster/assignment, assessor case access/assessment/information requests, and member responses.
- Private-table FORCE RLS with no direct API-role table privileges or client policies. Public RPCs use an empty `search_path`, derive the actor from `auth.uid()`, recheck current church/profile/appointment/assignment state, revoke default public execution and grant only the authenticated role.

No browser RPC can change the intake settings. Missing settings, disabled intake, missing feature/legal/controller approval, missing notice, missing retention policy/approval or a stale/missing retention heartbeat deny new requests. The heartbeat freshness check is an operational liveness gate; it does not define a retention duration.

## 3. Test-only execution model

The candidate deliberately remains in `tests/fixtures/`, not `supabase/migrations/`. Its companion runtime fixture:

1. Creates synthetic churches, member profiles, a Church Admin, a Coordinator and two Assessors.
2. Runs W1 and W2 candidate SQL inside one transaction against disposable PostgreSQL 17.
3. Proves that missing configuration and a stale retention heartbeat block intake.
4. Exercises only synthetic settings to check the positive RPC path.
5. Checks member receipt boundaries, the fixed category/notice contract, staff appointment, metadata-only queue, assignment, assessor narrative access, structured assessment, neutral information request/response, assignment revocation and appointment revocation.
6. Checks private-table privileges, FORCE RLS, no client policies and function EXECUTE ACLs.
7. Rolls the entire database fixture back.

The synthetic test timestamps are not real legal approvals or a real church retention policy.

## 4. Activation gates and exclusions

The following remain fail-closed or absent:

- No settings-management RPC, scheduler, retention purge worker or deployment secret is added.
- No shared Staging or Production migration is created or applied.
- No real intake, file upload, signed URL, retention purge, approval, budget reservation, disbursement, provider payout, journal, Accounting source event or transaction row is created.
- No welfare case, assessment or response is sent to BelieversMeet AI, analytics, Realtime, chat, notifications, ordinary exports or public church pages.
- No live browser acceptance is claimed. The frontend page/workspace integration is a separate acceptance step after the server contract passes.

Before any church can enable intake, the church-specific notice, local legal review, controller responsibility, retention schedule, tested purge process/heartbeat, role appointments, maker-checker staffing, and desktop/mobile browser acceptance must be reviewed and approved. A passing test suite is not launch approval.

## 5. Exact next acceptance work

- Run W2 static tests and the complete repository Node test suite.
- Run the W1+W2 candidates against disposable PostgreSQL 17, including positive and negative role scenarios.
- Fix all SQL/static/runtime failures and rerun the exact-head workflows.
- Integrate member and staff UI only against the approved RPC contract, with text rendered safely and no direct table access.
- Keep this PR Draft and dependent on PR #61 until W1 is accepted. Do not merge, apply a migration, enable a church or deploy to Production as part of this candidate.
