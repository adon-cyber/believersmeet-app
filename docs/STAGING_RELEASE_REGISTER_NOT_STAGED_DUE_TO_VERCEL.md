# BelieversMeet Staging Release Register — work not yet on the READY Vercel Preview

**Recorded:** 11 December 2026  
**Repository:** `adon-cyber/believersmeet-app`  
**Staging review branch:** `preview/receiving-church-and-coupon-print-20261211`  
**Application-code head:** `e7cc3cc503d283d0d517139fd32e39c90c7ed8eb`  
**This register commit:** `5d51936bf26524a486b71df2e448d506538ed4d0` (documentation-only update on the same branch).  
**Review PR:** [#31 — Church-owned identity and branded event admission passes](https://github.com/adon-cyber/believersmeet-app/pull/31)  
**PR target:** `staging` (draft; not merged)  
**Staging Supabase project:** `namosoubpvwbspuczzqj`  
**Production:** untouched

This file is the durable release handover. Update it whenever a new Preview becomes READY or more work is added to the review branch.

## 1. Exact Vercel deployment boundary

The latest READY Preview observed during this review is:

- **Deployment:** `dpl_fGa7KF44PgmJCfNsVGxWGpSyd97a`
- **State:** READY, Preview
- **Deployed commit:** `42851ae840396b74c3b1c80b731ca87abd2e2782`
- **Preview URL:** https://believersmeet-h3aoo9qhy-adoniakasango-3522s-projects.vercel.app
- **Branch alias:** https://believersmeet-app-git-previ-0d217b-adoniakasango-3522s-projects.vercel.app

The current Staging branch/PR application-code head is:

- **Head commit:** `e7cc3cc503d283d0d517139fd32e39c90c7ed8eb`
- **Difference from READY deployment:** 6 commits ahead.
- **GitHub Actions:** workflow #385 passed on application-code head `e7cc3cc`; **236 tests passed, 0 failed**. Documentation-only release-register update workflow #386 also passed.

A GitHub compare of `42851ae...e7cc3cc` identifies the following files changed after the deployed commit:

| File | What the branch contains beyond the deployed Preview |
|---|---|
| `js/accounting-admin-ui.js` | Final permission-query fixes, restricts functional currency choices to the backend-supported UGX/USD set, uses a single refresh after writes so success messages remain visible, and adds the separate authorized fiscal-year finalization click handler with independent-preparer and posted-journal guards. |
| `supabase/migrations/20261211142152_accounting_threshold_iso_4217_precision.sql` | Records the Staging-applied change making journal approval threshold precision use the ISO 4217 minor-unit catalogue instead of a hard-coded non-UGX decimal assumption. |
| `tests/accounting-management-ui.static.test.cjs` | Adds coverage for the approval threshold, fund net-asset mapping and dual-control year-end close, plus the functional-currency limitation and script syntax. |

The READY Preview now includes the Accounting Administration host and loads `js/accounting-admin-ui.js`. It has the initial threshold/fund-mapping/fiscal-year controls, but it predates the finalization handler and last safety/refresh refinements. **Do not use the deployed fiscal-year Finalize button or treat the latest settings and finalization behavior as browser-verified.** The full corrected behavior is on application-code head `e7cc3cc`, not yet on a READY deployment.

## 2. Why the latest branch head is not deployed

A direct Vercel deployment request was rejected with:

- HTTP `402 payment_required`
- Vercel code: `api-deployments-free-per-day`
- Message: more than 100 deployments for the Hobby daily allowance; retry window 24 hours.

No plan, billing, project security or deployment setting was changed to work around this restriction. The GitHub branch continues to receive code and CI checks, but a new READY Preview for application-code head `e7cc3cc` has not been confirmed.

## 3. Work already included in the READY Preview (through commit 42851ae)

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
- After Vercel quota recovery, deploy/allow the Git integration to deploy the branch head including the Accounting code at `e7cc3cc503d283d0d517139fd32e39c90c7ed8eb` (and the documentation-only release-register update `5d51936`), or a later validated head. Then update this register with the new deployment ID, URL and commit.
- Do not merge PR #31 to Staging or deploy Production as part of this release-register task.
- Production Supabase and Production deployment have not been changed.


### Accounting follow-up controls and current Staging readiness (11 December 2026)
- Added a permission-gated Journal Approval Threshold control. The server-side `accounting_update_journal_approval_threshold` function was updated by migration `20261211142152_accounting_threshold_iso_4217_precision` to validate amounts using `accounting_currency_minor_unit(v_currency)`, preserving the permission check and append-only audit entry.
- The threshold rule is **total debits greater than or equal to the configured threshold**. Staging currently has `0.0000` in both churches, so every submitted journal requires independent approval. No threshold value was changed.
- Added a permission-gated Fund Net-Asset Mapping control backed by `accounting_set_fund_net_asset_mapping`. It only offers active, direct-posting, credit-normal net-asset accounts in the church functional currency and requires a reason.
- Current Staging mapping coverage: **1 of 4 active funds mapped**. The first church's Unrestricted General Fund maps to account 3100, “Net Assets Without Donor Restrictions”. The second test church has three unmapped funds: Building Fund (donor restricted), Missions & Outreach Fund (donor restricted), and Unrestricted General Fund. No mapping was changed; Finance Admin must confirm the correct accounts for those funds.
- Added the multi-step Fiscal-Year Close UI using `accounting_prepare_fiscal_year_close` and `accounting_finalize_fiscal_year_close`. Preparation is offered only when the fiscal year has elapsed and the first eleven monthly periods are closed while the final period remains open. The generated closing journal must go through the normal independent journal approval/posting workflow before a different authorized Finance Administrator finalizes.
- Staging has **zero close runs**. Both churches have 12 monthly 2026 periods from 1 January to 31 December, and all 12 remain open. On 11 December 2026 the financial year had not elapsed, so no close preparation was attempted and no period was closed.
- Role split confirmed in Staging: Accountant can prepare and create the closing journal; Financial Approver can approve journals; Finance Administrator can independently finalize and configure fund mappings. The same user cannot prepare and finalize a close.
- The updated `accounting_update_journal_approval_threshold`, `accounting_set_fund_net_asset_mapping`, `accounting_prepare_fiscal_year_close`, and `accounting_finalize_fiscal_year_close` RPCs are executable by `authenticated` but not `anon`.
- Current functional-currency support is still limited by the database guard to **UGX and USD**. The setup UI now offers only those two; the wider ISO catalogue remains available for separately enabled native-account/reporting use. Do not describe all ISO currencies as available functional currencies yet.
- Native multicurrency journal feature gate remains **false** for both Staging churches. No FX or multicurrency activation was performed.
- No approval threshold, fund mapping, fiscal period, journal, or fiscal-year close data was changed in this pass. The only Staging database change was the audited RPC precision replacement recorded in migration `20261211142152`.
