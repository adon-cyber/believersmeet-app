# BelieversMeet Staging Release Register — Preview status and outstanding verification

**Recorded:** 11 December 2026  
**Repository:** `adon-cyber/believersmeet-app`  
**Staging review branch:** `preview/receiving-church-and-coupon-print-20261211`  
**Application-code head:** `b7269529b59a82180ff498cd1bd0dd0e97b76a1b`  
The register is maintained on the same Staging review branch; later commits may update this handover without changing application code.  
**Review PR:** [#31 — Church-owned identity and branded event admission passes](https://github.com/adon-cyber/believersmeet-app/pull/31)  
**PR target:** `staging` (draft; not merged)  
**Staging Supabase project:** `namosoubpvwbspuczzqj`  
**Production:** untouched

This file is the durable release handover. Update it whenever a new Preview becomes READY or more work is added to the review branch.

## 1. Exact Vercel deployment boundary

The latest READY Preview observed during this review is:

- **Deployment:** `dpl_HPB5idFqhXJ7z8vg3tfCcEf6Bj1X`
- **State:** READY, Preview
- **Deployed commit:** `b7269529b59a82180ff498cd1bd0dd0e97b76a1b`
- **Preview URL:** https://believersmeet-6u7mdvrve-adoniakasango-3522s-projects.vercel.app

The latest application-code head is `b7269529`; the current branch head is `31cb9939593ca9d84536c792fa168f29e60bb1b8`. Later commits align the Leadership Inbox migration filename with the already-applied Staging ledger, update its static test paths and refresh the release handover. They do not change browser application behavior.

- **Application-code commits ahead of READY Preview:** 0.
- **GitHub Actions workflow #396:** passed on `b7269529`; **246 tests passed, 0 failed**.
- **Supabase Staging migration ledger:** records `20261211165151_leadership_inbox_approval_archive`; the repository migration file now uses the same version prefix.

The current READY Preview includes the Accounting Administration controls and final dual-control fiscal-year finalization handler, plus the Leadership Inbox archive interface and external controller. A normal authenticated browser smoke test by a Pastor and Deacon is still required; automated tests and SQL/RPC checks do not replace that acceptance.

## 2. Previous Vercel deployment blocker (resolved for the current branch head)

During the earlier Accounting review, Vercel temporarily rejected deployments with HTTP `402 payment_required`, code `api-deployments-free-per-day`, after the Hobby daily deployment API allowance was reached. That temporary blocker has cleared for the current branch: deployment `dpl_HPB5idFqhXJ7z8vg3tfCcEf6Bj1X` is now READY at application-code commit `b726952`.

No plan, billing, project security or deployment setting was changed to obtain this deployment.

## 3. Work already included in the READY Preview (through commit b726952)

The following earlier branch work precedes the deployed commit and is therefore included in its source baseline, subject to manual browser testing:

- Church-owned public identity and church branding refinements across the workspace/profile/event-pass/receipt code.
- Church-first profile identity migration applied on **BelieversMeet-Staging**: `20261211130000_church_owned_public_profile_identity`.
- Small Groups leader and Group Admin assignment UI, with the associated database migrations applied on Staging:
  - `20261211130844_group_leader_and_admin_membership_approval`
  - `20261211131121_group_assignments_include_active_church_roles`
- The Groups page non-blocking list-loading fix and the explicit `canManageChurchGroups` state declaration.
- YouTube search Edge Function v2 deployed on Staging; the browser invocation path now handles preflight and proxies through the SSO-exempt public project domain.
- Existing Accounting dashboard, journal, budget, reconciliation V2, exchange-rate, FX-valuation and financial-report modules.
- Accounting Administration module and the final permission, currency-scope, refresh and fiscal-year dual-control refinements.
- Leadership Inbox Open, Archived and All records views, paginated approval listings, per-request activity history and the append-only history migration.

The READY Preview is a source/deployment fact, not proof of live browser acceptance. Church registration, coupons/receipts, Groups approvals, YouTube search, Accounting workflows and the Leadership Inbox still need the normal role-based browser smoke checks.

## 4. Accounting review completed

### Implemented and present in the current READY Preview

- Added `js/accounting-admin-ui.js` and wired it from `accounting.html`. The host and module are included in READY deployment commit `42851ae`.
- Added Finance-permission-gated chart-of-account creation using `create_accounting_account` and fund creation using `create_accounting_fund`.
- Added first-time accounting initialization using `initialize_church_accounting`; functional currency, IANA time zone and fiscal-year start month are explicit selections, with no implicit UGX/Africa/Kampala selection.
- Added a time-zone settings workflow using `update_church_accounting_settings`. Functional currency and fiscal-year start month remain locked after setup.
- Added period calendar controls for next fiscal-year generation, elapsed-period close with a reason, and separately permissioned reopen.
- Added the journal approval-threshold panel, the fund-to-net-asset mapping panel, and the initial fiscal-year preparation/close-run panels. These call existing server-side, permission-checked RPCs; the browser does not write accounting tables directly.
- Removed the dashboard's implicit UGX fallback when functional currency is unavailable.
- Replaced fixed monthly-total journal/account limits with stable, ordered pagination. Net contra-account movements are not clamped to zero.

### Application-code refinements now included in READY Preview

The current READY Preview is at application-code commit `b726952`. It includes the final Accounting Admin permission/currency/refresh refinements and the separate fiscal-year finalization handler. A different authorized Finance Administrator must finalize, and a generated closing journal must be posted first.

The Leadership Inbox external controller and archive views are also included in this deployment. The migration filename was subsequently aligned to the Staging ledger version; that is migration-file housekeeping and does not change the deployed browser code.

### Database/security verification

The Accounting schema and existing RPCs are already present in BelieversMeet-Staging. The only new Accounting database migration in this review is the Staging-applied journal approval threshold precision replacement: `20261211142152_accounting_threshold_iso_4217_precision`.

Read-only Staging validation confirmed:

- Accounting account, fund, period, settings and ISO currency-catalogue tables grant authenticated **SELECT** only, with church-scoped RLS on church data and a platform-supported/current-currency policy on the global catalogue.
- The checked account/fund/setup/period, approval-threshold, fund-mapping and fiscal-year close RPCs are executable by `authenticated`, not `anon`. The corresponding table privileges do not expose direct browser writes.
- Finance Administrator has account, fund, settings, period, approval-rule, fund-mapping and fiscal-year close permissions.
- Accountant has account management and can prepare a fiscal-year close, but cannot finalize it.
- Financial Approver can independently approve journals; Finance Administrator finalizes a prepared close as a different actor.
- Budget Manager has budget management but not account/fund/settings/period write permission.
- Financial Approver and Financial Viewer remain read/approval focused; Treasurer has reconciliation management but not general account/fund/settings management.
- Both current Staging churches have UGX functional currency, Africa/Kampala time zone, January fiscal-year start and completed setup. This is existing Staging data, not a global default for new churches. The current database guard supports UGX and USD functional currencies only.
- `native_multicurrency_journals_enabled` remains **false** for both Staging accounting setups.
- Journal header totals matched line totals; posted/reversed journals balanced within each fund; reconciliation statement currencies matched their linked reconciliation-account currencies; period date ranges were valid.

### Staging decisions and close readiness (no financial data altered)

- Both churches currently have a journal approval threshold of `0.0000`. The server rule is total debits greater than or equal to threshold, so every submitted journal currently requires independent approval. No threshold was changed.
- One of four active funds is mapped: the first church's Unrestricted General Fund maps to account 3100, Net Assets Without Donor Restrictions.
- The second test church's Building Fund, Missions & Outreach Fund and Unrestricted General Fund remain unmapped. No mappings were changed; Finance must confirm the proper net-asset accounts.
- Both churches have twelve monthly 2026 periods, all open from 1 January through 31 December. As of 11 December 2026 the year had not elapsed; no fiscal-year preparation or close was attempted. No periods or journals were modified.
- No fiscal-year close runs exist in Staging. Preparation remains unavailable until the year has elapsed, the first eleven monthly periods are closed and the final month is open.

### Accounting gaps intentionally left open

- The existing RPC inventory provides account/fund creation but no reviewed rename or archive/deactivation RPC. No direct table updates were added; lifecycle operations need dedicated audited RPCs and ledger-history safeguards.
- No built-in finance role has the default `accounting.periods.reopen` grant. Reopen remains hidden until that sensitive permission is separately assigned.
- FX valuation and native-multicurrency journal workflows remain behind existing feature gates. Do not enable native-multicurrency journals until the complete journal/FX/reconciliation workflow is staged and tested.
- `supabase/tests/accounting_trial_balance_behavior.sql` is for a fresh disposable database only; it was not run against Staging or Production.

## 5. Manual Staging acceptance required on the current READY Preview

1. Sign in as a Finance Administrator. Verify Accounting Administration appears, supported currency choices load, timezone/fiscal month are shown correctly, and create-account/create-fund forms are permission-gated. Use only agreed test records; do not introduce live financial entries during a smoke test.
2. Verify a Budget Manager cannot see/use account, fund, settings or period management actions.
3. Verify a Finance Administrator can generate the next fiscal year only when the existing calendar reaches a valid fiscal-year boundary.
4. Verify close-period readiness checks and reason capture. Verify reopen is absent unless separately granted.
5. Run Trial Balance, Income & Expenditure and Statement of Financial Position for a known Staging date range; compare against posted journal totals and fund balances.
6. Test reconciliation V2 with an account whose native currency differs from the church functional currency, if an approved test setup exists. The active page loads `accounting-reconciliation-v2.js`; do not switch it to the stale `v4_2` file.
7. Test Leadership Inbox as an active Pastor and an active Deacon: verify Open, Archived and All counts, page through more than 50 records if available, open each activity timeline, and confirm private prayer requests remain Pastor-only.
8. Verify approved/declined counseling and Church Admin approval decisions move into Archived with actor role and timestamp, and that archived records no longer show decision buttons.
9. Re-test Groups, YouTube search, registration, event passes and church-branded receipts in the same Preview.

## 6. Deployment and merge discipline

- Keep PR #31 open as a draft until the role-based manual acceptance checks pass on the current READY Preview.
- Before calling work “staged”, compare the Vercel deployment's `gitSource.sha` to the current branch head.
- Compare the next Vercel deployment SHA with the current branch head before describing any subsequent change as deployed. The current application-code head is already READY at `b726952`.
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


## 7. Leadership Inbox approvals and archive (11 December 2026)

### What is implemented

- Replaced the previous “open assignments only” view with three filters: **Open**, **Archived** and **All records**.
- Added server-side pagination (50 records per page) and separate open/archived/total counts so a long-running church can retain and navigate its full approval history.
- Counseling appointments no longer disappear from the inbox merely because their source status is no longer `Pending`. Approved and declined appointments remain available in Archived and All records.
- Closed assignments remain visible to their original assigned Pastor/Deacon while that leader remains active, appointed and in the same approved church. Archived cards are read-only; actions cannot be repeated.
- Added per-request activity timelines showing assignment, contact, archive, approval, decline and source-status transitions, with event time and actor role.
- Added database triggers to append history when assignments are created, contacted, closed or removed and when conversion, prayer or counseling request status changes.
- The history table stores action metadata only; it does not duplicate prayer text, counseling reasons or requester contact details. The table has RLS enabled and no direct grants to anon, authenticated or service_role; leaders receive their scoped timeline through the SECURITY DEFINER inbox RPC.
- Existing completed assignments were backfilled with a clearly labelled `legacy_state_imported` event. Where the old system did not record the original decision timestamp, the UI explicitly says that the earlier time was not retained; it does not invent a date.
- The archive migration was applied to BelieversMeet-Staging and the repository file version was aligned to the recorded remote migration version: `20261211165151_leadership_inbox_approval_archive`.

### Staging verification

- The previous hidden approved counseling assignment is now returned by the Pastor-scoped Archived inbox RPC: `request_status=Approved`, `assignment_status=closed`, `is_archived=true`.
- The scoped inbox counts RPC returns one archived record and zero open records for the existing Pastor test account.
- A rollback-only test simulated a declined source status plus contacted/closed assignment transitions and confirmed that each event was recorded with the acting role. The transaction was rolled back; the real Staging source status remains Approved, the assignment remains closed and only the legacy backfill event remains.
- Direct table grants for `church_request_action_history` are empty for anon, authenticated and service_role. The new inbox/count RPCs are executable by authenticated and not anon.
- GitHub Actions workflows **#396 and #399 passed: 246 tests, 0 failures**. Workflow #399 validates the current branch after aligning the migration filename and static test paths. Tests cover the archive table, automatic event capture, pagination/filter RPC contract, privacy boundaries, archived action lockout and external controller syntax.

### Remaining acceptance

- Sign in as a Pastor and a Deacon and verify the inbox tabs, counts, pagination and history rendering in the current READY Preview.
- Confirm counseling decisions appear in Archived and that private prayer records remain inaccessible to Deacons.
- Confirm Church Admin approval/status changes are reflected in the assigned leaders' archives.
- Existing assignment records created before this migration only have a current-state backfill; their old decision dates/actor identities cannot be reconstructed. New events will have proper timestamps and actor-role snapshots.

