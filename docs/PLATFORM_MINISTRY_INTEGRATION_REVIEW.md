# Platform and Ministry Integration Review — 22 December 2026

## Candidate branch

`work/platform-improvements-integration-20261222`

Base: PR #83 current head `32cab4fd0899a634668d0850b7a48cbe054fd334` — merchant-verification communication centre.

## Source workstreams preserved

- PR #84 — Platform: AI, appearance, chat and ministry workflow improvements.
- PR #85 — Ministry: harden Church Dashboard, group leader access and follow-up workflows.

Both source PRs remain open and unmerged. Their source branches were not modified.

## Consolidated implementation

- BelieversMeet AI: authenticated server-side Responses API endpoint, private server key, bounded history, daily quota, no private church/member records in prompts and reviewed local Help fallback.
- Appearance: shared Light/Dark/System preference in the workspace.
- Communication: listen-before-send voice preview, own plain-text message editing, group chat participation for appointed leaders, role-scoped notifications and attachment access.
- Access: active Church Admin-only Church Dashboard; Finance continues in the Accounting workspace; Super Admin remains in the separate platform workspace.
- Ministry: consented visitor follow-up assignment for active same-church Pastors, Deacons and Ushers without changing global profile verification.
- Volunteers: Kampala-local expiry and archive enforcement. Expired/archived opportunities are removed from member-facing sign-up listings and retained for church management history.
- Product UX: Prayer Wall-only prayer intake, truthful programme date presentation, seasonal accents and Accounting contrast improvements.
- Documentation: Terms of Use, Privacy Notice, How It Works, BelieversMeet AI Help and roadmap updates.

## Migration order

1. `20261222140000_role_access_ministry_operations.sql`
2. `20261222150000_platform_ux_workflow_upgrade.sql`
3. `20261222160000_platform_ministry_integration_hardening.sql`

The final integration migration makes `public.can_access_group_chat` delegate to `private.can_access_group_chat`, so message, roster, voice and attachment policies use the same participant decision. It also restores `is_archived IS FALSE` to the final volunteer signup policy after the later UX migration replaces the earlier policy.

## Validation and release boundary

- Source-level integration and static contracts are included in this branch.
- The PR #84 and PR #85 PostgreSQL 17 migration/runtime workflows are enabled for this integration head.
- The PostgreSQL 17 runtime test that applies all three candidate migrations sequentially remains a release gate; standalone source-PR runtime tests are not a substitute.
- A fresh exact-head Vercel Preview and browser acceptance remain outstanding while the Vercel build-rate/plan restriction is active.
- No shared Staging migration has been applied by this integration work. No Production database, deployment, environment variable or payment configuration has been changed.
- Keep the integration PR Draft until sequential PostgreSQL 17 validation, exact-head Preview and role-specific browser acceptance pass. Staging requires separate explicit approval; Production remains excluded.
