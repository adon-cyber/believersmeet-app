# BelieversMeet Development Guide

## Repository and branch policy

- Repository: `adon-cyber/believersmeet-app`.
- `staging` is the integration branch for ongoing development and verification.
- `main` is treated as the release branch. Do not commit, push, merge into, or deploy `main` as part of Staging work.
- For feature work, create a short-lived branch from the latest `staging` and open a pull request targeting `staging`. Small, explicitly approved Staging-only maintenance changes may be committed directly to `staging`.
- Never force-push, rewrite shared history, or delete branches as a routine repair.

Before editing locally, confirm the working branch and working tree:

```powershell
git branch --show-current
git status --short
git log -1 --oneline
```

The active branch must be the intended Staging work branch. Review `git diff --check` and `git diff` before committing. Preserve unrelated local changes. Do not use destructive shortcuts such as `git reset --hard` or `git clean -fd`.

## Application architecture

BelieversMeet is a multi-page web application built primarily with standalone HTML pages, vanilla JavaScript, Tailwind CSS, Supabase (Auth, Database and Storage), Vercel API functions, and Supabase Edge Functions. Preserve existing page behavior, shared authentication, authorization, payment, and database contracts when changing a feature.

Read the existing implementation and its callers before changing shared code, RPC names, database policies, or API request/response shapes. Prefer small, reviewable changes over broad rewrites.

## Environment separation

- Staging development and Preview testing must use the Staging Supabase project and Vercel **Preview** environment.
- The Preview environment uses the Staging-specific configuration, including `SUPABASE_PREVIEW_URL` and `SUPABASE_PREVIEW_SERVICE_ROLE_KEY` where server-side code requires them.
- Production configuration, including `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY`, must never be copied into Preview or used for Staging work.
- Service-role keys are server-side secrets only. Never place them in browser JavaScript, HTML, committed files, logs, screenshots, or pull-request descriptions. Browser code may use only the intended public/anonymous key.
- Keep local `.env*` files, access tokens, credentials, private exports, and customer data out of Git. Use safe placeholders in any example configuration.

## Database and payment safeguards

- Review every SQL migration before applying it. Test and validate Staging migrations against the Staging database only.
- Do not run a Staging migration against Production, and do not change Production database policies, functions, triggers, or data during a Staging task.
- Use Pesapal Sandbox for payment-flow testing. Do not initiate real payments during UI-only or smoke testing.
- Never assume a browser success screen proves that a payment, webhook, or database transaction completed. Verify the relevant Staging records and server-side status.

## Validation expectations

- The GitHub Actions workflow on `staging` checks the syntax of tracked JavaScript files with Node.js. This is a syntax gate, not a full application test.
- Run the relevant static checks and feature-specific tests locally as well. Record what was actually tested; do not mark a browser, device, realtime, media, payment, or database test as passed unless it was performed.
- For UI changes, verify desktop and narrow mobile layouts. For realtime features, test with separate signed-in Staging accounts.
- For video calls, verify remote participant audio/video. A local camera preview alone is not a successful call test.
- For security-sensitive changes, inspect both the server/database enforcement and the frontend behavior.

## Preview and release policy

- Deploy Staging work to a Vercel Preview deployment and verify that the deployment uses Preview environment variables and the Staging Supabase project.
- Do not use `vercel --prod`, alter Production environment variables, or trigger a Production deployment during Staging work.
- A Production release requires the owner's explicit approval after Staging verification, a reviewed change summary, and a rollback plan.
