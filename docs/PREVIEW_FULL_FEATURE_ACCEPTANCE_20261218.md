# BelieversMeet integrated Preview acceptance candidate — 18 December 2026

## Included work

This isolated Preview candidate combines the exact reviewed sources for:
- P1 visitor management and attendance recovery (PR #47).
- P2.1 adult, non-clinical Pastoral Care foundation (PR #48).
- P5.1 conservative installable PWA/offline shell (PR #49).
- P5.2 idempotent first-time attendance sync and private operation receipts (PR #50).
- P5.3 opt-in IndexedDB attendance queue (PR #51).
- Member signup OTP church-code recovery (PR #52) and guest/member event ticket/manual payment reconciliation (PR #54), already present in the base commit.

## Integration choices

- Attendance HTML and JavaScript use the final P5.3 stacked PR head so the offline queue is integrated with the attendance workspace.
- Shared workspace navigation uses the PR #48 head, including role-gated Pastoral Care links.
- Product roadmap files from the individual feature branches are not overwritten; this addendum preserves their separate review records.
- PR #50's Staging migration version 20261217164838 is recorded as applied on BelieversMeet-Staging. The private receipt table was empty after application in the recorded check.
- P1 visitor/attendance/reporting work has now been applied to BelieversMeet-Staging as forward-only migration `20261218083549_p1_visitor_attendance_reporting_forward_rollout`. Its exact SQL is recorded at `supabase/migrations/20261218083549_p1_visitor_attendance_reporting_forward_rollout.sql`. The P1 migration and Edge Function version 2 deployment were verified after application. A signed-in Church Admin smoke test successfully called the Attendance report and Visitor register RPCs with no schema-cache errors. P2 Pastoral Care remains source-only and has not been applied.
- Pastoral Care intake must remain disabled until its own migration, trusted retention scheduler attestation and a fresh purge heartbeat are configured and verified. P1 visitor retention is a separate job and does not satisfy Pastoral Care's scheduler gate. No pastoral request data has been created.
- The P5.3 queue remains opt-in and default-off. Enable only for controlled browser acceptance with the documented query flag; it is not an authorization boundary.

## Required acceptance

1. Member signup: one-time church-code entry, email OTP, same-tab reload, email verification return, failed link retry and successful linking.
2. Attendance online: timezone boundaries, member/manual check-in, QR check-in, session closure/cancellation, reporting and audit boundaries.
3. Visitor management: public consent intake, church scoping, assignment, return visit, member linking, retention health and stale scheduler fail-closed behavior.
4. Offline attendance: opt-in, first manual mark saved locally, reload/restart, duplicate target lock, two-tab lease, account switching, quota/storage failure and discard behavior.
5. Reconnection: same operation ID and payload replay, online sync, server-side reauthorization, success/conflict/rejection recovery and attendance/audit/receipt counts.
6. Pastoral Care: member consent, request/status, same-church Pastor routing and assignment-only access; verify intake is blocked while retention prerequisites are unhealthy.
7. Events: free coupon single-use, member/guest paid admissions, manual payment maker-checker, check-in and completed transaction/order reconciliation.
8. Responsive access: desktop and mobile layouts, shared navigation and role visibility.

## Release constraints

- This branch is an isolated Preview candidate, not the general Preview alias.
- No merge to Git staging, Production deployment, Production database change, real payment or real attendee/case writes are authorized by this source integration.
- P1 Staging dependencies, migration, retention job and visitor Edge Function are now installed and verified. Browser/mobile acceptance remains a release gate. P2 Pastoral Care and P0.11 event-payment Staging rollouts remain separate approvals. The repository still has historical source-only migration files; do not run a broad `supabase db push` before provenance reconciliation.


## 18 December 2026 — How It Works and Attendance interface refinement

- The public How It Works guide now includes instructions for Attendance schedules, QR check-in, anonymous visitor counts, consent-based Visitors & Follow-Up, offline first-time manual attendance and server-confirmed reconnection, and assignment-scoped Pastoral Care.
- Upcoming and Recent Attendance sessions are separated into compact, independently collapsible dropdowns with counts. Both start collapsed; Upcoming is oldest-to-newest and Recent is newest-to-oldest. Selecting a session expands its section. Existing session actions and role checks remain in place.
- Static acceptance added for feature guidance and session dropdown behavior. Final Preview build and CI checks are the next source-level gates; browser/mobile visual acceptance still needs human testing.


## 18 December 2026 — Super Admin profile verification workflow

- Added a Super Admin-only verification workflow to Platform User Directory. Super Admins can review eligibility, choose an approved verification method, provide a written reason and verify or revoke a profile. The UI clearly separates email confirmation from profile verification.
- Applied Staging migration source: `supabase/migrations/20261218094850_super_admin_profile_verification_workflow.sql`. It includes allowlist-checked list/update/audit RPCs, private audit records and a transaction-scoped trigger guard so direct profile updates cannot bypass the audited RPC. Supabase recorded this single application under ledger version `20261218094850`.
- The workflow rejects self-verification, platform-admin targets, unconfirmed emails, unapproved/unlinked churches, inactive or blocked accounts. It does not change roles or unblock accounts. No existing Staging accounts have been automatically verified.
- Until the separately approved Staging migration is applied, Super Admin's user directory remains usable and shows “Setup pending”; no Verify button is offered.
- Visitors & Follow-Up explains and disables assignment when the church has no eligible active, verified follow-up worker.
- Exact-head isolated PostgreSQL 17 security/audit contract, UI static checks and full repository regression passed, as did the integrated P1/P2/OTP workflows and JavaScript syntax on source commit `c76c479f6321a73b80a215bf407c4d05449e5772`. The dedicated Preview was READY.
- Staging rollout of migration `20261218094850` is complete. Production and the general Preview alias are unchanged.


## 18 December 2026 — Super Admin profile verification workflow

- The dedicated Preview source now includes an allowlist-only Super Admin profile-verification RPC and user-directory controls. Verifying requires a confirmed Auth email, approved church, active/unblocked account and an explicit reviewed method; a reason is mandatory. The operation does not automatically verify existing users.
- The verification audit is private, append-only and viewable only through a Super Admin-only audit RPC. A transaction-scoped guard rejects direct profile writes that attempt to change verification status or type outside the audited workflow.
- Approved methods: in-person identity check, official ID sighted (never store its number), church leadership confirmation and phone identity check. Reasons must not include ID numbers, passwords or sensitive details.
- Visitor Follow-Up now explains why no eligible workers appear and directs the Church Admin to a Super Admin for profile verification. A blocked profile remains ineligible until separately unblocked.
- Applied migration: `20261218094850_super_admin_profile_verification_workflow.sql`. No live account flags have been changed. The Super Admin UI still needs a fresh Vercel Preview deployment before browser acceptance.


### Final-head CI result and deployment status

- Source head: `6c51773c0665b86810cd7ff98b7c99ddbf61af3d`.
- Passed: Super Admin profile verification UI and PostgreSQL 17 security contract; full repository Node regression; P1 Attendance/Visitor PostgreSQL 17 runtime (including timezone and QR/manual check-in); P2 Pastoral Care two-church security/runtime; Staging JavaScript syntax; Church Registration OTP PostgreSQL runtime.
- The Super Admin and Visitor scripts have new cache-busting versions in source. The Super Admin audit reader and audit-history panel are included.
- Vercel did not create a deployment for this exact commit because the project daily build-rate limit was reached. The existing dedicated Preview deployment remains older and should not be used to validate the new verification UI.
- The migration `20261218094850_super_admin_profile_verification_workflow.sql` is applied to Staging. No existing member has been verified or unverified by this work.


## 18 December 2026 — Branded Pesapal subscription checkout and renewals

- Added branded Pesapal iframe shell, Church Admin Subscriptions & Billing page, invoice/payment history, monthly/annual pricing display and early-renewal actions.
- Server-side subscription checkout uses platform Pesapal credentials and dedicated callback/IPN endpoints; subscription provider settlement is isolated from donation and event-ticket payment handling.
- A new invoice is calculated from active member count and the approved currency catalogue. Annual billing receives the existing 20% discount. Pending/failed/ambiguous provider results do not alter the current access period. Only a verified COMPLETED status with matching provider identifiers, amount and currency marks the invoice paid and extends access.
- Trial prepayment preserves the unexpired free-trial period; the prepaid period starts after trial end. Internal test subscriptions are not billable.
- Existing donation and event-ticket payments now display the same BelieversMeet-branded checkout shell; their existing settlement/accounting logic remains separate. Stable same-deployment callback/IPN fallback added for the dedicated Preview branch.
- Integrated CI passed: subscription checkout/renewal PostgreSQL 17 contract, static checkout tests, complete 470-test repository suite, P1 Attendance/Visitor PostgreSQL runtime, P2 Pastoral Care security/runtime, profile-verification PostgreSQL 17 security, Church Registration OTP SQL and JavaScript syntax.
- **No live billing changes:** candidate migration `20261218110000_church_subscription_checkout_and_renewal.sql` has not been applied to Staging. No real Pesapal payments or Vercel environment setting changes were performed. Preview browser acceptance and a separate Staging migration approval remain required.


## 18 December 2026 — In-app subscription checkout polish

- The Church Admin subscription action opens BelieversMeet's own secure checkout page, not a Pesapal top-level website. Pesapal's hosted form is embedded in an iframe within the BelieversMeet branded page. The provider's “open in a new tab” fallback was removed.
- The checkout confirms the saved attempt with the signed-in Church Admin's `get_my_subscription_checkout_attempt` RPC before loading the iframe. It verifies attempt ownership/state and the saved Pesapal tracking ID, and displays the server-recorded invoice number, amount, currency, billing interval and pre-paid period dates.
- Active Church Admins can select monthly or annual prepayment while the current plan remains valid. The new period begins after the current period/trial end; failed or pending payments do not change current access. Outstanding invoices must be paid/reconciled before another invoice is created.
- The page navigation and expired-subscription route expose Subscriptions & Billing to Church Admins. No live payment was initiated.
- Subscription checkout migration `20261218110000_church_subscription_checkout_and_renewal.sql` remains source-only pending Staging rollout approval. This branch's subscription runtime workflow must pass on the latest commit; Vercel Preview build availability is tracked separately.


- Multi-admin authorization: subscription checkout attempts are church-owned. Any active, unblocked Church Admin in the same approved church can resume the existing invoice/attempt; a Church Admin from another church or an unapproved church is denied. The runtime PostgreSQL 17 contract includes both cases.
