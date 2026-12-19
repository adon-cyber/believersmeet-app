# Staging feature rollout readiness — 19 December 2026

## Current decision

**No shared Staging or Production migration is authorized by this report.** This is a read-only source/catalog review. The migration gaps are real; the existing application work should be preserved. Prepare the approved feature migrations as separate reviewed units, and retain PR #63 as Draft.

## 1. Subscription Checkout and Renewal

**Database state:** 2/10 expected objects present; 8/10 absent.

### Existing prerequisites
- All 61 columns actually referenced by `20261218110000_church_subscription_checkout_and_renewal.sql` were found across `churches`, `profiles`, `church_subscriptions`, `church_invoices`, `church_payments` and `subscription_price_catalog`.
- The absent `subscription_price_catalog.included_members` column was included in an initial broad inventory but is not referenced by the candidate migration.
- All four base billing tables have RLS enabled. Read-only ACL checks found no direct `anon` or `authenticated` SELECT/INSERT privileges on those billing tables.
- The existing `private.church_has_subscription_entitlement(uuid,timestamptz)` and `public.get_my_subscription_entitlement()` definitions have `search_path=''`, owner `postgres`, and no `anon` execution; the public member RPC is executable by `authenticated` only.

### Candidate migration security review
- 9/9 routines are `SECURITY DEFINER` and have an empty `search_path`.
- The migration assigns all 9 routine owners to `postgres` and explicitly revokes broad execution.
- 4 client RPCs are granted to `authenticated`: overview, begin checkout, entitlement read, and own-attempt read.
- 4 backend settlement/lease RPCs are granted to `service_role` only: claim, finalize, fail and settle payment. The private entitlement helper has no client execution grant.
- The private checkout-attempt table enables and forces RLS and revokes all table privileges from `PUBLIC`, `anon`, `authenticated` and `service_role`.
- Pending or failed payment states do not extend or replace current subscription access; the successful settlement path is backend-only.

### Product-flow verification
- The release source includes `subscriptions.html` and `js/subscriptions.js`.
- The page submits to `/api/subscription-checkout`, then navigates to the BelieversMeet-owned `payment-checkout.html` page.
- `payment-checkout.html` embeds the Pesapal payment form in an iframe; the app validates the Pesapal hostname/path and `OrderTrackingId`, checks the signed-in Church Admin's own checkout attempt, and calls `/api/subscription-verify` for server-side provider verification.
- This is the inbuilt branded checkout requested; the source does not send the user to a separate Pesapal page.

### Remaining gate
- The fail-closed migration preflight is now implemented in Draft PR #67: https://github.com/adon-cyber/believersmeet-app/pull/67. It checks the postgres owner, Supabase roles/schemas/Auth helpers, all required base relations and billing columns, the private target-table conflict, the five-table RLS/no-direct-browser-access baseline, and the paired entitlement-helper state.
- Exact-head CI on PR #67's branch passed: subscription static contract **7/7**, full repository Node suite **504/504**, expected rejection on an intentionally incomplete PostgreSQL database, and the positive PostgreSQL 17 subscription checkout/prepayment/settlement runtime fixture.
- Readiness: **source/product and migration preflight checks ready for review; shared Staging apply remains held for backup/recovery review and separate explicit authorization.**

## 2. Benevolence W1/W2

**Database state:** 0/33 expected objects present. The migration exists on PR #63's Draft head, not the Preview base.

### Preflight and security review
- The read-only Staging preflight found the required `churches`/`profiles` source columns, installed `pgcrypto` and `uuid-ossp`, and existing `private` schema.
- No conflicting Benevolence table or RPC names were found.
- The candidate contains 11 private tables; all 11 enable RLS and FORCE RLS.
- All 11 tables are included in explicit `REVOKE ALL` from `PUBLIC`, `anon`, `authenticated` and `service_role`.
- The candidate contains 22 routines: 21 `SECURITY DEFINER` and one invoker/trigger helper. All 22 use an empty `search_path` and are assigned to owner `postgres`.
- The public RPC layer grants 16 user-facing operations to `authenticated`; private implementation helpers are not exposed to API roles.

### Workflow and acceptance gates
- Intake is disabled by default. Enabling requires an approved church, configured consent notice/version, a permitted retention period, assigned active Pastor/Assessors as applicable, and a working retention purge scheduler.
- PR #63 documents exact-head CI acceptance: 503/503 repository Node tests, Benevolence frontend/legal/security tests, and PostgreSQL 17 W1/W2 runtime fixtures passed. The feature's disposable PostgreSQL runtime fixture rolls back; it did not alter shared Staging.
- The Preview mirror delivered static assets, but authenticated role-by-role browser acceptance is still incomplete pending a separately authorized shared Staging rollout.
- Readiness: **candidate has strong static/runtime/preflight evidence; eligible for a separately authorized Staging rollout after backup/restore review and final preflight. Do not enable church intake as part of schema installation.**

## 3. Event Guest / Manual Payment

**Database state:** 6/26 expected objects present; 20/26 absent. All 30 external table/function dependencies enumerated from the candidate were found in Staging.

### Source review
- 4 private extension tables are created; 22 routines are defined.
- All 22 routines use `search_path=''`; 19 are `SECURITY DEFINER`, while three trigger-maintenance functions are invoker functions.
- The 4 private tables enable RLS and revoke table access from `PUBLIC`, `anon` and `authenticated`.
- The migration begins by changing `public.event_ticket_orders.buyer_user_id` from NOT NULL to nullable. The live Staging column is currently NOT NULL, so this is a real schema change required for guest orders.
- The migration header still labels it **Development-only** and asks for isolated-DB validation. It has no explicit fail-closed preflight block, even though its PostgreSQL 17 runtime fixture is reported as passing on the current PR #63 head.
- Readiness: **hold for a Staging-specific SQL hardening/review pass**: add explicit dependency/column/constraint preflight, document the buyer identity nullability change and its rollback implications, and re-check maker-checker/transaction reconciliation before authorizing application.

## 4. Pastoral Care

**Database state:** 0/26 expected objects present.

The source keeps intake disabled by default and requires consent text/version, retention configuration, an assigned active Pastor and a successful retention-purge heartbeat. Treat it as a separate release candidate; do not bundle it with Subscription Checkout or Benevolence, and do not create real pastoral records during schema acceptance.

## 5. Recommended staged sequence

1. Add and test the Subscription Checkout fail-closed migration preflight.
2. Complete backup/restore review for the Staging project and preserve the current ledger snapshot.
3. Obtain explicit Staging authorization before running any migration. Apply Subscription Checkout as its own unit, then verify its eight missing objects, grants, payment state transitions and invoice/subscription dates.
4. Separately authorize and apply Benevolence W1/W2. Verify all 33 objects, FORCE RLS, ACLs and intake-disabled state. Run authenticated role acceptance for Member, Church Admin, Coordinator and Assessor without enabling live intake.
5. Keep Event Guest/Manual Payment on hold until its Staging-specific preflight and schema-change review are complete. Keep Pastoral Care separate behind its retention/legal gates.
6. Complete authenticated Preview/browser acceptance on the integrated release line. Keep PR #63 Draft until all release gates are satisfied.

## 6. Protected state and references

- Staging: `namosoubpvwbspuczzqj` (`BelieversMeet-Staging`), ledger latest `20261218094850`.
- Recovery branch: `work/recovery-staging-migration-sources-20261219`.
- Source recovery commit: `8f68f37f55726b19341dba4a0c9796eca2fb3f73`.
- Migration classification report: `docs/STAGING_MIGRATION_SOURCE_CLASSIFICATION_20261219.md`.
- PR #63: `https://github.com/adon-cyber/believersmeet-app/pull/63` — remains Draft, open and unmerged.
- No Staging migration apply, repair, `db push`, or DDL was executed for this readiness review. Production was not touched.