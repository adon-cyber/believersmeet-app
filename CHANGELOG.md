# Changelog

Notable BelieversMeet changes are recorded here. Entries describe changes that have been committed; they do not imply that a feature has passed browser or production testing.

## Unreleased

- Add the phased BelieversMeet product roadmap covering platform hardening, visitor-to-member journeys, attendance, pastoral care, family safeguarding, multi-branch operations, service planning, mobile/offline access, finance intelligence and a permission-scoped AI assistant.
- Deploy Staging member-signup Edge Function v13 as a preflight-only endpoint and apply the Church Admin 15-minute JWT `amr` email-OTP guard to new and resubmitted application RPCs; keep browser acceptance and exact-SHA Preview deployment as separate release gates.
- Replace obsolete Auth guidance that described member email auto-confirmation with the OTP-required member onboarding design; add Church Admin fresh-OTP sign-in for existing sessions and server-side 15-minute JWT `amr` guards on application submission/resubmission.
- Add Staging-only development guidance and release safeguards.
- Add a reusable Staging verification checklist.
- Add a pull-request checklist and a JavaScript syntax workflow scoped to `staging`.
- Exclude repository workflow documents from Vercel deployment output.

- Add a Staging Privacy Notice draft with explicit legal/controller, DPO, provider, transfer and retention placeholders; link it from public, donor and onboarding surfaces.
- Optimise 21 Staging RLS init-plan findings without changing policy logic, and remove the redundant duplicate Accounting journal-line unique constraint while preserving the key referenced by foreign keys.
- Display Church Admin trial expiry in Africa/Kampala time and report invalid expiry values for review rather than mislabelling them as expired.
- Add regression tests for Privacy Notice coverage and links, billing date/time behaviour, and release safeguards.
- Add an authoritative Staging-to-Production release readiness register; manual browser acceptance, legal approval and fresh deployment remain separate gates.
- Complete the Staging church registration and Super Admin approval channel with mandatory applicant contact phone, optional private church evidence uploads, detailed reviewer context/history, in-app decision notifications, and approval-only join-code release.
- Correct church-application Storage object-path policies and add applicant-status document upload/review controls.
- Keep manual Super Admin/applicant/browser acceptance and a fresh current-SHA Vercel Preview as explicit release gates.
