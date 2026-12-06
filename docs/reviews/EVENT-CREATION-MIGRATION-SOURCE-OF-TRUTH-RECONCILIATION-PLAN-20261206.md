# BelieversMeet Event Creation Migration Source-of-Truth Reconciliation Plan

**Prepared:** 6 December 2026  
**Repository:** adon-cyber/believersmeet-app  
**Review branch:** work/admin-panel-ui-overlap-audit-20261206  
**Baseline reviewed:** 9e22a7d7cbdabf82dfad0acc50d09fa0d454cdd3  
**Target inspected:** Supabase BelieversMeet-Staging (namosoubpvwbspuczzqj)  
**Status:** Read-only findings and proposed sequence only. No implementation or database change is authorised by this plan.

---

## 1. Purpose

Reconcile the difference between the event-creation implementation represented in the repository and the event-creation implementation currently present in Staging. The goal is to establish one reproducible, reviewed source of truth for the secure event creation contract and related pricing constraints, without overwriting live objects, fabricating migration history, weakening access controls or changing existing events.

This is a database-source and migration-history reconciliation task. It is not approval to consolidate Admin UI, alter event ticket release gates, or deploy to Staging/Production.

## 2. Verified facts

### 2.1 Repository source at the stated baseline

1. events.html invokes create_event_secure with ten named arguments: title, category, event date, location, description, coupon colour, image URL, pricing type, ticket price and currency code.
2. supabase/migrations/20261128150000_secure_event_creation_rpc.sql is explicitly labelled a Staging candidate and says it is not executed by the installer.
3. That tracked candidate defines a seven-argument function and inserts no event pricing fields.
4. admin.html contains a legacy Schedule New Event form that directly inserts title, event date, church ID and creator ID into events; it does not declare pricing.

### 2.2 Live Staging state observed on 6 December 2026

1. The database is PostgreSQL 17.11.
2. There is exactly one public.create_event_secure overload: ten required parameters, returning UUID.
3. It is SECURITY DEFINER, owned by postgres, configured with an empty search path, and executable by authenticated but not anon.
4. The function requires an authenticated actor and an active, unblocked profile; derives the church/profile identity from the authenticated session; calls can_create_event; and applies explicit Free/Paid, supported-currency and currency-precision validation.
5. Free requires price zero; Paid requires a positive price. The function inserts the three pricing fields.
6. public.events has pricing_type NOT NULL with no default. The validated pricing-type and pricing-state constraints accept the explicit legacy, Free and Paid states described in the audit report.
7. public.events has RLS enabled. No non-internal trigger is attached to that table.
8. Direct authenticated table INSERT privilege is false; direct authenticated table SELECT privilege is also false. Authenticated RPC execution is true; anonymous RPC execution is false.
9. The inspected current data comprises one Free event, two Paid events and one legacy-unpriced event. The legacy row has null price and currency.
10. Staging migration history does not list 20261128150000, 20261128160000 or 20261130231700. The targeted event-named migration lookup returned no matches, and searching the stored migration-ledger statement text for create_event_secure, pricing_type, ticket_price and the pricing constraint names returned no matches.
11. Git commit 00800df (28 November) added a seven-argument candidate and installer that copied but did not execute it; the Events page at that checkpoint called seven arguments.
12. Git commit ae199e0 (29 November) added Free/Paid UI and a ten-argument RPC payload in events.html, but changed no SQL migration file. The tracked candidate remained seven-argument.
13. The Trial Balance/currency-catalogue commits reviewed do not add event pricing columns, constraints or the event creation RPC.
14. The live function and associated event/invitation/ticket/accounting functions exist despite the missing expected event migration rows. The historical cause is not yet known.

## 3. Corrected risk statement

The original audit described a possible live seven-versus-ten argument runtime mismatch. Read-only Staging inspection disproved that specific live-runtime claim: the deployed ten-argument RPC matches the current Events page call.

The remaining P0 is migration provenance and reproducibility. The tracked seven-argument candidate does not explain the live ten-argument function or its pricing validations, and the expected event migration versions are not in the Staging migration ledger.

A separate P1 is the legacy Admin form. It is not a viable Staging event creation path under current privileges and schema: direct authenticated INSERT is not granted and pricing_type is mandatory without a default. Do not grant table INSERT merely to make it operate.

### 2.3 Historical Git provenance evidence

- Commit 00800df53e929f1de19e9fc6b9ffc60160d2d62a (28 November 2026) added the Event Dynamics package, seven-argument candidate migration, installer and README. The installer copies the SQL file but does not execute it; the README explicitly confirms that. The Events page at that checkpoint calls the seven-argument RPC.
- Commit ae199e0b4095ffb639f315485ee8ece9f7c2a12b (29 November 2026), titled "Add event pricing and simplify member signup", modifies events.html to add Free/Paid selection, currency loading, client precision checks and the ten-argument RPC payload. Its four changed files are events.html, join-church.html, signup.html and supabase/functions/member-signup/index.ts. It adds no SQL migration.
- The subsequent tracked event migration remains the seven-argument candidate. The Trial Balance/currency-catalogue commits reviewed add currency catalogue and reporting work but not the event pricing columns, constraints or create_event_secure definition.
- Therefore, Git history explains when the client adopted the pricing contract but does not supply the corresponding server-side SQL. The exact deployed SQL source remains unrecovered.

## 4. Reconciliation principles

- Treat the live Staging catalogue as evidence of deployed state, not as automatic authority for future source code.
- Treat committed, reviewed migration files as the intended reproducible deployment record, but do not replay a candidate that conflicts with live objects.
- Do not manually insert synthetic rows into supabase_migrations.schema_migrations to make the history appear complete.
- Do not edit an already-recorded migration to make it match a different live implementation.
- Do not blindly apply the seven-argument candidate, drop/recreate the function, or add an overload.
- Do not grant direct INSERT on public.events to authenticated users as a workaround.
- Preserve existing event records, including the legacy-unpriced row. Do not silently reclassify or invent prices for old events.
- Preserve the authenticated-only RPC boundary, active/unblocked actor check, server-derived church ownership, can_create_event authorization, pricing validations, supported-currency precision and RLS.
- Keep Production, the Staging application branch and all non-documentation work untouched until separately approved.

## 5. Proposed work sequence

### Step A — Preserve an auditable baseline

Before any source or schema action is proposed, capture and securely retain:
- the complete pg_get_functiondef output and identity arguments for create_event_secure;
- owner, ACL, prosecdef, configured search path and default-argument metadata;
- complete definitions, owners and grants for can_create_event, get_event_pricing_options, event visibility, event invitation and ticket-order functions that participate in this workflow;
- public.events column definitions, defaults, constraints, indexes, policies, grants and triggers;
- relevant ticket-order/transaction/accounting table constraints and triggers, where those are part of the event release path;
- the complete Staging migration ledger;
- a schema-only export and a separately protected backup before any future DDL.

All capture operations in this step are read-only. Do not include private payment secrets, access tokens, user contact details or unnecessary personal data in review artifacts.

### Step B — Establish historical provenance

Search the complete repository history and available approved backups for:
- the exact ten-argument create_event_secure definition;
- the SQL that added pricing_type, ticket_price, currency_code and both validated pricing constraints;
- SQL definitions for the currently deployed event invitation and ticket/accounting objects;
- the intended migration versions, names and commit history;
- any documented SQL Editor or one-off Staging execution record.

Compare the resulting source candidates against live definitions, including function body, owner, ACL, search_path, constraints, policies and dependent functions. Record matches, differences and evidence for each object.

**Decision gate:** classify each live object as (a) represented by an approved tracked migration, (b) applied outside the recorded migration chain with recoverable source, (c) applied outside the recorded migration chain without recoverable source, or (d) unexplained. Do not assume the reason from the missing ledger row alone.

### Step C — Define the canonical source

After provenance is established, select one reviewed source definition for:
- the ten-argument event-creation RPC or an explicitly approved successor contract;
- the event pricing columns and validated check constraints;
- the pricing currency lookup and minor-unit validation contract;
- actor, church-scope, platform-admin and execution-grant rules;
- the event invitation and ticket workflow objects that must be versioned together.

If the current live definition is selected as the intended behavior, reconstruct and review its full SQL in a new forward migration. Do not copy only the RPC and omit the constraints, grants, dependencies or related security objects.

If the live definition is not accepted, design a forward correction that preserves the required behavior and handles existing data deliberately. Do not roll back to the seven-argument candidate merely because that file is in Git.

### Step D — Repair the legacy Admin entry point

In an approved application-only change:
- replace the direct events table insert with navigation to the canonical Events creation workflow, or remove the legacy scheduling form after confirming links and operational parity;
- do not create another event insert path;
- keep event creation pricing explicit in the UI;
- preserve the existing secure RPC as the only client-callable creation contract unless a separately reviewed replacement is approved;
- add a static regression check that flags direct event creation inserts in legacy pages.

This does not authorise editing admin.html now.

### Step E — Validate outside Staging first

Use a fresh disposable PostgreSQL/Supabase test database with no connection to Production:
- apply the approved migration sequence from an empty schema;
- verify exactly one intended create RPC signature exists;
- verify Free with zero succeeds, Paid with positive valid price succeeds, and invalid/missing type, negative/zero Paid amount, nonzero Free amount, malformed/disabled currency and excess decimal precision fail;
- verify unauthenticated and anonymous execution fail;
- verify inactive/blocked profiles and unauthorized/cross-church actors fail;
- verify a valid church admin and the explicitly authorised platform-admin branch behave according to policy;
- verify direct authenticated table INSERT remains denied;
- verify legacy existing event rows can be preserved without fabricating pricing;
- verify ticket creation remains closed or gated until the separate payment/accounting release requirements are satisfied;
- run migration and schema drift checks after applying the sequence.

No live Staging writes are part of this plan.

### Step F — Staging approval and verification gate

Only after disposable-database tests, code review, backup confirmation and explicit user approval:
- select a Staging-only deployment/migration plan;
- verify project reference before every database operation;
- apply only the reviewed forward migration(s), never the stale seven-argument candidate;
- verify migration history, RPC signature/body/ACL, constraints, policies and direct INSERT denial;
- execute a controlled end-to-end test using a designated test church and explicit test event only after approval;
- inspect event creation, visibility, registration and ticket release flags without enabling live payments unintentionally.

Production remains out of scope and must not be touched.

## 6. Required acceptance criteria

The reconciliation is complete only when all of the following are true:

1. One canonical tracked migration chain reproduces the approved live event-creation contract from a clean disposable database.
2. The migration history and repository files agree on the intended event schema and functions; no manual/fabricated migration-ledger entries were used.
3. There is one client-callable secure creation path with server-side authorization and pricing validation.
4. Every newly created event explicitly declares Free or Paid; Free is exactly zero; Paid is strictly positive; currency and precision are supported.
5. Existing legacy_unpriced records are preserved and remain visibly distinguishable until a separately approved data policy resolves them.
6. Authenticated direct table INSERT remains denied; the RLS policy is not treated as a substitute for SQL privileges.
7. The legacy Admin form no longer attempts the incomplete direct insert.
8. Migration, static, RPC, authorization, currency and browser regression tests pass in the approved environments.
9. Staging work has explicit approval and is verified against the exact Staging project reference; Production remains untouched.

## 7. Explicit non-goals

This plan does not:
- apply SQL or alter Staging;
- update migration history rows;
- create or modify migration files;
- change event/ticket/payment release flags;
- enable live ticket payments;
- modify Admin or Events application source;
- alter RLS, grants, data or Storage;
- deploy to Vercel;
- change Production;
- modify the parked Singles Corner feature, branches or PR #5.

## 8. Approval record

**Current status:** Plan prepared for review. No implementation approval is recorded.

Required approvals before proceeding:
- approval of the authoritative event function and migration design;
- approval of the legacy Admin form treatment;
- approval of disposable-database validation results;
- separate explicit approval for any Staging database or application change.
