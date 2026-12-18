# Platform Finance Ledger — Foundation Implementation Plan

**Current status (18 December 2026):** The UGX-first private platform ledger foundation now includes reasoned setup submissions, immutable setup-approval history, independent Super Admin approval/rejection and the Super Admin maker/checker workspace. Exact source/test head `504640f5f5f4ccf27ad2f6c240fc0bb200323ae5` passed PostgreSQL 17 PR and push workflows (finance static suite **58/58**, maker/checker rollback-only runtime fixture and ledger concurrency checks) and the repository JavaScript suite (**472/472**). The Staging rollout gate remains HOLD. No shared Staging or Production migration has been applied.
**Date:** 18 December 2026
**Branch:** `work/platform-finance-ledger-20261218`
**Target:** BelieversMeet Staging workflow first; Production excluded.

## 1. Approved direction

- UGX is the initial platform functional currency.
- Additional currencies are supported from the foundation release, not bolted on later.
- Each journal must retain both transaction/native currency and functional currency amounts.
- ISO 4217 currency metadata supplies minor-unit precision; binary floating-point is not permitted for posted monetary values.
- Currency enablement, FX-rate approval and provider collection/settlement capability are three separate controls.
- Functional currency may not be changed through ordinary settings after the first journal is posted.

## 2. Read-only Staging preflight — 18 December 2026

Project: BelieversMeet-Staging (`namosoubpvwbspuczzqj`), PostgreSQL 17.11.0.011.

### Reuse the existing ISO currency catalogue

Staging already has `public.accounting_currency_catalog`, populated by the existing accounting currency catalogue migration. It provides:

- `currency_code` (ISO alpha code; primary currency identifier)
- `iso_numeric_code`
- `currency_name`
- `minor_unit_exponent`
- `iso_item_type`
- `is_current` and `valid_from` / `valid_to`
- `is_platform_supported`
- Import provenance, including source list, publication date and snapshot hash

Read-only samples verified these catalogue entries:

| Code | Currency | Minor-unit exponent |
|---|---|---:|
| UGX | Uganda Shilling | 0 |
| USD | US Dollar | 2 |
| EUR | Euro | 2 |
| KES | Kenyan Shilling | 2 |
| TZS | Tanzanian Shilling | 2 |
| JPY | Yen | 0 |
| KWD | Kuwaiti Dinar | 3 |

All sampled entries were current and marked platform-supported in the catalogue. This is catalogue support only; it does **not** mean every provider is configured to collect or settle each currency.

**Implementation rule:** do not create a duplicate platform ISO catalogue. Platform currency settings should reference `public.accounting_currency_catalog(currency_code)`, and only allow current supported items whose `iso_item_type = 'currency'`. Store the exponent snapshot on each posted source event/journal line so historical accounting is reproducible if catalogue metadata is later corrected.

### Do not reuse church-scoped FX tables as platform books

Staging has `public.accounting_exchange_rates`, but its schema requires `church_id` and records a church-specific base/quote rate, effective date, rate type, source, revision, approval and supersession. The existing FX positions and valuation-run/item tables also require `church_id` and use church accounting periods/accounts.

These objects serve a different legal and authorization boundary. Platform FX records must not be inserted with a fabricated church ID, nor should platform finance inherit church Finance Admin/Accountant policies.

**Implementation rule:** create a platform-owned FX-rate and valuation model in the non-exposed `private` schema. Reuse the ISO catalogue for currency identity/precision, but keep platform exchange rates, period references, valuation snapshots and journals independent.

### Existing ledger separation

- Church accounting objects remain church-owned and require `church_id`.
- Subscription invoices, payments and entitlements remain in the church billing subledger.
- No platform finance accounts, periods, journals, source-event ledger or platform settlement ledger were found.
- The payment candidate migrations are not a reason to place platform subscription receipts into a church donation transaction or church accounting journal.

No Staging schema, migration history or data was changed during this preflight.

## 3. Foundation schema scope

Create the initial private platform ledger in additive, reviewable units. Proposed tables:

| Table | Initial responsibility |
|---|---|
| `private.platform_finance_settings` | Singleton platform accounting setup: legal entity identity, functional currency (seed UGX), fiscal calendar, timezone and posting policy state. |
| `private.platform_finance_currencies` | Platform-specific currency enablement, activation/deactivation actor, timestamp and reason, FK to the shared ISO catalogue. Seed UGX enabled; do not auto-enable every catalogue row. |
| `private.platform_finance_exchange_rates` | Platform base/quote rates, effective date/time, rate type/source/reference, revision, approval and supersession. Positive finite decimal rates only. |
| `private.platform_finance_periods` | Platform-owned periods with open/closed/locked state, close actor/timestamps and period-control metadata. |
| `private.platform_finance_accounts` | Platform chart of accounts: code, label, account type, normal balance, currency policy, system-account marker and active state. |
| `private.platform_finance_source_events` | Immutable, idempotent verified provider/business source events with sanitized evidence and links to customer church/invoice/payment identifiers for traceability only. |
| `private.platform_finance_journals` | Platform-owned journal headers, source link, accounting date/period, functional-currency snapshot and maker/checker/posting lifecycle. |
| `private.platform_finance_journal_lines` | Debit/credit lines with transaction currency/amount, minor-unit snapshot, functional currency/amount, conversion-rate snapshot and line-level account identity. |
| `private.platform_finance_audit_log` | Append-only actor/action/reason/entity log for currency, rate, account, period and journal-control changes. |

Provider settlement batches and subscription revenue-recognition schedules are follow-on tables for their dedicated workflow tranche. The first foundation migration must not pretend that settlements have reconciled or revenue has been recognized.

### Core invariants

1. Ledger ownership is global/platform. Optional `church_id`, invoice ID and payment ID on a source event are traceability references, never journal ownership or access scope.
2. One verified external business event can be accepted once. Unique provider/event/idempotency keys must block duplicate callbacks and imports.
3. Pending, mismatched, unverified or rejected provider results cannot produce a posted receipt journal.
4. Posted journals are immutable. Corrections use linked reversal/replacement journals.
5. Journal header and lines share one platform period and a functional-currency snapshot.
6. Total functional-currency debits equal total functional-currency credits before posting.
7. Each foreign-currency amount is validated against its ISO minor-unit exponent; functional-currency conversion is independently rounded to the functional currency's exponent.
8. FX rate direction is explicit and fixed: `rate_value` means quote-currency units per one base-currency unit. For a foreign-currency journal line, the transaction/native currency is the base and the platform functional currency is the quote. Entry, conversion, posting and reporting must use this same convention.
9. Missing, stale, unapproved or ambiguous FX rates fail closed to a review state; no hidden 1:1 fallback.
10. A posted-journal existence check blocks ordinary changes to functional currency. A true functional-currency transition requires a separate approved conversion/opening-balance process.

## 4. Security model

- Keep all platform financial tables in `private`, not an exposed Data API schema.
- Enable RLS on every private ledger table as defence in depth.
- Grant no direct table privileges to `anon` or `authenticated`; do not make a client-facing policy that exposes platform books.
- Keep privileged mutation and posting paths server-only. The Vercel API must authenticate the session and verify canonical Super Admin authorization before calling any platform-finance server operation.
- Super Admin read/review access must use narrowly shaped server endpoints or guarded RPCs; never send provider credentials or raw private tables to the browser.
- Use `SECURITY DEFINER` only when the operation requires it, pin `search_path = ''`, schema-qualify all objects, revoke default `PUBLIC` execution, and grant execution only to the intended role. Authorization must be checked inside the privileged boundary, not only in the UI.
- Maker and checker identities must differ for manual journals, FX-rate approvals, material adjustments and period close.
- Use append-only audit records for actor, action, reason, before/after state and related source/journal IDs.
- Review Supabase security advisors after the migration, distinguishing intentional private-table RLS-without-client-policies from accidental exposure or overbroad function execution.

## 5. First chart-of-accounts seed proposal

The accountant must confirm account numbering and legal-entity treatment before any posting is enabled. A starter chart can reserve distinct codes for:

- Provider clearing — Pesapal
- Provider clearing — Flutterwave
- Bank/cash accounts, by actual platform bank account and currency
- Deferred subscription revenue / contract liability
- Recognized subscription revenue
- Payment-processing fee expense
- Refunds/chargebacks payable or receivable, as applicable
- Realized FX gain/loss
- Unrealized FX gain/loss

Do not seed fabricated bank accounts, balances or live provider settlement records. System account mappings must be validated before source-event posting is enabled.

## 6. Validation gates

### Disposable PostgreSQL 17 runtime

- Apply the exact migration chain to a disposable PostgreSQL 17 database only.
- Confirm all tables are in `private`, RLS is enabled, and anon/authenticated have no table privileges.
- Confirm service/server roles receive only the access explicitly required by the implemented RPC/API pattern.
- Confirm catalogue FK and seed UGX at exponent zero; test USD/EUR/TZS two-decimal, JPY zero-decimal and KWD three-decimal amounts.
- Test enabled versus disabled currencies and reject obsolete, unsupported or non-currency catalogue rows.
- Test positive FX rate, explicit rate direction, approval/supersession, missing/stale rate failure and historical snapshot stability.
- Test platform ledger rows cannot be scoped or read via church accounting roles.
- Test period locks, functional-currency immutability after first posting, journal balance, maker-checker separation and posted-journal immutability.
- Check every RPC's effective EXECUTE privileges and run Supabase security advisors against the disposable target if available.

### Shared Staging

No shared Staging migration is authorized by this branch creation or documentation work. Before any Staging rollout, compare the exact migration against live schema and migration history, back up and verify restore readiness, review the SQL and security model, and obtain explicit rollout approval.

### Production

Production is expressly out of scope.

## 7. Validation evidence — 18 December 2026

### Source-tested implementation head

**Implementation/test head:** `e6e6d8f1fdb5e035b7d53447ee1817dafedc5247`

- PostgreSQL 17 PR workflow **Platform Finance Ledger PostgreSQL 17 Runtime**, run **#53** (run ID `50333228448`) — **success**. The migration applied to disposable PostgreSQL 17; the rollback-only runtime fixture and two-session posting-concurrency test passed; the finance static suite completed **10 passed, 0 failed**.
- Matching PostgreSQL 17 push workflow **#52** (run ID `50333223909`) — **success**.
- Repository JavaScript/syntax PR workflow **#1643** — **success**, **400 passed, 0 failed**.
- The migration, runtime fixture, concurrency test and finance static test source were not changed by the following documentation-only commits.

### Latest PR-tip validation before this documentation correction

**PR head at verification:** `49676dbbb049b6edb6cb8e6ec92c117a244e394d`

- PostgreSQL 17 PR workflow **#56** (run ID `50333540191`) — **success**. The exact branch snapshot applied the migration to disposable PostgreSQL 17, passed the rollback-only runtime fixture, passed the two-session concurrency test and completed the static finance suite.
- Repository JavaScript/syntax PR workflow **#1644** (run ID `50333540260`) — **success**, **401 passed, 0 failed, 0 skipped**.
- This PR tip contained documentation-only changes after implementation/test head `e6e6d8f`; application migration and runtime test sources remained unchanged.
- No exact-head Vercel Preview deployment is claimed. The branch deployment was ignored by the configured Vercel build step, and the Vercel account also reported its daily deployment API limit. Browser acceptance remains outstanding.

### Read-only shared Staging compatibility review — 18 December 2026

Project: BelieversMeet-Staging (`namosoubpvwbspuczzqj`).

- The required `public.accounting_currency_catalog` exists. Its primary key is `currency_code`; the required `minor_unit_exponent`, `iso_item_type`, `is_current` and `is_platform_supported` columns have the expected types.
- Exactly one current, supported UGX currency row exists with `iso_item_type = 'currency'` and exponent `0`. Six sampled additional currencies were present as current, supported currency catalogue entries.
- None of the nine `private.platform_finance_*` tables or matching private finance functions exists.
- Migration version `20261218133417` is absent from Staging migration history.
- The existing `private` schema is owned by `postgres`. The migration explicitly grants `service_role` schema usage and the intended table privileges; it does not rely on current Staging `service_role` schema usage.
- The migration's object names and canonical catalogue dependency are structurally compatible with the observed Staging schema. This is a read-only compatibility finding, not rollout approval or proof of the future Vercel authorization boundary.

No shared Staging schema, data, privileges, or migration history was changed during this review. Production was not accessed or changed.

These results validate the **schema foundation** in an isolated PostgreSQL 17 fixture and confirm its named dependencies are present in Staging. They do not validate live provider callbacks, the production Super Admin authorization boundary through a Vercel API, settlement reconciliation, deferred revenue recognition, refunds/chargebacks or browser UI. Those remain follow-on acceptance gates.

## 8. Migration generation and local synchronization

The user generated the canonical migration with `npx --yes supabase@3.6.0 migration new platform_finance_ledger_foundation` in the isolated worktree. The generated filename is `20261218133417_platform_finance_ledger_foundation.sql`; the timestamp was not invented. The completed SQL, static test, preflight fixture, runtime fixture and PostgreSQL 17 workflow are now committed on this branch.

Local synchronization was confirmed on 18 December 2026 in the isolated worktree: `git pull --ff-only` fast-forwarded from `b4d0c25` to `49676db` (seven project files changed). The local branch is aligned with `origin/work/platform-finance-ledger-20261218`; `git status --short --branch` showed no modified or staged project files, and `git diff --check` returned no errors. The original zero-byte CLI scaffold remains preserved as the sole untracked file, `supabase/migrations/20261218133417_platform_finance_ledger_foundation.sql.generated-empty-backup`. Keep it temporarily, do not commit it, and remove it only after the latest committed migration and fixtures have been inspected locally and the user is satisfied that synchronization is complete.

Do not run `db push --remote`, `migration repair --remote` or any Supabase hosted mutation as part of local synchronization. The shared Staging database remains unchanged; its rollout requires separate exact-schema review and explicit approval.


## 9. Integrity hardening pass 2 — exact head `e6e6d8f1fdb5e035b7d53447ee1817dafedc5247`

The second source-review pass addressed the journal-line ownership, FX recovery, posting concurrency and audit-actor attribution gaps.

- **Journal-line parent identity:** updates cannot change `journal_id`. The PostgreSQL 17 runtime fixture attempts to move a line from a submitted journal to a different draft journal and asserts rejection.
- **Recoverable FX revision lineage:** revision numbers are allocated monotonically under a transaction-scoped advisory lock for each currency pair/date/rate type. Only one pending replacement may reference an approved rate. An approved rate may be superseded only after its replacement is submitted. If that replacement is rejected, an AFTER trigger restores the prior approved rate in the same transaction. Rejected initial-rate attempts no longer permanently consume the first approved revision path; a later revision can recover.
- **Posting concurrency:** posting locks referenced accounts, currencies and FX rows in deterministic order, and locks linked source-event evidence before its final verification check. Journal-line authoring also takes shared locks on its account and referenced FX row.
- **Audit actor context:** audit capture now prefers transaction-local `app.platform_finance_actor_user_id`, falling back to `request.jwt.claim.sub`. The runtime fixture sets the explicit actor context and verifies that the resulting audit row records the expected checker identity. The future server mutation boundary must set this value only after it has authenticated the session and verified the canonical Super Admin authorization.
- **Two-session PostgreSQL test:** a separate CI script starts two independent `psql` sessions. One session holds an account row lock and deactivates the account; the posting session waits, sees the committed inactive account, and rejects posting. The fixture verifies that the journal remains approved and unposted.

### Exact-head validation evidence

- PostgreSQL 17 PR workflow **Platform Finance Ledger PostgreSQL 17 Runtime**, run **#53** (run ID `50333228448`) — **success**. The migration applied, the rollback-only runtime fixture passed, the independent two-session posting concurrency test passed, and the platform finance static suite completed **10 passed, 0 failed**.
- Matching PostgreSQL 17 push workflow **Platform Finance Ledger PostgreSQL 17 Runtime**, run **#52** (run ID `50333223909`) — **success**.
- Staging JavaScript/syntax PR workflow **#1643** — **success**, **400 passed, 0 failed**.
- The source-level audit actor test does not constitute acceptance of the future Vercel API authorization boundary. The API must set the actor context in the same database transaction as the mutation after verifying Super Admin authority.
- No exact-head Preview deployment is claimed. Vercel's branch Ignore Build Step cancels the deployment candidate; browser acceptance remains outstanding.
- No shared Supabase Staging schema or migration history was changed. Production remains untouched. The preserved zero-byte CLI scaffold backup remains untracked and excluded from the PR.

The local worktree is now synchronized through the documentation tip recorded above. Retain the generated-empty backup until the committed migration and fixtures have been inspected locally and the user confirms it can be removed.


## 10. Server-side Super Admin HTTP authorization guard

A reusable fail-closed guard and a read-only authorization endpoint have been added on this branch:

- `lib/platform-finance-auth.js` validates the bearer token using the server Supabase Auth client, then calls the canonical `public.is_super_admin()` RPC through a request-scoped client carrying the same user's JWT.
- The canonical database function checks the platform-admin allowlist and the active, unblocked Super Admin profile. The helper does not trust `user_id`, `role` or any authorization claim from the request body or query.
- The service-role client is used only to validate the session and is not returned to the route handler.
- `GET /api/platform-finance/access` provides a minimal no-store access check and returns only `{ authorized: true }` after the database authorization check succeeds. It exposes no profile, email, JWT, service key or finance data.
- `tests/platform-finance-auth.test.cjs` covers bearer parsing, missing and invalid sessions, Auth/RPC outages, denied non-admin users, request-supplied role spoofing, and the successful user-context path.

**Scope of this HTTP guard:** the access endpoint itself is authorization-only/read-only. It does not read or mutate finance ledger records and does not set the audit actor. The following typed currency RPC is the first separate database mutation boundary. Every additional finance mutation must follow the same transaction-scoped authorization and actor-attribution pattern; no generic client-supplied SQL or arbitrary payload dispatcher is permitted.

The Staging rollout remains on HOLD. Exact-head CI for the first typed currency mutation has passed, but Preview/browser acceptance, all remaining mutation paths and backup/restore readiness remain separate prerequisites.


## 11. First typed platform-finance mutation RPC — currency enablement

The first database-backed write boundary is deliberately narrow:

- `public.platform_finance_set_currency_enabled(text, boolean, text)` changes only the enablement state of an already-provisioned currency row.
- It requires a non-null `auth.uid()` and independently rechecks `public.is_super_admin()` inside PostgreSQL. No actor ID or role parameter exists.
- The function is `SECURITY DEFINER`, owned by `postgres`, and pins `search_path = ''`. Its execute privilege is revoked from `PUBLIC`, `anon` and `service_role`, and granted only to `authenticated`.
- It locks the target currency row, validates the code/state/reason, and keeps the existing guard trigger responsible for canonical-catalogue validation and protection against disabling the functional currency.
- It sets `app.platform_finance_actor_user_id` and `app.platform_finance_reason` with transaction-local scope, then performs the mutation in the same transaction. The existing audit trigger records the verified JWT actor and typed reason.
- Repeated requests that do not change state are idempotent and do not create duplicate audit rows.
- `POST /api/platform-finance/currency` validates a strict typed payload and calls only this RPC through the same request's user-JWT context. The database still rechecks authority; HTTP authorization is not the sole control.

This is the first mutation slice only. It does not implement currency catalogue reads, settings, period lifecycle, chart-of-accounts maintenance, FX lifecycle, source-event ingestion or journal workflows. It does not enable posting. ### Exact-head validation — 18 December 2026

At source head `cd5c84ec55ecdda6f1adccbb586c86093f14d837`:

- PostgreSQL 17 PR workflow run `50340000657` — **success**. Both migrations applied to disposable PostgreSQL 17; the currency RPC runtime fixture, original ledger runtime fixture, two-session posting-concurrency test and combined static suite all passed. The static suite reported **19 passed, 0 failed**.
- Matching PostgreSQL 17 push workflow run `50339990663` — **success** on the same commit.
- JavaScript/syntax PR workflow run `50340000614` — **success**, **421 passed, 0 failed**.
- The currency mutation runtime fixture rolled back all synthetic state. It verified the database role grants, non-admin denial, missing-actor denial, JWT-derived audit actor overriding a forged session GUC, typed audit reason, idempotent no-op behavior and rejection of disabling UGX.

No exact-head Vercel Preview deployment or browser acceptance is claimed. Shared Staging remains on HOLD; Production remains out of scope.


## 12. Controlled platform accounting setup draft RPC

The next typed mutation is limited to saving initial setup inputs:

- `public.platform_finance_update_setup(text, text, integer, integer, text)` accepts a legal entity name, IANA timezone, fiscal-year start month, optional FX rate maximum age and a mandatory change reason.
- It requires `auth.uid()` and independently checks `public.is_super_admin()` inside PostgreSQL. The actor ID, role, functional currency, setup status and posting flag are not caller-supplied arguments.
- The function is `SECURITY DEFINER`, owned by `postgres`, pins an empty `search_path`, and grants EXECUTE only to `authenticated`.
- It locks the singleton settings row before checking for posted journals. It refuses changes while setup is suspended or after any journal has posted.
- It sets the transaction-local audit actor and reason from the verified JWT and typed reason, then updates the settings in the same transaction.
- Every successful non-no-op save is forced to `configuration_review` with `posting_enabled = false`. The RPC cannot approve setup, activate posting or change functional currency. An identical save while already under review is idempotent.
- The HTTP route is `POST /api/platform-finance/settings`; it calls only the typed RPC through the user's JWT context.

The RPC is a configuration draft/save operation, not approval to enable posting. A separate review/approval operation with independent controls is required before `setup_status = 'ready'` could ever be allowed. The disposable PostgreSQL 17 workflow now applies this migration after the foundation and currency RPC migrations and runs a rollback-only settings runtime fixture. Shared Staging remains on HOLD and Production remains out of scope.


## 13. Exact validation — first two typed mutation workflows

**Validated source head:** `9a066c5bf76a96e6d14ed482ab5292283ae4ce0b`.

- PostgreSQL 17 PR workflow run `50341398913` — **success** on the latest documentation head `c61c90482335484284b3e043c6588a7c1cf45355`. It created the isolated Supabase-compatible roles/catalogue fixture, applied the foundation, currency RPC and settings RPC migrations in order, ran both rollback-only mutation fixtures, ran the original ledger runtime fixture, ran the two-session posting concurrency test and passed the combined static suite **30/30**.
- Matching PostgreSQL 17 push workflow run `50341390270` — **success** on the same documentation head; runtime and test sources are identical to validated code head `9a066c5bf76a96e6d14ed482ab5292283ae4ce0b`.
- The settings mutation runtime fixture passed its typed-input/security/audit checks and rolled back all synthetic setup and audit changes. It verified non-admin denial, missing-actor denial, forged actor replacement, audit reason, no-op idempotency, invalid timezone rejection, suspension protection, and that posting remained disabled.
- The currency mutation runtime fixture passed, including function grants, JWT-derived actor attribution, idempotency and protection of UGX as functional currency.
- Combined finance static regression suite: **30 passed, 0 failed**.
- JavaScript/syntax PR workflow run `50341398869`: **success**, **432 passed, 0 failed** on the same documentation head.
- No Vercel Preview deployment or browser acceptance is claimed for this commit. CI used only an ephemeral PostgreSQL 17 service. Shared Staging and Production were not modified.

The next security boundary is separate setup review/approval. This draft-save RPC cannot set `setup_status = 'ready'`, switch `posting_enabled` on, change the functional currency, or approve itself. Period/account/FX/source-event/journal operations remain unimplemented.


## 14. Read-only platform accounting setup review

A fourth, read-only database boundary now provides the Super Admin review snapshot without exposing the private schema through PostgREST:

- Migration: `20261218190000_platform_finance_setup_review_rpc.sql`.
- RPC: `public.platform_finance_get_setup_review()`; it requires a signed-in actor from `auth.uid()` and rechecks `public.is_super_admin()` inside PostgreSQL.
- The function is owned by `postgres`, uses `SECURITY DEFINER` with an empty `search_path`, revokes execution from `PUBLIC`, `anon` and `service_role`, and grants execution only to `authenticated`. Authenticated users still receive no direct private-table privileges.
- The function is read-only. Its single-statement snapshot returns the current setup fields, canonical functional-currency validation, aggregate counts for enabled currencies/accounts/periods/approved FX rates/posted journals, explicit review checks, and at most ten recent setup audit entries containing only timestamp, actor UUID, action and reason.
- Raw audit `before_data` / `after_data`, provider payloads, account rows, journal rows, credentials and user profiles are not returned.
- The snapshot explicitly reports that setup approval and posting activation are unavailable. This read endpoint cannot set `ready`, write approval metadata or enable posting.
- `GET /api/platform-finance/review` first validates the bearer session and Super Admin allowlist, then calls only this RPC through the same user's JWT context. It is no-store and masks private database diagnostics.
- Disposable PostgreSQL 17 runtime coverage verifies role grants, no direct table grants, non-admin and missing-actor rejection, the UGX baseline, read-only audit behavior, safe audit metadata, and reflection of a submitted setup draft. HTTP and static tests cover endpoint method/auth/response handling and the non-mutating boundary.

The PostgreSQL 17 workflow now applies this migration after the foundation, currency and settings migrations and runs the new rollback-only review fixture. Shared Staging remains on HOLD and Production remains out of scope.

**Latest exact implementation/test head:** `a8fb17a67cd5157a5497d5aa018d5847e787e457`.

- PostgreSQL 17 PR workflow **#108** (run ID `50343392793`) and matching push workflow **#107** (run ID `50343376817`) — **success**. All four migrations applied in order; currency, settings and setup-review rollback-only runtime fixtures passed; the original ledger runtime fixture and two-session posting-concurrency test passed; finance static suite **41 passed, 0 failed**.
- Full repository JavaScript/static regression PR workflow **#1667** (run ID `50343392944`) — **success**, `node --test tests/*.test.cjs` reported **443 passed, 0 failed, 0 skipped**.
- The tested code head includes the final simplification of the review endpoint's generic RPC-error response. PostgreSQL work ran only on disposable PostgreSQL 17. Shared Staging and Production were not changed. No exact-head Vercel Preview deployment or browser acceptance is claimed.




## 15. Super Admin Platform Finance review workspace

The read-only setup snapshot is now integrated into the dedicated Super Admin Control Center:

- Added a separate **Platform Finance** destination under the dedicated Super Admin Administration menu, with a responsive review panel in `super-admin.html`. This is not the ordinary church Admin Console.
- The panel shows the legal entity, functional currency and ISO validation, timezone, fiscal-year start, FX freshness policy, setup state and posting state. It also displays enabled/provisioned currency totals, active account count, open periods, approved FX-rate count, posted-journal count, the database-generated review checklist and up to ten recent setup audit metadata entries.
- `js/super-admin-platform-finance.js` is loaded by the Super Admin page. `js/super-admin.js` invokes it only after the existing signed-in session, canonical `public.is_super_admin()` allowlist check and Super Admin profile check have succeeded.
- The browser obtains the current access token from Supabase Auth and calls only `GET /api/platform-finance/review` using same-origin credentials and `cache: no-store`. It does not query `private` tables or call platform-finance RPCs directly. The server endpoint and PostgreSQL RPC repeat authentication/authorization at their own boundary.
- Server-returned values and audit reasons are rendered with DOM `textContent`, not HTML interpolation. The interface intentionally does not display actor UUIDs, raw before/after audit data or provider payloads.
- A clear read-only notice explains that setup approval and journal posting cannot be performed in this panel. No approval, setup-ready or posting-activation control was added.
- Eight dedicated UI regression tests protect menu placement, the read-only boundary, script wiring, authorization order, no-store same-origin fetch, absence of mutation methods, safe text rendering and responsive styling.

### Exact-head validation — 18 December 2026

**Latest validated workspace integration head:** `109eeccb121b0f36862160b21d717f189c4886d2`.

- PostgreSQL 17 PR workflow **#125** (run ID `50344677710`) and matching push workflow **#124** (run ID `50344665756`) — **success**. All four finance migrations applied in order; currency, settings and setup-review runtime fixtures passed; ledger foundation and two-session posting concurrency passed; finance static tests **41 passed, 0 failed**.
- Full repository JavaScript/static regression PR workflow **#1673** (run ID `50344677780`) — **success**, **451 passed, 0 failed, 0 skipped**. This includes the eight new Super Admin Platform Finance UI regressions.
- The `api` tree currently contains 8 root API entrypoint files plus 4 `api/platform-finance` entrypoints (12 total). The UI integration adds browser JavaScript only and does not add another Vercel API function. Any future serverless route additions must account for the current 12-function deployment ceiling.
- No exact-head Vercel Preview deployment or browser acceptance is claimed. Shared Staging and Production were not modified. The Staging rollout gate remains HOLD.


## 16. Independent maker/checker setup approval — 18 December 2026

The fifth migration, `20261218200000_platform_finance_setup_maker_checker_approval.sql`, adds an independent, immutable approval workflow for the platform finance setup configuration.

### Maker submission

- The existing `POST /api/platform-finance/settings` endpoint now supports the typed `submit` action (the existing payload shape remains backward compatible) and requires a reason.
- The database submission RPC independently checks `auth.uid()` and canonical `public.is_super_admin()`, updates the singleton configuration into `configuration_review`, and creates a pending snapshot containing the maker, timestamp, legal entity, functional currency, IANA timezone, fiscal-year month, optional FX age and change reason.
- A partial unique index permits only one pending setup submission. Repeating an identical pending submission returns the same request instead of creating a duplicate. Only the original maker may revise their own pending submission, which supersedes that maker's prior immutable snapshot and creates a new revision. A different Super Admin cannot overwrite or replace a maker's pending request: the checker must approve or return it first. The database enforces this restriction, and the workspace disables the setup form for a checker while another maker's request is pending.
- Setup changes remain blocked for suspended setup and once platform journals have been posted. Functional currency remains immutable through this settings form.

### Independent checker decision

- The same existing settings endpoint dispatches only to the typed `platform_finance_approve_setup(uuid,text)` or `platform_finance_reject_setup(uuid,text)` RPC for the corresponding action. No new Vercel function entry point was added.
- Both decision RPCs re-check the authenticated actor and canonical Super Admin allowlist inside PostgreSQL, lock the settings and request rows, verify that the pending snapshot still matches the active configuration, require a checker different from the maker, and require a 1–500 character decision reason.
- A maker cannot approve or return their own submission. Only a pending snapshot can receive one final decision. A checker cannot submit a replacement configuration over another maker's pending item; only the original maker may revise their own pending item. Submitted values, maker identity, timestamp and reason are immutable; decision metadata is also final. Approval/rejection events are appended to the private audit log with the database-verified actor and reason.
- Approval changes the configuration state to `ready` only after checking the legal entity, supported enabled functional currency, IANA timezone and fiscal-year month. It explicitly retains `posting_enabled = false`. Approval does not seed or create accounts, periods, opening balances, provider events or journals.
- Rejection leaves setup in `configuration_review`, records feedback and allows the maker to submit a new revision after addressing the feedback. It does not activate posting.

### Super Admin workspace

- The separate Platform Finance workspace now contains the maker submission form and checker decision panel. The browser calls the existing same-origin, no-store review and settings endpoints with the current Supabase session token; it does not access private tables or invoke finance RPCs directly.
- Review data enables decision buttons only when the database confirms the viewer is a different Super Admin from the maker and a pending request exists. The browser additionally requires a decision reason. PostgreSQL independently enforces these conditions; the UI is not the security boundary.
- The server review response exposes the pending request ID and viewer-relative booleans, but does not return raw maker/checker UUIDs. User-supplied reasons and other returned values are rendered using DOM `textContent`.
- The existing Super Admin authorization path controls when the controller loads the review. The controller attaches form handlers separately but does not issue a pre-authorization review request.
- Configuration approval is distinct from any future posting activation or provider-ingestion release gate. No posting activation control is present.

### Exact source/test validation — 18 December 2026

**Exact validated source/test head:** `504640f5f5f4ccf27ad2f6c240fc0bb200323ae5`.

- PostgreSQL 17 PR workflow **#178** (run ID `50349020588`) and matching push workflow **#177** (run ID `50349012043`) — **success**. All five migrations applied in order on disposable PostgreSQL 17. The maker/checker rollback-only fixture, including the guard that prevents a checker from replacing another maker's pending request, passed; the existing ledger runtime and two-session posting-concurrency checks passed; the finance static suite reported **58 passed, 0 failed, 0 skipped**.
- Full repository JavaScript/static PR workflow **#1698** (run ID `50349020503`) — **success**, **472 passed, 0 failed, 0 skipped**. This includes typed submit/approve/reject API tests, maker/checker UI and authorization-loading tests, checker form-lock tests and browser-controller syntax validation.
- The tests ran only in GitHub Actions and disposable PostgreSQL 17. They do not constitute Vercel Preview deployment or browser acceptance.
- The `api` tree remains at 12 Vercel function entry points (8 root API files and 4 under `api/platform-finance`); this tranche reuses the existing settings endpoint.
- The fifth migration has not been applied to shared Staging. Production was not accessed or changed. The separate Staging rollout gate remains **HOLD — preparation only**.
