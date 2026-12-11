# BelieversMeet Staging Release Register — Preview status and outstanding verification

**Recorded:** 11 December 2026  
**Repository:** `adon-cyber/believersmeet-app`  
**Staging review branch:** `preview/receiving-church-and-coupon-print-20261211`  
**Application-code head:** `5b0c57b35b7390b71154a20143b01afc5779fa5a`  
**Current review branch head:** `c68e7bdd5c7f67f041365ba9eb4cbe7f78bb5eab`  
The register is maintained on the same Staging review branch; later commits may update this handover without changing application code.  
**Review PR:** [#31 — Church-owned identity and branded event admission passes](https://github.com/adon-cyber/believersmeet-app/pull/31)  
**PR target:** `staging` (draft; not merged)  
**Staging Supabase project:** `namosoubpvwbspuczzqj`  
**Production:** untouched

This file is the durable release handover. Update it whenever a new Preview becomes READY or more work is added to the review branch.

## 1. Exact Vercel deployment boundary

The latest READY Preview observed during this review is:

- **Deployment:** `dpl_CTfc2jEYEyWnhmpZDcJBWeUjLw2x`
- **State:** READY, Preview
- **Deployed commit:** `f7ee45d32115d02bee6a2168efedbd063327ca1c`
- **Preview URL:** https://believersmeet-lz1hoxjvg-adoniakasango-3522s-projects.vercel.app

This deployment includes the guest-session/duplicate-email corrections and the first Church Admin OTP panel. I fetched `/register-church.html`: HTTP 200 and the OTP panel is present. **The deployed version's email and digit validation patterns are incorrectly escaped and reject valid inputs. Do not use its OTP form.** The corrected patterns are on the current branch in application-code commit `5b0c57b`, but that code is not in the deployed version.

The current application-code head is `5b0c57b` (six-digit OTP verification with corrected validation, login email normalization and the two-session notice). **A new Preview deployment was requested for branch commit `e3ff77a` and rejected with HTTP 402 `payment_required`, resource `api-deployments-free-per-day`; the API reported more than 100 deployments and a 24-hour retry window.** The current review branch head is `5b4080f`; its later commit updates the release register only. No billing, plan, project security or deployment settings were changed. The Staging database session-cap migration is already applied independently of the web deployment.

- **GitHub Actions workflow #427:** passed on application-code commit `5b4080f`; **254 tests passed, 0 failed**, including corrected OTP validation and the ordinary-member auto-confirmation assertion.
- **GitHub Actions workflow #430:** passed on current documentation branch head `c68e7bb`; **254 tests passed, 0 failed**.
- **Supabase Staging migration ledger:** records `20261211165151_leadership_inbox_approval_archive` and `20261211172024_enforce_two_auth_sessions_per_user`; both repository migration filenames now match the ledger.

The READY Preview still includes Accounting Administration controls and the Leadership Inbox archive interface. Role-based browser acceptance of Accounting and Leadership Inbox remains required; the Church Registration source has been fetched from the Preview but not manually submitted with a real email.

## 2. Vercel deployment boundary and previous quota blocker

During the earlier Accounting review and again on 11 December, Vercel temporarily rejected deployments with HTTP `402 payment_required`, code `api-deployments-free-per-day`, after the team exceeded the free daily deployment API allowance. An intermediate OTP UI deployment at commit `f7ee45d` did become READY, but that copy contains a validation-regex defect. The fixed application-code commit is `5b0c57b`; the request to deploy branch commit `e3ff77a` was rejected with a 24-hour retry window. Do not treat the currently READY OTP form as usable until the corrected application-code SHA is deployed.

No plan, billing, project security or deployment setting was changed to obtain the READY Preview. The remaining deployment gap is recorded explicitly rather than describing branch-only login UI as deployed.

## 3. Work already included in the READY Preview (through commit f7ee45d)

The following earlier branch work precedes the deployed commit and is therefore included in its source baseline, subject to manual browser testing:

- Church-owned public identity and church branding refinements across the workspace/profile/event-pass/receipt code.
- Church Registration guest-session handling and duplicate-email response handling (deployed at `c0c084b`).
- Initial Church Admin OTP verification panel (deployed at `f7ee45d`; **not ready for user testing** because its email/code validation patterns were subsequently corrected on the branch).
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

The Accounting application baseline at `b726952` is included in the earlier READY deployment. The later READY deployment at `c0c084b` also includes the Church Registration fix. The latest login copy/normalization change at `7f5205d` is on the current branch but awaits its next READY Preview. A different authorized Finance Administrator must finalize, and a generated closing journal must be posted first.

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
9. Test guest access to Church Registration without signing in. Confirm the page no longer displays Auth session missing, and verify the duplicate-email path offers sign-in/recovery without creating a second account.
10. Test the two-session rule using two test devices, then a third. Confirm the oldest session is signed out while the two most recently active remain.
11. Re-test Groups, YouTube search, event passes and church-branded receipts in the same Preview.

## 6. Deployment and merge discipline

- Keep PR #31 open as a draft until the role-based manual acceptance checks pass on the current READY Preview.
- Before calling work “staged”, compare the Vercel deployment's `gitSource.sha` to the current branch head.
- Compare the next Vercel deployment SHA with application-code head `7f5205d` before describing the login-page normalization/notice change as deployed. The guest Church Registration fix is already READY at `c0c084b`; the session cap is already active in Staging.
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
- GitHub Actions workflows **#396 and #399 passed: 246 tests, 0 failures** for the earlier archive implementation. The current full branch workflow **#411 passed: 252 tests, 0 failures**, including Leadership Inbox and new registration/session regressions.

### Remaining acceptance

- Sign in as a Pastor and a Deacon and verify the inbox tabs, counts, pagination and history rendering in the current READY Preview.
- Confirm counseling decisions appear in Archived and that private prayer records remain inaccessible to Deacons.
- Confirm Church Admin approval/status changes are reflected in the assigned leaders' archives.
- Existing assignment records created before this migration only have a current-state backfill; their old decision dates/actor identities cannot be reconstructed. New events will have proper timestamps and actor-role snapshots.



## 8. Account registration, duplicate email and session security (11 December 2026)

### Church Registration error

- Root cause: the public registration page called Supabase Auth getUser() for every visitor before checking whether a session existed. Supabase returns AuthSessionMissingError ("Auth session missing!") when the visitor is not signed in; the page incorrectly displayed that normal guest state as a fatal registration error.
- Fix: the page now calls getSession() first, and only calls getUser() when a session is present. A stale missing session is cleared locally; other Auth/network errors still fail visibly.
- The guest Church Registration page now opens without requiring a prior login. After signUp() with email confirmation enabled, it preserves non-sensitive church details and waits for verification/session before submitting the church application.
- The current branch OTP code requires the Supabase Confirm sign up template to include `{{ .Token }}` and `{{ .RedirectTo }}`. That Auth template is not yet configured.
- Duplicate signup response: where Supabase returns an obfuscated user with an empty identities array, the page stops, creates no second account, and offers sign-in, password recovery and verification resend.
- READY Preview check: the deployed register-church.html returned HTTP 200 and its HTML includes the new getSession-first and duplicate-email logic. The new six-digit OTP entry flow is on the current review branch and awaits a newer READY Preview and real inbox/browser acceptance.

### One email, one account

- Staging Auth already has Supabase's unique users_email_partial_key index on auth.users.email. A read-only check found 6 Auth accounts, 6 distinct normalized email addresses and zero duplicate rows.
- Church Admin registration, ordinary member signup and login normalize email addresses to lowercase before sending them to Auth.
- The member signup Edge Function uses Auth admin.createUser and returns HTTP 409 when a duplicate account prevents creation. It does not create a second profiles row.
- Static regression tests cover these paths. No existing Auth users were added, changed or deleted.

### Two active sessions per account

- Applied to BelieversMeet-Staging: migration `20261211172024_enforce_two_auth_sessions_per_user`.
- The trigger on auth.sessions serializes concurrent logins per user and keeps at most two unexpired sessions, retaining the two most recently active. Older sessions are deleted and their refresh tokens cascade-delete with them.
- Rollback-only database test inserted three synthetic sessions and observed active counts of **1, 2, 2**. A second assertion verified the oldest synthetic session was deleted and the middle/newest sessions remained. Both test transactions were rolled back; Staging returned to its original one real active session.
- Revoking the session row also cascades to its refresh tokens. An already-issued stateless access JWT may remain usable until its normal expiry unless a sensitive endpoint checks `session_id` against `auth.sessions`; this policy caps refreshable sessions, not instantaneous JWT revocation.
- This is a two-session cap across all devices/IPs, not a geographic geofence. Auth stores the connection IP and user agent, but city/country determination needs a trusted server-side IP-geolocation provider and would only be approximate. Do not trust browser-supplied locality values for enforcement.

### Church Admin email confirmation and delivery

- Ordinary member signup remains exactly as it is today: the member-signup Edge Function sets `email_confirm: true`, does not send a confirmation email, and signs in the new member as before. No member confirmation change is planned or included.
- Church Admin signup remains subject to email verification. The review branch now contains a six-digit OTP input using Supabase `verifyOtp({ email, token, type: 'email' })`, a page-opening link target, saved-draft email matching and a 60-second resend cooldown.
- The Supabase **Confirm sign up** template must be configured to include `{{ .Token }}` (six-digit code) and a button to `{{ .RedirectTo }}`. The button opens `register-church.html?verify=1`; the user enters the code there. The link is deliberately not a one-use confirmation URL, avoiding scanners consuming it.
- Supabase's built-in email service is testing infrastructure: it sends only to project-organization team addresses and has a shared limit of two emails per hour while email confirmation is enabled.
- Recommended initial provider candidate: Brevo custom SMTP. Its current Free plan includes transactional email and 300 sends/day; Starter is listed from $9/month with 5,000 monthly sends and no daily cap. Resend is a developer-oriented alternative with a free tier of 3,000/month but a 100/day limit. Final provider selection remains with the account owner.
- Configure custom SMTP only after the sender domain is authenticated with SPF/DKIM and DMARC policy, and a verified sender is available. Store credentials in Supabase settings only. No credentials or DNS records have been supplied, so custom SMTP is not configured.
- Current web deployment boundary: the OTP UI and latest login-page copy are on the review branch but not in the latest READY Preview because Vercel rejected the current Preview request with the daily deployment API limit. The Confirm sign up template still needs to be updated in Supabase Dashboard before OTP email delivery can work end-to-end.
- Full template, provider comparison and implementation notes are in docs/AUTH_SECURITY_AND_EMAIL_DELIVERY.md.

### Verification and release boundary

- GitHub Actions workflow **#411 passed: 252 tests, 0 failures** on branch commit `3b4d046`.
- Staging session count after rollback-only test: 1 active session; no real account was signed out.
- No Production Auth settings, users, sessions, SMTP provider or database were changed.



## 9. BelieversMeet domain and email sender plan (11 December 2026)

- User-selected public domain: `believersmeet.com`.
- Intended canonical website URL: `https://believersmeet.com`, after it is connected to the Vercel project and HTTPS is confirmed.
- Planned transactional mail subdomain: `mail.believersmeet.com`.
- Suggested sender identity: `BelieversMeet Accounts <no-reply@mail.believersmeet.com>`.
- Private account/technical-owner contact: `adoniakasango@gmail.com` (not shown publicly).
- Public support and Reply-To contact: `believersmeeta@gmail.com`.
- Branded From remains `no-reply@mail.believersmeet.com` after sender-domain authentication; do not use either Gmail address as From.
- Initial provider recommendation: Brevo custom SMTP. This is a recommendation, not an account created or a service subscribed to.
- Brevo SMTP relay host: `smtp-relay.brevo.com`; SMTP port 587 (or 2525 as an alternate), SMTP login from Brevo's SMTP page, and an SMTP key rather than a Brevo API key.
- Brevo must generate the actual DNS values for the `mail.believersmeet.com` domain. Expected authentication includes a sender-domain ownership record, DKIM, and a single DMARC policy. Do not invent values. Inspect existing SPF/DMARC/MX records before changing anything; do not duplicate SPF or DMARC records or break any existing mailbox provider.
- After the public domain is routed to Vercel and HTTPS is working, configure Supabase Site URL `https://believersmeet.com` and allow the exact Church Admin verification redirect `https://believersmeet.com/register-church.html?verify=1`. Keep the exact current Staging Preview/branch URL allow-listed for Staging tests; do not broadly allow every Vercel deployment.
- Supabase Confirm sign up template should use six-digit `{{ .Token }}` and a button to `{{ .RedirectTo }}`. Supabase's current CLI config documents a default six-digit email OTP length (configurable from 6 to 10). Confirm Staging remains at six digits before relying on the current six-digit UI.
- Vercel team-domain inventory currently has no `believersmeet.com` entry. Vercel's read-only registration check reported the domain available, and the current one-year quote is USD 11.90 with auto-renew OFF. No purchase was made.
- Outstanding prerequisites: user approval for domain purchase, registrant contact information, create/authorize the Brevo account, obtain its generated DNS records and SMTP key, authenticate the sending subdomain in Vercel DNS, configure the Staging SMTP/template/redirect settings, and pass real-inbox/browser tests. The current corrected OTP branch still needs a Vercel deployment; the earlier READY OTP commit has a known validation bug.
- No DNS, registrar, Vercel custom-domain, SMTP-provider or Supabase Auth SMTP/template settings have been changed. Production remains untouched.
