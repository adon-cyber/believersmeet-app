# BelieversMeet Staging System Review

**Review date:** 9 December 2026  
**Environment:** Staging / Vercel Preview and Staging Supabase project only  
**Repository:** `adon-cyber/believersmeet-app`  
**Working branch:** `work/staging-main-integration-public-church-20261209`  
**Pull request:** [#12 – Sync Staging navigation and restore the Public Church experience](https://github.com/adon-cyber/believersmeet-app/pull/12)

## Executive result

This review examined the main public entry points, church/member onboarding, public church profile and giving pages, payment processing, shared footer/navigation, and the related Staging database access paths. It identified and corrected several real defects in public giving and presentation, added broad platform Terms of Use, refreshed developer information, and removed the remaining legacy REOSTEC support address found in the source scan.

The changes are committed to the Staging PR branch. **They have not been merged into Production or deployed to the live Production domain.** PR #12 remains a draft pending browser-based verification, especially for payment return states and the earlier event-ticket check-in acceptance test.

## Areas reviewed

- Homepage and navigation links, Business Listings wording, shared footer and contact destinations.
- Public Church approved-directory lookup, church profile, programmes, events/activity cards, connection request, prayer request and published giving instructions.
- Member onboarding and church application submission.
- Giving page, giving history, donor destination rules, UGX/USD amount entry and payment-result messaging.
- Pesapal donation checkout, payment verification and IPN status handling.
- Event ticket payment/check-in code included in the consolidated Staging PR.
- Staging read-only database checks for the approved church directory, giving view, relevant RLS policies, transaction columns and payment-status timestamp trigger.
- Static regression tests and JavaScript syntax checks through GitHub Actions.

This was a source, configuration and Staging-data review. It was not a formal penetration test, independent legal opinion, or a live payment-provider certification.

## Findings and changes

### 1. Public Church activity images

**Finding:** The He Reigns event records returned no `image_url`; the activity renderer substituted a fallback path that did not exist in the deployed source.

**Change:** Activity cards now render a branded calendar fallback when no photo exists and switch to that fallback if a previously supplied image URL fails. Existing valid photos still render normally.

### 2. Public Church donation instructions

**Finding:** The public giving view includes Airtel Money fields, but the Public Church page rendered only bank and MoMo details. The page also claimed that online funds were automatically disbursed directly to a church bank account, which was too broad for the actual Pesapal merchant-settlement flow.

**Change:** Added a published Airtel Money card and hid it when no Airtel details are published. Updated the explanatory text to distinguish online Pesapal processing from direct bank/mobile-money instructions and to avoid promising an automatic settlement route.

**Staging observation:** He Reigns is approved and has Pesapal credentials configured for the Staging Sandbox. It does not currently have a published row of bank/mobile-money/Airtel instructions in the public giving view. Therefore, its direct-giving cards should remain hidden until the church publishes those instructions. No account or payment credentials were exposed or changed.

### 3. Authenticated donor without a church affiliation

**Finding:** The Giving page allowed an authenticated user without `profiles.church_id` to choose a church, but the checkout API rejected that same user for not being linked to a church.

**Change:** The API now permits both guests and authenticated users without a church affiliation to select an approved receiving church. It still validates the church as approved and requires that church's own Pesapal setup. An authenticated member who already has a church affiliation is still restricted to that church; the API does not trust a browser-supplied alternate church ID.

The Giving page now states the receiving church and explains when the signed-in member's own church affiliation controls the destination.

### 4. Pesapal Pending Payment and INVALID responses

**Finding:** The donation verification path did not recognise Pesapal's HTTP-success response carrying provider status `500 / Pending Payment`. In addition, the donation status map treated `INVALID` like `FAILED`, while the event-ticket path already distinguished provider review from failure. The donation IPN had only enabled the explicit pending response for event-ticket transactions.

**Change:**
- Donation verification now recognises the explicit Pending Payment response and leaves the saved transaction state unchanged. It does not mark the payment failed or trigger accounting capture based on a pending result.
- The donation IPN now acknowledges Pending Payment notifications for both donations and event tickets without changing payment, accounting or fulfillment state.
- Donation `INVALID` results now return a provider-review state and preserve the existing transaction status. The donor is told not to pay again for the same reference.
- The Giving page displays explicit pending and provider-review messages.

### 5. Currency precision and Giving page markup

**Finding:** The custom donation amount input was configured with integer-only steps even when USD was selected, blocking valid cent amounts in the browser. The page also closed its document body before its navigation, checkout form and footer.

**Change:** The amount input now uses whole shillings for UGX and two decimal places for USD. The premature closing body tag was removed, and a regression test now checks that the navigation, main content and footer remain inside the document body.

### 6. Terms of Use and onboarding acceptance

**Finding:** The repository did not have a broad, central Terms of Use page.

**Change:** Added `terms-of-use.html` with platform-wide terms covering eligibility and accounts, the platform's role, church and organiser responsibilities, acceptable use, user content, events/tickets, donations and payments, subscriptions, personal information, intellectual property, third-party services, availability and suspension, disclaimers, liability, indemnity, governing law and updates.

Added Terms links to the homepage, shared footer, Giving, Public Church, signup, member join, church registration, developer information and trial-expiry page. Member onboarding and church application submission require explicit acceptance before the relevant submission proceeds.

**Legal limitation:** This is a broad general platform draft, not legal advice. It should be reviewed by qualified Ugandan counsel before being treated as the final binding agreement, especially for privacy/data-protection, consumer, fundraising, payment, subscription, refund and liability provisions.

### 7. Developer information and REOSTEC references

**Finding:** The former developer page contained unrelated company/employment information. A separate trial-expired support link also pointed to `admin@reostec.com`, and the homepage footer displayed an inconsistent Burundi-format number.

**Change:** Rebuilt the developer page around BelieversMeet, the platform's purpose and the developer's product role; removed unrelated company information. Replaced the obsolete trial-expiry email with the BelieversMeet support address and removed the incorrect +257 contact from the homepage footer.

A keyword scan of 108 regular HTML, JavaScript, CSS, Markdown and text source files (excluding oversized bundled files and JSON configuration) found the stale trial-expired address as the additional remaining match; it has been replaced. The scan found no further matches in those files.

### 8. Existing Staging access and payment architecture

Read-only Staging checks confirmed the approved church directory is exposed through the safe public directory view, and the public giving information is read from the church giving directory view. The Public Church events RPC checks that the requested church remains in the approved directory before returning activities. The transaction table has RLS enabled and a church-scoped authenticated read policy. The legacy `donations` table has RLS enabled but no policies; the reviewed online Pesapal checkout path writes to `transactions`, not that legacy table.

The payment API keeps merchant credentials server-side, validates the approved receiving church and its configured merchant account, creates a pending transaction server-side, verifies the Pesapal response against the stored reference, amount and currency, and sends completed/reversed payments through the accounting capture path. No service-role key or merchant secret is placed in frontend code.

No database migration, policy change, payment credential edit, or data mutation was performed during this review.

## Remaining verification before merge

The following still require interactive Staging checks; static tests and source inspection cannot substitute for them:

1. Test a guest donation to He Reigns using Pesapal Sandbox, confirming the selected church, amount/currency, redirect, callback, pending state, final verification and giving-history behavior. Do not use a live card or production account.
2. Test an authenticated user without a church affiliation selecting an approved church, and test a member linked to a church to confirm the server enforces that member's own church.
3. Test each public giving card after a church publishes its own approved bank, MoMo and Airtel instructions.
4. Exercise Pesapal Pending and INVALID responses against safe Sandbox transactions and confirm neither path encourages duplicate payment.
5. Complete the prior PR #11/#12 church-admin event ticket check-in browser test using only the designated dummy Staging ticket; verify the first scan succeeds and a second scan is rejected as already checked in.
6. Review the rendered terms and registration consent on desktop and mobile; obtain local legal review before treating the Terms as final.

**Release decision:** Keep PR #12 as a Staging draft until the manual checks above are completed. The request to update the homepage/review entry has been applied to `index.html`. No Production branch, Production Supabase project or live deployment was changed.


## Follow-up review: public donor navigation and church leadership routing

**Follow-up date:** 9 December 2026

### Public Giving navigation

The Public Church Give action opens `giving.html?church_id=<church UUID>`. This route is now explicitly identified as a public donor checkout before workspace navigation initializes. It hides the authenticated workspace sidebar, topbar navigation, notification control, finance chat shortcut and giving-settings edit control, and shows a standalone BelieversMeet donor header with a Back to church link. The internal Giving route without `church_id` continues to render the workspace for church staff. The change is frontend-only and does not change server-side donation authorization, recipient selection or Pesapal verification.

### Leadership and pastor request routing

A separate source/schema review is recorded in [LEADERSHIP-REQUEST-ROUTING-REVIEW-20261209.md](LEADERSHIP-REQUEST-ROUTING-REVIEW-20261209.md). The key findings are:

- The `pastor` profile role already exists and the Church Admin role-management RPC can appoint an eligible same-church member as Pastor.
- The public `church_leaders` table is only a display list and has no link to a signed-in profile ID; it must not be treated as an authorization source.
- The broad `can_manage_church_content` permission is intentionally Church-Admin/Super-Admin only. It should not be expanded to all pastors.
- Counseling is labelled as a service with the Pastor, but the current submission RPC sends notifications only to Church Admins. The `counseling_appointments` row does not persist its church ID, which should be corrected as part of a safe routing migration.
- Public Prayer & Spiritual Guidance and public prayer request queues are also limited to the current Church Admin content-management permission.
- The current Staging profile counts show no profiles assigned the Pastor role.

Proposed first routing map: counseling, prayer requests, Prayer & Spiritual Guidance and Learn about Christ to explicitly assigned Pastor accounts; Church Membership and general enquiries to Church Admin; payment and giving questions to Finance. Church Admin retains oversight and is the fallback when a route has no eligible pastoral recipient. A future migration should add explicit church-scoped route configuration, snapshot request assignments, scoped pastor RLS/RPC permissions and recipient notifications, followed by a dedicated Leadership Inbox. No pastor accounts, request assignments, RLS policies, database rows or migrations were changed in this review.

### Follow-up validation

- Latest GitHub Actions run passed **49 tests (0 failures)**, including the public donor navigation regression test.
- Staging Preview deployment for this follow-up is READY. Preview HTTP checks returned 200 for the homepage, Public Church, donor Giving, Terms of Use and developer page.
- Public donor checkout was verified by source and automated regression tests. A manual browser visual check is still recommended.
- Production remains untouched.


## Approved implementation direction: Pastors and Deacons

### Who appoints whom

1. **First Church Admin:** A person applying to register a church does not choose a role. While the application is pending, the applicant remains an ordinary member account and has no Church Admin powers. The existing Super Admin approval workflow promotes that applicant to the first `church_admin` account only when the church is approved. The registration UI now states this and no longer presents a position/role selector; its legacy position metadata is fixed to `Church Administrator` and is not an authority grant.
2. **Pastors and Deacons:** After approval, the active Church Admin appoints existing active, unblocked member accounts in the same church as `pastor` or `deacon`. The protected `assign_profile_role(uuid,text)` RPC enforces same-church scope, blocks self-role changes and blocks Church Admin/Super Admin appointment by a Church Admin. The assignment is audited in `role_audit_log`. Super Admin retains global administrative oversight.
3. **Request recipients:** Church Admin configures the individual routing categories. A person displayed in a public leadership card is not authorized to receive private requests unless their signed-in account is appointed and explicitly assigned.

### Role responsibilities and routing defaults

| Request type | Pastor | Deacon | Church Admin |
|---|---|---|---|
| Learn about Christ / New Believer | May receive assigned requests | May receive assigned requests | Oversight and fallback |
| Prayer & Spiritual Guidance | May receive assigned requests | May receive assigned requests | Oversight and fallback |
| Public, non-private Prayer Requests | May receive assigned requests | May receive assigned requests | Oversight and fallback |
| Private Prayer Requests | May receive assigned requests | No access | Oversight under existing church permission |
| Counseling Appointments | May receive assigned appointments and approve/decline their own assigned appointment | No access | May review and approve/decline any appointment for their church |
| Church Membership / general enquiries | No default assignment | No default assignment | Primary queue |
| Giving / payment issues | No default assignment | No default assignment | Church Admin oversight; Finance handles finance workflow |

If no eligible Pastor/Deacon is configured for a pastoral category, the new request falls back to the Church Admin queue/notification. Removing or revoking a leader's role prevents their account from accessing assignments. A Deacon never receives private prayer or counseling access by virtue of the role alone.

### Staging implementation in the release branch

- Removed the role/position selector from `register-church.html`; updated `signup.html` to explain automatic first Church Admin assignment.
- Added `deacon` to the protected role assignment function and Church Admin/Super Admin role controls. A privileged assignment requires the target account to be active and unblocked.
- Added migration `20261209080507_church_pastor_deacon_request_routing.sql` with church-scoped routing configuration, request-assignment snapshots, route audit history, request routing triggers, limited Pastor/Deacon inbox RPCs, counseling church scope, and narrowly scoped counseling decision permissions.
- Added `leadership-routing.html` for Church Admins and `leadership-inbox.html` for appointed Pastors/Deacons. Workspace navigation only presents each page to its intended role.
- The Pastor can approve/decline only counseling appointments explicitly assigned to that Pastor. Church Admin retains the existing ability to manage the church's counseling queue. Deacons cannot act on counseling appointments.
- No default recipient routes are configured by this migration, and no existing member is automatically promoted to Pastor or Deacon. A Church Admin must appoint eligible accounts and explicitly configure routes.

### Validation and release boundary

- GitHub Actions on the latest branch head: **61 tests passed, 0 failed**.
- Migration compiled on disposable Neon branch `bm-leadership-routing-validation-v3-20261209`; the compile copy omitted only the Supabase-specific database-owner guard and function ownership statements because Neon connects as its database owner. The committed Supabase migration remains unchanged and retains the `postgres` preflight.
- A synthetic Auth-account runtime simulation was blocked by the database tool's safety checks. It was not bypassed; therefore full role assignment and request-routing runtime behavior still requires manual Staging verification after the migration is applied.
- The disposable Neon replay schema contains an additional profile-to-public-leadership sync trigger and `church_leaders.profile_id` column that are not present in current Staging. Those replay-only objects were not relied on for this migration; public leadership-card/account linking remains a distinct follow-up.
- **No live Staging Supabase migration, role assignment, request route or test record has been applied. Production remains untouched.**


## Follow-up: automatic Church Admin appointment, Deacons and leadership routing

**Follow-up date:** 9 December 2026

### Church registration and appointment authority

The Church Registration form no longer offers an Admin/Pastor/Deacon role selector. The applicant account remains a member while the application is pending. The existing protected Super Admin church-approval workflow assigns the applicant the first `church_admin` role only when the church is approved. After approval, the Church Admin may appoint active, unblocked same-church members as `pastor` or `deacon` through the protected role-management RPC. Only the Super Admin can appoint/change another Church Admin. The existing role-audit log remains the record of role changes.

### Pastor and Deacon scopes

- Pastors may be routed new-believer, prayer-guidance, prayer-request and counseling items. They may approve or decline counseling appointments explicitly assigned to them.
- Deacons may be routed new-believer, prayer-guidance and non-private prayer-request items. They cannot receive private prayer requests or counseling appointments.
- Church Membership, general church enquiries and Finance/giving matters remain with their existing Admin/Finance workflows.
- Church Admins retain oversight notifications. An empty route falls back to the Admin queue.
- Pastors and Deacons use a dedicated Leadership Inbox backed by a SECURITY DEFINER scoped RPC. Their access does not expand the broad `can_manage_church_content` permission.

### Public leadership board

The Church Admin may publish or hide active appointed Pastors and Deacons on the Public Church “Meet the Leadership” section. The public card is linked to the real `profiles.id`; the public display name and role are derived from the appointed profile. A public leadership card is not an authorization source. When a profile is demoted, blocked, made inactive or moved to another church, its linked card is removed, invalid routes are disabled and outstanding assignments are closed.

### Staging database reconciliation

The live Staging migration ledger already contains version `20261209080507` named `church_pastor_deacon_request_routing`. The current GitHub `staging` and work-branch trees do not contain that original migration file, so the repository contains a later idempotent forward/canonical migration at `20261209080507_church_pastor_deacon_request_routing.sql` to preserve the complete schema definition in version control.

Read-only Staging checks confirmed the request-routing tables, assignment policies, profile-linked leadership board column, counseling church scope, routing triggers, Pastor/Deacon functions and counseling status RPC already exist. All relevant SECURITY DEFINER RPCs are executable by `authenticated`; the anonymous role does not have execute permission. The current Staging counts were: 0 Pastor profiles, 0 Deacon profiles, 0 configured routes, 0 request assignments, 0 route-audit rows and 0 linked public leadership cards. No real member was appointed and no request was rerouted in this review.

No additional Supabase migration was applied during this follow-up because the equivalent routing schema was already present in Staging. The repository now contains the canonical routing migration at `20261209080507_church_pastor_deacon_request_routing.sql`, and the live Staging ledger records version `20261209080507` under the matching name. The public-leader privacy migrations are also aligned with the live ledger at `20261209081434` and `20261209081535`. The earlier missing-source/history warning is resolved; do not reapply these already-recorded migrations.

### Validation

- GitHub Actions passed **61/61 tests** on the leadership implementation commit; a further test run is underway for the entitlement-gated navigation and counseling-recipient copy.
- The migration compiled on a disposable Neon validation branch. A separate disposable behavioral exercise verified Pastor/Deacon routing, private-prayer restrictions, empty-route Admin fallback, route revocation and public-card cleanup. No test rows were retained.
- The counseling decision RPC is present on Staging and covered by CI. A full live user/browser test still requires an appointed Pastor test account; no genuine Pastor/Deacon role was assigned for this review.
- Production remains untouched.


## Final Staging application and rollback-only integration verification

**Staging migration ledger:** `20261209080507_church_pastor_deacon_request_routing` — applied successfully to Supabase Staging project `namosoubpvwbspuczzqj` on 9 December 2026. The repository migration filename is aligned to the exact ledger version so a later CLI push will not attempt to apply the same migration again.

Post-application checks:
- All 3 new request-routing tables exist with RLS enabled.
- 5 new routing/scope/notification triggers are installed.
- The protected request, routing, role and counseling functions are SECURITY DEFINER with empty search paths.
- Anonymous users cannot select route/assignment tables or execute the leadership inbox RPC.
- Authenticated route/assignment reads remain filtered by RLS.
- Existing counseling rows were church-scoped; the Staging row count after backfill showed zero counseling appointments with a missing church ID.
- Existing role state is unchanged: 0 Pastor profiles and 0 Deacon profiles.
- Routing remains unconfigured by default: 0 routes, 0 assignment rows and 0 routing-audit rows after tests.

### Rollback-only Staging integration test

A transaction used existing He Reigns Staging test profiles to temporarily appoint a test member as Pastor and a test Finance account as Deacon, set routes, submit synthetic new-believer, guidance, membership, public/private prayer and counseling requests, call both inboxes and execute the counseling decision. The entire transaction was rolled back.

Observed within that transaction:
- Pastor inbox contained 5 requests, including private prayer and counseling.
- Deacon inbox contained 3 requests: new believer, prayer guidance and public prayer. It contained no private prayer and no counseling.
- The Pastor successfully approved the assigned counseling appointment; the appointment status became `Approved`, that Pastor's counseling assignment closed, and the requester notification was present.
- The Deacon's attempt to approve counseling was denied by the database authorization path.
- The Deacon could mark an assigned new-believer request as contacted.
- 8 request-assignment notifications were created for the assigned Pastor/Deacon recipients during the test transaction.
- Church Admin oversight notifications were also created for conversion/prayer requests, including requests that were assigned to leaders. Membership requests therefore remain in the Admin oversight queue; Admin is not removed from the workflow.

After rollback, independent counts confirmed no new Pastor/Deacon roles, route rows, assignment rows, synthetic requests or test notifications were persisted. The three original He Reigns test profiles retained their original roles.

**Current leadership-card boundary:** Staging now has `church_leaders.profile_id`, linked to `profiles.id` by a foreign key and unique church/profile index. The Church Admin UI can publish or hide eligible appointed Pastors and Deacons. The public page selects only display-safe fields; anonymous users cannot select `profile_id`, while authenticated management can use it. The public card remains display-only and does not itself grant inbox or request access; that authority comes from the authenticated profile role and explicit route assignment. Staging currently has zero published leader rows. Production was not modified.


### Preview deployment note – 9 December 2026

The current reviewed PR head is `18e6a5d6229fe93bba141411363c663670b0fdfb`. The latest READY Staging Preview is deployment `dpl_BgGQxhRsikNeWvqJTb9ahE6oJdXf`, commit `d7a2743c77abbaee00431be76b21020c1d19bd37`, at `https://believersmeet-app-git-work-70ed49-adoniakasango-3522s-projects.vercel.app`. Comparing that deployment commit with the current PR head shows only review-document updates, the already-ledger-aligned migration filename correction/removal, and a regression-test update; no HTML or JavaScript application files changed after `d7a2743`. The Preview therefore contains the current application frontend. Vercel's free-plan daily deployment-creation limit is currently blocking a new build; do not bypass project protection or change deployment settings to get around it. Production has not been touched.


### Final release validation (9 December 2026)

- GitHub Actions run **#138** on the final review-document head completed successfully: **62 tests passed, 0 failed**.
- Staging schema and rollback-only request-routing verification were completed after the migration was applied.
- Latest Vercel Preview deployment remains READY; the registration, Leadership Routing, Leadership Inbox, Public Church and Public Giving pages returned HTTP 200 in the preview checks.
- The PR remains a draft pending a human browser review of the role appointment and routing screens. Production has not been changed.


### Public leadership ID privacy hardening – 9 December 2026

The live Staging `church_leaders` table originally granted anonymous table-wide SELECT, which also exposed the new internal `profile_id` link. This was corrected with applied Staging migrations `20261209081434_restrict_public_church_leader_profile_ids` and `20261209081535_restrict_public_church_leader_table_select`: anonymous table-wide SELECT is revoked and only the display-safe columns (`id, church_id, name, role, bio, image_url, created_at`) are granted. The internal `profile_id` remains selectable to authenticated Church Admin functions/accounts only. Read-only permission verification returned anonymous `profile_id` SELECT = false, anonymous `name` SELECT = true and authenticated `profile_id` SELECT = true.

The Public Church leadership query now explicitly selects only the display-safe columns, and a regression test enforces this. The latest GitHub Actions run #144 passed **63/63 tests**: https://github.com/adon-cyber/believersmeet-app/actions/runs/48259494597.

**Preview status:** the READY deployment at commit `d7a2743` already contains the current Public Church column selection. The six later commits contain no HTML or JavaScript changes, so the preview is suitable for the remaining frontend browser checks, including the leadership-board display. A fresh deployment remains blocked by Vercel's daily free-plan quota.

## Consolidated Staging release review – 9 December 2026

### Current source and release scope
- Repository: `adon-cyber/believersmeet-app`.
- Integration branch: `work/staging-main-integration-public-church-20261209`.
- Reviewed head: `18e6a5d6229fe93bba141411363c663670b0fdfb`.
- Pull request: [#12 – Staging review: Public Church, giving and Pastor/Deacon leadership](https://github.com/adon-cyber/believersmeet-app/pull/12), targeting `staging`.
- Scope includes the broad Terms of Use and onboarding acceptance, refreshed developer/support information, public donor checkout navigation, public church content/giving, Pesapal pending/INVALID handling, automatic first Church Admin assignment after Super Admin approval, Pastor/Deacon appointment and scoped request routing, public leadership-board linking/privacy, and the event-ticket one-time check-in work already present on the integration branch.

### Live Staging confirmation
- Supabase Staging project `namosoubpvwbspuczzqj` is `ACTIVE_HEALTHY` on PostgreSQL 17.
- The migration ledger contains the event check-in, ticket-reference search, Pastor/Deacon routing, and both public-leader privacy migration versions: `20261208141907`, `20261209060308`, `20261209080507`, `20261209081434`, and `20261209081535`.
- The three Pastor/Deacon routing tables exist with RLS enabled. Scoped inbox and routing functions have empty search paths and no anonymous EXECUTE grants.
- Anonymous access to `church_leaders.profile_id` is denied; anonymous access to the display-safe leadership fields remains permitted. The Public Church frontend query selects only those display-safe fields.
- Staging currently has 0 appointed Pastor profiles, 0 Deacon profiles, 0 request routes, 0 assignments and 0 linked public leader cards. This is the expected unconfigured starting state; no real leader has been appointed and no live request has been routed by this review.
- One existing row is present in the private event-check-in ledger. This review did not add, delete or modify it.
- No migration was applied and no user, payment or request data was changed during this final source/schema review.

### Automated checks and Preview
- The current PR-head GitHub Actions workflow completed successfully. Its JavaScript syntax check and `node --test tests/*.test.cjs` step both passed.
- The latest READY Preview is [the Staging integration Preview](https://believersmeet-app-git-work-70ed49-adoniakasango-3522s-projects.vercel.app), deployment `dpl_BgGQxhRsikNeWvqJTb9ahE6oJdXf`. Its application HTML/JavaScript matches the reviewed PR head; the later commits contain documentation, migration-file alignment and test changes only.
- Vercel's daily free deployment limit has blocked a newer deployment. The existing READY Preview remains the single browser-test link; a new deployment should be created only after the quota resets normally.

### Open security and operational findings
- Supabase's current security linter marks `public.church_directory` and `public.church_giving_directory` as SECURITY DEFINER views. Their present definitions expose only approved-church identity fields and published manual-giving fields, not church secrets, but they still bypass base-table RLS as owner-executed views. Plan a separate security-invoker/underlying-grant and RLS hardening change, with public and authenticated regression tests, before treating the database audit as fully clean. Do not change these view semantics casually in this release.
- Six anonymous-executable SECURITY DEFINER RPCs are flagged. The reviewed definitions return a boolean, enabled currency codes, aggregate registration counts, or public/approved event metadata with a bounded church-event limit. Keep these endpoints under periodic least-privilege review and ensure they remain limited to public information.
- Leaked-password protection is disabled in the Staging Auth configuration; this is a configuration hardening item for an authorised administrator.
- Supabase also reports RLS policy init-plan/performance warnings and one duplicate accounting journal-line index. These are follow-up performance/maintenance items, not reasons to remove existing RLS protections.
- A no-policy warning on a table with RLS enabled means client access is denied by default; it is not by itself evidence of public exposure. Each such table still requires an intentional owner/RPC access review.

### Manual Staging acceptance still outstanding
1. Use an approved dummy/member account to appoint a Pastor and a Deacon through Member Management, then configure the routing categories in Leadership Routing.
2. Submit safe synthetic requests and verify Pastor/Deacon inbox boundaries, Admin oversight, fallback routing, and Pastor-only counseling decisions in a browser.
3. Verify Public Church → Give opens the standalone donor layout without the workspace sidebar and returns to the selected church.
4. Run a Pesapal Sandbox donation through the pending and final verification screens; do not use live payment credentials or submit repeated charges.
5. Use the designated dummy event ticket to verify one successful check-in and one rejected duplicate.
6. Have qualified Ugandan counsel review the Terms of Use before treating them as the final binding agreement.

**Release boundary:** This integration targets Staging only. The Production branch, Production Supabase project, Production deployment/domain and Production Pesapal settings remain unchanged. Passing static tests and SQL checks does not replace the listed authenticated browser tests or the legal review.


### Related open Events work not included in this integration
- PR #11 (event passes and secure one-time check-in) is already contained in the integration branch.
- PR #7 (paid-ticket Finance contact, Finance-role-based access and Accounting navigation) and PR #8 (free-event coupon issuance and private attendee-photo storage) remain separate draft Staging PRs. Both report merge conflicts against Staging and are not part of PR #12. Their changes have not been silently dropped or partially copied into this release. They need conflict resolution and their own complete regression/security checks before being added to the one Staging branch.

---

## Final Staging reconciliation — 9 December 2026

This section is the current release-state record and supersedes earlier status statements in this document where they describe PR #7/#8 as open, the public church directory views as still security-definer, or the Events/Calling/Singles work as not yet integrated.

### Branch and release boundary

- Protected `staging` HEAD: `0190f995372ab89c659a16a9c7998c38fa98f77f`.
- Production `main` HEAD remains `c582755f2c921d5d12001f829d71cf43c2916fa0`.
- There are no open pull requests. The old draft PRs #1, #7, #8, #11 and #14 were closed with notes identifying the replacement integrations. Their branches remain available for historical review.
- Production source, Production Supabase migrations, Production Edge Functions, Production Vercel deployment and Production Pesapal settings were not changed.

### Integrated Staging work

The following work is now consolidated in Staging:

- PR #12: public church and Giving updates, Terms of Use, donor-mode navigation, leadership routing, Pastors/Deacons, ticket reference lookup and the private one-time admission check-in foundation.
- PR #13: invitation-authorized one-to-one calls, group-call UI, group Agora token function source, JWT checks and regression coverage. The two video-call migrations were already in the Staging ledger; source was restored without replaying them.
- PR #15: Singles Corner profile, consent, safety and discovery UI plus migration-source reconciliation. Discovery remains deliberately blocked while the stored consent document version is `0.3-draft`.
- PR #16: assigned Church Finance contact/inbox, paid-ticket accounting-readiness preflight, buyer-only pending-ticket recheck, private attendee-photo Storage, Free-only coupon workflow, Paid Tickets status display and Accounting sidebar permission checks. The existing private check-in ledger and `event_ticket_check_in(uuid,text)` RPC remain the only admission check-in implementation.
- PR #17: accessible Free-event registration confirmation before the existing registration RPC.
- PR #18: converts `church_directory` and `church_giving_directory` to security-invoker views, with narrow grants and approved/published RLS policies.
- PR #20: pins the shared `update_updated_at_column()` trigger function to an empty search_path; its trigger body and attachments are unchanged.

### Database and security verification

- Staging records 49 applied migration versions. Every recorded Staging migration version has a matching source migration file in the current repository tree.
- The repository currently contains 128 migration SQL files. 79 source files do not have a matching row in the current Staging migration ledger. They must be classified as historical, alternate, manually applied or not applied before any replay; do not bulk-run them.
- The latest applied Staging migration is `20261209094840_lock_updated_at_trigger_search_path`.
- Supabase's critical security issue category now reports zero findings. Both public church directory views have `security_invoker=true` and `security_barrier=true`; the underlying tables retain RLS and narrowly scoped column grants. Anonymous and authenticated directory row counts remain unchanged (2 church directory rows and 0 published giving rows at review time).
- The attendee-photo bucket is private, has a 5 MB limit and allows JPEG, PNG and WebP. Its three Storage object policies are authenticated-only.
- Paid-ticket accounting readiness is service-role-only. The buyer-only pending tracking lookup is authenticated-only and verifies the caller owns the pending, unissued order.
- The existing private one-time check-in ledger is retained; the alternative public admission-check-in table/RPC from an older candidate was deliberately excluded.
- Both `agora-token` and `group-agora-token` are active in Staging with JWT verification enabled.

### Automated and Preview checks

- The final Staging workflow succeeded. The full repository static/syntax suite passed **142 tests, 0 failures**.
- The SQL contract for the public church directory view hardening passed against the live Staging database. The Finance, attendee-photo, paid-ticket preflight and buyer-only tracking SQL contracts also passed against Staging.
- A READY Vercel Preview was built from `6f279fe55d349f4dcf62ab31e5c20b7da4d2916f`. Its application files match the final Staging app source; subsequent commits only corrected a test matcher and merged the same documentation/test-only changes. The shared Preview URL is:

  `https://believersmeet-qtwemgca2-adoniakasango-3522s-projects.vercel.app/?_vercel_share=aF3ydQVWf6E7FZSgvqMLBGA0N2f4HsoQ`

  The share link expires on 10 December 2026. The deployment's `js/supabase-config.js` points to the Staging project `namosoubpvwbspuczzqj`, not Production. Root, Terms, Public Church, donor Giving route, Events, Singles Corner, leadership routing/inbox, group chat/call, one-to-one call, Accounting Team and Chat all returned HTTP 200.
- This is a Vercel Preview URL, not the Production URL. The most recent automatic `staging` branch deployment still points to the earlier video-call merge; the build limit prevented a fresh alias deployment for the final Staging HEAD.
- Paid checkout remains release-gated. The share Preview hostname is not the dedicated Staging alias used by the UI gate, so do not treat a disabled Buy Ticket button in this Preview as proof of a failed payment integration. Do not submit a live or duplicate payment as part of acceptance.

### Remaining findings and release gates

- The shared `update_updated_at_column()` trigger function now pins an empty search_path; the corresponding mutable-search-path warning is cleared.
- Remaining non-critical Supabase security warnings: six anonymous-executable SECURITY DEFINER read/metadata RPCs, 234 authenticated-executable SECURITY DEFINER business RPCs, and disabled Auth leaked-password protection. Review each RPC's returned data and purpose; do not revoke business RPC permissions blindly.
- Remaining performance warnings: 21 RLS init-plan findings, 9 multiple-permissive-policy findings and one duplicate accounting journal-line index. These are follow-up review/maintenance items, not permission to weaken RLS.
- The Production Supabase project reports `ACTIVE_HEALTHY` and its publishable API keys are enabled, but database-management connector calls fail authentication for the stored `postgres` and `supabase_read_only_user` credentials. This prevents a fresh Production migration/schema audit through the connector; it is not evidence that the live Supabase API or website is down. No Production password was reset.
- Manual browser acceptance is still required using approved dummy Staging accounts: Pastor/Deacon appointment and request routing; donor-mode navigation; Free registration confirmation; Free coupon issuance and attendee-photo ownership; Finance inbox/contact boundaries; one-to-one and group calls; and one successful plus one rejected duplicate check-in.
- Paid-ticket readiness should be tested without submitting a real Pesapal charge. Confirm mapping, functional/source currencies, an approved effective rate and an open accounting period first.
- No live Pesapal payment, real member-role assignment, leadership route assignment or synthetic private prayer/counseling submission was performed during this review.
- Singles discovery remains disabled until final consent documents are approved. The Terms of Use and Privacy Notice still require qualified Ugandan legal review and completion of the legal entity/DPO/retention placeholders.

**Release decision:** Staging is consolidated and automated checks are green. It is ready for controlled browser acceptance, not yet a blanket Production promotion. Keep Production isolated until the manual checks, legal review, Vercel fresh deployment and Production database-connector access are resolved.


## Current release readiness register — 9 December 2026

The authoritative status snapshot is maintained in RELEASE-READINESS-REGISTER-20261209.md. It supersedes earlier statements in this historical review where the branch SHA, applied migration count, Singles Corner status, RLS warning counts or deployment state differ. Read that register before any Production decision.
