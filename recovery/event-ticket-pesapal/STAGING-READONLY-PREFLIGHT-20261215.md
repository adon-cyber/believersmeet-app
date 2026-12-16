# Staging Read-Only Preflight — 2026-12-15

## Target confirmation

- Supabase project name: `BelieversMeet-Staging`
- Project ref: `namosoubpvwbspuczzqj`
- Region: `eu-west-1`
- Project status: `ACTIVE_HEALTHY`
- PostgreSQL: 17.11.0.011

Only this Staging project was queried. No SQL mutation was run.

## Migration ledger

- Total ledger rows: 97
- Latest recorded version: `20261215094919`
- Name of latest version: `donation_checkout_attempt_idempotency`
- Each of the following historical candidate versions remains absent:
  - `20261129170000`
  - `20261129180000`
  - `20261129190000`
  - `20261129200000`
  - `20261130100000`

The historical absence is unchanged from the previous read-only audit. Absence from the ledger does not mean the underlying SQL is missing.

## Function fingerprint verification

All 18 expected function definitions were found by exact function name and argument types and matched their expected MD5 fingerprints and normalized source lengths after removing CR characters from the catalog source (the archived SQL source uses LF and the live database stores CRLF for several functions).

Result: **18 / 18 exact matches**.

The set includes the historical ticket-order guard, checkout attachment, fulfilment failure, deferred-revenue accounting functions, attendee integration functions, multicurrency processing/precision guards, plus the later checkout-readiness and current order-creation functions from the ledgered 2026-12-09 migration.

All 18 inspected functions:
- are owned by `postgres`;
- are `SECURITY DEFINER`;
- have a pinned empty `search_path` setting.

## Structural object verification

Result: **36 / 36 named objects present** across the targeted inventory.

| Object type | Checked | Result |
|---|---:|---|
| Required columns | 6 | 6 present |
| Named constraints | 13 | 13 present and validated |
| Named indexes | 6 | 6 present, valid and ready |
| Named triggers | 11 | 11 present and enabled |

The seven core tables were also checked:
- `event_ticket_orders`
- `event_ticket_delivery_confirmations`
- `accounting_event_ticket_mappings`
- `accounting_event_ticket_accounting_snapshots`
- `accounting_event_ticket_mapping_audit`
- `event_registrations`
- `event_attendees`

All seven exist and have RLS enabled. RLS is forced on the five ticket/accounting-specific tables; it is enabled but not forced on `event_registrations` and `event_attendees`.

## Critical RPC permissions

Verified execute privileges:
- Service-role-only (not `anon` or `authenticated`): `event_ticket_attach_transaction`, `event_ticket_process_verified_transaction`, `event_ticket_mark_fulfillment_failed`, `accounting_process_event_ticket_transaction`, and `accounting_event_ticket_checkout_is_ready`.
- Authenticated member path (not `anon`): `event_ticket_create_order`.
- `accounting_event_ticket_create_journal` is owner-only.
- Church-facing delivery confirmation and mapping functions grant `authenticated`, and their function bodies enforce their own authorization logic.

## Decision

The refreshed ledger, function fingerprint, object, RLS, trigger, and critical RPC permission checks support moving to a final migration-history repair review.

**No migration repair has been performed.** The next action is still approval-gated. Before any repair:
1. Reconfirm the project ref and CLI's exact `migration repair --help` syntax at execution time.
2. Review the precise historical version list, including the fact that the separate `20261130231700` candidate was not included because its exact recovered source was not established here and later checkout-readiness behavior is carried by the ledgered 2026-12-09 migration.
3. Obtain explicit operator approval for a metadata-only Staging repair.
4. Never replay archived SQL, run `db push`, or touch Production as part of this repair.

This is a targeted structural preflight, not a claim that a live Pesapal payment lifecycle has been tested. Sandbox/browser E2E remains outstanding.
