# Staging Reconciliation Record

Audit mode: read-only. Audit date: 2026-12-15.

## Migration ledger observation

The inspected Staging project had 97 migration-ledger rows, latest version `20261215094919`. No rows were present in the inspected historical window `20261129160000` through `20261130235959`.

This absence must not be interpreted as permission to replay the historical SQL. The database already contained the corresponding ticket and accounting objects.

## Object and security observations

The read-only inspection found the expected ticket order, attendee/registration, delivery confirmation, accounting mapping, accounting snapshot, and mapping-audit structures. RLS was enabled and forced on the audited ticket/accounting tables; RLS was enabled on event registrations and attendees.

Observed triggers included order guarding, registration-delete guarding, active-event registration checking, currency precision guards, and receipt-posted recognition retry.

Inspected SECURITY DEFINER functions were owned by postgres and used a pinned empty search_path. Sensitive payment attachment, fulfilment, failure-recording, and checkout-readiness functions had service-role-only execution grants. These findings describe only the inspected objects and grants; they are not a complete security certification.

## Function fingerprint result

Seventeen recovered function bodies matched live Staging `pg_proc.prosrc` after LF/CRLF normalization. The matching set included:
- Tranche 2C: delivery confirmation, deferred-revenue journal creation, receipt-posted trigger, order recognition, and mapping functions.
- Tranche 2D: active-event registration guard, admin-only coupon enforcement, registration-delete guard, verified-transaction processing, and registration synchronization.
- Tranche 3A: currency precision guards, multicurrency transaction processing, and order guard.
- Tranche 2A: payment attachment and fulfilment-failure recording.
- Later migration: current `event_ticket_create_order(uuid)`.

The current Staging `accounting_event_ticket_checkout_is_ready` and `event_ticket_create_order(uuid)` bodies were also checked against the later repository migration `20261209091855_prevent_event_ticket_checkout_without_accounting_readiness.sql` and matched after line-ending normalization.

## Required caution

The original historical migration files must remain outside `supabase/migrations/` until a reviewed repair plan exists. Adding them to that folder with old timestamps could make the CLI regard them as unapplied and attempt execution.

A future `supabase migration repair --status applied` operation changes migration metadata, not database objects, but it is still a consequential Staging mutation and requires explicit approval after exact IDs and live state are revalidated. Production is strictly excluded.
