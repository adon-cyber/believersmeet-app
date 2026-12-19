# Staging migration source recovery — 19 December 2026

## Scope and provenance

- Repository base: `preview/full-feature-acceptance-20261218` at `fc967c0848dec6d25f505015c30a99b53e51028e`.
- Database source: `BelieversMeet-Staging` (`namosoubpvwbspuczzqj`), read from `supabase_migrations.schema_migrations.statements`.
- Recovery branch: `work/recovery-staging-migration-sources-20261219`.
- All 20 versions below were already recorded as applied in Staging.
- Each file was reconstructed from the ordered `statements` array, joining statement boundaries with semicolons and blank lines. Statement bodies and comments returned by the ledger are retained; inter-statement whitespace is normalized. These are SQL-source reconstructions, not byte-for-byte claims about the original local files.
- Source recovery only: no `apply_migration`, migration repair, `db push`, DDL, or other database write was performed.

## Recovered migrations

| Version | Ledger name | Recovered file | Statement count |
|---|---|---|---:|
| 20261129170000 | `event_ticket_order_foundation` | `20261129170000_event_ticket_order_foundation.sql` | 21 |
| 20261129180000 | `event_ticket_checkout_fulfillment` | `20261129180000_event_ticket_checkout_fulfillment.sql` | 20 |
| 20261129190000 | `event_ticket_deferred_revenue_accounting` | `20261129190000_event_ticket_deferred_revenue_accounting.sql` | 55 |
| 20261129200000 | `event_ticket_attendee_registration_integration` | `20261129200000_event_ticket_attendee_registration_integration.sql` | 19 |
| 20261130100000 | `event_ticket_multicurrency_foundation` | `20261130100000_event_ticket_multicurrency_foundation.sql` | 40 |
| 20261210190843 | `document_storage_upload_authorization_helper` | `20261210190843_document_storage_upload_authorization_helper.sql` | 1 |
| 20261211092845 | `church_first_admin_identity_and_branding` | `20261211092845_church_first_admin_identity_and_branding.sql` | 1 |
| 20261213054241 | `add_signup_referral_attribution` | `20261213054241_add_signup_referral_attribution.sql` | 1 |
| 20261213182044 | `church_service_and_group_attendance` | `20261213182044_church_service_and_group_attendance.sql` | 1 |
| 20261213183519 | `consent_aware_connection_followup` | `20261213183519_consent_aware_connection_followup.sql` | 1 |
| 20261213183930 | `harden_attendance_group_scope` | `20261213183930_harden_attendance_group_scope.sql` | 1 |
| 20261213194559 | `notification_preferences_push_devices_delivery_outbox` | `20261213194559_notification_preferences_push_devices_delivery_outbox.sql` | 1 |
| 20261213195405 | `notification_delivery_worker_claim_and_retry_controls` | `20261213195405_notification_delivery_worker_claim_and_retry_controls.sql` | 1 |
| 20261213195851 | `notification_worker_secret_key_compatibility` | `20261213195851_notification_worker_secret_key_compatibility.sql` | 1 |
| 20261213200009 | `notification_worker_channel_selection_and_push_cleanup` | `20261213200009_notification_worker_channel_selection_and_push_cleanup.sql` | 1 |
| 20261213202455 | `accounting_native_multicurrency_feature_gate` | `20261213202455_accounting_native_multicurrency_feature_gate.sql` | 1 |
| 20261214113000 | `20261214113000_accounting_native_multicurrency_audit_actions` | `20261214113000_accounting_native_multicurrency_audit_actions.sql` | 1 |
| 20261214170000 | `accounting_fx_valuation_reversal_snapshot_fix` | `20261214170000_accounting_fx_valuation_reversal_snapshot_fix.sql` | 1 |
| 20261214191500 | `accounting_budget_creator_checker_guard` | `20261214191500_accounting_budget_creator_checker_guard.sql` | 1 |
| 20261214201500 | `accounting_financial_role_descriptions` | `20261214201500_accounting_financial_role_descriptions.sql` | 1 |

## Rollout safeguards

- Earlier attendance/group and visitor component migrations are retained for historical provenance only. The later applied P1 consolidated rollout `20261218083549_p1_visitor_attendance_reporting_forward_rollout.sql` remains authoritative; do not replay the historical components against Staging.
- Restoring source does not authorize reapplication. All 20 versions were already present in the Staging ledger at inspection time.
- Event-ticket and accounting migrations still require separate object/dependency classification before any further Staging rollout.
- PR #63 remains separate, Draft, open and unmerged.