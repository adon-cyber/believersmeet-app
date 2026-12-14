# Multicurrency Source Gap – Tracked Function Override Analysis

**Date:** 14 December 2026  
**Baseline migration inspected:** `supabase/migrations/20261121100000_accounting_double_entry_journals.sql`  
**Live source:** `pg_get_functiondef` from BelieversMeet Staging  
**Scope:** Read-only comparison of normalized PL/pgSQL function bodies.

## Result

The current Staging database replaces several journal functions that were introduced by the tracked accounting foundation migration. The live function bodies are materially different from the tracked base definitions. The newer bodies contain native currency amounts, approved exchange-rate snapshots, position locks, FX gain/loss handling, and/or valuation snapshot validation.

The comparison ignored whitespace/line-ending differences and compared the content between the `AS $function$` delimiters.

| Function | Tracked base body found | Live body found | Body identical? | Recovery reference |
|---|---:|---:|---:|---|
| `accounting_replace_journal_lines` | Yes | Yes | **No** | `04f-native-journal-line-builder-reference.sql` |
| `accounting_submit_journal` | Yes | Yes | **No** | `04g-journal-submit-approve-reference.sql` |
| `accounting_approve_journal` | Yes | Yes | **No** | `04g-journal-submit-approve-reference.sql` |
| `accounting_post_journal` | Yes | Yes | **No** | `04h-journal-posting-reference.sql` |
| `accounting_reverse_journal` | Yes | Yes | **No** | `04i-journal-reversal-reference.sql` |
| `accounting_update_draft_journal` | Yes | Yes | **No** | `04j-draft-journal-update-reference.sql` |
| `accounting_create_journal` | Yes | Yes | Yes | Remains represented by tracked base migration |

### Implication

A clean database built only from the current tracked migrations will receive the original journal workflow functions. It will not receive the later native-currency overrides preserved in the reference snapshots.

Those overrides must be represented in a new, ordered source migration package after the prerequisite tables/columns/guard functions exist. The recovered snapshots must not simply be executed wholesale because existing-table backfills and dependency order remain unresolved.

## Further missing definitions

The following Staging functions have no corresponding complete definition in the tracked native-multicurrency migration sources identified so far, and must be preserved in the reference folder:

- Currency enable/disable and monetary account setup RPCs.
- Exchange-rate creation, amendment, correction, approval and selection functions.
- FX account mapping/position guard functions.
- FX position and valuation tables and trigger guards.
- Native journal compatibility/precision/snapshot validation functions.
- FX valuation preparation, calculation, approval, journal generation, cancellation and lifecycle synchronization functions.

The feature-gate functions themselves are represented in the tracked migration `20261213202455_accounting_native_multicurrency_feature_gate.sql`; the currency minor-unit helper is represented in the tracked currency catalogue migration. Neither should be duplicated.

## Safe next step

Construct a clean disposable database from the tracked migrations, then author a *new* migration set that:
1. adds the missing tables and compatible columns in dependency order;
2. backfills legacy account/journal records with validated logic;
3. replaces the six journal functions listed above with the recovered live versions;
4. installs the remaining RPCs/guards with their exact owner, `SECURITY DEFINER`, empty search_path and grants;
5. verifies RLS, privileges, triggers and functional behavior against the Staging reference.

No live Staging migration application or Production action is authorized by this comparison.
