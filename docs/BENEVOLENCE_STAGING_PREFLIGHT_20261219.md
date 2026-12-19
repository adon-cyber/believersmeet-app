# Benevolence W1/W2 — Staging Read-Only Preflight

**Checked:** 19 December 2026 (Africa/Kampala)  
**Target:** BelieversMeet Staging Supabase project  
**Method:** Read-only catalog, privilege, migration-history and Supabase Advisor queries  
**Result:** Source prerequisites match the migration preflight. No Benevolence objects are installed. This report does not authorize a shared migration or feature activation.

## 1. Existing source-table contract

The live Staging catalog confirms the columns used by the W1/W2 migration preflight:

| Source object | Column | Live type |
|---|---|---|
| `public.churches` | `id` | `uuid` |
| `public.churches` | `status` | `text` |
| `public.profiles` | `id` | `uuid` |
| `public.profiles` | `church_id` | `uuid` |
| `public.profiles` | `status` | `text` |
| `public.profiles` | `is_blocked` | `boolean` |
| `public.profiles` | `role` | `text` |
| `public.profiles` | `display_name` | `text` |
| `public.profiles` | `full_name` | `text` |

The `pgcrypto` extension (1.3) and `uuid-ossp` extension (1.1) are installed. The migration uses `pg_catalog.gen_random_uuid()`; no new extension install is required.

The `private` schema already exists. Its current schema-level USAGE privileges are: `authenticated = true`, `anon = false`, `service_role = false`. The Benevolence migration does not alter these existing schema-level grants.

## 2. Object-conflict check

Read-only catalog checks found:

- No `private.benevolence_*` tables.
- No `public.benevolence_*` RPCs.
- No matching W1/W2 private helper functions.
- No existing Benevolence table or function names that conflict with the candidate.

This agrees with the migration's explicit "already exists" preflight. It must still be reviewed against the database immediately before any future apply because the live schema can change.

## 3. Migration-history alignment

The live Staging migration ledger reports:

- **108 applied migration records**
- Latest recorded version: `20261218094850`
- Two applied migration versions begin with `20261218`

The source branch `preview/full-feature-acceptance-20261218` contains 177 migration files. Of those files, the only version later than the current Staging maximum is:

- `20261218110000_church_subscription_checkout_and_renewal.sql`

The difference between the source-file count and the live ledger must not be interpreted as 69 simple unapplied migrations. Earlier branch recovery/provenance work identified historical source-only and alternative migration files. Continue the migration-history reconciliation before any integrated shared Staging rollout. In particular, the subscription checkout/renewal migration is present in the Preview base but is not recorded in the live Staging ledger observed in this preflight.

The Benevolence preflight's direct dependencies on `churches`, `profiles`, `auth.uid()`, Supabase roles and the existing private schema are present. This does not remove the need to reconcile the complete release-line migration sequence.

## 4. Read-only security baseline

Supabase security advisors observed the following existing Staging findings at 19 December 2026, 06:14 UTC:

| Advisor | Count | Interpretation |
|---|---:|---|
| RLS enabled, no policy | 65 | 36 private-schema tables and 29 public-schema tables have RLS enabled but no policies. |
| Anonymous SECURITY DEFINER execution | 7 | Existing public RPCs are callable by `anon`; review each function's intended public data contract. |
| Authenticated SECURITY DEFINER execution | 276 | Existing authenticated RPC endpoints require routine-by-routine authorization review; the advisor warning alone does not prove a bypass. |
| Leaked password protection disabled | 1 | Supabase Auth's compromised-password protection is currently disabled. |

For the 29 public tables reported as RLS-enabled/no-policy, a direct privilege check confirmed:

- RLS is enabled on all 29 tables.
- Neither `anon` nor `authenticated` has direct table SELECT/INSERT/UPDATE/DELETE privileges.
- `service_role` has SELECT on four operational/billing tables only: `church_invoices`, `church_payments`, `church_subscriptions` and `subscription_price_catalog`.
- The remaining listed public tables have no direct table privileges for those API roles.

Thus the no-policy advisor items are not, by themselves, proof of direct Data API exposure. The seven anonymous SECURITY DEFINER RPCs and 276 authenticated SECURITY DEFINER RPCs are separate review items. These baseline findings pre-date this candidate; the Benevolence migration does not attempt to rewrite them.

Performance advisors also reported existing index, policy and RLS-initplan findings. They are not changed by this migration candidate and should be triaged in the separate database-performance workstream.

## 5. Candidate-specific acceptance

The current combined forward-only migration candidate is:

`supabase/migrations/20261218203000_benevolence_w1_w2_foundation.sql`

The exact-head GitHub Actions acceptance for the release-line candidate passed:

- Benevolence frontend static tests: 6/6.
- Legal-document boundary tests: 4/4.
- Benevolence backend/migration security static tests: 9/9.
- Full repository Node regression suite: 503/503.
- W1 private-schema PostgreSQL 17 runtime: passed.
- Combined W1/W2 migration installed and exercised in disposable PostgreSQL 17; the fixture completed its authorization/workflow assertions and rolled back.
- Current Preview-base profile-verification, subscription-checkout and event guest/manual-payment PostgreSQL 17 workflows: passed.
- Staging JavaScript syntax workflow: passed.

No shared Staging or Production DDL was run during these checks. No church intake was enabled and no welfare records were created.

## 6. Remaining release gates

1. Reconcile the integrated Preview source migration history with live Staging, including the subscription checkout/renewal migration and historical source-only versions.
2. Review the Benevolence migration, its preflight, ownership/ACL changes, backup/restore plan and recovery approach.
3. Vercel delivery: a Preview mirror of the same source tree is now READY at https://believersmeet-app-git-previ-353adf-adoniakasango-3522s-projects.vercel.app. Static GET smoke checks for the Benevolence page/JavaScript, shared navigation, How It Works, Terms, Privacy and the browser Supabase configuration returned HTTP 200; no `service_role` reference appears in the browser configuration. The direct `work/*` deployment was canceled by the existing Ignore Build Step. Complete authenticated desktop/mobile role acceptance after the separately approved Staging schema rollout.
4. Obtain separate explicit Staging authorization before any shared migration is applied.
5. Keep intake disabled until each participating church's notice, controller/legal review, retention schedule and tested purge process are approved.

This preflight is evidence for review only. It is not Staging rollout approval, Production approval or legal advice.
