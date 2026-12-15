# BelieversMeet — Implementation Status and Roadmap

**Status checked:** 15 December 2026  
**Staging integration source:** c56312f9340277c75a2ca2aa6114f67e72340f8e (12 December 2026).  
**Important:** A later PR head or Preview deployment may contain features beyond this Staging commit. This register keeps those states separate.

## 1. Current release picture

| Area | Verified position at review |
|---|---|
| Staging source | The integration branch contains the product foundation, community pages, public church experience, church registration/approval, church-owned identity, groups, leadership routing, events, giving, video calling and substantial Accounting code. |
| Staging database | Separate Staging Supabase project. A 15 December read-only review confirmed five specifically repaired migration ledger entries; this was metadata-only, not SQL replay. The full read-only reconciliation found 142 canonical Staging migration files versus 102 live ledger versions: 63 exact version matches, 79 source-only files and 39 live-only versions. Most live-only entries map to draft PRs #30/#32/#35/#36; one is on the Preview integration branch; five are covered by the previously authorised metadata-only repair; four still need provenance. No bulk replay or history repair is authorised. See SYSTEM_RECONCILIATION_AND_FEATURE_TRACEABILITY_20261215.md. |
| Production source/deployment | The latest READY Production deployment then visible was main commit c582755f2c921d5d12001f829d71cf43c2916fa0, created 21 November 2026. Do not describe newer Staging features as Production live. |
| Preview | Several READY Previews exist, each for a specific commit. The 15 December Staging Preview base commit was a20d0b779c28a0d19536849b711b3f7b5d70e36c. PR #32's exact head had a READY Preview. PR #38's READY Preview was for an older commit, not its latest head. |
| Vercel quota | Hobby daily deployment API limit had been reached on 15 December. No upgrade/payment is assumed; preserve future Preview attempts for high-value current commits. |

## 2. Live Staging database and Edge Function state (read-only inspection, 15 December 2026)

A read-only PostgreSQL catalogue inspection of BelieversMeet-Staging returned 119 public tables + 23 private tables = 142 total, all with RLS enabled; 37 also had FORCE ROW LEVEL SECURITY. It found 3 public views and 398 SQL functions across public/private. Six Edge Functions were ACTIVE: member-signup v12, notification-dispatch v2, notification-push-config v2, youtube-search v3, agora-token v2 and group-agora-token v6.

This evidence is distinct from the Git Staging source snapshot at commit c56312f (12 December). Live Staging contains private attendance, notification-delivery, chat-identity and donation checkout idempotency structures. The notification-dispatch v2 and notification-push-config v2 functions are absent from that canonical baseline but their exact deployed source text matches the unmerged PR #32 branch; live member-signup v12 also exactly matches PR #32 and adds referral attribution. Treat these as branch/source alignment work, not permission to recreate, replay or drop objects.

The live database also contains retired Singles Corner tables even though Singles Corner is disabled and removed from active navigation. Their presence is historical database state, not an active user-facing module.

See DATABASE_DICTIONARY.md, RPC_CATALOG.md, API_CONTRACT_CATALOG.md and ROLE_PERMISSION_MATRIX.md for exact catalogue details.

## 3. Staging feature baseline

Feature families present in the documented Staging source:
- Public homepage, public church directory/profiles, legal pages and church discovery.
- Member authentication/profile, church joining, feed, connections, messaging, groups and notifications.
- Church administration, church-owned identity/branding, registration review and leadership routing/inbox.
- Prayer, counselling, testimonies, sermons/media, programmes, documents, gallery, business directory and community needs.
- Events, individual member invitations, registrations, ticket references and check-in controls.
- Giving configuration, Pesapal donation checkout/verification/IPN handling and donor history.
- One-to-one and group video call UI plus authenticated token functions.
- Super Admin governance and billing/trial UI.
- Church Accounting foundation, double-entry journals, budgets, permission model, reconciliation, exchange rates and reporting.

Source presence does not mean every feature is browser-accepted, provider-certified or active in Production.

## 4. Important current limitations

### Pesapal and payments
- Donation code distinguishes PENDING, COMPLETED, FAILED, REVERSED and provider INVALID/review behavior. The explicit Pesapal HTTP 200 / status 500 / Pending Payment response remains non-terminal.
- Event-ticket checkout and verification are deliberately restricted to Vercel Preview and server-side release flags in the Staging source.
- Event-ticket checkout requires deferred-revenue accounting readiness and checks currency precision and supported event-ticket accounting currency.
- A previous Staging review observed a completed USD event payment whose ticket remained held because the approved USD-to-UGX accounting rate was unavailable. This is an integrity hold, not permission to issue a ticket manually without Finance reconciliation.
- PR #40 adds timeout/ambiguous-submit hardening for event-ticket Pesapal. At review time it had source assertions but no current-head Preview or full Sandbox/browser E2E. Keep it draft pending CI/Preview and end-to-end acceptance.
- The five-version repair recorded in PR #39 restored/hash-checked original SQL files, then repaired Staging migration history only. SQL was not replayed. Other migration discrepancies remain separate review items.

### Events and volunteers
- Individual member event invitations and event participation data exist in Staging.
- Church-to-church invitation inbox, accepted/declined organisation-level participation and timezone-aware volunteer scheduling are in draft PR #38.
- The new PR #38 database objects were absent from the Staging database at the 15 December inspection, and the current PR head had no matching READY Preview. An older Preview commit is not proof of current behavior.
- Do not submit writes against Staging for a feature whose database contract has not been rolled out and verified.

### Accounting and multicurrency
- The Staging foundation includes a currency catalogue and ISO minor-unit precision, accounting settings, chart of accounts, funds, departments, periods, double-entry journals, budgets, approvals, reconciliation, exchange-rate and reporting modules.
- Native-currency account balances, full multi-currency journal workflow, FX positions and period-end foreign-currency valuation require additional implementation and acceptance.
- PRs #34 and #35 contain guided native-multicurrency setup and source-recovery work; their heads were not READY Preview deployments. The native multi-currency feature gate must remain off until source/database state, permissions, accounting behavior and regression tests are confirmed.
- PR #36 is an accounting permission/workflow acceptance audit. Browser role acceptance remains distinct from SQL/source tests.
- PR #37 proposes audited giving-category mapping and FX direction defaults; do not assume mappings/rates were changed by the draft.

### Community, messaging and governance
- Shared profile identity, cross-church relationship enhancements and quoted message replies are represented in draft PR #32. Its exact head had a READY Preview, but that does not mean the work is merged into Staging.
- A separate Super Admin navigation refinement is in draft PR #33; preserve the full platform-administration functions and role scope when simplifying the menu.
- UI spacing/branding/privacy work remains represented in draft PRs #28 and #30; the exact current heads did not have a confirmed matching READY Preview at the deployment audit.
- In-app notifications and realtime behavior exist in source. Full email/push sender setup and delivery acceptance remain operational dependencies.
- Singles Corner is disabled and removed from active navigation. Keep it retired.

## 5. Open draft pull requests checked 15 December 2026

These pull requests were open and marked draft during review. None was merged by this documentation task.

| PR | Workstream | State / release interpretation |
|---|---|---|
| [#28](https://github.com/adon-cyber/believersmeet-app/pull/28) | Standardise spacing across screens | Draft; exact current head not verified by a READY Preview. |
| [#30](https://github.com/adon-cyber/believersmeet-app/pull/30) | Unified BelieversMeet branding and Privacy Notice | Draft; partial historical Preview evidence only; final head not confirmed deployed. |
| [#32](https://github.com/adon-cyber/believersmeet-app/pull/32) | Profile identity, messaging replies, Super Admin governance and Accounting UI | Draft; exact head had a READY Preview; two-account/role browser acceptance required. |
| [#33](https://github.com/adon-cyber/believersmeet-app/pull/33) | Super Admin single-navigation refinement | Draft; current head not deployed to a verified Preview. |
| [#34](https://github.com/adon-cyber/believersmeet-app/pull/34) | Guided native-multicurrency setup UI | Draft; no current-head READY Preview; feature gate remains off. |
| [#35](https://github.com/adon-cyber/believersmeet-app/pull/35) | Native-multicurrency Staging source recovery | Draft; no current-head READY Preview; database/source reconciliation required. |
| [#36](https://github.com/adon-cyber/believersmeet-app/pull/36) | Accounting permissions/workflow acceptance audit | Draft; automated evidence does not replace role-based browser acceptance. |
| [#37](https://github.com/adon-cyber/believersmeet-app/pull/37) | Audited giving mappings and FX direction defaults | Draft; proposed changes are not assumed applied. |
| [#38](https://github.com/adon-cyber/believersmeet-app/pull/38) | Church event invitation inbox and timezone-aware volunteers | Draft; current head not Preview-verified; required database objects absent from Staging during review. |
| [#39](https://github.com/adon-cyber/believersmeet-app/pull/39) | Event-ticket Pesapal SQL evidence archive and migration-repair record | Draft; documentation/recovery package, not a website feature deployment. Five metadata-only Staging ledger repairs are separately verified. |
| [#40](https://github.com/adon-cyber/believersmeet-app/pull/40) | Bound event-ticket Pesapal network requests | Draft; source assertions passed, but no current-head Preview or full Sandbox/browser E2E at review time. |
| [#41](https://github.com/adon-cyber/believersmeet-app/pull/41) | Vercel deployment and undeployed-work register | Draft; documentation only, no deployment or merge. |

PRs may be based on staging, an intermediate Preview branch or another work branch. Review exact base and head commits before integrating a chain of work.

## 6. Current READY Preview references

| Purpose | Commit | Result | What it proves |
|---|---|---|---|
| Staging Preview base | a20d0b779c28a0d19536849b711b3f7b5d70e36c | READY | The exact baseline Preview exists; it is not Production. |
| Profile/chat/governance/Accounting UI (PR #32) | f37bdaad5a2f43366bddd30a66850a355c296d74 | READY | Exact PR #32 head had a Preview; browser acceptance and Staging integration remain separate. |
| Church invitations/volunteer inspection (older PR #38 work) | 24cebd3e3a5f4297ae801dd0b0450c9f54077440 | READY, older head | Only the older commit is deployed; not proof for current PR #38 head 9b7ca97f. |

A READY Preview is evidence only for its exact commit. Recheck the deployment record/URL before using it.

## 7. Staging database and migration history

A Staging read-only preflight for event-ticket recovery recorded 18/18 expected function fingerprints and 36/36 named structural checks present; seven core event-ticket/accounting tables had RLS enabled. A selected five-version event-ticket migration-ledger repair was completed on 15 December after original SQL files were restored and SHA-256 checked. It was metadata-only and did not execute SQL.

The five versions were 20261129170000, 20261129180000, 20261129190000, 20261129200000 and 20261130100000.

The recorded Staging migration ledger contained 102 rows with latest version 20261215094919 at the time of the check. This is a database-ledger observation, not proof that every repository migration file is reconciled. 20261130231700 and other differences were deliberately not mass-repaired. Continue one migration/source/schema match at a time.

## 8. Recommended roadmap

### Priority 1 — Financial correctness and payment reliability
- Finish Pesapal donation and event-ticket Sandbox verification with repeatable references and server-side records.
- Complete event-ticket timeout recovery and idempotency review before any ticket checkout enablement.
- Reconcile every completed/reversed payment with its accounting journal outcome.
- Fix remaining currency, FX-direction and reconciliation-account native-currency mismatches.
- Complete accounting permission acceptance using separate Church Admin, Finance preparer, approver and poster accounts.
- Preserve the native multicurrency feature gate until the whole ledger workflow is proven.

### Priority 2 — Church participation and ministry operations
- Complete church-to-church event invitation inbox: invited church visibility, accept/decline, named participants, attendance and organiser communication.
- Finish volunteer sign-up/approval, roster and timezone-aware schedules; make coordinator and response ownership clear.
- Verify church-owned identity throughout workspace, public pages, receipts and event passes.

### Priority 3 — Community and governance
- Complete quoted replies in direct/group chat and confirm member/admin names/photos resolve consistently.
- Complete cross-church profile/friend request behavior and privacy settings.
- Audit Super Admin navigation and retain all platform controls: applications, users/roles, moderation, announcements, audit records and billing.
- Confirm announcements have target audience, schedule, expiry, delivery and audit behavior.

### Priority 4 — Release safety and documentation
- Reconcile migration source and target ledgers individually.
- Maintain a current exact-SHA Vercel Preview register.
- Complete two-role browser/mobile tests and manual provider acceptance.
- Finalise Privacy Notice, Terms and transactional email sender review with qualified/legal and provider approval.
- Do not attempt a broad Production release until the complete Staging acceptance package is signed off.

## 9. Acceptance gates by domain

| Domain | Minimum release evidence |
|---|---|
| Identity / roles | Member, Church Admin, Finance and Super Admin account tests; allow and deny paths; profile and church ownership verified. |
| Church application | OTP, submit, evidence upload, review, request changes/re-submit, approve/reject, status notification and join-code release verified. |
| Feed/chat/groups | Two-account and cross-church tests; membership, blocking and message privacy verified; replies tested if merged. |
| Notifications | Realtime in-app test, mark-read behavior, email/push provider delivery test and failure handling. |
| Events | Free and paid paths, invited church response, capacity, coupons, registration, cancellation and check-in verified. |
| Pesapal | Sandbox order, active IPN, verified terminal/pending/reversed states, duplicate/replay safety, timeout and retry policy, transaction record. |
| Accounting | Functional currency, periods, mapped source event, journal lifecycle, approvals, posting, reversal, trial balance and reconciliation evidence. |
| Storage | Allowed/denied upload/download with member, Church Admin and Super Admin; private object path and signed/public URL rules. |
| Video | Remote audio/video between separate authenticated users/devices; invitation, token, expiry, leave/end and failure cases. |
| Production | Exact source SHA, separate Production DB review, secrets/config check, backup/rollback and explicit owner approval. |

## 10. Items intentionally not assumed

- A READY Preview does not mean the change is merged into staging or released to Production.
- A UI screen does not prove the underlying table/RPC exists in the target database.
- A provider redirect does not prove payment completion.
- A completed Pesapal payment does not by itself prove ticket issuance or accounting posting.
- A migration in Git does not prove it was applied.
- A currency in the ISO catalogue does not prove it is enabled by the merchant or supported by a specific accounting routine.
- A green syntax/static check does not prove a full browser, payment, media or security test.
- This documentation does not authorise a merge, migration, environment change or Production deployment.

## 10. Whole-application inventory and feature traceability

The 15 December read-only repository reconciliation inventoried **52 root HTML pages, 37 JavaScript modules, seven Vercel API routes and six active live Staging Edge Functions**. It traced the main onboarding, authority, church administration, leadership, chat/video, Pesapal and Accounting caller paths and compared all 142 source migration versions with the 102-row live Staging ledger.

The page inventory confirms the member, public church, church workspace, Church Admin, Platform Super Admin, giving, event-ticket, accounting, ministry, leadership, communications and policy surfaces. It also identifies three admin compatibility redirects, the signup choice gateway, a lingering developer-information link, the Attendance page present only in PR #32, and an accounting reconciliation module whose active loader needs clarification.

Current delivery state must remain branch-specific:
- PR #32 contains the source matching live notification-dispatch v2, notification-push-config v2 and member-signup v12; it remains open/draft.
- PRs #34–#36 are a dependent native-multicurrency/accounting chain.
- PR #38 contains church-to-church event invitations and timezone-aware volunteer scheduling; this is not part of the canonical Staging baseline.
- PRs #37–#41 are based on a separate Preview integration branch and require deliberate ancestry reconciliation before Staging integration.
- Four live migration versions remain without an identified file in the inspected canonical/active PR trees; five other versions are separately covered by the approved metadata-only repair evidence.

See [SYSTEM_RECONCILIATION_AND_FEATURE_TRACEABILITY_20261215.md](SYSTEM_RECONCILIATION_AND_FEATURE_TRACEABILITY_20261215.md) for the complete 52-page catalogue, all 37 module names, route contracts, critical RPC caller map, migration version lists, PR provenance map and the required documentation rule for future feature changes.

No database write, migration replay, Vercel deployment, merge or Production action was performed by this review.


## 11. Migration provenance update

The four live-only ledger versions previously marked “unresolved” now have known origins or preserved source evidence. The exact SQL for the original live Attendance foundation (20261213182044) was recovered from the Staging migration ledger and preserved in \`docs/archived-attendance/\` as a non-executable \`.sql.disabled\` archive. The older archived Attendance design is not the applied schema. PR #32's current Attendance migration has a different SQL body and version; the live Attendance security hardening is independently matched to the PR #32 hardening migration.

A targeted footprint audit of the 79 source-only migration files found that most core table/column/function/policy effects are represented in the current schema, but with important legacy removals and model changes (Auth users plus profiles rather than public.users; subscription entitlement helpers replacing old access functions; event-registration security triggers replacing an earlier update trigger; and a new volunteer-roster shape). The migration ledger remains incomplete as a provenance record. Do not use the raw 79/39 counts to justify bulk replay or blanket repair.


## 12. Accounting migration provenance and staged dependency chain

The native multicurrency/reconciliation code recovery is tracked in PRs #34–#36, stacked on PR #32. Read the chain in order. PR #35 contains four migrations with no matching live migration-ledger rows, but all 23 table names and every function name declared by those files were found in the live Staging catalogue. Two additional PR #35 versions (20261213202455 and 20261214170000) are already in the ledger. PR #36's two migration versions are also in the ledger and exactly match its source files.

Live Staging has RLS enabled on all 23 accounting tables reviewed. The FX account/fund positions table has no direct RLS policy and no direct anon/authenticated table privileges; maintain the RPC/SECURITY DEFINER access boundary. The native multicurrency journal feature flag is false in both current Accounting settings rows (0/2 enabled). Do not present native multicurrency journals as generally enabled.

CI/Preview checks at the review point:
- PR #32 JavaScript syntax check and Vercel commit status succeeded; its exact recorded head had a READY Preview.
- PR #34 Vercel status succeeded; no GitHub pull-request workflow run was returned for the exact head in the inspected result.
- PR #35 JavaScript syntax check succeeded, but Vercel failed at the Hobby build-rate-limit boundary. Do not upgrade/pay for a deployment.
- PR #36 JavaScript syntax check and Vercel status succeeded.

PR #32's three Attendance/follow-up migration files with new version numbers overlap live migration versions 20261213182044, 20261213183519 and 20261213183930. Reconcile those before any migration run after integrating the branch. See the system reconciliation and feature traceability register for the exact comparison and evidence.


## 13. Giving History and source-only migration follow-up (15 December 2026)

The effect-level review has now scanned all 79 migration files that are present in canonical Staging source but absent from the 102-row live Staging migration ledger. Most principal object effects are represented by later live structures, policies or RPCs; several older migrations describe models that are no longer active. The detailed classifications and the important exceptions are in the system reconciliation register and Data Model and Security chapter.

A confirmed donor-access mismatch was found: Giving History filters `public.transactions` by the signed-in user's ID, while the live table's sole SELECT policy permits only an eligible Church Admin for the transaction's church. Draft PR [#43](https://github.com/adon-cyber/believersmeet-app/pull/43) proposes a separate owner-only SELECT policy without changing the existing Church Admin policy or adding table/write grants.

PR #43 validation:
- GitHub Actions run [#49624263234](https://github.com/adon-cyber/believersmeet-app/actions/runs/49624263234): JavaScript syntax passed; **263 Node tests passed, 0 failed, 0 skipped**.
- Vercel Preview is unavailable because the account reached its daily deployment API limit.
- Supabase Preview was skipped.
- PR #43 remains **open/draft**; its migration has not been applied to Staging.

No database write, ledger repair, migration replay, merge, deployment, or Production action was performed by this follow-up.
