# Changelog

Notable BelieversMeet changes are recorded here. Entries describe changes that have been committed; they do not imply that a feature has passed browser or production testing.

## Unreleased

- Add Staging-only development guidance and release safeguards.
- Add a reusable Staging verification checklist.
- Add a pull-request checklist and a JavaScript syntax workflow scoped to `staging`.
- Exclude repository workflow documents from Vercel deployment output.

- Add a Staging Privacy Notice draft with explicit legal/controller, DPO, provider, transfer and retention placeholders; link it from public, donor and onboarding surfaces.
- Optimise 21 Staging RLS init-plan findings without changing policy logic, and remove the redundant duplicate Accounting journal-line unique constraint while preserving the key referenced by foreign keys.
- Display Church Admin trial expiry in Africa/Kampala time and report invalid expiry values for review rather than mislabelling them as expired.
- Add regression tests for Privacy Notice coverage and links, billing date/time behaviour, and release safeguards.
- Add an authoritative Staging-to-Production release readiness register; manual browser acceptance, legal approval and fresh deployment remain separate gates.
