# BelieversMeet Staging migration-ledger reconciliation

**Audit date:** 2027-01-01  
**Target:** `BelieversMeet-Staging` (`namosoubpvwbspuczzqj`, `eu-west-1`)  
**Database:** PostgreSQL 17.11  
**Method:** read-only Supabase catalog/ledger inspection plus source-file comparison  
**Hosted writes:** none; no migration repair, no schema changes, no deploy

## Executive result

The Staging ledger currently contains **160 rows**, from `20261105180000` (`foundation_v4`) through `20270101160000` (`p31_organization_member_invitations`).

The branch migration directory contains **280 SQL files**. **120 source files are absent from the live Staging ledger**, grouped as follows:

| Group | Count | Treatment |
|---|---:|---|
| Valid pre-`foundation_v4` history | 63 | Compare against consolidated baseline; do not replay |
| Malformed 12-digit prefixes | 2 | Do not normalize or repair until their canonical versions are decided |
| Later legacy migrations | 28 | Per-file coverage/replacement review; several are already represented by later rollouts |
| M2 branch-scope migrations | 11 | Release migrations, not historical repairs |
| P3.2/P3.3 | 3 | Release migrations, not historical repairs |
| P4.0–P4.5 / safeguarding | 10 | Draft-chain release migrations, not historical repairs |
| New forward-only Staging reconciliation migrations | 3 | Timestamp, volunteer archive and business-directory status gaps; not yet deployed |
| **Total absent** | **120** | No bulk replay or blind history repair |

The 120 absent files are not 120 missing features. A number of legacy changes were consolidated into `foundation_v4`, later hardened, or rolled out under different migration versions. The four aliases listed below must not be rerun. Conversely, the archive lifecycle, timestamp-column contract and business-directory status constraint are genuine Staging gaps and have now been isolated into three forward-only migrations for disposable PostgreSQL 17 validation.

## Current Staging evidence

- `supabase_migrations.schema_migrations`: 160 rows; latest version `20270101160000`.
- `public.church_directory` is a restricted public identity/location view; it does not expose the old bank or Pesapal credential fields from the legacy directory definition.
- Branch-scoped finance role tables and current assignment/revocation RPCs exist.
- Visitor-management private tables, visitor reporting RPCs and the `believersmeet-church-visitor-retention` cron job exist. The earlier visitor foundation and reporting sources were consolidated into recorded rollout `20261218083549`.
- Attendance reporting RPCs exist. The two attendance mutation RPCs reject changes to cancelled sessions.
- Event guest/manual-payment tables and functions exist; capacity and provider-confirmation objects are present.
- The current `create_event_secure` contract is the 10-argument paid/free pricing signature. The old 7-argument source migration must not be replayed over it.
- `public.get_group_member_roster_v2(uuid)` and `public.edit_my_message(uuid,text)` exist. The legacy `private.can_access_group_chat(uuid)`, `public.can_access_group_chat(uuid)`, and `private.can_reply_to_group_message(uuid,uuid)` helpers are absent; group-leader chat authorization therefore remains a separate compatibility review, not a claim of completed legacy replay.

### Confirmed live gaps

1. **Core updated-at contract:** `churches`, `events`, and `prayer_requests` have no `updated_at` column. `business_directory.updated_at` exists but is nullable. The four canonical update triggers are absent. Forward migration: `20270102020000_staging_updated_at_trigger_reconciliation.sql`.
2. **Volunteer archive lifecycle:** `volunteer_roster` has neither `is_archived` nor `archived_at`; the archive trigger and RPC are absent; cron job `bm-archive-past-volunteer-slots` is absent; the current public view and signup policies do not filter archived slots. Forward migration: `20270102030000_staging_volunteer_archive_reconciliation.sql`. This extracts only the missing volunteer lifecycle from the larger legacy ministry sequence.
3. **Business directory status invariant:** `business_directory.status` has a `pending` default and all three current rows have non-null values, but the live column is nullable. The original migration specified `NOT NULL`. Forward migration: `20270102040000_staging_business_directory_status_reconciliation.sql`; it fills only NULL rows (from `is_approved`) and enforces NOT NULL without restoring the obsolete direct-update policy. The current `moderate_business_listing` SECURITY DEFINER RPC and absence of authenticated UPDATE table grants remain the moderation write path.
4. **Provisioning authorization table RLS:** `private.organization_branch_provisioning_authorizations` has RLS disabled. Catalog inspection found only the `postgres` owner ACL, no table privileges for `anon` or `authenticated`, and no policies. This is not evidence of direct browser-role table exposure. Review the owning SECURITY DEFINER provisioning path before adding RLS; do not enable it without its required policy/transaction design.


### Pre-foundation semantic resolution

| Source migration(s) | Expected effect | Live Staging comparison / resolution |
|---|---|---|
| `20260728122300_create_initial_tables.sql` | Initial `users`, churches, events and prayer-request tables plus old updated-at triggers | `public.users` is absent; `public.profiles` is the current identity table. Churches/events/prayer_requests exist. Their timestamp columns/triggers were absent and are restored by `20270102020000`. Do not recreate the old `users` table or old triggers. |
| `20260728122500_setup_rls_policies.sql` | Broad initial RLS for users/churches/events/prayer requests | The old policies are not present; current per-feature RLS/SECURITY DEFINER authorization replaces them. `profiles` has own-profile policies; churches, events and prayer requests have current scoped policies. Never replay the broad policies. |
| `20260728122700_create_is_admin_function.sql` | `public.is_admin()` reading the obsolete `public.users` table | Neither `public.users` nor this helper exists. Platform admin authority is now `private.platform_admins` + `public.is_super_admin()`; profile-role protection and hardened role RPCs exist. |
| `20260729000000`–`20260729030000` church logo/code/join-code/address | Church identity/registration columns | All four columns exist on `public.churches`; no repair required. |
| `20260729040000_make_groups_location_optional.sql` | Nullable group location | `groups.location` exists and is nullable; covered. |
| `20260729050000_create_group_members.sql` | Group membership table/RLS | `group_members` exists, RLS enabled, with approved membership status and current member/manager policies. Covered by later group model. |
| `20260729060000_create_messages_table.sql` | Direct/group message table and RLS | `messages` exists with current direct, finance and group policies; writes are scoped by current authorization helpers. Covered/replaced. |
| `20260729070000_create_prayer_responses.sql`, `20260729080000_add_parent_id_to_prayer_responses.sql` | Prayer responses and threaded parent link | Table, `parent_id` FK and current RLS policies exist. Covered. |
| `20260730110000_create_giving_settings.sql` | Legacy public `giving_settings` table/RLS | Legacy table exists but has no browser-role table grants. Current giving settings use `church_giving_settings` and authenticated RPCs (`get_church_giving_settings`, `save_church_giving_settings`); do not restore legacy direct grants. |
| `20260730120000_add_coupon_to_event_registrations.sql`, `20260730130000_add_photo_url_to_event_registrations.sql` | Coupon, payment and photo fields | `coupon_number`, `amount_paid`, `photo_url` exist. Current ticket-order integration and stricter registration RLS supersede the old workflow. |
| `20260730140000_create_connections_table.sql` | Connection relationship table and direct RLS writes | Table exists. Authenticated users have SELECT only; request/response use secure `request_connection` and `respond_to_connection` RPCs. No replay. |
| `20260806223500_create_gallery_images.sql` | Gallery table and public/manager access | Table exists, RLS enabled; public access is limited to approved churches and authenticated insert/read is manager-scoped. Covered by current policies. |
| `20260808221000_add_invited_church_ids_to_events.sql` | Event host church and invited church array | `events.host_church_id` and `invited_church_ids` exist. |
| `20260808223000_update_event_policies_for_admins.sql` | Direct admin/super-admin event policies/invitation access | Replaced by current `can_create_event`, `can_manage_event`, `can_view_event` and event invitation RPCs/policies. Do not replay broad role checks. |
| `20260808230000_create_violations_and_announcements.sql`, `20260808235000_add_proof_url_to_violations.sql` | Violations, announcements, profile block flag, proof URL | Both tables and `profiles.is_blocked`, `violations.proof_url` exist. Violations FKs to reporter/reported profile and event exist. Current announcements are scoped/scheduled; violations use restricted insert + platform moderation RPCs. |
| `20260809060000_super_admin_role_update_fix.sql`, `20260813223000_standardize_super_admin_hyphen.sql` | Legacy profile role policy/helper/RPC | Old permissive policy is absent. `super_admin_update_user_role(uuid,text)` remains with allowlist checks; `is_super_admin()` uses the private allowlist and current active/unblocked profile. No legacy hyphen-policy replay. |
| `20260809121500_fix_violations_relationships.sql` | Named violations foreign keys | Reporter, reported-user and event foreign keys exist with explicit current names. |
| `20260814064500_create_worship_songs.sql` | Worship song table and RLS | Table exists, RLS enabled. Old policies remain, but browser roles have no direct table privileges; review any future UI access through a secure RPC. |
| `20260814070000_create_music_uploads_bucket.sql` | Public `music-uploads` Storage bucket and authenticated upload/delete policies | Bucket is absent and no current-branch source search hit was found. Do not recreate the historical public bucket or unrestricted authenticated upload/delete policies without confirming a current product requirement. |
| `20260814100000_add_department_to_messages.sql` | Message department field and finance chat | `messages.department` exists. Current direct-message RLS distinguishes general and finance access, with event-finance contact helper. Covered by later finance/chat controls. |
| `20260814120000_add_coupon_color_to_events.sql` | Event coupon color | `events.coupon_color` exists. |
| `20260814130000_event_registrations_rls.sql` | Initial registration read/insert/delete RLS | Current policies allow own/managed read/delete and tightly constrained own registration insert; paid/coupon fields are protected by current ticket flow. Replaced. |
| `20260815120000_create_counseling_appointments.sql` | Counseling appointment table and member/admin actions | Table exists, RLS enabled; browser table grants are read-only and authenticated workflows use `submit_counseling_appointment` and scoped status RPCs/triggers. Replaced by current workflow. |
| `20260815130000_create_important_documents.sql` | Documents table, bucket and broad public file read | Table and private `documents` bucket exist. Current storage policies use scoped path helpers and church-admin permissions; document reads use eligibility/publish RPCs. Never restore public document access. |
| `20260815140000_create_notifications_table.sql` | Notifications table and owner access | Table exists with owner-only read and own `is_read` update; inserts are service/RPC driven. Covered. |
| `20260815150000_create_donations_table.sql`, `20260815190000_update_donations_for_pesapal.sql` | Donations and Pesapal tracking columns | Table and Pesapal fields exist. No direct browser table grants or RLS policies; current giving checkout is mediated by private idempotency/lease workflow RPCs and service processing. Do not restore old direct member INSERT/SELECT grants. |
| `20260815160000_create_volunteer_roster.sql` | Volunteer roster | Table exists. Archive lifecycle is a genuine gap handled only by `20270102030000`. |
| `20260815170000_update_sermons_media_schema.sql` | Sermons media/category fields and church-scoped policies | Table and media type, media URL, video/audio/thumbnail and category fields exist. Current policies use approved-public-church reads and manager-authorized inserts. |
| `20260815200000_add_pesapal_settings_to_churches.sql` | Church-specific Pesapal configuration | Current church Pesapal credentials, IPN ID and environment columns exist. |
| `20260815210000_update_volunteer_roster_schema.sql` | Legacy `role` and `total_spots` fields and direct member UPDATE policy | Those fields and broad direct update policy are absent. Current roster uses `title` and `max_capacity`; browser members cannot directly update roster rows. No current usage of legacy field names was found, so do not restore them without product confirmation. |
| `20260815220000_create_business_directory.sql`, `20260816210000_add_status_to_business_directory.sql` | Directory table, review status and trigger | Table exists with `status` and `updated_at`, but `status` is nullable and `updated_at` is nullable; there are zero NULL status rows today. The status NOT NULL invariant is restored by `20270102040000`; timestamp column/trigger contract is restored by `20270102020000`. Current business moderation uses an authorized RPC, not the old direct-update policy. |
| `20260816170000_create_conversion_requests.sql` | Conversion request table and basic public/member policies | Table exists with category/contact/consent fields. Current approved-church, consent and restricted-column grants replace the old policy. |
| `20260816180000_add_church_visit_columns_to_profiles.sql` | Sunday/midweek service time, physical address and map embed fields | All four fields exist on `profiles`. The old filename refers to church visit context, but the SQL adds church service/location profile fields, not visit-history columns. |
| `20260817120000_create_volunteer_signups.sql` | Volunteer signup table and member/manager access | Table exists with owner/manager select, own insert/delete policies; the archive forward migration adds archive-aware signup rejection. |
| `20260821190000_create_user_reflections.sql`, `20260821193000_create_sermon_notes.sql` | Member-owned reflections and sermon notes | Both tables exist, RLS enabled, current own-row policies. Covered. |
| `20260821200000_create_community_needs.sql` | Community needs board | Table exists with current own-church/owner-scoped policies. Covered. |
| `20260824120000_add_live_stream_to_churches.sql` | Live stream configuration | `churches.live_stream_id` and `is_live` exist; current controlled live-stream authorization is the supported write path. |

The `business_directory.status` gap is a constraint mismatch, not missing data: the live table has three approved rows and zero NULL statuses. The new migration preserves all non-null statuses and only backfills NULL values from the approval flag before enforcing NOT NULL.

## Four historical aliases — never replay these source versions

These source migrations are already represented in Staging under later recorded versions:

| Older source filename (absent version) | Recorded Staging version | Comparison | Action |
|---|---|---|---|
| `20261217180000_add_event_guest_manual_payment_workflow.sql` | `20261225080809` | Byte-for-byte identical | Never replay older version |
| `20261224090000_church_dashboard_member_roster_rpc.sql` | `20261224083732` | Same SQL after whitespace/BOM normalization | Treat as covered by recorded version |
| `20261224160000_event_capacity_v1.sql` | `20261225080828` | Byte-for-byte identical | Never replay older version |
| `20261224170000_event_ticket_provider_confirmation_persistence.sql` | `20261225080845` | Byte-for-byte identical | Never replay older version |

Do not add these older versions to an automated replay list. A later recorded version already owns the effect.

## Later legacy migration review (28)

| Missing source version / file | Live evidence and decision |
|---|---|
| `20261106160000_secure_conversion_requests_access.sql` | RLS and current approved-church/consent policies exist. Replaced by the later hardened policy set; do not replay. |
| `20261106170000_secure_announcements_access.sql` | Scoped read/insert/delete policies and narrow grants exist. Current policies add schedule-window checks; do not replay. |
| `20261106180000_secure_inbox_access.sql` | Church-scoped inbox select/insert policies and restricted grants exist; do not replay. |
| `20261106190000_secure_volunteer_roster_access.sql` | RLS, public view, manager RPCs and current access policies exist. Archive columns/trigger/cron do not; apply only the isolated forward archive migration after CI. |
| `20261106200000_secure_notifications_owner_access.sql` | Owner-only read/update policies and grants exist; do not replay. |
| `20261106200100_secure_connection_request_notifications.sql` | Connection request/notification behavior has subsequent hardening. Keep as a semantic-review item; do not replay without comparing current triggers and function grants. |
| `20261107090000_secure_groups_and_group_messages.sql` | Group membership approval helper and current group/message policies exist. Later policy and branch-scope work supersedes this source; do not replay wholesale. |
| `20261107130000_add_church_subscription_access_helpers.sql` | Old `has_valid_church_subscription` / `current_user_can_access_church_features` contract is not the current entitlement boundary. Modern `private.church_has_subscription_entitlement` is present; do not restore old helpers blindly. |
| `20261109090000_secure_prayer_requests_and_responses.sql` | RLS policies and church moderation/status RPCs exist; do not replay. |
| `20261127170000_church_registration_onboarding_recovery.sql` | Application history table, history triggers, submission guard and current resubmission/status/currency RPCs exist; do not replay. |
| `20261127190000_church_admin_managed_financial_roles.sql` | Current financial-role manager helper, assignment/revocation RPCs and role roster reader exist; do not replay. |
| `20261128150000_secure_event_creation_rpc.sql` | Its 7-argument function contract is absent; the newer 10-argument paid/free pricing contract is present. Do not recreate the old signature. |
| `20261128160000_event_individual_invitation_access_v2.sql` | Bounded member search, invitation RPC and event visibility logic exist in the current database. Do not replay the old source without a diff. |
| `20261130231700_event_ticket_checkout_rpc_returns_title.sql` | Current event ticket order creation RPC exists. Preserve its current JSON contract; do not replay the older definition. |
| `20261216190000_church_visitor_management_foundation.sql` | Consolidated into recorded P1 rollout `20261218083549`; private visitor tables, retention control and cron exist. |
| `20261216195226_fix_attendance_schedule_local_date_window.sql` | Local-date session generation is present from the same P1 rollout; do not replay. |
| `20261217083000_add_church_attendance_reporting_rpc.sql` | Church attendance aggregate report RPC exists from the P1 rollout. |
| `20261217083100_add_church_visitor_reporting_rpcs.sql` | Church and assigned-worker aggregate visitor reporting RPCs exist from the P1 rollout. |
| `20261217083200_add_attendance_report_export_audit.sql` | Shared private report-export audit table and attendance export RPC exist. |
| `20261217083300_add_visitor_report_export_audit.sql` | Shared report-export audit table and visitor export RPC exist. |
| `20261217100000_reject_cancelled_attendance_mutations.sql` | Both live attendance mutation RPCs already reject cancelled sessions. |
| `20261217180000_add_event_guest_manual_payment_workflow.sql` | Exact content alias of recorded `20261225080809`; never replay. |
| `20261222140000_role_access_ministry_operations.sql` | Composite source includes several group-chat and visitor changes plus volunteer archive. It is not safe to replay as a whole. Only its missing volunteer lifecycle is isolated in the new forward migration. |
| `20261222150000_platform_ux_workflow_upgrade.sql` | Message editing and the v2 group roster reader are present; group-chat access/reply helpers are absent. Reconcile with current M2 policies before any group-chat forward fix. |
| `20261222160000_platform_ministry_integration_hardening.sql` | Depends on the two preceding ministry migrations and archive columns. Its group authorization wrapper and archive-aware signup policy are not present as a complete sequence. Do not run until dependencies and the branch-scoped group policy design are reviewed. |
| `20261224090000_church_dashboard_member_roster_rpc.sql` | Covered by recorded `20261224083732`; SQL differs only by BOM/whitespace normalization. |
| `20261224160000_event_capacity_v1.sql` | Exact content alias of recorded `20261225080828`; never replay. |
| `20261224170000_event_ticket_provider_confirmation_persistence.sql` | Exact content alias of recorded `20261225080845`; never replay. |

## Pre-foundation history: 63 valid timestamped files

These precede the consolidated `foundation_v4` baseline. Their absence as individual ledger rows is not proof of missing schema. The current audit compared the SQL effects with the live Staging table/column inventory, RLS policies, grants, functions and Storage buckets. **Do not replay these files.** The semantic mapping follows; items identified as gaps are addressed by new forward migrations, not by replaying their historical source versions.

```text
20260728122300_create_initial_tables.sql
20260728122500_setup_rls_policies.sql
20260728122700_create_is_admin_function.sql
20260729000000_add_logo_url_to_churches.sql
20260729010000_add_code_to_churches.sql
20260729020000_add_join_code_to_churches.sql
20260729030000_add_address_to_churches.sql
20260729040000_make_groups_location_optional.sql
20260729050000_create_group_members.sql
20260729060000_create_messages_table.sql
20260729070000_create_prayer_responses.sql
20260729080000_add_parent_id_to_prayer_responses.sql
20260730110000_create_giving_settings.sql
20260730120000_add_coupon_to_event_registrations.sql
20260730130000_add_photo_url_to_event_registrations.sql
20260730140000_create_connections_table.sql
20260806223500_create_gallery_images.sql
20260808221000_add_invited_church_ids_to_events.sql
20260808223000_update_event_policies_for_admins.sql
20260808230000_create_violations_and_announcements.sql
20260808235000_add_proof_url_to_violations.sql
20260809060000_super_admin_role_update_fix.sql
20260809121500_fix_violations_relationships.sql
20260813223000_standardize_super_admin_hyphen.sql
20260814064500_create_worship_songs.sql
20260814070000_create_music_uploads_bucket.sql
20260814100000_add_department_to_messages.sql
20260814120000_add_coupon_color_to_events.sql
20260814130000_event_registrations_rls.sql
20260815120000_create_counseling_appointments.sql
20260815130000_create_important_documents.sql
20260815140000_create_notifications_table.sql
20260815150000_create_donations_table.sql
20260815160000_create_volunteer_roster.sql
20260815170000_update_sermons_media_schema.sql
20260815190000_update_donations_for_pesapal.sql
20260815200000_add_pesapal_settings_to_churches.sql
20260815210000_update_volunteer_roster_schema.sql
20260815220000_create_business_directory.sql
20260816170000_create_conversion_requests.sql
20260816180000_add_church_visit_columns_to_profiles.sql
20260816210000_add_status_to_business_directory.sql
20260817120000_create_volunteer_signups.sql
20260821190000_create_user_reflections.sql
20260821193000_create_sermon_notes.sql
20260821200000_create_community_needs.sql
20260824120000_add_live_stream_to_churches.sql
20261028080000_secure_event_registrations_admin_insert.sql
20261028090000_secure_event_registrations_comprehensive.sql
20261028100000_secure_event_registrations_comprehensive.sql
20261028120000_prevent_ended_event_registrations.sql
20261029102000_add_super_admin_church_rpc.sql
20261029103000_add_church_approval_action_rpcs.sql
20261029110000_add_super_admin_list_churches_rpc.sql
20261029112000_add_super_admin_extend_trial_rpc.sql
20261029113000_add_get_my_church_subscription_rpc.sql
20261029120000_enforce_role_and_ownership_rules.sql
20261029130000_create_church_directory_view.sql
20261029140000_enhance_conversion_requests_security.sql
20261102090000_add_church_id_to_transactions.sql
20261102100000_add_payer_country_to_transactions.sql
20261103090000_secure_transactions_access.sql
20261104100000_secure_platform_admin_allowlist.sql
```

## Two malformed pre-foundation filenames

These two files have 12-digit, not 14-digit, version prefixes. They are not included in the 63 valid timestamped pre-foundation files and must not be assigned guessed versions:

- `202607281230_create_profiles_table.sql`
- `202607281231_rls_policies_for_profiles.sql`

Their effects are represented in the later consolidated profile baseline/security model, but their canonical historical version mapping remains unassigned. Keep them out of any `migration repair` list until the repository history establishes the intended version values.

## M2, P3 and P4 release migrations (not history repairs)

### M2 branch scope — 11 absent versions

These are source-controlled feature migrations not recorded on Staging. They must be released and validated in dependency order; they must not be marked applied simply because related legacy tables/functions exist.

```text
20261229230000_m2_finance_branch_scope.sql
20261229240000_m2_pastoral_care_branch_scope.sql
20261229250000_m2_preserve_explicit_branch_access.sql
20261229260000_m2_branch_scoped_groups_attendance.sql
20261229270000_m2_branch_scoped_event_authorization.sql
20261229280000_m2_branch_selected_event_creation_and_drafts.sql
20261229290000_m2_branch_scoped_event_banner_storage.sql
20261230130000_m2_visitor_branch_scope.sql
20261230140000_m2_visitor_branch_reporting.sql
20261231120000_m2_organization_affiliation_review.sql
20261231130000_m2_branch_event_eat_schedule.sql
```

The M2 PG17 suites validate these feature migrations in disposable databases. They are not evidence that the live Staging ledger contains them.

### P3 — 3 absent versions

```text
20261230200000_p32_inter_branch_collaborations.sql
20261230210000_p33_network_intelligence_foundation.sql
20261230220000_p33_event_programme_intelligence.sql
```

P3.2/P3.3 remain release work and are not recorded on Staging.

### P4 — 10 absent versions

```text
20270101170000_p40_discipleship_academy_foundation.sql
20270101180000_p41_discipleship_member_learning_journey.sql
20270101190000_p42_discipleship_curriculum_administration.sql
20270101200000_p42b_discipleship_cohorts_small_groups.sql
20270101210000_p43a_discipleship_mentorship_consent.sql
20270101220000_p43b_discipleship_course_knowledge_assessments.sql
20270101230000_p43c_discipleship_certificates_verification.sql
20270101235000_p43s_discipleship_adult_safeguarding.sql
20270102000000_p44_discipleship_pathways_progression.sql
20270102010000_p45_discipleship_leadership_progress_intelligence.sql
```

All are still Draft/source-controlled work; they are not in the live Staging ledger.

## Forward migrations added for the confirmed gaps

1. `20270102020000_staging_updated_at_trigger_reconciliation.sql`
   - Adds missing `updated_at` columns to `churches`, `events`, and `prayer_requests`.
   - Normalizes `business_directory.updated_at` to non-null with a default.
   - Installs four canonical update triggers using the existing shared trigger function.
2. `20270102030000_staging_volunteer_archive_reconciliation.sql`
   - Adds archive columns and backfills already-past slots using the Africa/Kampala calendar date.
   - Installs the write-time archive trigger and privileged archive RPC.
   - Updates public view, volunteer board policies, signup policy and slot summary RPC to exclude archived/past slots.
   - Replaces the named cron job at 21:00 UTC (00:00 Kampala).
3. `20270102040000_staging_business_directory_status_reconciliation.sql`
   - Repairs only NULL `business_directory.status` values using `is_approved`, preserves all non-null statuses, and enforces the original `NOT NULL DEFAULT 'pending'` contract.
   - Does not introduce a direct-update policy or table grant; the current moderation RPC remains the write path.

All three are forward migrations. They are **not applied to hosted Staging** by this PR. The PG17 runtime test applies all three actual migration files twice against disposable Staging-shaped schemas. It checks timestamp refresh, non-null status repair/preservation, archive backfill/visibility, signup rejection, slot-summary filtering and cron-job idempotency.

## Recommended ledger repair / rollout sequence

1. Complete the remaining per-file semantic mapping of the 63 pre-foundation files against `foundation_v4` and recorded successors. Preserve the two malformed names as unresolved historical aliases until source history provides canonical versions.
2. Never replay or independently repair the four historical aliases listed above.
3. Validate and approve the three forward-only gap repairs, then deploy them as normal new migration versions during an explicitly authorized Staging rollout.
4. Release the 11 M2 migrations in order with their dependency gates; verify the group chat leader/reply authorization path separately before adopting the old ministry group-chat changes.
5. Release P3 and P4 only after their parent PR chains and release gates are approved.
6. Only then produce a version-by-version `supabase migration repair --status applied` manifest for genuinely snapshot-covered historical entries. That manifest must be review-only, include source hashes and rationale, and exclude feature migrations that still need to run. No repair command has been issued.

## Safety statement

This audit used read-only Staging catalog and ledger queries. No Staging or Production data was changed. No migration was applied, no migration version was repaired, no merge/deployment was performed, Production credentials were not touched, and the unrelated Budget project was not accessed.
