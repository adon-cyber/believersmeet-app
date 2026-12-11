# BelieversMeet Staging Release Register — work not yet on the READY Vercel Preview

**Recorded:** 11 December 2026  
**Repository:** `adon-cyber/believersmeet-app`  
**Staging review branch:** `preview/receiving-church-and-coupon-print-20261211`  
**Application-code head:** `76723218a737a94b2ce5590dd98ffff482e43656`  
**This register commit:** documentation-only update on the same branch.  
**Review PR:** [#31 — Church-owned identity and branded event admission passes](https://github.com/adon-cyber/believersmeet-app/pull/31)  
**PR target:** `staging` (draft; not merged)  
**Staging Supabase project:** `namosoubpvwbspuczzqj`  
**Production:** untouched

This file is the durable release handover. Update it whenever a new Preview becomes READY or more work is added to the review branch.

## 1. Exact Vercel deployment boundary

The latest READY Preview observed during this review is:

- **Deployment:** `dpl_EL6P7SphD5FahzCNszqUBpgk1JVQ`
- **State:** READY, Preview
- **Deployed commit:** `91b87853577738738ac7114811af8d58c89614dd`
- **Preview URL:** https://believersmeet-cbab50s4a-adoniakasango-3522s-projects.vercel.app
- **Branch alias:** https://believersmeet-app-git-previ-0d217b-adoniakasango-3522s-projects.vercel.app

The current Staging branch/PR head is:

- **Head commit:** `76723218a737a94b2ce5590dd98ffff482e43656`
- **Difference from READY deployment:** 7 commits ahead.
- **GitHub Actions:** workflow #375 passed; 232 tests passed, 0 failed.

A GitHub compare of `91b8785...7672321` identifies the following files changed after the deployed commit:

| File | What the branch contains beyond the deployed Preview |
|---|---|
| `accounting.html` | Adds the Accounting Administration host and loads `js/accounting-admin-ui.js`. The READY deployment predates this wiring, so the new controls are not yet present in the deployed Accounting page. |
| `js/accounting-admin-ui.js` | Follow-up permission handling and feedback fixes for settings management and period actions. |
| `js/accounting.js` | Removes the implicit UGX fallback and paginates posted-journal and account lookups for monthly dashboard totals. |
| `tests/accounting-management-ui.static.test.cjs` | Adds eight Accounting regression tests covering permissions, setup, periods, native-currency reconciliation, pagination and script syntax. |

**Conclusion:** the Accounting Administration module exists in the branch, but the READY Preview commit does not include the `accounting.html` script wiring. Do not treat the Accounting management controls or the newest monthly-total safeguards as deployed/Preview-verified yet. The latest application-code commit is `76723218`; the release-register document is an additional documentation-only commit after that code head.

## 2. Why the latest branch head is not deployed

A direct Vercel deployment request was rejected with:

- HTTP `402 payment_required`
- Vercel code: `api-deployments-free-per-day`
- Message: more than 100 deployments for the Hobby daily allowance; retry window 24 hours.

No plan, billing, project security or deployment setting was changed to work around this restriction. The GitHub branch continues to receive code and CI checks, but a new READY Preview for head `7672321` has not been confirmed.

## 3. Work already included in the READY Preview (through commit 91b8785)

The following earlier branch work precedes the deployed commit and is therefore included in its source baseline, subject to manual browser testing:

- Church-owned public identity and church branding refinements across the workspace/profile/event-pass/receipt code.
- Church-first profile identity migration applied on **BelieversMeet-Staging**: `20261211130000_church_owned_public_profile_identity`.
- Small Groups leader and Group Admin assignment UI, with the associated database migrations applied on Staging:
  - `20261211130844_group_leader_and_admin_membership_approval`
  - `20261211131121_group_assignments_include_active_church_roles`
- The Groups page non-blocking list-loading fix and the explicit `canManageChurchGroups` state declaration.
- YouTube search Edge Function v2 deployed on Staging; the browser invocation path now handles preflight and proxies through the SSO-exempt public project domain.
- Existing Accounting dashboard, journal, budget, reconciliation V2, exchange-rate, FX-valuation and financial-report modules.

The READY Preview is a source/deployment fact, not proof of live browser acceptance. The church account registration, coupons/receipts, Groups approvals and YouTube search still need the normal end-to-end browser smoke checks.

## 4. Accounting review completed on the branch

### Implemented in the branch; pending a newer READY Preview

- Added `js/accounting-admin-ui.js` and wired it from `accounting.html`.
- Added permission-gated chart-of-account creation using `create_accounting_account`.
- Added permission-gated fund creation using `create_accounting_fund`.
- Added first-time accounting initialization using `initialize_church_accounting`; currency, IANA time zone and fiscal-year start month are explicit user selections. The UI does not silently default a church to UGX or Africa/Kampala.
- Added a time-zone settings workflow using `update_church_accounting_settings`. Functional currency and fiscal-year start month are shown as locked after setup, consistent with the database transition safeguards.
- Added period calendar controls for generating the next fiscal year, closing an elapsed period with a reason, and reopening a closed period only where the separate `accounting.periods.reopen` permission is granted.
- Management writes call the existing permission-checked database RPCs; the browser does not write accounting tables directly.
- Removed the dashboard's implicit UGX fallback when functional currency is unavailable.
- Replaced the fixed 5,000-journal and 500-account monthly-total limits with stable, ordered pagination. Net contra-account movements are no longer clamped to zero.
- Added `tests/accounting-management-ui.static.test.cjs`.

### Database/security verification

The Accounting schema and existing RPCs are already present in BelieversMeet-Staging. No new Accounting DDL migration was required for these UI changes.

Read-only Staging validation confirmed:

- Accounting account, fund, period, settings and ISO currency-catalogue tables grant authenticated **SELECT** only, with church-scoped RLS on church data and a platform-supported/current-currency policy on the global catalogue.
- The checked account/fund/setup/period RPCs are executable by `authenticated`; the corresponding table privileges do not expose direct browser writes.
- Finance Administrator has the account, fund, period, settings and currency permissions needed for the new controls.
- Accountant has account management but not fund/settings/period management.
- Budget Manager has budget management but not account/fund/settings/period write permission.
- Financial Approver and Financial Viewer remain read-focused; Treasurer has reconciliation management but not general account/fund/settings management.
- The current Staging churches have UGX functional currency, Africa/Kampala time zone, January fiscal-year start and completed setup. This is existing Staging data, not a global default for new churches.
- `native_multicurrency_journals_enabled` remains **false** for both Staging accounting setups. It was deliberately not enabled.
- Journal header totals matched line totals; posted/reversed journals balanced within each fund; reconciliation statements matched their linked reconciliation-account currencies; period date ranges were valid.

### Accounting gaps intentionally left open

- The deployed Preview does not yet include the new Accounting Administration host/script wiring.
- The existing RPC inventory exposes account/fund creation, but no reviewed account/fund rename or archive/deactivation RPC. No direct table update was added; lifecycle changes need separately designed, audited RPCs with ledger-history safeguards.
- Existing built-in finance roles do not expose a default `accounting.periods.reopen` permission. Reopen controls remain hidden unless that sensitive permission is explicitly granted.
- FX valuation and native-multicurrency journal workflows remain subject to their existing feature gates. Do not turn on native-multicurrency journals until the full journal/FX/reconciliation end-to-end workflow has been staged and tested.
- `supabase/tests/accounting_trial_balance_behavior.sql` is marked for a fresh disposable database only. It was not run against Staging or Production.

## 5. Manual Staging acceptance still required after the next READY Preview

1. Sign in as a Finance Administrator. Verify Accounting Administration appears, supported currency choices load, timezone/fiscal month are shown correctly, and create-account/create-fund forms are permission-gated. Use only agreed test records; do not introduce live financial entries during a smoke test.
2. Verify a Budget Manager cannot see/use account, fund, settings or period management actions.
3. Verify a Finance Administrator can generate the next fiscal year only when the existing calendar reaches a valid fiscal-year boundary.
4. Verify close-period readiness checks and reason capture. Verify reopen is absent unless separately granted.
5. Run Trial Balance, Income & Expenditure and Statement of Financial Position for a known Staging date range; compare against posted journal totals and fund balances.
6. Test reconciliation V2 with an account whose native currency differs from the church functional currency, if an approved test setup exists. The active page loads `accounting-reconciliation-v2.js`; do not switch it to the stale `v4_2` file.
7. Re-test Groups, YouTube search, registration, event passes and church-branded receipts after the same Preview deployment.

## 6. Deployment and merge discipline

- Keep PR #31 open as a draft until a READY Preview contains the current branch head and the manual acceptance checks pass.
- Before calling work “staged”, compare the Vercel deployment's `gitSource.sha` to the current branch head.
- After Vercel quota recovery, deploy/allow the Git integration to deploy the branch head including the Accounting code at `76723218a737a94b2ce5590dd98ffff482e43656` (and this documentation-only register update), or a later validated head. Then update this register with the new deployment ID, URL and commit.
- Do not merge PR #31 to Staging or deploy Production as part of this release-register task.
- Production Supabase and Production deployment have not been changed.
