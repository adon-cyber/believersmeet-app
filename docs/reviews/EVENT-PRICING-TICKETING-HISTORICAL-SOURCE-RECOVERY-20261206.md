# BelieversMeet Event Pricing and Ticketing — Recovered Historical Sources

**Date:** 2026-12-06  
**Branch:** `work/event-pricing-recovery-20261206`  
**Scope:** Forensic source recovery and comparison only. No database changes.

## Recovery result

Recovered the historical event-pricing and paid-ticket SQL source candidates from the ChatGPT Library archive. They were not found in the local Staging backup folders inspected by the operator, which is why the earlier local search did not locate them.

A separate source archive was prepared:

`BelieversMeet_Event_Pricing_Ticketing_Recovered_Sources_20261206.zip`

It contains the corrected event-pricing SQL and the ticketing Tranches 1, 2A, 2C, 2D and 3A SQL sources, plus their contemporaneous READMEs and the Tranche 3 review report. The archive README records the original file hashes and explicitly labels the bundle as recovery evidence, not an execution package.

## Recovered source sequence

| Source | Original file | SHA-256 |
|---|---|---|
| Event pricing (corrected) | `BelieversMeet-Staging-Event-Pricing-20261129-CORRECTED.sql` | `42dabaecc63410bdb18046a753850ed817277ff8400dd88927403678f364265d` |
| Ticketing Tranche 1 | `20261129170000_event_ticket_order_foundation.sql` | `16c677bf3b32c943e33e4de04dc8bf1bf239c6156fb98834a0ebfdb50690737e` |
| Ticketing Tranche 2A | `20261129180000_event_ticket_checkout_fulfillment.sql` | `d51e23bb4c09531e46c43786378106a051add8de2d7c1d1a94b4d788f242b59f` |
| Ticketing Tranche 2C | `20261129190000_event_ticket_deferred_revenue_accounting.sql` | `e64b34f1d62c23c71a9f63a9b12846f5549607a04bbf2dd27d4401d725cfb76b` |
| Ticketing Tranche 2D | `20261129200000_event_ticket_attendee_registration_integration.sql` | `276d9503872a0ed15dfc06f142ff39c446bcf3465e20e8e27c442ccb71874df3` |
| Ticketing Tranche 3A | `20261130100000_event_ticket_multicurrency_foundation.sql` | `004746dc7f43e0753191065587e1c3ff93511644aa10feab49dac3e77362f45b` |

The separately tracked later checkout RPC source is:
`supabase/migrations/20261130231700_event_ticket_checkout_rpc_returns_title.sql`
(Blob: `c956e084af8aed20a85e9cf863c5d7cecfb9763a`).

## Live Staging comparison

Read-only comparison with the December 6 Staging snapshots produced these body matches after normalizing whitespace:

- Corrected event-pricing source: `create_event_secure()` and `get_event_pricing_options()`.
- Tranche 2A source: `event_ticket_attach_transaction()` and `event_ticket_mark_fulfillment_failed()`.
- Tranche 2C source: `accounting_event_ticket_create_journal()` and `accounting_event_ticket_try_recognize_order()`.
- Tranche 2D source: `event_ticket_guard_registration_delete()`, `event_ticket_sync_registration()`, and the later `event_ticket_process_verified_transaction()` implementation.
- Tranche 3A source: `guard_event_ticket_order()` and `accounting_event_ticket_snapshot_currency_precision_guard()`.
- The current live `event_ticket_create_order()` matches the tracked November 30 “returns title” migration.

The Staging schema also has the Tranche 3A precision columns, catalogue FK/check, source-event precision trigger, and no missing order or source-event precision snapshots in the read-only checks.

The November 29 Tranche 3 review report explicitly described Staging Tranches 1, 2A, 2C and 2D as already installed at the time of that report. Earlier tranche README files still state “review candidate” because they were written before or around the installation window; those old status lines should not override the later report and current live-database evidence.

## Important gaps and interpretation

- The Staging migration ledger does not record this event-pricing/ticketing source sequence. Its live schema and functions are present despite the missing migration ledger entries.
- The source-to-live matches strongly identify the historical source bodies, but they do not by themselves prove the exact installation order, exact SQL Editor execution history, or that every statement in every candidate was executed.
- Tranche 2B is not represented here as a database migration; the Tranche 3 review report describes related API/frontend integration as a candidate and says the checkout UI/release flags remained disabled.
- The original seven-argument `20261128150000_secure_event_creation_rpc.sql` is an older event-dynamics candidate. It is not the source for the live ten-argument pricing-aware RPC.
- The current migration correction `20261206164126_align_event_ticket_checkout_price_limit.sql` is a separate forward migration. It must not be used to mask the historical ledger gap.

## Release boundary

No SQL, DDL, DML, grants, migrations, or migration repairs were applied to Supabase Staging. Production was not accessed. The recovered files remain forensic source material; do not copy them into `supabase/migrations` and replay their original timestamps until a clean disposable replay and a migration-baseline reconciliation are complete.
