# Migration-History Reconciliation Plan and Repair Record

Status: **COMPLETED for the five approved event-ticket versions** on 2026-12-15. The operator explicitly approved a metadata-only repair limited to the five versions below. The command completed successfully against the Staging project, and both CLI and independent read-only database checks verified the result.

## Completed repair record (2026-12-15)

- **Target:** Supabase project `BelieversMeet-Staging`
- **Project ref:** `namosoubpvwbspuczzqj`
- **CLI:** Supabase CLI `3.5.0`
- **Command:**

```powershell
npx --yes supabase@3.5.0 migration repair 20261129170000 20261129180000 20261129190000 20261129200000 20261130100000 --status applied --remote=namosoubpvwbspuczzqj
```

The CLI confirmed the target project and prompted to mark exactly these five versions as applied. The operator confirmed. CLI result:

```
Repaired migration history: [20261129170000 20261129180000 20261129190000 20261129200000 20261130100000] => applied
Finished supabase migration repair.
```

### Post-repair verification

1. `supabase migration list --remote=namosoubpvwbspuczzqj` showed all five versions in both the Local and Remote columns.
2. An independent read-only query against `supabase_migrations.schema_migrations` returned **102 rows**, earliest version `20261105180000`, latest version `20261215094919`, and all **5/5** recovered event-ticket versions present.
3. A second read-only query returned the exact five version/name pairs:
   - `20261129170000` — `event_ticket_order_foundation`
   - `20261129180000` — `event_ticket_checkout_fulfillment`
   - `20261129190000` — `event_ticket_deferred_revenue_accounting`
   - `20261129200000` — `event_ticket_attendee_registration_integration`
   - `20261130100000` — `event_ticket_multicurrency_foundation`

This was a **migration-history metadata repair only**. No archived migration SQL was replayed, no schema/data migration was run, and `db push` was not used. The existing read-only schema/function/RLS/trigger/privilege preflight evidence remains the basis for associating these versions with already-present Staging objects.

## Scope and exclusions

- Only the five versions listed above were repaired.
- Target was only `BelieversMeet-Staging` (`namosoubpvwbspuczzqj`).
- No Production project or database was selected or modified.
- No Neon replay.
- No automatic repair in CI or deployment workflows.
- The separate `20261130231700` local-only candidate was deliberately excluded. Its exact source and ledger/object history must be located and verified before it is considered.
- Other Local-only and Remote-only migration-history differences remain **unreconciled** and require a separate evidence-led audit. Do not repair them in bulk or run `db push`.

## Original reason for the repair

The 2026-12-15 pre-repair read-only Staging audit observed 97 migration-ledger rows, latest version `20261215094919`, and no rows in the historical event-ticket range. The corresponding event-ticket database objects were already present, the recovered function definitions matched live Staging, the seven core tables had RLS enabled, and the targeted structural and critical RPC privilege checks passed.

This was a migration-history mismatch, not evidence that the historical SQL should be replayed.

## Recovered candidate source files

| Version | Recovered source | Notes |
|---|---|---|
| `20261129170000` | `event_ticket_order_foundation` | Ticket-order foundation |
| `20261129180000` | `event_ticket_checkout_fulfillment` | Initial checkout and fulfilment |
| `20261129190000` | `event_ticket_deferred_revenue_accounting` | Deferred-revenue accounting |
| `20261129200000` | `event_ticket_attendee_registration_integration` | Attendee registration integration |
| `20261130100000` | `event_ticket_multicurrency_foundation` | Multicurrency-aware ticket foundation |

The original source hashes are preserved in `SHA256SUMS.txt`. The five SQL files remain archived under `recovery/event-ticket-pesapal/sql/`, outside the executable `supabase/migrations/` directory in this recovery PR.

## Remaining work

1. Audit all remaining Local-only and Remote-only migration versions individually and map their source files, purpose, and live-object evidence.
2. Do not mark any further migration applied/reverted and do not replay SQL without a separate read-only evidence package and explicit operator approval.
3. Continue event-ticket/Pesapal validation: checkout creation, provider submission, pending IPN handling, verified payment, accounting journal posting, ticket fulfilment, duplicate callbacks, retries, reversals, and attendee/check-in integration.
4. Keep this PR draft until the wider review is complete.
