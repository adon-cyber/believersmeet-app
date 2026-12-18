# Platform Finance Ledger — Staging Rollout Gate

**Status: HOLD — preparation only. No rollout approval is recorded by this document.**

- Target: BelieversMeet-Staging
- Supabase project ID: `namosoubpvwbspuczzqj`
- Proposed migrations (ordered; neither is approved):
  1. `20261218133417_platform_finance_ledger_foundation.sql`
  2. `20261218170000_platform_finance_currency_mutation_rpc.sql` (depends on the foundation migration)
  3. `20261218180000_platform_finance_settings_mutation_rpc.sql` (depends on the foundation and uses the same authenticated actor/audit boundary)
  4. `20261218190000_platform_finance_setup_review_rpc.sql` (read-only Super Admin review snapshot; depends on the platform-finance foundation)
- Review PR: [#57 — Platform finance ledger foundation](https://github.com/adon-cyber/believersmeet-app/pull/57)
- Production: explicitly excluded

## 1. Change boundary

This change would create the first private platform-owned finance ledger foundation. It is not church accounting and must not create or post church journals.

The foundation migration creates nine private tables, trigger guards, audit history, RLS policies and server-role table grants. It reuses `public.accounting_currency_catalog`; it must not create a duplicate currency master. Follow-on migrations add typed currency enablement and setup-draft RPCs with user-context HTTP routes; neither is a generic write dispatcher. The setup RPC can only save to `configuration_review` and keeps posting disabled. The fourth migration adds a GET-only, read-only setup review RPC; it cannot approve setup or enable posting.

The migration seeds UGX as the functional currency and leaves posting disabled. It does not ingest live Pesapal or Flutterwave events, reconcile settlements, recognize subscription revenue, process refunds or chargebacks, or provide a Super Admin Finance UI.

This gate does not authorize:
- Applying any migration to shared Staging.
- Any Production database change.
- Merging PR #57 or deploying an application release.
- Enabling posting, creating opening balances, or enabling live provider ingestion.
- Any `migration repair`, destructive SQL, manual table drops, or broad privilege changes.

## 2. Evidence already checked

### Read-only Staging preflight — 18 December 2026

The following findings were obtained without writing to Staging:

| Check | Finding |
|---|---|
| Existing `private` schema | Present; owner is `postgres` |
| Canonical currency catalogue | `public.accounting_currency_catalog` exists |
| Catalogue primary key | `currency_code` |
| Required precision/type/status columns | Present with expected types |
| Valid UGX row | Exactly one current supported currency, exponent 0 |
| Additional sampled supported currencies | Six |
| Existing platform-finance tables | None of the nine names exists |
| Existing platform-finance functions | None found |
| Migration ledger | Version `20261218133417` absent |
| Current `service_role` private-schema USAGE | Not present; migration explicitly grants it |
| Shared Staging writes during review | None |

The migration's named dependency and object-name checks passed against the observed Staging schema. This is structural compatibility evidence, not permission to apply the migration.

### Isolated PostgreSQL 17 and repository checks

- Implementation/test head: `e6e6d8f1fdb5e035b7d53447ee1817dafedc5247`.
- PostgreSQL 17 PR workflow #53: success; migration apply, rollback-only runtime fixture, two-session concurrency test and finance static suite **10/10** passed.
- Repository regression workflow #1643: **400/400** passed.
- Later PR tip `49676dbbb049b6edb6cb8e6ec92c117a244e394d): PostgreSQL 17 PR workflow #56 succeeded, and repository regression workflow #1644 passed **401/401**.
- Documentation-only corrections followed; no migration or finance runtime/test source changed after the implementation/test head.
- The documentation correction workflow must be confirmed green on the final documentation tip before this gate is reconsidered.

No exact-head Vercel Preview deployment or browser acceptance is claimed. The branch deployment was ignored by the Vercel build step and the account reported a daily deployment API limit.

## 3. Mandatory blockers before Staging application

### A. Server authorization and audit actor boundary

**Implemented in three layers on the review branch:**
- `lib/platform-finance-auth.js` validates the bearer token using Supabase Auth, then executes canonical `public.is_super_admin()` through the same user's JWT context.
- `GET /api/platform-finance/access` is a no-store read-only access check and reveals no profile, token, service credential or finance data.
- The typed currency mutation, `public.platform_finance_set_currency_enabled(text, boolean, text)`, changes only the enabled state of an existing currency. The typed setup-draft mutation, `public.platform_finance_update_setup(text, text, integer, integer, text)`, saves legal entity/timezone/fiscal-year/FX-age setup inputs, locks and checks the singleton row, refuses suspended or posted books, and can only set `configuration_review` with posting disabled. Both recheck `auth.uid()` and `public.is_super_admin()` inside PostgreSQL, set audit actor/reason transaction-locally, and grant EXECUTE only to `authenticated`.
- Unit tests cover missing/invalid sessions, Auth/RPC outages, unauthorized users, request-supplied role spoofing and the verified success path.

**Still required before additional finance mutations or any shared Staging rollout:**

1. Every additional mutation RPC must independently re-check `public.is_super_admin()` using the authenticated caller's JWT context. The currency enablement RPC is the first implemented example, not a reusable bypass or generic dispatcher.
2. Derive the actor only from `auth.uid()`; never trust a browser-supplied user ID or role.
3. Set `app.platform_finance_actor_user_id` transaction-locally inside each mutation RPC and perform the corresponding write in that same transaction. The currency RPC follows this pattern; every subsequent write function must be reviewed independently.
4. Keep the actor/reason context inaccessible to arbitrary client SQL; do not add generic SQL or arbitrary-payload execution endpoints.
5. Keep every read/write narrowly scoped, audited and fail closed.
6. Prove maker/checker separation and prohibit self-approval.
7. Exercise the endpoint and mutation RPCs in the exact Preview/Staging test environment after a suitable deployment is available.

The currency mutation fixture exercises role grants, JWT-derived actor attribution, denial paths, idempotency and functional-currency protection. The settings mutation fixture additionally checks typed configuration validation, non-admin/missing-actor denial, forged actor replacement, audit reason, idempotency, invalid timezone rejection, suspended-state refusal and the invariant that posting remains disabled. On exact source head `9a066c5bf76a96e6d14ed482ab5292283ae4ce0b`, the PostgreSQL 17 PR workflow `50341162330` succeeded after applying all three migrations in order, passing both mutation fixtures, the original ledger runtime, the concurrency test and the finance static suite **30/30**. The JavaScript/syntax workflow `50341170897` passed **432/432**. These checks ran only in disposable CI PostgreSQL 17, not shared Staging. Preview/browser acceptance and all remaining mutation paths are still outstanding.

### B. Backup and restore readiness

Before any shared Staging DDL:
- Identify the current Staging recovery point or approved backup.
- Confirm its timestamp and target project.
- Confirm restore readiness using the team's approved recovery process.
- Record who authorized the recovery point.

No backup/restore proof was established by the read-only compatibility queries in this review. Do not infer backup readiness.

### C. Final exact-target preflight

Immediately before a separately approved rollout, recheck:
- Supabase project ID is exactly `namosoubpvwbspuczzqj`.
- Migration version is still absent.
- The nine target table names and associated trigger/function names remain absent.
- The expected UGX catalogue row still exists exactly once.
- No intervening schema or migration-history change has invalidated this review.

If any check differs, stop and reconcile rather than adapting the migration ad hoc.

## 4. Post-application acceptance plan — only after separate approval

If, and only if, the required blockers are resolved and the user explicitly approves this exact migration on this exact Staging project:

1. Apply only the explicitly approved migrations, in dependency order, using the agreed Supabase migration process: foundation `20261218133417_platform_finance_ledger_foundation.sql`, currency RPC `20261218170000_platform_finance_currency_mutation_rpc.sql`, and setup RPC `20261218180000_platform_finance_settings_mutation_rpc.sql` only if each is named in the approval.
2. Confirm migration history records each approved version and no others.
3. Confirm all nine ledger tables are in `private`, with RLS enabled and forced.
4. Confirm deny-all client policies exist and `anon`/`authenticated` have no direct table privileges.
5. Confirm `service_role` receives only the grants declared by the migration and required sequence privileges.
6. Confirm all platform-finance trigger functions use invoker security, an empty `search_path`, and no unintended direct EXECUTE grants.
7. Confirm UGX is the only initially enabled platform currency, setup remains in `setup_required` unless an explicitly approved configuration save moves it to `configuration_review`, and platform posting remains disabled.
8. Confirm no chart-of-accounts records, accounting periods, journals, source events or balances were fabricated by the bootstrap.
9. Run the applicable Supabase security advisors and capture results.
10. Recheck that existing church-owned accounting tables and policies are unchanged.

A failed application must be investigated from the transaction/error output. Do not attempt cleanup with broad `DROP ... CASCADE`, manual migration-ledger edits or `migration repair`.

## 5. Separate approval required

This package is a review aid, not an approval. Before applying, the user must explicitly approve the exact operation, naming:

`APPROVE APPLY migrations 20261218133417_platform_finance_ledger_foundation.sql, 20261218170000_platform_finance_currency_mutation_rpc.sql, 20261218180000_platform_finance_settings_mutation_rpc.sql and 20261218190000_platform_finance_setup_review_rpc.sql to BelieversMeet-Staging project namosoubpvwbspuczzqj only, in that order.`

That approval is still insufficient while backup/restore readiness and exact Preview/browser acceptance remain unresolved. If the approval names only a subset, apply only those exact migrations and only after all blockers are cleared; do not infer approval for a dependent follow-on migration.

## 6. Release boundary

Even after a successful schema rollout, the foundation must remain non-posting and server-only. Currency enablement and saving setup details into configuration review are the only finance mutation workflows implemented in this tranche. Setup approval/readiness and posting enablement remain unavailable; the setup-draft RPC cannot perform them. Periods, accounts, FX, source-event and journal workflows also remain unavailable until their own typed RPCs, maker-checker controls where applicable, authorization/audit checks, Preview acceptance and functional tests pass. Legal-entity configuration, timezone, fiscal calendar, chart-of-accounts design and provider-event/settlement/revenue-recognition workflows also require separate acceptance gates.

Production stays out of scope throughout this work.


## 7. Read-only setup review addition — 18 December 2026

The fourth migration adds `public.platform_finance_get_setup_review()` and `GET /api/platform-finance/review`. The RPC independently checks `auth.uid()` and `public.is_super_admin()`, returns a one-statement summary of setup configuration and operational counts, and exposes at most ten setup audit metadata rows without raw before/after snapshots. It grants EXECUTE only to `authenticated` and does not grant direct access to private finance tables.

This feature is a review surface only. It cannot approve setup, mark setup ready, write approval metadata or enable posting. Its exact-head PostgreSQL 17 and full repository regression checks have passed:

**Latest exact implementation/test head:** `a8fb17a67cd5157a5497d5aa018d5847e787e457`.

- PostgreSQL 17 PR workflow **#108** (run ID `50343392793`) and matching push workflow **#107** (run ID `50343376817`) — **success**. All four migrations applied in order; currency, settings and setup-review rollback-only runtime fixtures passed; the original ledger runtime fixture and two-session posting-concurrency test passed; finance static suite **41 passed, 0 failed**.
- Full repository JavaScript/static regression PR workflow **#1667** (run ID `50343392944`) — **success**, `node --test tests/*.test.cjs` reported **443 passed, 0 failed, 0 skipped**.
- The tested code head includes the final simplification of the review endpoint's generic RPC-error response. PostgreSQL work ran only on disposable PostgreSQL 17. Shared Staging and Production were not changed. No exact-head Vercel Preview deployment or browser acceptance is claimed.

No Staging application is authorized by this addition. Production remains excluded.


## 8. Super Admin review workspace integration — 18 December 2026

The read-only review RPC is now connected to a dedicated **Platform Finance** destination in the Super Admin Control Center. The browser retrieves the current session token and requests `GET /api/platform-finance/review`; it does not query private finance tables or call finance RPCs from the browser. Existing Super Admin authentication is completed before the panel loads, while the API and database RPC independently repeat authorization.

The interface shows setup details, operational summary counts, the server-generated checklist and limited setup-change metadata. It deliberately has no setup-approval or posting-activation actions.

Exact workspace integration head `109eeccb121b0f36862160b21d717f189c4886d2` passed PostgreSQL 17 PR run **#125** (`50344677710`) and push run **#124** (`50344665756`), including all four migrations and finance static tests **41/41**. Full repository PR workflow **#1673** (`50344677780`) passed **451/451** tests, including eight new UI checks. These tests ran in GitHub Actions and disposable PostgreSQL 17; they are not Vercel browser acceptance.

The branch has 12 API function entry points at this point (8 root plus 4 under `api/platform-finance`). The new workspace uses the existing review endpoint and adds no serverless function. No exact-head Preview deployment or browser acceptance is claimed. No Staging or Production changes were made. This remains **HOLD — preparation only**.
