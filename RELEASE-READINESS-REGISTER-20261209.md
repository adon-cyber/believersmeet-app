# BelieversMeet Release Readiness Register

## 0. Current Staging security, product and deployment update — 16 December 2026

This section supersedes older status statements below wherever they differ. It separates repository source, applied Staging objects, READY Preview source and unfinished manual acceptance.

| Control | Verified state |
|---|---|
| Staging project | BelieversMeet-Staging: `namosoubpvwbspuczzqj` |
| Member signup Edge Function | Version **13** deployed; preflight-only, no Auth user creation or `email_confirm: true` |
| Member OTP browser UI | Present in READY Preview commit `83a35d763096f9b0143d023eae67b1ba6a725976`; real inbox/browser acceptance pending |
| Church Admin OTP server guard | Migration `20261216101942` applied; both new-application and resubmission core RPCs guarded |
| Church Admin OTP browser UI | Present in the same READY Preview; the exact current PR head is not deployed, but no application HTML/CSS/JS differs between the Preview SHA and current PR head |
| Email templates | Confirm sign-up OTP template and custom SMTP are reported configured; existing-account **Magic link or OTP** template still needs final confirmation and real send test |
| PR #46 | Open, draft, unmerged; target `staging` |
| PR #46 current head | `9b0c4cb9d94fa307c013ec8d22ff0bc661c5e4db` |
| READY Preview for PR #46 application source | `83a35d763096f9b0143d023eae67b1ba6a725976` — https://believersmeet-d3d84gd0e-adoniakasango-3522s-projects.vercel.app |
| PR #46 exact-head deployment | Not available; Vercel returns daily build-rate-limit. The nine commits after the READY Preview contain only docs/workflow/test changes and a migration filename/provenance correction; no HTML/CSS/JS changes |
| PR #46 CI | Focused integration run #49774204800: **78 passed**; full regression run #49774204924: **286 passed**; syntax checks passed |
| PR #40 Pesapal source acceptance | Separate review ref `preview/pesapal-payment-hardening-acceptance-20261216`; code/test head `9d8da6fdcab4bb70a553a9505828fcd02b28aca0`; run #967: **304 passed, 0 failed, 0 skipped** |
| PR #40 Preview | READY Preview exists at https://believersmeet-d7m0zxfi1-adoniakasango-3522s-projects.vercel.app for older commit `d297f91c9378b03e0c4796a7611aa10ff8e5b05e`; later donation-verification/settings timeout changes are not deployed there |
| PR #36 Accounting source/database audit | Staging role/RLS/grants and workflow definitions checked read-only; run #968: **383 passed, 0 failed, 0 skipped** |
| PR #36 browser Preview | Its `work/*` deployment is CANCELED by the Vercel Ignored Build Step; no Accountant or Financial Viewer Staging test assignment exists |
| Chat/Profile/Super Admin Staging migrations | All **19** migration versions in the current PR #46 chat/profile/governance list are present in the Staging ledger |
| Chat Storage | `chat-voice-messages` and `chat-attachments` buckets exist and are private; 8 MiB voice and 15 MiB attachment limits, with authenticated participant/group-scoped Storage policies |
| Production | No Production database, Auth, Edge Function, Vercel deployment, environment variable or user-data changes were made |

### Current workstream acceptance status

**P0.1 — Identity and email verification**
- Member Edge Function v13 and Church Admin database OTP guard are deployed to Staging.
- Member and Church Admin OTP browser UI can be reviewed on the READY Preview above because its application HTML/CSS/JS matches the current PR head.
- Still open: inspect the existing-account Magic link or OTP template, verify real inbox delivery and logo/link, and complete new-member/new-Church-Admin/already-signed-in browser cases including wrong, expired, resent and stale OTP.

**P0.2 — Pesapal, Giving and payment integrity**
- Donation checkout idempotency migration `20261215094919` is recorded as applied to Staging; it was not replayed.
- The separate payment-hardening acceptance ref adds bounded Pesapal requests to donation checkout, donation verification, merchant settings, event-ticket checkout/verification and shared IPN. The timer remains active through response-body reading. Pending/invalid states and ambiguous post-submission idempotency semantics are preserved.
- CI run #967 passed 304 tests. The READY Preview for this workstream is behind the code/test head, so later donation verification and merchant-settings timeout changes have no matching deployment yet.
- Still open: current-head Preview and authorised Pesapal Sandbox lifecycle acceptance for pending, completed, failed, reversed, duplicate IPN, timeout/retry and invalid/review cases. No real charge was made.

**P0.3 — Accounting and Budgeting role acceptance**
- Staging contains six roles with expected permission counts: Finance Administrator 45, Accountant 24, Treasurer 23, Budget Manager 10, Financial Approver 22, Financial Viewer 15.
- All ten reviewed role/Accounting tables have RLS enabled. Authenticated has direct SELECT only; anon has no table privileges. Assignment/approval paths use guarded RPCs. Budget creator/submitter maker-checker guard, independent journal and reconciliation approvals, and period-end controls were confirmed from live definitions.
- Staging has six assignment rows (five active, one revoked), but no Accountant or Financial Viewer test assignment. CI run #968 passed 383 tests.
- Still open: approved disposable role identities and six-role desktop/mobile browser matrix, including Church Admin role assignment/revocation, cross-church isolation, role refresh and period-end cases.

**P0.4 — Super Admin and shared workspace navigation**
- PR #46 contains the shared sidebar-only application navigation; Super Admin remains a separate platform governance workspace with DB allowlist/server-backed checks and governance destinations in the gated sidebar.
- The READY Preview above contains the same application code as current PR #46. Focused integration tests include 78 passing checks.
- Still open: live Super Admin/non-Super-Admin role browser checks and desktop/mobile navigation acceptance.

**Admin, Accounting and Budgeting visual redesign**
- PR #46 uses the Ocean Teal / Sea-Glass / Amber design system: deep blue-teal navigation, light sea-glass canvas, white workspace cards, amber accents, readable forms/tables, keyboard focus states and reduced-motion treatment.
- The redesign is page-scoped to Admin and Accounting; the Budgeting workspace is restyled within Accounting. It does not change accounting calculations, permission checks or posting behaviour.
- Automated visual regression tests pass. Still open: browser review of Admin, Accounting and Budgeting at desktop/mobile sizes.

**P0.5 — Chat, identity and collaboration**
- All 19 relevant chat/profile/governance migration versions listed in the PR #46 source are in the Staging migration ledger.
- Direct and group chat code includes voice messages (up to 120 seconds; 8 MiB voice files), attachments (up to 15 MiB), replies/quoted context, sender identity and cross-church profile connection flows. A UI refresh failure after a successful insert does not delete the saved message object.
- Staging voice and attachment buckets are private, have the size/MIME restrictions above and have authenticated participant/group-scoped upload/read/delete policies. Message, connection and notification tables inspected have RLS enabled.
- Still open: two-account browser validation for direct/group voice recording and playback, file upload/download, replies, profile identity, friend-request accept/reject, retry/network failure and mobile layout.

**P0.6 — Events, invited churches and volunteers**
- PR #38 current source head `9b7ca97f6894dc8db52ae3b2e11662ddbd664f5c` passed full CI run #970: 324 tests passed, 0 failed. The earlier full suite run #876 (317/317) belongs to Preview commit `24cebd3e3a5f4297ae801dd0b0450c9f54077440`, not the current PR head.
- The READY visual/page-load Preview remains at `https://believersmeet-482azhd08-adoniakasango-3522s-projects.vercel.app` on commit `24cebd3e3a5f4297ae801dd0b0450c9f54077440`. The current `work/church-invitations-volunteer-20261215` deployment is CANCELED by the Vercel Ignore Build Step. A separate `preview/event-invitations-volunteer-acceptance-20261216` ref was created from current PR #38 source for CI; Vercel has no READY deployment for it under the daily build-rate-limit.
- Read-only Staging ledger inspection found no row for prerequisite volunteer migration `20261106190000_secure_volunteer_roster_access` or candidate migrations `20261215114500_volunteer_atomic_signup_capacity_and_shift_timing`, `20261215150000_event_church_invitation_acceptance_workflow`, and `20261215153000_church_timezone_for_serving_schedule`.
- Read-only schema inspection confirms `event_church_invitations`, `event_church_invitation_activity`, `church_timezone_audit` and `churches.timezone_name` are absent; the new invitation-response and church-timezone RPCs are absent.
- The live Staging legacy `invite_church_to_event(uuid, uuid)` remains SECURITY DEFINER with an empty search path and authenticated-only execution, but it immediately appends the invited church to `events.invited_church_ids`; there is no pending invitation/acceptance record yet. The legacy volunteer roster/signup RLS still permits direct own-signup INSERTs and its public view is not yet event-visibility filtered.
- PR #38's candidate migration replaces that legacy access model with pending invitations, invited-Church-Admin acceptance, required coordinator/headcount, invitation activity/notifications, scoped event-visible volunteer rosters and atomic capacity/cancellation RPCs. These are not live in shared Staging.
- Do not test the new invitation acceptance or atomic-capacity workflows against shared Staging, and do not apply these candidate migrations until their full dependency order, verified backup, legacy-array backfill, exact grants/RLS, rollback/recovery and owner approval are complete. The READY older Preview is visual/page-load only; its volunteer capability has been reported disabled and it does not target a database with these new tables.