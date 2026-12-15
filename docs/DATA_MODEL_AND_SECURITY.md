# BelieversMeet — Data Model and Security

## 1. Data ownership

Supabase PostgreSQL is the authoritative store for users, churches, content, transactions, events, accounting and workflow state. Supabase Auth is authoritative for login identity and sessions. public.profiles.id corresponds to auth.users.id; do not create a second profile identity to work around an existing Auth account.

BelieversMeet is multi-tenant. Church-owned data normally carries a church relationship, while member-owned data carries an owner/user relationship. Cross-church visibility is explicit: public directory records, connection relationships, invitations or another permitted collaboration. It is not a blanket right to read another church's private records.

## 2. Main data domains

**Live Staging database note (15 December 2026):** a read-only catalogue query found 119 public tables and 23 private tables (142 total), all with RLS enabled; 37 also use FORCE ROW LEVEL SECURITY. This live inventory is broader than the 12 December Git Staging tree. The complete table/column/constraint/policy inventory is in DATABASE_DICTIONARY.md. Do not treat Git migration filenames alone as the live schema.

This is a conceptual inventory of the Staging source and migration families, not an exhaustive schema dump. Confirm exact live columns, constraints, policies, indexes and migration state against the specific environment before writing SQL.

| Domain | Representative tables / objects | Purpose |
|---|---|---|
| Identity and church tenancy | auth.users, public.profiles, public.churches, public.church_profiles, public.church_leaders | Auth identity, member profile, church record, public identity and leadership association. |
| Church onboarding and membership | church_join_requests, join_church_requests, join_requests, public_church_requests, church_application_documents, church_request_action_history | Application, join/request lifecycle, private evidence, review and action history. Several request tables coexist; use the current RPC contract rather than assuming one table is authoritative for every flow. |
| Feed and social graph | posts, comments, likes, post_reactions, connections, blocks | Member content, reactions and connection/safety controls. |
| Chat and groups | messages, chat_messages, groups, group_members, event_invitations, inbox | Direct/group conversations, group membership, invitations and routed inbox records. |
| Notifications and governance | notifications, announcements, violations, role_audit_log | In-app notification state, bulletins, moderation reports and role audit records. |
| Faith and care | prayer_requests, prayers, prayer_responses, prayer_supports, counseling_appointments, testimonies, testimony_replies, user_reflections, sermon_notes | Prayer, response/support, counselling requests, testimonies, reflections and notes. |
| Church media and directory | sermons, music_tracks, worship_songs, gallery_images, important_documents, programmes, business_directory, community_needs | Published and private church media, documents, programmes, listings and needs. |
| Events and attendance | events, event_registrations, event_attendees, event_rsvps, rsvps, transactions, private.event_checkins | Event details, registration/tickets, payment linkage and secure admission check-in. |
| Giving and subscription | donations, giving_settings, transactions, church_subscriptions, church_invoices, church_payments, subscription_events | Giving settings and transactions plus church subscription, invoice, payment and lifecycle records. |
| Accounting | accounting_settings, accounting_periods, accounting_departments, accounting_funds, accounting_accounts, accounting_source_events, accounting_giving_category_mappings, accounting_journals, accounting_journal_lines | Accounting setup, periods, ledger dimensions, source capture, journals and double-entry lines. |
| Budgeting | accounting_budgets, accounting_budget_lines, accounting_budget_allocations, accounting_budget_approvals | Budgets, detail lines, approved allocations and workflow. |
| Currency catalogue | accounting_currency_catalog_imports, accounting_currency_catalog, accounting_currency_display | Currency metadata, display preferences and minor-unit precision. |

Other records and database objects exist beyond this representative list. A migration name is evidence that a change was authored; it is not proof that the target database has that change applied.

## 3. Privileged and private schemas

The current live Staging private schema also contains dedicated chat identity, church attendance schedules/sessions/records/audit, donation checkout idempotency, notification preferences/push subscriptions/delivery outbox/attempts, private event check-ins, signup attribution, moderation/platform-announcement audit and profile authorization helpers. Some of these were not present in the 12 December tracked Staging source tree; reconcile each to its migration/source before replaying or changing it.

The source contains a private schema for internal authorisation/state such as private.platform_admins, member-signup rate-limit material and controlled profile/role authorisation records. A private event check-in table is also used for secure admission records. A dedicated private Storage authorisation helper was introduced to avoid Storage policies directly querying restricted public church rows in an unsafe way.

Private schemas must not be exposed as public API surfaces. Privileged functions should expose narrow, validated business actions rather than general-purpose access to private tables.

## 4. Authorisation model

### Layer 1 — Authenticated identity
Supabase Auth provides the signed-in user UUID and JWT. Every user-owned operation begins from the verified identity, not a browser-supplied user ID.

### Layer 2 — Canonical profile and church membership
The profile row links an Auth identity to a role and, where applicable, a church. Church ownership, active membership, role status and relationship context are evaluated by database functions and policies.

### Layer 3 — Platform authority
Platform administrators are tracked through the private allowlist. public.is_platform_admin() and public.is_super_admin() derive platform authority from that allowlist. Sensitive Super Admin functions also verify authority server-side. A profile label or hidden navigation link cannot grant platform privileges.

### Layer 4 — Church and finance permissions
Church content-management and finance permissions are resolved through controlled database functions/RPCs. Financial permissions use explicit keys such as accounting.accounts.read, accounting.journals.create, accounting.journals.approve, accounting.journals.post and budget/department/period permissions. Permissions are church-scoped and granted only for defined responsibilities.

### Layer 5 — RLS and narrow RPCs
Direct browser queries are constrained by RLS. Sensitive state transitions use narrow database RPCs, including church application review, role assignment, member join, event registration, event check-in, accounting journal operations and budgeting. The database is the final authorisation boundary.

## 5. RLS and database safeguards

The Foundation v4 migration creates/enables RLS for the main public application tables, and later migrations add or refine policies and functions. The Staging source includes explicit security work for user/profile access, groups and group messages, church transactions, counselling, prayer requests, announcements, notifications, conversion requests, volunteer rosters, public directory views, event registration, ticket check-in and accounting.

**Important historical audit caveat:** a prior Production schema export reported RLS enabled on all 58 public tables, but eight tables had zero explicit policies in that snapshot: church_invoices, church_payments, church_subscriptions, churches, prayer_supports, role_audit_log, rsvps and subscription_events. That same review identified broad default privileges for future public tables. These findings were flagged for remediation/review; this handbook does not claim every Production table is now policy-complete. RLS enabled does not automatically mean the intended access model is complete. Audit grants, policies, views, functions, triggers, default privileges and Storage policies separately, for Staging and Production independently.

Never resolve the historical warning by adding broad policies without inspecting the business rule. For each table ask: who owns the row, what is the church boundary, who can read/insert/update/delete, can anonymous access occur, and do privileged RPCs have explicit caller checks?

## 6. Storage security

Storage access is governed by object policies and, for sensitive documents, private authorisation helpers. A church application document must be tied to the applicant/application and a reviewer with appropriate access. An event attendee photo is not automatically public because it is associated with an event.

Avoid Storage policies that directly select from protected public tables when doing so causes permission recursion or bypasses the expected access path. Prefer a narrowly scoped helper in the private authorisation schema that validates the exact object path and requesting user/role.

Use non-guessable object paths, enforce allowed content types/size in the application and server where relevant, and avoid returning private document URLs to unauthorised users.

## 7. Account and session security

The Staging account-security implementation records these decisions:
- One email address corresponds to one Auth account; email inputs are trimmed and lower-cased before account creation.
- public.profiles.id remains the same UUID as auth.users.id.
- Church Admin registration uses an email OTP, with the app link opening the page where the OTP is entered.
- Ordinary member sign-up intentionally remains distinct and does not require a confirmation email in the reviewed flow.
- A Staging migration enforces a maximum of two refreshable Auth sessions per user by pruning the oldest active session when a new session is inserted.

**JWT limitation:** deleting an Auth session removes its refresh-token chain. A stateless access-token JWT already issued may continue to be accepted until expiry unless a sensitive server endpoint validates its session ID against auth.sessions. The two-session rule is not an instantaneous kill switch for every access token and does not prevent password sharing.

## 8. Server secrets and request context

- Browser code uses only the intended Supabase publishable key. Never place service-role keys, Pesapal secrets, Agora certificates, YouTube API keys, SMTP credentials or signing salts in HTML, browser JavaScript, committed examples or logs.
- Vercel server code uses the server-side Supabase admin helper. In Preview it selects the Staging configuration; in Production it selects the separate Production configuration and validates the expected project host.
- Where a database routine depends on auth.uid(), use a server-side client with the verified user's bearer token as Authorization context; do not accidentally turn a user operation into an unscoped service-role operation.
- Validate request method, origin/CORS where appropriate, content type, input size, UUIDs, amount, currency, merchant, church ownership and provider response.
- Rate-limit public account-creation operations and avoid disclosing sensitive identity existence beyond the intended user flow.

## 9. Payment and accounting integrity

- Browser values are proposals; the server loads the church, merchant settings, transaction identity and authoritative order amount.
- Provider status is verified server-to-server. A redirect to the website is not proof of completion.
- PENDING and Pesapal's explicit Pending Payment response are non-terminal; do not mark failed or issue a ticket based on them.
- INVALID is distinct from FAILED and is treated as provider review, not a final failure that invites a duplicate payment.
- Merchant reference, tracking ID, transaction church, currency and amount must agree before a status update is accepted.
- Double-entry journal posting and ticket fulfilment are separate but linked. A completed payment whose accounting outcome is not accepted remains held for retry/review; a reversed payment requires a controlled accounting response.
- Posted journals are protected from casual edits or deletion. A reversal should use the dedicated reversal workflow.
- Event-ticket currency support and currency precision are validated separately from the full ISO catalogue.

## 10. Privacy and legal documents

The repository contains a Privacy Notice page and Terms of Use page. The product has had privacy copy grounded in Ugandan data-protection requirements, but a technically complete page still needs a clear controller/contact, retention schedule, processor and transfer details, incident handling and legal approval appropriate to the actual service. A software review is not an independent legal opinion.

Private data requiring extra care includes identity/contact details, church application evidence, prayer/counselling records, conversations, member connection/block lists, donation history, financial records and event attendee information. Do not use real personal data in test reports or screenshots unless properly authorised and minimised.

## 11. Security review checklist

Before a feature is accepted:
1. Confirm the actual Auth user and church scope.
2. Review RLS for SELECT, INSERT, UPDATE and DELETE separately.
3. Review RPC caller checks, security-definer ownership/search path and grants.
4. Review server endpoints for bearer verification and correct user context.
5. Review Storage bucket/object policies for private path handling.
6. Confirm privileged keys remain server-only.
7. Test allowed and denied cases with separate member, Church Admin, Finance and Super Admin accounts.
8. Confirm status changes and audit rows are recorded.
9. Repeat the audit in the target environment; Staging and Production are not interchangeable.

No penetration test or comprehensive independent security certification is claimed by this handbook.

## 12. Detailed database and permission references

Use DATABASE_DICTIONARY.md for the 142-table live Staging catalogue, RPC_CATALOG.md for SQL function signatures/grants, and ROLE_PERMISSION_MATRIX.md for financial role definitions and permission keys. The live catalogue found 52 RLS-enabled tables without explicit policies (29 public and 23 private); the read-only privilege check found no direct anon/authenticated table grants on those tables. This is an audit observation, not blanket permission to add policies. Review service-role, views, Storage and SECURITY DEFINER access paths separately.


## 13. Giving History donor row access — Staging finding and proposed correction

**Observed in live Staging on 15 December 2026:** `public.transactions` has RLS enabled and the browser-facing `authenticated` role has SELECT privileges on the fields used by Giving History. Its only SELECT policy is `transactions_church_admin_read`, which calls `public.can_church_admin_view_transactions(church_id)`. That helper accepts an active, unblocked Church Admin associated with the same approved church as the transaction.

The signed-in `giving-history.html` page instead queries `public.transactions` and filters by the authenticated user's `user_id`. The live policy therefore blocks ordinary donors from reading their own transaction rows. This is an authorization mismatch between the page and the current database policy.

Draft PR [#43](https://github.com/adon-cyber/believersmeet-app/pull/43) proposes an additive permissive SELECT policy for `authenticated`:

`user_id = (SELECT auth.uid())`

The existing Church Admin policy remains in place. The proposal does not change table grants, add write access, expose NULL-owner guest transactions, or add cross-church Super Admin visibility. It does not alter Pesapal or accounting processing. Its migration is source-only and has **not** been applied to Staging.

The older `public.donations` table is not the active Pesapal path: live Staging has no policies or direct browser privileges on that table, while the current checkout, verification, IPN and Giving History flows use `public.transactions`. Do not recreate legacy donation policies to solve this page's issue.

The old `public.worship_songs` table has broad legacy policy predicates, but direct browser table privileges are absent and the `music-uploads` Storage bucket is absent. Treat this as a dormant legacy surface; any reactivation needs new scoped authorization and Storage review.

**Acceptance before applying PR #43:** test an ordinary signed-in donor reading their own rows and being denied another user's rows; verify a NULL-owner guest transaction is not returned; confirm the Church Admin policy is unchanged; and confirm there are no new anon/write grants. The current PR's Node regression suite passed 263/263 tests, but browser role testing and Preview acceptance remain pending.
