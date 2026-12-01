## Summary

Describe the change and the reason for it.

## Scope

- [ ] This pull request targets `staging`.
- [ ] No changes to `main`, Production Vercel settings, Production Supabase, or Production data are included.
- [ ] The change is limited to the stated feature and preserves existing contracts.

## Verification

- [ ] `git diff --check` passes.
- [ ] Relevant JavaScript syntax/static checks pass.
- [ ] Relevant Staging functional tests were performed and results are recorded.
- [ ] Desktop and narrow mobile layouts were checked for UI changes.
- [ ] Backend authorization/RLS was reviewed where data access is affected.
- [ ] Any database migration was reviewed and applied only to Staging, if applicable.

## Safety

- [ ] No service-role keys, access tokens, passwords, private user data, or local environment files are included.
- [ ] Payment testing, if applicable, used Pesapal Sandbox only.
- [ ] Vercel Preview and Staging Supabase are the only environments used.
- [ ] A rollback or recovery approach is documented for risky changes.

## Evidence and notes

Add screenshots, test results, deployment details, known limitations, and follow-up work. Do not include secrets or personal data.
