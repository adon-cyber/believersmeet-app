# Benevolence W2 — Intake and Assessment Implementation Candidate

**Date:** 18 December 2026 (Africa/Kampala)  
**Status:** Product-owner defaults approved on 18 December 2026. The backend SQL remains a test-only candidate; the authenticated role-gated workspace is implemented against the RPC contract. This is not a migration, shared Staging rollout, live feature or Production release.  
**Release-line base:** `preview/full-feature-acceptance-20261218` at `fc967c0848dec6d25f505015c30a99b53e51028e`.  
**Branch:** `work/benevolence-w2-release-line-20261218`.  
**Migration candidate:** `supabase/migrations/20261218203000_benevolence_w1_w2_foundation.sql` (review-only; tested on disposable PostgreSQL 17, not applied to shared Staging).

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

The source SQL under `tests/fixtures/` remains available as readable test fixtures. The forward-only combined W1/W2 migration candidate is `supabase/migrations/20261218203000_benevolence_w1_w2_foundation.sql`. It is based on the current full-feature Preview release line and includes explicit prerequisite and already-exists preflight checks. It has not been applied to shared Staging or Production.

The migration adds:

- Private church activation controls, including a default-disabled intake switch, reviewed notice version/text, policy approvals, a versioned church retention schedule reference and a retention-worker heartbeat.
- Separate private Coordinator/Assessor appointments with auditable grant/revoke actions. Revoking an Assessor appointment atomically revokes that person's active case assignments, so a later fresh appointment cannot resurrect old case access.
- Structured assessment records with no monetary, approval or payout fields.
- Fixed-code information requests and bounded member responses.
- Authenticated RPCs for a server-derived access projection, appointment management and roster, member submission/receipt, coordinator queue/roster/assignment, assessor assigned-case list/access/assessment/information requests, and member responses.
- Composite church/case foreign keys on appointment audit and information-response links. A requester cannot be assigned as their own Assessor, and a Coordinator cannot assign themself to a case.
- An assessor cannot submit an information request after final assessment; the information-gathering loop must finish before the non-binding assessment is submitted.
- A submitted non-binding assessment moves the case to `awaiting_decision`, removes it from the Coordinator open queue and prevents further W2 reassignment.
- Private-table FORCE RLS with no direct API-role table privileges or client policies. Public RPCs use an empty `search_path`, derive the actor from `auth.uid()`, recheck current church/profile/appointment/assignment state, revoke default public execution and grant only the authenticated role.

No browser RPC can change the intake settings. Missing settings, disabled intake, missing feature/legal/controller approval, missing notice, missing retention policy/approval or a stale/missing retention heartbeat deny new requests. The heartbeat freshness check is an operational liveness gate; it does not define a retention duration.

## 3. Frontend workspace

- `benevolence.html` provides the member request form and receipt/status area, Church Admin appointment management, Coordinator metadata-only routing queue, and assigned-Assessor workspace.
- `js/benevolence.js` uses the Supabase client only through the approved Benevolence RPCs. It does not query private tables, call an external AI/provider, or use `innerHTML` for returned data; dynamic values are inserted through DOM text APIs.
- The member form is displayed only when the server access projection confirms an active approved-church member, an enabled church intake gate and a current versioned notice. Otherwise the form remains hidden and a paused/unavailable message is shown.
- Team panels are displayed only from the server-returned appointment capabilities. The page rechecks access when the browser tab becomes visible and clears the assessor detail panel when current assignment access is no longer present.
- The workspace has no file upload controls, financial decision controls, payout actions or AI integration. The sidebar entry is shown only to active profiles with a church association; the page itself remains server-gated.

## 4. Test-only execution model

The original W1/W2 source fixtures remain in `tests/fixtures/`; the combined migration is the only deployable migration candidate. Its companion runtime fixture:

1. Creates synthetic churches, member profiles, a Church Admin, a Coordinator, two working Assessors and a requester who is deliberately also appointed as an Assessor to prove self-case assignment is rejected.
2. Runs the combined W1/W2 forward-only migration inside one transaction against disposable PostgreSQL 17.
3. Proves that missing configuration and a stale retention heartbeat block intake.
4. Exercises only synthetic settings to check the positive RPC path.
5. Checks member receipt boundaries, the access projection, Church Admin appointment roster, the fixed category/notice contract, staff appointment, metadata-only queue, self-case conflict denial, assignment, assessor assigned-case listing/narrative access, structured assessment, neutral information request/response, terminal awaiting-decision state, assignment revocation, appointment revocation and no assignment restoration after reappointment.
6. Checks private-table privileges, FORCE RLS, no client policies and function EXECUTE ACLs.
7. Rolls the entire database fixture back.

The synthetic test timestamps are not real legal approvals or a real church retention policy.

## 4. Activation gates and exclusions

The following remain fail-closed or absent:

- No settings-management RPC, scheduler, retention purge worker or deployment secret is added.
- The combined migration is present for review only and is exercised exclusively in the disposable PostgreSQL 17 workflow. No shared Staging or Production DDL has been run.
- No real intake, file upload, signed URL, retention purge, approval, budget reservation, disbursement, provider payout, journal, Accounting source event or transaction row is created.
- No welfare case, assessment or response is sent to BelieversMeet AI, analytics, Realtime, chat, notifications, ordinary exports or public church pages.
- No live browser acceptance is claimed. The page and JavaScript are added to the Draft PR, but browser acceptance requires the exact-head Preview and the backend migration to be reviewed and safely deployed to a disposable/shared Staging environment first.

Before any church can enable intake, the church-specific notice, local legal review, controller responsibility, retention schedule, tested purge process/heartbeat, role appointments, maker-checker staffing, and desktop/mobile browser acceptance must be reviewed and approved. A passing test suite is not launch approval.

## 5. Exact-head acceptance — 18 December 2026

Full application code/test commit: `45a70308531d4bcd6a0e6c27d5dc6ba2660c74f7`. The exact acceptance results were recorded in documentation-only commits `c7d5db1c2a0d1f6e18f23f60bf36cd76151fd06d` and `6c4b41d14b82501354b54f14aa31660f70d19edf`. The latest PR head reran the complete CI set successfully, including the 503-test suite and W1/W2 PostgreSQL runtime.

GitHub Actions completed successfully on this exact head:

- Benevolence frontend static checks: 6 passed, 0 failed.
- Legal-document boundary checks: 4 passed, 0 failed.
- Benevolence backend/migration security checks: 9 passed, 0 failed.
- Complete repository Node suite: 503 passed, 0 failed.
- W1 private-schema PostgreSQL 17 runtime: passed.
- Combined W1/W2 migration applied in a disposable PostgreSQL 17 transaction; workflow/authorization assertions passed and the transaction rolled back.
- Benevolence JavaScript syntax check: passed.

The migration candidate has **not** been applied to shared Staging or Production. No shared database writes were performed.

## 6. Remaining release gates

- Preview delivery: the `preview/benevolence-w2-acceptance-20261219` mirror for the same source tree is READY. Static GET checks returned HTTP 200 for `benevolence.html`, `js/benevolence.js`, shared navigation, How It Works, Terms, Privacy and the browser Supabase configuration; no `service_role` reference was found in that browser configuration. Authenticated role-by-role desktop/mobile browser acceptance remains outstanding because the shared Staging migration has not been applied. The direct `work/*` deployment is canceled by the existing Vercel Ignore Build Step; no Vercel project setting was changed.
- Review the migration diff, preflight checks, backup/restore plan and rollback/recovery procedure.
- Obtain separate explicit Staging application approval before any shared migration is applied.
- Complete the participating church's feature-specific notice, controller/legal review, data-class retention schedule and tested purge process before a church can enable intake.
- Keep this PR **Draft**. Do not merge, apply to shared Staging, enable a church or deploy to Production as part of this candidate.
