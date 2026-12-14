# Native multicurrency source recovery

**Status:** forensic source snapshot recovered; executable migration reconstruction is still pending.

## Scope

The SQL snapshot in this folder was generated from read-only catalog queries against BelieversMeet Staging on 14 December 2026. It records the live definitions of:

- Six support tables: church currencies, exchange rates, FX fund mappings, FX account/fund positions, valuation runs, and valuation items.
- 26 multicurrency-related columns on the existing Accounting accounts, settings, journals, and journal-lines tables.
- Constraints and indexes tied to those additions.
- 25 triggers and nine RLS policies.
- 45 related live function definitions, including native journal posting/reversal, currency management, exchange-rate approval, FX valuation, and related reconciliation functions.
- Function ownership/EXECUTE grants and table ownership/grants.

The source file is:

`native_multicurrency_staging_source_snapshot_20261214.sql`

## Comparison with tracked migration source

The recovery snapshot was compared with the 14 tracked Accounting and dependent migration files on the current branch:

- None of the six support tables has a `CREATE TABLE` definition in those migrations.
- 39 of the 45 recovered related function definitions are absent from those tracked migrations.
- Four existing definitions differ from live Staging: `accounting_guard_journal_line_mutation`, `accounting_post_journal`, `accounting_replace_journal_lines`, and `accounting_reverse_journal`.
- Two match exactly: `accounting_get_native_multicurrency_readiness` and `accounting_set_native_multicurrency_journals_enabled`, which are already represented by the tracked feature-gate migration.

The 45-function snapshot intentionally includes related reconciliation and period-close functions that depend on native-account or FX fields. Their final migration boundaries still need review; the snapshot is a recovery evidence file, not a decision to place every function in one migration.

## Important limitations

This is **not an executable migration**. It is a catalog-derived reference snapshot. In particular, it does not reconstruct the original historical-data backfill. The existing ledger has journal-line history, including reversal snapshots, so a backfill must be designed for the migration-time state and tested on a disposable database.

Do not rename this snapshot into `supabase/migrations`, run it with `supabase db push`, or apply it to Staging or Production.

## Verified Staging state at capture

| Check | Observed |
|---|---:|
| Churches with Accounting settings | 2 |
| Native multicurrency gates enabled | 0 |
| Ledger accounts | 74 |
| Accounts outside their church functional currency | 0 |
| Journal lines | 20 |
| Functional-identity journal lines | 18 |
| Reversal-snapshot journal lines | 2 |
| Church currency rows | 3 |
| Exchange-rate rows | 3 |
| FX account/fund positions | 0 |
| FX valuation runs | 0 |

All six support tables have RLS enabled and forced. Five have authenticated SELECT access protected by permission-specific policies. The FX position table has no direct anon/authenticated grants or policy. The snapshot records that restriction explicitly.

## Migration-order issue to resolve

The tracked migration `20261209091855_prevent_event_ticket_checkout_without_accounting_readiness.sql` already references the church-currency foundation. Therefore, the recovered foundation must be ordered **before** that migration for a clean database to build successfully. The later tracked feature-gate and audit-action migrations depend on the same foundation.

Do not assign an arbitrary timestamp or attempt to push this file as a new migration yet. First compare the recovered source against the existing migration set and determine the correct historical reconciliation strategy.

## Next recovery stages

1. Compare the snapshot with the tracked currency catalogue, double-entry, event-ticket readiness, feature-gate, and audit-action migrations. Separate already-tracked definitions from missing definitions.
2. Reconstruct an ordered, executable foundation migration with a safe legacy-account and journal-line backfill. Preserve existing table permissions, forced RLS, immutable exchange-rate history, independent approvals, and audit behavior.
3. Compile and run regression tests against a disposable PostgreSQL database, not Staging.
4. Review the resulting migration diff and the Staging migration ledger. Any migration-history repair or database write requires a separate explicit approval.

## Protected environments

The investigation used read-only Staging catalog queries. No Staging schema, records, migration ledger, feature-gate values, or Production resources were changed by the recovery snapshot operation.