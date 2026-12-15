# Event Ticket / Pesapal Recovery Evidence

Status: documentation-only recovery record, created 2026-12-15.

## Safety boundary

- This branch is based on the reviewed Staging Preview code line at `a20d0b779c28a0d19536849b711b3f7b5d70e36c`.
- No SQL was executed by this recovery patch.
- No migration was added to `supabase/migrations/`.
- Do not replay the recovered historical SQL against Staging or Production.
- Do not run `supabase migration repair` until the live ledger, repository history, and exact migration IDs have been independently rechecked and the operator explicitly approves that metadata-only change.
- Production remains out of scope.

## Evidence available

The original five SQL candidates and two supporting function snapshots were recovered from preserved conversation/library artifacts. Their SHA-256 hashes are recorded in `SHA256SUMS.txt`. A verified evidence bundle was also generated outside the repository as `BelieversMeet-Event-Ticket-Pesapal-Recovery-Evidence.zip`.

The SQL candidates are historical source evidence only. They must not be treated as pending migrations merely because their timestamps are absent from the live migration ledger.

## Key conclusions

1. The live Staging database contained the expected event-ticket order, fulfilment, attendee integration, accounting mapping/snapshot, trigger, RLS, and helper-function objects during the read-only audit.
2. Seventeen recovered function bodies matched the live Staging definitions after normalizing line endings.
3. The current Staging checkout-readiness function and order-creation function matched the later repository migration `20261209091855_prevent_event_ticket_checkout_without_accounting_readiness.sql`.
4. The historical Nov 29–30 migration IDs were absent from the inspected Staging migration ledger despite the corresponding database objects being present. This is a migration-history reconciliation issue, not proof that those objects are missing.
5. The disposable Neon branch inspected was not a clean replay target; do not force the historical migrations into it.

## Next controlled steps

1. Preserve the five SQL files as evidence under a non-executable recovery/archive directory (not `supabase/migrations/`).
2. Verify the archive files against the SHA-256 manifest.
3. Recheck Staging migration ledger and object/function fingerprints read-only.
4. Prepare a migration-history repair proposal listing exact IDs and preconditions.
5. Obtain explicit approval before any migration-ledger repair.
6. After Preview is available, run browser and Pesapal Sandbox lifecycle tests. No live payment lifecycle was completed in this audit.
