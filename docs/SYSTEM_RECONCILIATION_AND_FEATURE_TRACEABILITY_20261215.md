# BelieversMeet — System Reconciliation and Feature Traceability

**Review date:** 15 December 2026  
**Repository:** adon-cyber/believersmeet-app  
**Canonical Staging source baseline:** c56312f9340277c75a2ca2aa6114f67e72340f8e  
**Live database inspected:** BelieversMeet-Staging, project namosoubpvwbspuczzqj  
**Supplemental branch evidence:** current open pull requests and staging-preview/pesapal-idempotency-e2e-20261215  
**Review mode:** read-only source, GitHub and database catalogue inspection.

This document answers four questions: which application pages and technical components exist; which ones are actually connected to their backend; what differs between canonical Staging source and live Staging; and which newer features are still in draft branches. It is an inventory and reconciliation record, not release approval.

No database writes, migration replay, Vercel deployment, Production change, PR merge or paid-plan upgrade was performed.

## 1. Executive findings

| Inventory | Verified count / position |
|---|---:|
| Root HTML pages in canonical Staging | 52 |
| JavaScript files in canonical Staging | 37 |
| Vercel API route files | 7 |
| Active live Staging Supabase Edge Functions | 6 |
| Edge Function folders in canonical Staging source | 4 |
| Public + private Staging database tables | 142 |
| Canonical Staging migration files | 142 |
| Live Staging migration-ledger rows | 102 |
| Exact migration version matches between source and ledger | 63 |
| Source migration versions without a ledger row | 79 |
| Live migration versions without a file on canonical Staging | 39 |

The application inventory is complete for root-level HTML pages and the listed JavaScript/API source directories at the stated baseline. It does not prove every page has passed browser acceptance, every external provider is configured, or every feature is available to all roles.

The 39 live-only migration versions are not all unexplained. Twenty-nine have exact-version files in open draft PR branches (#30, #32, #35 and #36); one is present on the separate staging-preview integration branch; five are the versions involved in the previously authorised metadata-only ledger repair; one exact source file is on the document-storage work branch; two have exact SQL-content matches in PR #32 under later version numbers; and one Attendance migration was recovered verbatim from the live ledger and archived here. The 79 source-only versions were also checked for current object footprints; many are reflected in the live schema, while some old names/shapes have been superseded. Neither discrepancy count is an instruction to apply or repair migrations.

## 2. Complete application-page inventory

### 2.1 Public, identity, onboarding and policy pages

| Page | Purpose / observed route role |
|---|---|
| index.html | Public BelieversMeet homepage and church/community discovery entry point. |
| signup.html | “Get Started” choice gateway. It routes people to church registration or member joining; it is not itself the account form. |
| login.html | Existing-account sign-in. |
| forgot-password.html | Password recovery request. |
| reset-password.html | Password reset completion. |
| change-password.html | Authenticated password change. |
| join-church.html | Member account setup and church join-code flow. It contains a form, invokes the member-signup Edge Function, and calls join_church_by_code. |
| register-church.html | Two-step church application and Church Admin account flow. It includes registration currency lookup, application-document upload and registration-detail RPC calls. |
| church-status.html | Church application/review status surface. |
| public-church.html | Public church directory and public church profile. |
| public-profile.html | Public member profile view. |
| member-profile.html | Member profile detail view. |
| profile.html | Current user's profile and profile settings surface. |
| edit-profile.html | Profile edit screen. |
| settings.html | Account/profile settings screen. |
| member-menu.html | Central member navigation/menu. |
| system-flow.html | Public “How BelieversMeet Works” guide. |
| terms-of-use.html | Terms of Use. |
| privacy-notice.html | Privacy Notice. |
| about-developer.html | Legacy developer information page. It remains linked from the signup page footer despite the earlier product direction to remove developer details. |
| activate-trial.html | Trial-activation status/result page. |
| subscription-expired.html | Expired-trial/subscription information page. |

Important onboarding distinction: signup.html is a two-path gateway. The actual member form and join-code processing are in join-church.html; the Church Admin application is in register-church.html. The absence of a form in signup.html is therefore not, by itself, evidence of a broken signup flow.

### 2.2 Community, discipleship, communication and ministry pages

| Page | Purpose / observed route role |
|---|---|
| feed.html | Community feed and member posts. |
| directory.html | Church business and skills directory. |
| groups.html | Small groups and membership. |
| group-chat.html | Group messaging. |
| chat.html | Direct messaging/inbox. |
| prayer-wall.html | Prayer requests and responses. |
| testimonies.html | Testimonies and praise reports. |
| sermons.html | Sermons and worship media. |
| gallery.html | Church photo gallery. |
| programmes.html | Church programmes and upcoming activities. |
| counseling.html | Member counselling request/booking surface. |
| documents.html | Church resource/document library. |
| video-call.html | One-to-one video calling. |
| group-video-call.html | Group video calling. |
| events.html | Event discovery, participation and registrations. |
| volunteer.html | Volunteer and serving board. |
| leadership-inbox.html | Leadership request and counselling inbox. |
| leadership-routing.html | Leadership and request-routing workflow. |

### 2.3 Church operations, administration, giving and finance pages

| Page | Purpose / observed route role |
|---|---|
| church-dashboard.html | Church Leadership workspace/dashboard. |
| admin.html | Church Admin console. Source contains separate panels/forms for church documents, Pesapal settings, rosters, gallery/media, announcements, events and other church operations. |
| super-admin.html | Separate Platform Super Admin control centre. It is not interchangeable with Church Admin. The platform-level gate uses is_super_admin. |
| admin-events.html | Compatibility redirect to admin.html?tab=registrations; not a separate event application. |
| admin-bulletins.html | Compatibility redirect to admin.html?tab=dashboard; not a separate announcements application. |
| admin-counseling.html | Compatibility redirect to admin.html?tab=counseling; not a separate counselling application. |
| giving.html | Member/guest giving and Pesapal donation checkout. |
| giving-history.html | Donor giving history. |
| payment-success.html | Donation payment-status verification/result surface. |
| event-payment-success.html | Event-ticket payment-status verification/result surface. |
| accounting.html | Church Accounting workspace and modules for journals, budgets, reconciliation, exchange rates, FX valuation and reports. |
| accounting-team.html | Church Finance Team and financial-role assignment surface. |

The three admin-*.html compatibility routes deliberately redirect into tabs in admin.html. They should be documented as aliases, not counted as three independent admin applications. The full inventory still contains 52 root-level HTML files.

### 2.4 Navigation coverage

The shared workspace navigation source contains route targets for the main church-workspace areas: accounting, finance team, Church Admin, church dashboard, chat, directory, documents, events, feed, gallery, giving, giving history, groups, leadership inbox/routing, prayer wall, programmes, profile/settings, sermons, testimonies, volunteer and Super Admin. The generic navigation source also contains member-facing routes including feed, groups, chat, directory, events, gallery, giving, prayer, sermons, testimonies and profile.

Navigation is role/context-aware; a page not present in a generic menu is not necessarily missing. Some pages are public entry points, authentication callbacks, deep links, aliases or role-restricted workspaces.

### 2.5 Newer page not in the canonical Staging baseline

attendance.html is present in PR #32's open work branch, together with js/attendance.js and attendance-related database changes. It is **not** one of the 52 pages on canonical Staging commit c56312f. Treat Attendance as draft/branch work, not as an already released Staging page. Its live database structures and the UI source must be reconciled together before describing it as generally available.

## 3. JavaScript module inventory

The 37 JavaScript files on canonical Staging are grouped below. Many HTML pages also contain inline JavaScript, so the number 37 is a count of external files, not the total amount of browser code.

**Shared application shell, identity, security and utilities (17):**  
AgoraRTC.js; app-utils.js; auth-guard.js; bible-service.js; church-branding.js; church-profile-settings.js; emergency-nav.js; footer.js; go-back.js; nav.js; notifications.js; supabase-config.js; supabase.js; system-verification.js; theme.js; utils.js; workspace-nav.js.

**Feature and administration modules (8):**  
admin-events.js; feed.js; group-video-call.js; leadership-inbox.js; public-church.js; super-admin.js; super-admin-billing.js; video-call.js.

**Accounting modules (12):**  
accounting.js; accounting-admin-ui.js; accounting-budgets.js; accounting-currency.js; accounting-exchange-rates.js; accounting-financial-position.js; accounting-fx-valuation.js; accounting-income-expenditure.js; accounting-journals.js; accounting-reconciliation-v2.js; accounting-reconciliation-v4_2.js; accounting-reports.js.

The current accounting.html page loads accounting-reconciliation-v2.js. The separate accounting-reconciliation-v4_2.js file exists in the repository, but it was not found in the inspected accounting.html script list. Treat it as retained/legacy or candidate-unused code until its intended loader and runtime role are confirmed; do not treat its mere presence as proof that the V4.2 path is active.

**Additional modules on draft branches, not canonical Staging:**  
- PR #32 adds attendance.js, notification-preferences.js and voice-message-recorder.js.
- PR #38 adds church-event-invitations.js and volunteer-timezone.js.

## 4. Vercel API routes

The seven API route files in canonical Staging are:

| HTTP route | Source file | Purpose |
|---|---|---|
| POST /api/pesapal-checkout | api/pesapal-checkout.js | Donation checkout and server-side Pesapal order submission. |
| POST /api/pesapal-verify | api/pesapal-verify.js | Donation payment-status verification. |
| GET/POST /api/pesapal-ipn | api/pesapal-ipn.js | Pesapal notification handling for giving and event-ticket transactions. |
| GET/POST /api/pesapal-settings | api/pesapal-settings.js | Church merchant configuration and Super Admin/settings checks. |
| POST /api/pesapal-event-ticket-checkout | api/pesapal-event-ticket-checkout.js | Event-ticket order/checkout, subject to feature flags and accounting readiness. |
| POST /api/pesapal-event-ticket-verify | api/pesapal-event-ticket-verify.js | Event-ticket payment verification and fulfillment. |
| GET /api/youtube-search?q=... | api/youtube-search.js | Server-side YouTube search proxy. |

The event-ticket routes are a separate payment path from donations. Their code requires payment identity, accounting readiness, supported ticket currency, idempotency and verified provider outcomes. The route files being present does not establish that all flags, merchant settings or E2E acceptance requirements are satisfied.

## 5. Live Staging Supabase Edge Functions and source alignment

Six Edge Functions were ACTIVE in the live Staging project on 15 December 2026:

| Function | Live version | JWT verification | Canonical Staging source |
|---|---:|---|---|
| member-signup | 12 | false; function performs its own request validation and controls | Older tracked copy exists; live version 12 exactly matches the source copy in PR #32, not the canonical Staging baseline. |
| notification-dispatch | 2 | false; internal secret-based worker authorization is used | Not in canonical Staging tree; exact live source text matches PR #32. |
| notification-push-config | 2 | true | Not in canonical Staging tree; exact live source text matches PR #32. |
| youtube-search | 3 | true | Exact live source text matches canonical Staging source. |
| agora-token | 2 | true | Exact live source text matches canonical Staging source. |
| group-agora-token | 6 | true | Tracked source folder exists in canonical Staging. The provider's function-bundle retrieval failed during this review, so byte-for-byte comparison was not completed. |

This resolves the earlier “missing notification source” question more precisely: notification-dispatch and notification-push-config are missing from the **canonical Staging baseline**, but source is present and exactly matches live in the unmerged PR #32 branch. The same is true for the live member-signup v12 referral-attribution additions. These are not source files to recreate from memory; review and integrate the existing PR #32 source and migration chain.

No Edge Function was deployed or changed during this review.

## 6. Critical RPC and API caller map

This map identifies the main source-to-backend connections. It is a traceability index for critical flows, not a claim that every one of the 255 catalogued public callable RPCs has a browser caller. Some accounting modules use dynamic RPC-name dispatch, and some functions are internal/server-to-server contracts.

| Feature area | Browser/API caller | Verified backend call examples |
|---|---|---|
| Platform authority and workspace routing | nav.js, workspace-nav.js, auth-guard.js, super-admin.js, super-admin-billing.js | is_super_admin; can_manage_church_content; has_church_financial_permission; get_my_church_subscription. |
| Member church joining | join-church.html | member-signup Edge Function; join_church_by_code. |
| Church application and registration | register-church.html | get_enabled_church_registration_currencies; add_my_church_application_document; get_my_church_registration_details. |
| Super Admin governance | super-admin.js | super_admin_list_violation_reports; super_admin_list_churches; list_church_applications_v2; get_super_admin_church_stats; approve_church_application; reject_church_application; request_changes_church_application. |
| Super Admin billing | super-admin-billing.js | super_admin_get_billing_dashboard_summary; super_admin_list_subscription_dashboard; super_admin_list_billing_invoices; super_admin_list_billing_payments, plus action-specific billing RPCs. |
| Feed and content visibility | feed.js | get_feed_author_profiles; get_church_prayer_moderation; get_visible_events; additional feed/moderation operations. |
| Prayer and notifications | notifications.js | expire_video_call_invitation; get_church_pending_prayer_notifications; notification state/delivery operations. |
| Church-owned identity | church-profile-settings.js | update_my_church_logo. |
| Church events and registrations | admin-events.js and inline admin.html logic | get_managed_events; get_event_registration_stats; get_event_invitable_churches; get_event_roster; remove_event_registration; event invitation and volunteer roster functions. |
| Leadership and counselling | leadership-inbox.js and inline counselling/admin pages | get_my_leadership_inbox_counts; get_my_leadership_inbox; update_counseling_appointment_status; update_my_leadership_request_status. |
| Group video calling | group-video-call.js | group-agora-token Edge Function; get_group_member_roster; end_group_video_call; can_end_group_video_call. |
| One-to-one video calling | video-call.js and notifications.js | respond_to_video_call_invitation; invitation expiry/status RPCs; agora-token Edge Function. |
| Donation accounting | api/pesapal-verify.js and api/pesapal-ipn.js | accounting_process_pesapal_transaction. |
| Event-ticket accounting and fulfillment | api/pesapal-event-ticket-checkout.js, api/pesapal-event-ticket-verify.js and api/pesapal-ipn.js | event_ticket_create_order; accounting_event_ticket_checkout_is_ready; event_ticket_attach_transaction; accounting_process_event_ticket_transaction; event_ticket_process_verified_transaction; event_ticket_mark_fulfillment_failed. |
| Accounting setup and settings | accounting-admin-ui.js | create_accounting_account; create_accounting_fund; initialize_church_accounting; accounting_update_journal_approval_threshold; accounting_set_fund_net_asset_mapping; update_church_accounting_settings; fiscal close/period operations. |
| Accounting budgets and reports | accounting-budgets.js, accounting-reports.js, accounting-income-expenditure.js, accounting-financial-position.js | has_church_financial_permission; accounting_trial_balance; budget and report RPCs, including dynamically dispatched names. |
| Accounting exchange rates and reconciliation | accounting-exchange-rates.js, accounting-reconciliation-v2.js | accounting_configure_monetary_account; accounting_enable_church_currency; accounting_disable_church_currency; accounting_create_exchange_rate; accounting_approve_exchange_rate; reconciliation V2 list/create/match/submit/approve/complete/cancel RPCs. |

The direct caller scan confirms a real backend connection for the main critical flows listed above. It does not replace a runtime test of every action, each role, every dynamic RPC dispatch branch or each external provider.

## 7. Migration source versus live Staging ledger

### 7.1 Exact comparison

The source tree at c56312f contains 142 SQL migration files with 142 unique version prefixes. The live Staging ledger returned 102 unique versions. Sixty-three versions are present in both places. Seventy-nine source file versions have no matching row in the live ledger, and 39 live ledger versions have no matching file in the canonical Staging tree.

### 7.2 Live-only versions and current provenance

| Provenance | Count | Versions / branch |
|---|---:|---|
| Open PR #30 | 1 | 20261211092845 |
| Open PR #32 | 25 | 20261212105820, 20261212134356, 20261212134427, 20261212134526, 20261212135656, 20261212140517, 20261212141308, 20261212141326, 20261212143812, 20261212144455, 20261212144638, 20261212144936, 20261212145131, 20261212145206, 20261212145841, 20261213054241, 20261213173039, 20261213173151, 20261213193645, 20261213194559, 20261213195405, 20261213195851, 20261213200009, 20261213202455, 20261214113000 |
| Open PR #35 | 1 | 20261214170000 |
| Open PR #36 | 2 | 20261214191500, 20261214201500 |
| Separate staging-preview integration branch | 1 | 20261215094919 (donation checkout attempt idempotency) |
| Previously authorised metadata-only repair | 5 | 20261129170000, 20261129180000, 20261129190000, 20261129200000, 20261130100000 |
| Exact source on standalone work branch | 1 | 20261210190843 (document storage authorization helper). |
| Exact SQL matches in PR #32 under a later version | 2 | 20261213183519 matches PR #32's 20261213200000 consent-follow-up file; 20261213183930 matches PR #32's 20261213220000 Attendance hardening file. |
| Recovered verbatim from live ledger and archived | 1 | 20261213182044 (original Attendance foundation). |
| **Total live-only versions** | **39** | |

The five repair versions above were previously restored from a verified backup archive and repaired in Staging migration metadata only, under explicit user approval. Their SQL was not replayed. PR #39 records the evidence. This audit does not broaden that narrow authorization.

The 29 versions represented in PR #30/#32/#35/#36 belong to unmerged work. Their presence in the live ledger does not mean the related PRs have been reviewed, accepted or merged into canonical Staging source. The donation idempotency version is on the separate Preview integration branch, not canonical Staging.

### 7.3 Source-only versions

These 79 SQL filenames are present in canonical Staging source but have no matching live Staging ledger row:

20260728122300, 20260728122500, 20260728122700, 202607281230, 202607281231, 20260729000000, 20260729010000, 20260729020000, 20260729030000, 20260729040000, 20260729050000, 20260729060000, 20260729070000, 20260729080000, 20260730110000, 20260730120000, 20260730130000, 20260730140000, 20260806223500, 20260808221000, 20260808223000, 20260808230000, 20260808235000, 20260809060000, 20260809121500, 20260813223000, 20260814064500, 20260814070000, 20260814100000, 20260814120000, 20260814130000, 20260815120000, 20260815130000, 20260815140000, 20260815150000, 20260815160000, 20260815170000, 20260815190000, 20260815200000, 20260815210000, 20260815220000, 20260816170000, 20260816180000, 20260816210000, 20260817120000, 20260821190000, 20260821193000, 20260821200000, 20260824120000, 20261028080000, 20261028090000, 20261028100000, 20261028120000, 20261029102000, 20261029103000, 20261029110000, 20261029112000, 20261029113000, 20261029120000, 20261029130000, 20261029140000, 20261102090000, 20261102100000, 20261103090000, 20261104100000, 20261106160000, 20261106170000, 20261106180000, 20261106190000, 20261106200000, 20261106200100, 20261107090000, 20261107130000, 20261109090000, 20261127170000, 20261127190000, 20261128150000, 20261128160000, 20261130231700.

A missing migration-ledger row is not proof that its SQL effects are absent. Some objects may have arrived through an earlier schema restore, a different approved migration path or a separate branch. Compare SQL effects, constraints, functions, grants and live schema before deciding whether a row should be repaired, a file archived, or a migration applied. Do not bulk-replay this list.

## 8. Open feature and delivery branches

All entries below were open draft PRs at the review point. None is a release approval.

| PR | Scope | Branch relationship / release note |
|---|---|---|
| #28 | Shared UI spacing standardisation. | Based on canonical Staging. |
| #30 | Church-owned identity/branding and completed Privacy Notice. | Based on canonical Staging; includes migration 20261211092845 and member-signup source evolution. |
| #32 | Profile identity, approved cross-church connections, chat replies/identity, voice messages, Super Admin announcement/moderation audit, Attendance, referral attribution and notification delivery/preferences. | Based on canonical Staging; exact live source matches were confirmed for member-signup and the two notification functions. PR head had a READY Preview at the recorded SHA. |
| #33 | Super Admin workspace navigation polish. | Based on canonical Staging; preserve the separate platform-level administration authority and navigation. |
| #34 | Guided native-multicurrency setup UI. | Stacked on PR #32; do not treat as independently integrated into canonical Staging. |
| #35 | Recovery of native multicurrency SQL/source and accounting workflows. | Stacked on PR #34; includes additional accounting migrations and source-recovery evidence. |
| #36 | Accounting permission and workflow acceptance audit, including budget creator/checker controls and role descriptions. | Stacked on PR #35. |
| #37 | Audited giving mappings and FX direction defaults. | Based on staging-preview/pesapal-idempotency-e2e-20261215, not canonical Staging. |
| #38 | Church-to-church event invitation acceptance and timezone-aware volunteer scheduling. | Based on the Preview integration branch; adds church-event-invitations.js, volunteer-timezone.js and three later migrations. The new migration objects were absent in the 15 December live Staging inspection. |
| #39 | Event-ticket Pesapal SQL recovery evidence. | Based on the Preview integration branch; documentation/evidence work, not permission to replay SQL. |
| #40 | Bounded event-ticket Pesapal network timeouts and ambiguous-submit handling. | Based on the Preview integration branch; complete CI, current-head Preview and Sandbox/browser E2E remain acceptance requirements. |
| #41 | Vercel deployment and undeployed-work register. | Based on the Preview integration branch. |
| #42 | BelieversMeet System Handbook. | Based on canonical Staging; this audit is being added to this PR. |

The dependency chain #32 → #34 → #35 → #36 must be reviewed as a chain. PRs #37–#41 use the separate staging-preview integration branch as their base; their ancestry must be reconciled deliberately before they are integrated into canonical Staging. Do not merge a stacked or Preview-based PR as though it were an independent Staging change.

## 9. Findings and next actions

1. **Core page inventory:** 52 root HTML pages are present on the canonical Staging baseline. The three admin compatibility pages are redirects into tabs of admin.html, not missing applications. Signup is a route-selection page; the two actual onboarding forms are present.
2. **Legacy developer details:** about-developer.html still exists and is linked from signup.html. This conflicts with the earlier direction to remove developer information from the working product; remove the link/page through a separately reviewed UI change.
3. **Accounting reconciliation module clarity:** accounting.html loads reconciliation V2; the additional V4.2 file was not found in the accounting page's script list. Confirm intended use and either document the supported path or safely retire the unused variant in a dedicated source change.
4. **Attendance is draft UI:** attendance.html and attendance.js exist in PR #32 but are absent from canonical Staging. Keep the feature marked draft until the UI, permission rules, database migrations and role-based acceptance are integrated.
5. **Notification source recovery:** the live notification-dispatch v2 and notification-push-config v2 sources exactly match PR #32. Integrate through the reviewed PR chain; do not recreate the functions from scratch.
6. **Member signup source alignment:** deployed member-signup v12 exactly matches PR #32 and includes referral attribution not present in the canonical Staging copy. The matching database migration is in PR #32.
7. **Migration provenance:** the four versions 20261210190843, 20261213182044, 20261213183519 and 20261213183930 need their original SQL source/owner mapped. The five metadata-repair versions remain separately documented. No migration action is implied.
8. **Event church invitations and timezone volunteers:** PR #38 is the current draft implementation. It is not part of canonical Staging and its database objects were not present in the live Staging catalogue review.
9. **Native multicurrency:** PRs #34–#36 contain guided UI, recovered SQL and permissions/acceptance work. Do not mark the full native-currency workflow released until the dependency chain and end-to-end accounting tests pass.
10. **Preview/deployment constraint:** Vercel Hobby daily deployment limits had been reached on 15 December. Preserve the current Preview evidence and do not pay/upgrade or attempt repeated deployment retries. No new Preview or Production deployment was made for this audit.

## 10. Mandatory documentation rule for future features

Every new or materially changed BelieversMeet feature must update its relevant documentation in the same feature PR—not in a later memory-only note.

- Update FEATURE_CATALOG_AND_WORKFLOWS.md with purpose, user roles, eligibility, end-to-end flow, states, error/empty states and known limitations.
- Update ARCHITECTURE_AND_DATA_FLOWS.md when the feature adds a new page, service, integration, security boundary or data flow.
- Update DATABASE_DICTIONARY.md for new/changed tables, columns, constraints, indexes, views, RLS policies or triggers.
- Update RPC_CATALOG.md for new/changed SQL functions, signatures, execution grants, security-definer/invoker status and callers.
- Update API_CONTRACT_CATALOG.md for Vercel routes or Edge Functions, including auth mode, methods, input/output, errors and secrets by name only.
- Update ROLE_PERMISSION_MATRIX.md and DATA_MODEL_AND_SECURITY.md whenever role checks, tenant boundaries, grants, RLS, Storage access or privileged code changes.
- Update INTEGRATIONS_OPERATIONS_AND_RELEASES.md and IMPLEMENTATION_STATUS_AND_ROADMAP.md for provider configuration, feature gates, migrations, tests, branch/Preview status, release gates and rollback notes.
- Record the exact source commit/PR and target environment. Label the feature as draft, in Staging source, database verified, Preview verified, manually accepted or Production released only when the evidence supports that state.

A feature PR should include its documentation updates, tests and acceptance evidence as part of the change. If the feature is incomplete, document what remains instead of writing it as though it is live.

---
**Review boundary:** read-only inspection of canonical Staging Git source, open PR metadata/files, and live Staging catalogue/Edge Function metadata/source where available. Production was not queried or changed as part of this reconciliation.


### 7.4 Forensic provenance resolution for the four previously unmatched live versions

A read-only query of \`supabase_migrations.schema_migrations\` exposed the stored migration names and full statement text. This allowed the four previously unresolved versions to be identified:

| Live version | Ledger name | Source evidence | Finding |
|---|---|---|---|
| 20261210190843 | document_storage_upload_authorization_helper | Exact 2,771-character SQL match on branch \`work/document-storage-authz-fix-20261210\`, file \`supabase/migrations/20261210190843_document_storage_upload_authorization_helper.sql\`. | Source is preserved on that work branch. No associated pull request was found. The live helper exists in \`private_storage\` and the three church-application document Storage policies are present. |
| 20261213182044 | church_service_and_group_attendance | Exact applied SQL recovered from the live Staging migration ledger; 40,005 characters; one recorded statement; MD5 \`53148d59d422bf5a0c54247db019c6a7\`. Archived as [20261213182044_church_service_and_group_attendance_original.sql.disabled](archived-attendance/20261213182044_church_service_and_group_attendance_original.sql.disabled). | This is the original applied design, not the earlier archived alternative. It creates the private schedules/sessions/records/audit-log model and its RPC suite. |
| 20261213183519 | consent_aware_connection_followup | Exact 12,765-character SQL match in PR #32 at \`supabase/migrations/20261213200000_consent_aware_connection_followup.sql\`. | Same SQL content, different migration version. Live columns \`next_follow_up_at\`, \`last_contact_at\`, \`follow_up_outcome\` and the check constraint exist. |
| 20261213183930 | harden_attendance_group_scope | Exact 5,751-character SQL match in PR #32 at \`supabase/migrations/20261213220000_harden_attendance_group_scope.sql\`. | Same SQL content, different migration version. It replaces the private Attendance permission helper with stricter group/church/type validation. |

The existing file \`docs/archived-attendance/20261213213200_church_service_and_group_attendance.sql.disabled\` is a different, older Attendance design: it uses series/entries objects, whereas the live applied model uses schedules/records. It must not be cited as the applied migration. The PR #32 migration \`20261213190000_church_service_and_group_attendance.sql\` is another revised source copy (40,892 characters) and differs from the live 13182044 SQL. It includes stricter validation in the manager helper; the live database obtains that hardening through the separate 13183930 migration.

The current live Attendance catalogue contains four private tables—\`church_attendance_schedules\`, \`church_attendance_sessions\`, \`church_attendance_records\` and \`church_attendance_audit_log\`. All four have RLS enabled. No direct table policies were present in the catalogue; the reviewed access path is through the Attendance RPC set and private helper functions. The private permission helper and Attendance functions are SECURITY DEFINER, making their internal authorization checks a critical security boundary. Keep access through the reviewed RPC contract; do not grant direct client table access as a shortcut.

### 7.5 Source-only migration footprint review

The 79 source-only migration files are **not equivalent to 79 unapplied schema changes**. A targeted read-only comparison checked the core table, column, function, trigger and policy footprints against live Staging. Many of the objects described by the source-only files are present, but some original names or data shapes have been replaced by later implementations:

- Core public tables and feature tables from the older migration sequence are present, including churches, events, profiles, groups, messages, prayer, giving, event registrations, counselling, documents, announcements, notifications, donations, volunteer, directory and transaction objects. The original public \`users\` table is absent; the current identity model is Supabase Auth users plus \`public.profiles\`.
- The historical event invitation fields \`events.host_church_id\` and \`events.invited_church_ids\` are present. Church stream settings use \`live_stream_id\` and \`is_live\`. Profile service/location fields and the event-registration coupon/attendee columns are present.
- The original event-registration coupon field in the migration is \`coupon_number\`, not \`coupon_code\`. The current event-registration table retains \`coupon_number\`, \`amount_paid\`, \`is_free\`, attendee details and \`photo_url\`.
- The earlier Pesapal donation migration added a tracking ID to \`donations\`; the current design keeps that tracking field but also uses the more general \`transactions\` table for merchant references, payment method, payment type and payer country. Do not add old transaction fields back to \`donations\` simply because the older migration list contains them.
- The old volunteer-roster role/total-spots shape is not present. The current roster uses fields such as \`event_date\`, \`max_capacity\` and \`is_active\`; signup capacity and serving schedule workflows have evolved.
- Several legacy helper names are absent because the authorization model evolved: \`is_admin\` is not present as a callable helper; current platform authority uses \`is_platform_admin\` and \`is_super_admin\`. Old \`has_valid_church_subscription\` and \`current_user_can_access_church_features\` helpers are absent; the live entitlement model includes \`private.church_has_subscription_entitlement\`, \`get_my_subscription_entitlement\` and \`get_my_church_subscription\`. The older \`handle_updated_at\` helper is replaced by newer timestamp-trigger helpers.
- The older \`enforce_event_registration_updates\` trigger function is absent. Current event-registration protections include the scoped own-or-managed RLS policies and triggers \`enforce_admin_only_event_coupons\`, \`check_event_active_before_registration\` and \`event_ticket_guard_registration_delete\`. The prior policy names have also been replaced by current scoped policy names.

This comparison demonstrates why a migration file with no ledger row must be reviewed against the current schema and later migration history before any repair decision. A table may exist with a newer shape; an old column may have moved to another table; an RPC may have been renamed; and an RLS policy may have been replaced by a narrower one. The source-only list remains a migration-provenance and reproducibility concern, but this inspection does not justify bulk replay or blanket metadata repair.

The recovered Attendance SQL is retained under \`docs/archived-attendance/\` with a \`.sql.disabled\` suffix as historical evidence only. Do not move it into the executable \`supabase/migrations/\` directory or replay it. Its exact contents and live-ledger identity are documented in the archive README.


### 7.6 Native-multicurrency and reconciliation source-recovery check (PR #35 / #36)

PR #35 contains six accounting migration files. A read-only comparison against the live Staging migration ledger found two versions recorded there and four without corresponding ledger rows:

| PR #35 migration | Live ledger state | Live object-footprint check |
|---|---|---|
| 20261209091853 — recovered support foundation | No row | All table and function names declared by the migration were found in the live catalogue. |
| 20261209091854 — native multicurrency foundation | No row | All table and function names declared by the migration were found in the live catalogue. |
| 20261209091856 — native journal and FX workflows | No row | All function names declared by the migration were found in the live catalogue. |
| 20261211142153 — reconciliation, fiscal close and event-ticket workflows | No row | Both table names and all declared function names were found in the live catalogue. |
| 20261213202455 — native multicurrency feature gate | Recorded | The migration version is present in the live ledger. |
| 20261214170000 — FX valuation reversal snapshot fix | Recorded | The migration version is present in the live ledger. |

Across the four unledgered PR #35 migrations, all **23 distinct table names** and all function names parsed from those files were present in the live Staging catalogue. This is strong object-footprint evidence that the effects exist, but it is not proof that every column, constraint, trigger, grant, index and function body is byte-for-byte equal to the recovered source. Do not replay these four migrations or add their ledger rows based only on the object-name check. Compare the full live definitions and constraints first.

The 23 accounting tables reviewed all had RLS enabled. Twenty-two had an explicit RLS policy; public.accounting_fx_account_fund_positions had no direct table policy. A separate privilege check confirmed that neither anon nor authenticated has direct SELECT/INSERT/UPDATE/DELETE privileges on that table. The current design therefore relies on privileged accounting functions and guards for those positions; do not expose direct table access to make a screen work.

The live accounting_settings.native_multicurrency_journals_enabled flag is false in both current settings rows (0 of 2 enabled). Native multicurrency journals remain feature-gated in the inspected Staging data. The existence of its setup functions or tables does not mean the feature is enabled for a church or ready for general use.

PR #36 contains two migration files: 20261214191500_accounting_budget_creator_checker_guard.sql and 20261214201500_accounting_financial_role_descriptions.sql. Both versions are already recorded in the live ledger, and the SQL text in PR #36 exactly matches the corresponding stored migration statements after newline normalization.

### 7.7 Attendance RPC access boundary

The four live private Attendance tables are RLS-enabled and have no direct anon/authenticated table privileges. The public Attendance RPC functions inspected have EXECUTE for authenticated and not anon. The private helpers private.can_manage_attendance, private.attendance_profile_in_session and private.generate_attendance_sessions are not directly executable by authenticated or anon. The public functions and private helpers run as SECURITY DEFINER, so their authorization logic is part of the critical trust boundary.

The database catalogue therefore supports the intended pattern: client calls go through authenticated, permission-checked RPCs; the private Attendance tables are not directly exposed to browser roles. This is a read-only permission result, not a full adversarial security test of every Attendance function branch.



### 8.1 Dependent-branch review order and latest checks

The current accounting dependency chain is:

PR #32 (Staging) → PR #34 (based on #32) → PR #35 (based on #34) → PR #36 (based on #35).

All four were open, draft, unmerged and reported mergeable by GitHub at this review. “Mergeable” is a conflict-status signal, not feature acceptance or deployment approval.

| PR | Current exact-head checks observed | Review position |
|---|---|---|
| #32 | Staging JavaScript syntax workflow passed; Vercel commit status succeeded; a READY Preview for the exact recorded head was previously verified. | Review first. Reconcile the three differently-versioned Attendance/follow-up migrations before any Staging migration run. |
| #34 | Vercel commit status succeeded; no pull_request workflow run was returned for this exact head during this check. | Review only on top of #32; it adds the guided setup UI. |
| #35 | Staging JavaScript syntax workflow passed; Vercel status failed with the Hobby build-rate-limit / upgrade link. | Review after #34. Do not pay/upgrade; the Vercel failure is a deployment quota block, not evidence of a JavaScript syntax failure. Four recovered migrations have live object footprints but no matching ledger rows. |
| #36 | Staging JavaScript syntax workflow passed; Vercel commit status succeeded. | Review last in this chain; its two migration versions are already recorded live and their exact SQL matches the ledger. |

The separate PRs #37–#41 are based on staging-preview/pesapal-idempotency-e2e-20261215, not canonical Staging. They form a different integration train and must not be treated as children of #32–#36. Reconcile their base ancestry deliberately before integrating them into Staging.

#### PR #32 migration-version collision note

PR #32 contains 28 SQL migration files. Twenty-five of its migration versions are already present in the live ledger. Three other files have migration versions not present in the live ledger, but their effects overlap with recorded versions:

- PR #32 20261213190000_church_service_and_group_attendance.sql is a revised Attendance foundation. Compared line-by-line with live ledger version 20261213182044, it differs in three function blocks (manager scope and session/group checks). The live DB separately records 20261213183930, whose exact SQL matches PR #32 20261213220000_harden_attendance_group_scope.sql; this already installs the stricter helper logic.
- PR #32 20261213200000_consent_aware_connection_followup.sql is an exact SQL-content match to live version 20261213183519, but has a different migration version.
- PR #32 20261213220000_harden_attendance_group_scope.sql is an exact SQL-content match to live version 20261213183930, but has a different migration version.

These are not missing features. They are duplicate/re-versioned migration sources whose history must be reconciled before the next database migration run. In particular, a db push after merging #32 would see the three new version numbers as pending even though the related effects are already present. Do not rely on the filename, IF NOT EXISTS clauses or a successful preview as proof that automatic replay is the correct action. First compare the complete effects and decide how to preserve a single coherent migration history.



## 9. Effect-level reconciliation of all 79 source-only migrations (15 December 2026)

All **79 source-only migration files** in the canonical Staging tree were inventoried and scanned for their principal DDL and side effects. The scan was followed by targeted live-catalogue checks for tables, RLS state, policy predicates, direct browser privileges, selected RPC signatures, triggers, columns and Storage buckets. This is an effect-level reconciliation, not a claim that every historical function body and constraint has been byte-compared against every live definition.

### 9.1 Effects represented in the live Staging model

The older migrations mostly describe historical foundations or policies whose responsibilities now exist in a later model. Verified examples include:

- Church onboarding: current church application history, submission-rule triggers, resubmission/status RPCs and church-owned profile identity enforcement.
- Event registration: current owner/manager-scoped registration policies, active-event checks, coupon validation and ticket-delete guards.
- Super Admin: the private platform-admin allowlist and current Super Admin/role-management RPCs are live, while the older role-label and legacy-user model must not be replayed blindly.
- Messaging and groups: participant-scoped direct-message policies, group-member policies, membership/roster RPCs, reply-scope validation and notification triggers.
- Announcements and moderation: scoped announcement policies and Super Admin violation/moderation audit RPCs.
- Prayer and leadership: scoped prayer request/response policies, moderation RPCs and workflow-routing triggers.
- Documents and media: current document table policies and private Storage helpers are present; the old public music-upload bucket is not.
- Subscription access: the old `has_valid_church_subscription(uuid)` and `current_user_can_access_church_features()` helper signatures are absent. The live model instead contains `private.church_has_subscription_entitlement(uuid,timestamptz)` and the public `get_my_subscription_entitlement()` contract. This is a model replacement, not a reason to recreate the old functions.
- Church service/location fields: the older profile migration adds `sunday_service_time`, `midweek_service_time`, `physical_address` and `map_embed_url`; all four columns are present on `public.profiles`.
- Live stream setup: the old migration adds `live_stream_id` and `is_live`; both columns are present on `public.churches`. The source file's `live_stream_url` label was not the actual migration column.

The old `public.users` table and `public.is_admin()` helper are absent from live Staging. The active model uses `auth.users`, `public.profiles`, `public.is_platform_admin(uuid)` and `public.is_super_admin()`. Any migration that targets the legacy table or helper needs call-site and object-provenance review before it is considered executable.

### 9.2 Dormant legacy objects and true exceptions

| Object / source family | Read-only Staging observation | Assessment |
|---|---|---|
| `public.donations` and early donation policies | Table exists with RLS enabled but no RLS policies and no direct anon/authenticated table privileges. Active Vercel Pesapal checkout, verification, IPN and Giving History code use `public.transactions`. | Legacy model is not the active payment path. Do not restore old donation-table policies as a shortcut. |
| `public.worship_songs` and old music upload migration | Table exists with four broad legacy policies; several use `true` predicates. Direct anon/authenticated table privileges are absent, and the `music-uploads` Storage bucket is absent. | Dormant legacy surface. No current browser table access was found in the privilege check; if reactivated, replace the permissive authorization with church-scoped policies and a deliberately private/public Storage design. |
| `public.event_invitations` | Table exists with RLS enabled but no RLS policies or direct authenticated table privileges. Individual-invitation RPCs exist. | Do not treat the table itself as an active browser workflow. The fuller church-to-church invitation acceptance path remains in draft PR #38 on a separate Preview integration branch. |
| `public.transactions` | RLS is enabled; its only live SELECT policy is `transactions_church_admin_read`, which calls `can_church_admin_view_transactions(church_id)`. That helper permits only an active, unblocked Church Admin of the approved church. | Confirmed mismatch: signed-in Giving History queries transactions by the current user's `user_id`, but an ordinary donor cannot read their own row under the current policy. |
| Early `public.users` / `is_admin()` foundation | Neither the legacy table nor legacy helper is present. | Superseded by Auth + profiles + platform-admin allowlist. Do not replay the old migration family without a caller-by-caller review. |

### 9.3 Giving History correction proposal

PR [#43 — Fix: allow donors to read their own Giving History](https://github.com/adon-cyber/believersmeet-app/pull/43) is an open draft based directly on canonical Staging. It proposes one additive permissive SELECT policy on `public.transactions`:

`user_id = (SELECT auth.uid())`

The existing Church Admin SELECT policy is preserved. The proposal adds no table grants and no INSERT/UPDATE/DELETE policy. Rows with a NULL `user_id` (guest transactions) remain outside signed-in Giving History. Payment processing, accounting capture, ticket fulfilment and Super Admin cross-church access are unchanged.

GitHub Actions run [#49624263234](https://github.com/adon-cyber/believersmeet-app/actions/runs/49624263234) passed on the PR head: JavaScript syntax succeeded and the full Node suite reported **263 passed, 0 failed, 0 skipped**. Vercel could not produce a Preview because the account's daily deployment API limit was reached; Supabase Preview was skipped. The migration has not been applied.

This is a targeted source proposal, not a Staging database repair. Review and explicit authorization are required before applying it. The effect-level reconciliation does not authorise bulk replay, bulk ledger repair or merging any dependent PR.
