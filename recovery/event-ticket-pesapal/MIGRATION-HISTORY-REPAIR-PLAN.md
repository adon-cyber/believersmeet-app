# Migration-History Reconciliation Plan (Approval-Gated)

Status: approved by the operator on 2026-12-15 for exactly the five candidate versions listed below. The 2026-12-15 fresh read-only Staging preflight passed the targeted function, object, RLS, trigger, and privilege checks. The metadata repair has **not yet been executed** because the available session has no shell/CLI attached to the user's workstation; it must be run from the linked local BelieversMeet repository using the documented Supabase CLI command. See `STAGING-READONLY-PREFLIGHT-20261215.md`.

## Why this is needed

The 2026-12-15 read-only Staging audit observed 97 migration-ledger rows, latest version `20261215094919`, and no rows in the historical range `20261129160000`–`20261130235959`. At the same time, the corresponding event-ticket database objects existed and the recovered function definitions matched live Staging.

This is a migration-history mismatch. It is not evidence that the historical SQL should be replayed.

## Candidate historical versions

| Version | Recovered source | Notes |
|---|---|---|
| `20261129170000` | `event_ticket_order_foundation` | Ticket-order foundation |
| `20261129180000` | `event_ticket_checkout_fulfillment` | Initial checkout and fulfilment |
| `20261129190000` | `event_ticket_deferred_revenue_accounting` | Deferred-revenue accounting |
| `20261129200000` | `event_ticket_attendee_registration_integration` | Replaces the earlier verified-transaction processor |
| `20261130100000` | `event_ticket_multicurrency_foundation` | Replaces selected functions with multicurrency-aware versions |

The later ledgered migration `20261209091855_prevent_event_ticket_checkout_without_accounting_readiness.sql` was verified against the current Staging checkout-readiness and order-creation functions. Do not add a repair entry for the unarchived `20261130231700` candidate based only on inferred behavior; first locate and verify its exact source and ledger/object history.

## Fresh preflight result (2026-12-15)

The Staging project ref and health were reconfirmed. The migration ledger still has 97 rows with latest version `20261215094919`; all five candidate historical versions remain absent. All 18 expected function fingerprints matched after line-ending normalization, and all 36 named structural objects checked were present (13 validated constraints, 6 valid indexes, 11 enabled triggers, 6 columns). All seven core tables had RLS enabled. Critical RPC grants were consistent with the service-role and authenticated-member paths. Full details are in `STAGING-READONLY-PREFLIGHT-20261215.md`.

These results make the candidate list suitable for final review, but they do not themselves authorize any mutation.

## Preconditions before any repair

1. Confirm the target is the Staging project only; print and independently verify the project ref.
2. Take a fresh migration-ledger export and confirm the five versions remain absent.
3. Confirm the five source files in this recovery archive still match the SHA-256 manifest's original-source hashes, accounting for the documented line-ending normalization in Git.
4. Re-run read-only catalog checks for the objects, constraints, triggers, policies, function signatures, function bodies, owners, security-definer settings, search paths, and grants represented by each migration.
5. Confirm no later migration has already subsumed or superseded any candidate in a way that makes a ledger entry misleading.
6. Review the exact proposed version list and expected effect with the operator.
7. Obtain explicit approval before running any migration repair command.

## Only after approval

A metadata-only repair may be considered for the exact versions proven already applied. It must use the CLI's `migration repair --status applied` operation for the approved version IDs, not `db push`, not SQL replay, and not an improvised ledger INSERT.

Illustrative shape only (DO NOT RUN without the preconditions and explicit approval above):

```powershell
supabase migration repair 20261129170000 20261129180000 20261129190000 20261129200000 20261130100000 --status applied --linked
```

Before executing, confirm the installed CLI's supported syntax with `supabase migration repair --help`, and confirm that the linked project is Staging. If the CLI syntax or linked target differs, stop.

## Explicit exclusions

- No Production project or database.
- No `supabase db push`.
- No replay of archived SQL.
- No edits to existing migration files to disguise history.
- No Neon replay; the inspected Neon branch was not a clean baseline.
- No automatic repair from CI or deployment workflows.

## Post-repair verification (only if approved and executed)

1. Re-read the Staging migration ledger and confirm only the approved versions were added.
2. Re-run read-only object/function fingerprints.
3. Confirm no schema/data changes occurred as a side effect.
4. Record the CLI output, timestamp, project ref, and operator approval in a follow-up audit note.
5. Keep this PR draft until the review is complete.
