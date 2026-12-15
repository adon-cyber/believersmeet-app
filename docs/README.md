# BelieversMeet System Handbook

**Documentation date:** 15 December 2026  
**Repository:** adon-cyber/believersmeet-app  
**Primary source baseline:** Staging branch, commit c56312f9340277c75a2ca2aa6114f67e72340f8e (12 December 2026).  
**Supplemental delivery evidence:** Vercel and open pull-request state checked on 15 December 2026.

This handbook is the durable product and technical reference for BelieversMeet. It describes the Staging source baseline and separates code that is present from work still in a draft branch, work requiring a Preview deployment, and behavior requiring real-world acceptance.

## Read in this order

1. [Product and system overview](PRODUCT_AND_SYSTEM_OVERVIEW.md) — purpose, users, product boundaries, church lifecycle and commercial model.
2. [Architecture and data flows](ARCHITECTURE_AND_DATA_FLOWS.md) — web application, Vercel, Supabase, integrations, trust boundaries and diagrams.
3. [Feature catalogue and workflows](FEATURE_CATALOG_AND_WORKFLOWS.md) — public, member, church, Super Admin, events, giving, communications and accounting.
4. [Data model and security](DATA_MODEL_AND_SECURITY.md) — principal data domains, database responsibilities, authorization, RLS, storage, identity and security caveats.
5. [Live Staging database dictionary](DATABASE_DICTIONARY.md) — all current public/private tables, columns, constraints, policies, RLS and views.
6. [PostgreSQL RPC catalogue](RPC_CATALOG.md) — SQL function signatures, return types, security-definer status and execution grants.
7. [API and Edge Function contracts](API_CONTRACT_CATALOG.md) — Vercel routes, live Edge Functions, methods, authentication and request/response fields.
8. [Role and permission matrix](ROLE_PERMISSION_MATRIX.md) — platform role boundaries and the actual church financial-role permission map.
9. [Integrations, operations and releases](INTEGRATIONS_OPERATIONS_AND_RELEASES.md) — provider integrations, environments, secrets, testing, deployment, backups and incident handling.
10. [Implementation status and roadmap](IMPLEMENTATION_STATUS_AND_ROADMAP.md) — what is in Staging, Preview-only or draft work, known gaps, release gates and priorities.
11. [System reconciliation and feature traceability](SYSTEM_RECONCILIATION_AND_FEATURE_TRACEABILITY_20261215.md) — all 52 root pages, JavaScript modules, API/Edge Function callers, migration/source drift, open feature PRs and the mandatory documentation rule.

## What this handbook is and is not

It is a source-led system description. It is not a promise that every screen has passed browser acceptance, every provider configuration is live, or every migration has been deployed to every environment. Each status statement is qualified accordingly.

This documentation does not authorise a merge, database write, migration replay, Vercel deployment, Production change, or paid plan upgrade.

## Status vocabulary

| Label | Meaning |
|---|---|
| **In Staging source** | The implementation exists on the documented Staging source baseline. This does not prove browser acceptance or that a particular Preview serves the same commit. |
| **Staging database verified** | A read-only check or specifically recorded Staging migration/test supports the statement. The date and scope matter. |
| **Preview verified** | A named Vercel Preview deployment exists for the exact commit stated. An older Preview is not evidence for a newer head. |
| **Draft / work branch** | Code or documentation exists in an unmerged pull request. Treat it as proposed until reviewed and integrated. |
| **Feature-gated** | A server-side switch, environment restriction, or database readiness requirement prevents general use. |
| **Manual acceptance pending** | Automated/source checks do not replace role-based browser, device, media, payment or accounting verification. |
| **Production released** | Use this label only after verifying the exact Production deployment and related database state. |

## Source-of-truth hierarchy

For code and current behavior, inspect the exact Git commit and its callers. For database behavior, inspect the matching migration plus the actual target database; a migration file alone does not prove that it was applied. For deployment, use the exact Vercel deployment commit and environment. For payment completion, use the server-verified provider status and saved transaction record—not a browser success message.

The repository's default branch is Main, but the active engineering baseline has been Staging-first. The Staging baseline documented here is not the current Production application.

## Core repository map

| Path | Responsibility |
|---|---|
| Root HTML files | Public, member, church, administration, events, giving, accounting and feature pages. |
| js/ | Browser-side feature logic, shared navigation, auth guard, Supabase client, branding and accounting modules. |
| css/ and root CSS files | Brand styles, shared workspace shell, administration, accounting and video-call layouts. |
| api/ | Vercel serverless HTTP functions, including Pesapal and YouTube API proxy routes. |
| lib/ | Server-side helpers for Supabase administration and event-ticket money/accounting outcomes. |
| supabase/functions/ | Deno Edge Functions for member signup, Agora token generation and YouTube search proxying. |
| supabase/migrations/ | Ordered PostgreSQL schema, functions, policies, triggers, storage and workflow changes. |
| supabase/tests/ | SQL contract checks for selected security, accounting and event-ticket behavior. |
| tests/ | Node static regression tests for frontend and integration contracts. |
| .github/workflows/ | Staging syntax and automated regression checks. |
| docs/ | Product, architecture, security, release and operational documentation. |

## Important limitations

- The codebase is a multi-page application, not a React/Vue/Next.js single-page app.
- The database is a multi-tenant church system; do not assume every record is public or that a frontend role check is authorization.
- Native multicurrency accounting, church-to-church event invitations, timezone-aware volunteer scheduling, full notification delivery and newer UI enhancements remain separate release work.
- Privacy Notice and Terms pages exist, but documentation presence is not a substitute for final legal review and approval.
- Singles Corner is disabled and must not be presented as an active product module.

For date-sensitive deployment status and open work, use the status chapter and the separate [Vercel deployment and undeployed-work register PR #41](https://github.com/adon-cyber/believersmeet-app/pull/41).

## Live Staging database reference

The live Staging database was introspected read-only on 15 December 2026 and returned 119 public tables, 23 private tables, 3 public views and 398 public/private SQL functions. This live inventory is broader than the 12 December tracked Staging source snapshot. See DATABASE_DICTIONARY.md and IMPLEMENTATION_STATUS_AND_ROADMAP.md.


## Mandatory feature documentation

Every new or materially changed feature must update its relevant feature/workflow, architecture, database, RPC, API, permissions/security, integration and release-status documentation in the same PR. Record exact source commit, target environment, tests and acceptance evidence. Mark incomplete work as draft or pending; never describe a feature as live based only on a branch file or migration. See [the system reconciliation and feature traceability register](SYSTEM_RECONCILIATION_AND_FEATURE_TRACEABILITY_20261215.md#10-mandatory-documentation-rule-for-future-features).


## Historical migration archives

The \`docs/archived-attendance/\` folder preserves historical Attendance SQL evidence using the \`.sql.disabled\` suffix. Its README identifies which SQL came from the live Staging migration ledger and which file represents a different, non-applied alternative design. These files are documentation archives, not executable migrations.


## Current migration and accounting review

The full reconciliation now identifies all four previously unmatched live Staging migration versions. It also documents the source-only migration footprint review, the Attendance archive, the PR #32 version collisions, and the native-multicurrency/reconciliation source-recovery status in PRs #35/#36. Read the system reconciliation register before any Staging migration run or merge in the dependent PR chain.
