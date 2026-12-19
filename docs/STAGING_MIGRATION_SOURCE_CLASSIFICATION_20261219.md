# Staging migration history reconciliation — 19 December 2026

## Executive result

- Staging migration ledger: **108 applied versions**, latest `20261218094850`.
- Preview baseline `preview/full-feature-acceptance-20261218`: **177 migration files**.
- Compared against the ledger: **87 versioned Preview files are source-only**, split into 63 pre-foundation historical files, 14 intermediate historical files, and 10 December feature files. These are not 87 instructions to run.
- Two additional legacy profile files use non-standard 12-digit timestamps and are not counted in the 87.
- A separate recovery branch restores the 20 already-applied Staging versions missing from the Preview baseline. After restoration, the migration directory contains 197 files and every one of the 108 applied Staging versions has a source file.
- All work documented here was read-only against Staging. No migration was applied, repaired, replayed or pushed; Production was not accessed.

## 1. Pre-foundation historical files — 63

**Classification: historical baseline represented; do not replay.**

The first canonical ledger baseline is `20261105180000_foundation_v4` (272 stored SQL statements), followed by the five applied RLS sections `20261105180100`–`20261105180500` (41, 47, 20, 23 and 24 statements). The foundation source identifies itself as a merged schema export; the RLS sections contain focused security/grant policies. These applied baseline records and the live catalogue explain why the older incremental source files are not a simple pending-migration queue.

Read-only cross-checks against Staging:
- 26 of 27 core table names checked from the older incremental files exist. The only absent name is `public.users`, the obsolete initial identity table.
- All 22 targeted legacy column additions checked are present, including church branding/join fields, event registration fields, service/location fields and other schema additions.
- `public.profiles.id` currently references `auth.users(id)`; the old `public.profiles` source file instead references `public.users(id)`. Current profiles policies are `profiles_select_own` and `profiles_update_own_avatar`, not the permissive old Admin policies.
- Therefore the old `public.users`-based initial schema/profile/RLS files are historical material and must not be replayed or restored as current schema design.

Files in this category:
- `20260728122300_create_initial_tables.sql`
- `20260728122500_setup_rls_policies.sql`
- `20260728122700_create_is_admin_function.sql`
- `20260729000000_add_logo_url_to_churches.sql`
- `20260729010000_add_code_to_churches.sql`
- `20260729020000_add_join_code_to_churches.sql`
- `20260729030000_add_address_to_churches.sql`
- `20260729040000_make_groups_location_optional.sql`
- `20260729050000_create_group_members.sql`
- `20260729060000_create_messages_table.sql`
- `20260729070000_create_prayer_responses.sql`
- `20260729080000_add_parent_id_to_prayer_responses.sql`
- `20260730110000_create_giving_settings.sql`
- `20260730120000_add_coupon_to_event_registrations.sql`
- `20260730130000_add_photo_url_to_event_registrations.sql`
- `20260730140000_create_connections_table.sql`
- `20260806223500_create_gallery_images.sql`
- `20260808221000_add_invited_church_ids_to_events.sql`
- `20260808223000_update_event_policies_for_admins.sql`
- `20260808230000_create_violations_and_announcements.sql`
- `20260808235000_add_proof_url_to_violations.sql`
- `20260809060000_super_admin_role_update_fix.sql`
- `20260809121500_fix_violations_relationships.sql`
- `20260813223000_standardize_super_admin_hyphen.sql`
- `20260814064500_create_worship_songs.sql`
- `20260814070000_create_music_uploads_bucket.sql`
- `20260814100000_add_department_to_messages.sql`
- `20260814120000_add_coupon_color_to_events.sql`
- `20260814130000_event_registrations_rls.sql`
- `20260815120000_create_counseling_appointments.sql`
- `20260815130000_create_important_documents.sql`
- `20260815140000_create_notifications_table.sql`
- `20260815150000_create_donations_table.sql`
- `20260815160000_create_volunteer_roster.sql`
- `20260815170000_update_sermons_media_schema.sql`
- `20260815190000_update_donations_for_pesapal.sql`
- `20260815200000_add_pesapal_settings_to_churches.sql`
- `20260815210000_update_volunteer_roster_schema.sql`
- `20260815220000_create_business_directory.sql`
- `20260816170000_create_conversion_requests.sql`
- `20260816180000_add_church_visit_columns_to_profiles.sql`
- `20260816210000_add_status_to_business_directory.sql`
- `20260817120000_create_volunteer_signups.sql`
- `20260821190000_create_user_reflections.sql`
- `20260821193000_create_sermon_notes.sql`
- `20260821200000_create_community_needs.sql`
- `20260824120000_add_live_stream_to_churches.sql`
- `20261028080000_secure_event_registrations_admin_insert.sql`
- `20261028090000_secure_event_registrations_comprehensive.sql`
- `20261028100000_secure_event_registrations_comprehensive.sql`
- `20261028120000_prevent_ended_event_registrations.sql`
- `20261029102000_add_super_admin_church_rpc.sql`
- `20261029103000_add_church_approval_action_rpcs.sql`
- `20261029110000_add_super_admin_list_churches_rpc.sql`
- `20261029112000_add_super_admin_extend_trial_rpc.sql`
- `20261029113000_add_get_my_church_subscription_rpc.sql`
- `20261029120000_enforce_role_and_ownership_rules.sql`
- `20261029130000_create_church_directory_view.sql`
- `20261029140000_enhance_conversion_requests_security.sql`
- `20261102090000_add_church_id_to_transactions.sql`
- `20261102100000_add_payer_country_to_transactions.sql`
- `20261103090000_secure_transactions_access.sql`
- `20261104100000_secure_platform_admin_allowlist.sql`

## 2. Intermediate historical files — 14

**Classification: current object state represented, with two obsolete subscription-helper names absent. Do not replay as a batch.**

Read-only object/policy comparison checked 62 target signatures derived from these migration sources. **60/62 exist** in Staging. The only two absent signatures are `public.has_valid_church_subscription()` and `public.current_user_can_access_church_features()` from `20261107130000_add_church_subscription_access_helpers.sql`.

Neither missing helper name is referenced by any current RLS policy or any other current database function body. The newer `private.church_has_subscription_entitlement(...)` and `public.get_my_subscription_entitlement(...)` helpers are present. The old helper migration is therefore classified as superseded/unused pending ordinary source-call-site confirmation; it must not be replayed just to make its old names appear.

All other 60 checked table/function/policy signatures are present, including conversion-request policies, announcements/inbox/notification/volunteer/group/prayer security policies, church-onboarding RPCs, church financial-role objects, event creation/invitation RPCs and the event-ticket order RPC.

Files in this category:
- `20261106160000_secure_conversion_requests_access.sql`
- `20261106170000_secure_announcements_access.sql`
- `20261106180000_secure_inbox_access.sql`
- `20261106190000_secure_volunteer_roster_access.sql`
- `20261106200000_secure_notifications_owner_access.sql`
- `20261106200100_secure_connection_request_notifications.sql`
- `20261107090000_secure_groups_and_group_messages.sql`
- `20261107130000_add_church_subscription_access_helpers.sql`
- `20261109090000_secure_prayer_requests_and_responses.sql`
- `20261127170000_church_registration_onboarding_recovery.sql`
- `20261127190000_church_admin_managed_financial_roles.sql`
- `20261128150000_secure_event_creation_rpc.sql`
- `20261128160000_event_individual_invitation_access_v2.sql`
- `20261130231700_event_ticket_checkout_rpc_returns_title.sql`

## 3. December feature migrations — 10

### 3A. Attendance and Visitor Management — 7 files

**Classification: superseded by the applied consolidated P1 rollout; do not replay.**

The seven component sources listed below are represented by the already-applied `20261218083549_p1_visitor_attendance_reporting_forward_rollout.sql`. The Staging catalogue contains attendance schedules/sessions/records, sync receipts, visitor intake/follow-up/assignment/audit objects and related reporting foundations. The consolidated rollout is the authoritative Staging history.

- `20261216190000_church_visitor_management_foundation.sql`
- `20261216195226_fix_attendance_schedule_local_date_window.sql`
- `20261217083000_add_church_attendance_reporting_rpc.sql`
- `20261217083100_add_church_visitor_reporting_rpcs.sql`
- `20261217083200_add_attendance_report_export_audit.sql`
- `20261217083300_add_visitor_report_export_audit.sql`
- `20261217100000_reject_cancelled_attendance_mutations.sql`

### 3B. Pastoral Care — 1 file

**Classification: feature source exists; all expected live objects are absent.**

- Source: `20261217120000_pastoral_care_intake_foundation.sql`.
- Expected objects: 7 tables + 19 routines = 26.
- Staging result: **0/26 present**.
- The migration keeps intake disabled by default and requires an assigned active Pastor, approved consent text/version, a retention period and a working purge scheduler before intake can be enabled. Keep this as a separate reviewed rollout; absence of objects is not approval to apply it.

### 3C. Event Guest / Manual Payment — 1 file

**Classification: existing event-ticket base plus incomplete guest/manual-payment extension.**

- Source: `20261217180000_add_event_guest_manual_payment_workflow.sql`.
- Expected objects: 4 private tables + 22 routines = 26.
- Staging result: **6/26 present; 20/26 absent**.
- Present routines: `accounting_event_ticket_try_recognize_order`, `accounting_process_event_ticket_transaction`, `check_event_active_before_registration`, `enforce_admin_only_event_coupons`, `event_ticket_check_in`, `event_ticket_sync_registration`.
- Missing tables: `private.event_ticket_guest_attendees`, `private.event_ticket_guest_checkins`, `private.event_ticket_manual_payment_audit`, `private.event_ticket_manual_payments`.
- Missing routines: `private.assert_event_ticket_guest_identity`, `private.assert_event_ticket_order_identity`, `private.audit_manual_event_ticket_payment`, `private.guard_manual_event_ticket_payment`, `private.prevent_guest_attendee_mutation`, `private.prevent_manual_event_ticket_audit_mutation`, `private.process_manual_event_ticket_accounting`, `public.approve_event_ticket_manual_payment`, `public.create_event_ticket_venue_order`, `public.get_event_ticket_admission_summary`, `public.get_event_ticket_manual_payment_inbox`, `public.get_event_ticket_payment_events`, `public.record_event_ticket_manual_payment`, `public.reject_event_ticket_manual_payment`, `public.search_event_guest_tickets`, `public.search_event_ticket_members`.
- The earlier event-ticket order/checkout/deferred-revenue/multicurrency foundations were among the recovered already-applied historical migrations. Do not replay those five older versions. Review only the guest/manual-payment extension against its dependencies and existing PostgreSQL 17 runtime acceptance.

### 3D. Subscription Checkout — 1 file

**Classification: checkout extension not yet installed; existing billing foundation and dependencies are present.**

- Source: `20261218110000_church_subscription_checkout_and_renewal.sql`.
- Expected objects: 1 private checkout-attempt table + 9 routines = 10.
- Staging result: **2/10 present; 8/10 absent**.
- Present routines: `private.church_has_subscription_entitlement`, `public.get_my_subscription_entitlement`.
- Missing objects: `private.church_subscription_checkout_attempts`, `public.begin_church_subscription_checkout`, `public.claim_church_subscription_checkout`, `public.fail_church_subscription_checkout`, `public.finalize_church_subscription_checkout`, `public.get_my_church_subscription_overview`, `public.get_my_subscription_checkout_attempt`, `public.settle_church_subscription_payment`.
- The migration's referenced base columns across `churches`, `profiles`, `church_subscriptions`, `church_invoices`, `church_payments` and `subscription_price_catalog` were checked; all 61 referenced columns are present. The one absent `subscription_price_catalog.included_members` field is not referenced by the candidate migration.
- This remains a forward-only Staging candidate. Pending/failed Pesapal transactions must not change active subscription entitlement.

Files in the December category:
- `20261216190000_church_visitor_management_foundation.sql`
- `20261216195226_fix_attendance_schedule_local_date_window.sql`
- `20261217083000_add_church_attendance_reporting_rpc.sql`
- `20261217083100_add_church_visitor_reporting_rpcs.sql`
- `20261217083200_add_attendance_report_export_audit.sql`
- `20261217083300_add_visitor_report_export_audit.sql`
- `20261217100000_reject_cancelled_attendance_mutations.sql`
- `20261217120000_pastoral_care_intake_foundation.sql`
- `20261217180000_add_event_guest_manual_payment_workflow.sql`
- `20261218110000_church_subscription_checkout_and_renewal.sql`

## 4. Two non-standard legacy profile files

These two files are not part of the 87 because their names do not use the current 14-digit migration-version convention:

- `202607281230_create_profiles_table.sql
- `202607281231_rls_policies_for_profiles.sql

Their contents use the obsolete `public.users` identity relationship and broad Admin profile policies. Staging has no `public.users`; `public.profiles.id` references `auth.users(id)`, and current profile policies are owner-scoped. Classification: **stale historical source; do not rename into a migration version or replay**.

## 5. Benevolence W1/W2 — separate PR #63 candidate

PR #63 adds `20261218203000_benevolence_w1_w2_foundation.sql` on its Draft head; this is not one of the 177 migration files in the Preview base used for the source-only count.

- Expected objects: 11 private tables + 22 private/public routines = 33.
- Staging result: **0/33 present**.
- The 19 December read-only Benevolence preflight found the referenced `churches`/`profiles` columns, `pgcrypto` and `uuid-ossp`, and the private schema prerequisites present; it found no conflicting Benevolence tables or RPCs.
- PR #63 exact-head CI reported 503/503 repository Node tests, Benevolence static/security checks, PostgreSQL 17 runtime fixtures and Preview-base subscription/event/profile regressions passing. The mirror Preview deployment delivered static assets (HTTP 200), but authenticated role-by-role acceptance remains incomplete until the shared Staging schema is separately authorized and installed.
- W1/W2 intake stays closed by default. The PR remains Draft until migration-history reconciliation, backup/recovery review, authenticated acceptance and separate Staging authorization are complete. Church-specific notice/controller/legal/retention/purge prerequisites remain release gates.

## 6. Sequencing decision

1. Keep the recovery branch separate and review the reconstructed SQL source. Inter-statement whitespace was normalized from the ordered migration-ledger `statements` array; these are source reconstructions, not byte-for-byte copies of the original local files.
2. Do not replay the 20 recovered historical versions. They were already recorded as applied in Staging.
3. Keep the seven attendance component migrations excluded; the applied P1 consolidation is authoritative.
4. Prepare distinct reviewed Staging candidates for subscription checkout and event guest/manual payment. Confirm final dependency/preflight checks immediately before any authorized apply.
5. Treat Pastoral Care and Benevolence as separate, explicitly gated workflows; do not enable intake or create real welfare/pastoral records as part of schema preparation.
6. Do not apply any shared Staging migration until the user gives separate explicit Staging rollout authorization. Production remains out of scope.
7. PR #63 stays Draft/open/unmerged. Complete authenticated Preview acceptance once the matching Staging schema rollout has been authorized and available.

## 7. Evidence snapshot

- Staging project: `namosoubpvwbspuczzqj` (`BelieversMeet-Staging`).
- Staging ledger latest version: `20261218094850`.
- Baseline: `20261105180000 foundation_v4` (272 statements), followed by RLS sections 01–05 (41/47/20/23/24 statements).
- Preview base: `preview/full-feature-acceptance-20261218`.
- Recovery branch: `work/recovery-staging-migration-sources-20261219`.
- Recovery commit: `8f68f37f55726b19341dba4a0c9796eca2fb3f73`.
- PR #63: `https://github.com/adon-cyber/believersmeet-app/pull/63` — Draft, open, unmerged at the time of this report.
- Read-only only: no Staging/Production migration apply, repair, push or DDL was executed.