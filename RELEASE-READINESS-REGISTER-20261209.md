# BelieversMeet Release Readiness Register

**Snapshot date:** 9 December 2026 (Africa/Kampala)  
**Repository:** adon-cyber/believersmeet-app  
**Release path:** staging → controlled Production review  
**Status:** Staging source consolidated; controlled browser acceptance and release prerequisites remain. **Not approved for Production promotion.**

> This register is the current source of truth for release state. It distinguishes source code, applied database migrations, Vercel deployments, external configuration, manual acceptance and Production readiness. Earlier review sections are historical unless repeated here.

## 1. Repository and environment boundary

| Item | Verified state |
|---|---|
| Staging base commit for this audit | 7893785cbeb32bcd21a405cfdf9b2d05ae29aae6 |
| Production main baseline | c582755f2c921d5d12001f829d71cf43c2916fa0 |
| Staging vs Production | Staging was 57 commits ahead, 0 behind at audit start |
| Production changes made in this audit | **None** |
| Production Supabase migrations / Edge Functions changed | **No** |
| Production Vercel deployment or environment variables changed | **No** |
| Open PRs at audit start | 0 |
| Working branch for this audit | work/release-readiness-audit-20261209 |

The Staging release line contains the current implementation of Public Church/Giving, Terms of Use, church leadership request routing, Pastor/Deacon role support, Events and ticket workflows, Finance/Accounting integration, one-to-one and group video calling, public directory view hardening, updated-at trigger hardening, and Singles Corner shutdown.

### Singles Corner removal
- Removed from the Staging app route, member navigation and browser client modules.
- Staging migration 20261209100320_disable_singles_corner_module is applied.
- All Singles RPC grants and photo Storage policies were revoked; all discovery settings are off.
- Existing data was retained: 3 profiles, 18 consent rows, 3 photo records and 3 private-bucket photo objects.
- Historical migrations remain as history. Do not delete preserved profile, consent or photo data without an approved retention/deletion decision.
- Old Preview URLs may still show Singles Corner because they are built from earlier commits.

## 2. Database state and migrations

At audit start the Staging ledger had 50 applied migrations. All 50 applied versions had matching source files; 79 repository migration files did not match the current ledger. Two additional performance migrations were then applied to Staging and their exact ledger versions added to this branch.

| Version | Name | Staging state |
|---|---|---|
| 20261209104148 | optimize_rls_initplans_and_remove_duplicate_journal_line_key | Applied |
| 20261209104214 | optimize_volunteer_signup_owner_select_policy | Applied |

These migrations:
- optimized 20 RLS policies by wrapping auth.uid() and auth.jwt() in scalar SELECT expressions without changing policy roles, commands or logical predicates;
- optimized the final volunteer_signups_own_select policy;
- removed only the redundant accounting_journal_lines_church_id_id_uq unique constraint;
- retained accounting_journal_lines_church_id_id_uk, which is referenced by reconciliation, FX valuation and reversal foreign keys.

**Post-change advisor result:** the RLS init-plan warning fell from 21 findings to 0; the duplicate Accounting journal-line index warning fell from 1 to 0. No critical Supabase findings were reported.

The repository contains 79 additional migration source files that are not in the Staging ledger. Classify them as historical, alternate, manually applied or unapplied before any replay. **Never bulk-apply the unmatched files.** Every applied migration must have a matching source file.

### Remaining Staging Supabase warnings

| Finding | Current count | Release handling |
|---|---:|---|
| Anonymous-executable SECURITY DEFINER functions | 6 | Review each function and every frontend/RPC callsite; do not blanket revoke public functions needed for directory/events. |
| Auth leaked-password protection disabled | 1 | Enable through Auth configuration after review and record the exact change. |
| Authenticated-executable SECURITY DEFINER functions | 215 | Review by business domain and permission contract; many are deliberate guarded RPCs. Do not blanket revoke. |
| Multiple permissive RLS policies | 9 | Review possible policy consolidation without changing effective access. |
| RLS enabled with no policy | 38 | Many are private/service-only or deny-all by design. Confirm grants, schemas, functions and ownership before adding any policy. |
| Unindexed foreign keys | 189 | Prioritise based on table size and query workload; no blanket index creation. |
| Unused indexes | 27 | Do not drop without workload evidence and dependency review. |

## 3. Application modules: implemented vs accepted

| Area | Source status | Still required before Production |
|---|---|---|
| Public Church directory and donor-mode Giving | Integrated into Staging | Browser acceptance for guest and signed-in donors; confirm own-church lock and published instruction display. |
| Pesapal donations | Server-side checkout/verification/IPN changes integrated | Run full Sandbox lifecycle with pending and completed responses; no live charge in this acceptance pass. |
| Church leadership board and Pastor/Deacon routing | Schema, RPCs, inbox and UI integrated | Assign real Staging dummy accounts, configure routes, submit synthetic requests and verify Pastor/Deacon/Church Admin boundaries and fallback. |
| Events Free RSVP, coupons, paid tickets, photos and check-in | Source and Staging migrations integrated | Browser-test Free RSVP confirmation/cancel, coupon issuance, photo ownership, Finance support, and one accepted + one duplicate-rejected check-in. |
| Finance inbox/contact and Accounting readiness | Integrated | Verify assigned role boundaries and ticket accounting preflight on a configured dummy church. |
| One-to-one and group video calls | Security and UI source integrated; one-to-one layout matches the group-call design in this audit branch | Test two separate Staging accounts/devices, local/remote media, permissions, expiry, decline, leave/end, token renewal and mobile layout. |
| Singles Corner | Removed and access disabled in Staging | No normal acceptance required; confirm old deployed Preview URL is retired/replaced after fresh deployment. Data retained intentionally. |
| Super Admin billing | Trial/period fields already come from the subscription dashboard RPC; helper renders a trial with no period end distinctly | This branch fixes Church Admin trial banner timezone/invalid-date handling and adds regression tests. Still validate Trial Ends/Period Ends visually on current build. |
| Privacy Notice | New draft page added on this branch | Complete legal and operational placeholders and obtain Ugandan counsel/DPO approval. Not a final policy. |

### Observed Staging operational configuration
- Subscription price catalogue currently has 1 enabled currency: UGX 30,000 monthly base + UGX 150 per additional active member. Do not enable additional currencies without approved prices and billing rules.
- 2 accounting settings rows are configured and setup-completed; 1 active event-ticket accounting mapping exists. Verify the exact mapping, rate and open period for the dummy church before checkout testing.
- 0 church direct-giving profiles are currently published; direct bank/MoMo/Airtel cards will remain hidden until authorised church data is published.
- 0 active church leadership routes and 0 request assignments are present. Church Admin fallback remains the safety default until routes are explicitly configured.
- Staging has historic call/session rows and retained Singles data; do not treat table row counts as evidence that live user tests have passed.

## 4. Vercel and environment configuration

### Deployment state
- The latest verified READY deployment attached to the Staging branch at audit start still pointed to an older commit (d22cf3eb4cd3d36b2db141f3f964ab571f16c371), not the current Staging source.
- An earlier screenshot URL came from Preview commit 6f279fe55d349f4dcf62ab31e5c20b7da4d2916f; it predates the Singles Corner shutdown and later UI updates.
- Vercel rejected new deployments with HTTP 402 / api-deployments-free-per-day and a 24-hour retry window. This blocks publication of the newest Staging source until the account limit is cleared or the plan/usage is resolved.
- A READY Preview URL is not proof that the latest Staging branch is deployed. Always record deployed commit SHA alongside URL.

### Giving and event-payment variables
- Staging Preview branch has PESAPAL_IPN_URL and PESAPAL_CALLBACK_URL configured for branch staging.
- The screenshot branch work/security-public-directory-views-20261209 had separate branch-scoped donation variables added, but the old running deployment cannot inherit changes until redeployed.
- Paid event-ticket checkout is intentionally **Preview-only** in api/pesapal-event-ticket-checkout.js and requires EVENT_TICKET_CHECKOUT_ENABLED=true, EVENT_TICKET_ACCOUNTING_READY=true, PESAPAL_IPN_URL and PESAPAL_EVENT_CALLBACK_URL. Keep this gate in place until Production accounting readiness and provider settlement behaviour are formally approved.
- Production Vercel contains entries for donation callback/IPN and core Supabase/Pesapal keys, but encrypted values were not inspected. Do not expose or copy any secret into source or browser code.

## 5. Legal and privacy release gates

The current Terms of Use remains a general draft. This audit adds a separate Privacy Notice draft and links it from public pages, Giving and onboarding surfaces. The notice deliberately leaves placeholders for:
- full legal identity and address of the platform operator;
- Data Protection Officer / privacy contact;
- controller vs processor roles for churches and platform operator;
- current processor/sub-processor inventory, processing locations and cross-border transfer safeguards;
- retention periods for account, ministry, message, payment, event, security and backup records;
- children’s data policy, PDPO registration and complaint-handling process;
- final version and effective date.

Under Uganda’s Data Protection and Privacy Act, the notice must accurately explain controller identity, purposes, recipients, retention and data-subject rights. Do not treat the placeholder document as final or claim counsel approval until obtained. Relevant review references: ULII Data Protection and Privacy Act, 2019 and applicable 2021 Regulations.

## 6. Production audit blockers

- Production Supabase project metadata reports ACTIVE_HEALTHY, but database connector SQL fails PostgreSQL authentication for postgres (earlier read-only credential also failed). This means the Production schema and migration ledger have **not** been re-audited in this session.
- Do not reset Production database passwords automatically. First establish an approved recovery path and impact plan for integrations.
- Production main remains at c582755f2c921d5d12001f829d71cf43c2916fa0. No Production app, migration, Edge Function, Vercel, Pesapal variable or user data has been changed.
- GitHub reported the Production main branch as not protected at audit start. Before promotion, enable required PR review, required CI checks and protected direct pushes with the repository owner.
- A Production release cannot be certified solely from Staging tests. Reconcile Production schema/migration parity first; review the deployment diff and environment configuration; then run a planned, approved rollout and rollback.

## 7. Required manual Staging acceptance (not yet recorded as passed)

1. **Identity and permissions:** member, Church Admin, Pastor, Deacon, Finance and Super Admin using separate dummy accounts; confirm server-side restrictions.
2. **Leadership:** configure routes for test church; submit public spiritual connection, public prayer and counselling requests; verify exact assigned recipients, audit trail, private prayer protection, Pastor-only counselling and Church Admin fallback/oversight.
3. **Giving:** guest and unaffiliated signed-in donor select approved church; affiliated member cannot redirect; run Pesapal Sandbox pending → verified completed flow; verify duplicate prevention and giving history. Never use a live card.
4. **Events:** cancel then confirm Free RSVP; issue and validate Free coupon; confirm private attendee photo ownership; verify Finance messaging; paid-ticket preflight without submitting a charge; first check-in accepted, duplicate rejected.
5. **Calling:** one-to-one invitation and group call with two devices/browsers; check remote audio/video, permission denial, decline, cancel, expiry, token renewal, reconnect, leave/end, responsive screen.
6. **Billing:** confirm Trial Ends and Period Ends values, timezone, null trial period end and invalid date handling on the fresh Staging deployment.
7. **Public UX:** Public Church → Give has no workspace sidebar; donor return navigation; Privacy Notice/Terms links accessible; mobile layouts and keyboard accessibility.
8. **Legal:** qualified Ugandan counsel and the appointed privacy contact review Terms and Privacy Notice; fill every placeholder before Production.
9. **Security:** review the remaining 6 anon and 215 authenticated SECURITY DEFINER warnings by endpoint; enable leaked-password protection after Auth policy review; review multiple permissive policies and private no-policy tables.
10. **Release:** fresh READY Vercel Preview from latest Staging SHA, verify Supabase target is Staging, check runtime logs and environment variables without exposing secrets, record deployment SHA and test evidence.

## 8. Production release decision

**Do not push to Production yet.** The main blockers are:
- fresh Staging deployment blocked by Vercel daily deployment limit;
- manual browser acceptance not yet recorded;
- Terms and Privacy Notice legal approval and placeholder completion;
- Production Supabase database authentication prevents schema/migration audit;
- remaining security warnings require endpoint-by-endpoint review;
- event-ticket checkout remains Preview-only pending Production accounting/provider release design;
- branch protection and release/rollback controls should be enabled before promotion.

### Next order of work
1. Merge this audit branch to Staging after CI passes.
2. Resolve Vercel deployment limit and publish the exact Staging SHA.
3. Complete controlled manual acceptance and record evidence.
4. Complete legal/privacy review and remaining security checks.
5. Restore a safe read-only Production DB audit path and compare schema/migrations.
6. Prepare a separate Production PR/release candidate and rollback plan.
7. Promote only after explicit owner approval.

**This register does not authorise Production deployment.**
