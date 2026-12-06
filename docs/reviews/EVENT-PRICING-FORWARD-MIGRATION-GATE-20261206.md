# Event Pricing — Forward Migration Gate

**Date:** 2026-12-06  
**Recovery branch:** `work/event-pricing-recovery-20261206`  
**Base commit:** `a7e6503f001fdd693efcd688634ed47d709c51dd`  
**Verified recovery commit before this note:** `7f6d45e3d5d59240c2837d2c10ea3562d812367c`

## Current determination

The event-pricing ceiling correction remains a tested candidate, not a deployable migration yet.

No DDL, DML, grants, migration repairs, or migrations were applied to Supabase Staging. Production was not accessed.

## Fresh live-Staging verification

Read-only checks against Supabase project `namosoubpvwbspuczzqj` returned:

- PostgreSQL 17.11.
- `public.create_event_secure(text,text,timestamptz,text,text,text,text,text,numeric,text)` remains present.
- Its live function-definition MD5 remains `b7aed82d4760afd5d0e508bbb1235256`, matching the previously captured live snapshot.
- It remains `SECURITY DEFINER`, owned by `postgres`, with an empty `search_path`.
- Its ACL remains owner plus `authenticated`; there is no PUBLIC or anon execute grant.
- `public.events` currently has the validated `events_pricing_type_chk` and `events_pricing_state_chk`. The proposed price-ceiling constraint is not yet installed.
- Current pricing preflight: 2 Paid events; 0 above the proposed 1,000,000,000 ceiling; highest Paid price 10,000; 1 legacy-unpriced event.

The live schema still has the ten-argument creation RPC, not the obsolete seven-argument repository migration.

## Disposable Neon verification

The isolated Neon branch `br-noisy-pine-bda3suva` in project `polished-bonus-16783000` remains ready. Its test schema contains the proposed `events_paid_ticket_price_limit_chk`.

Read-only function inspection confirms:
- The disposable `create_event_secure` test copy contains the 1,000,000,000 creation ceiling and the 0–4 currency precision predicate.
- The disposable `event_ticket_create_order` retains its matching 1,000,000,000 checkout ceiling.

Previously executed disposable tests cover the exact ceiling, rejection above it, non-finite Paid prices, pricing-state checks, checkout idempotency, order snapshot guards, transaction attachment, and RLS/grant metadata. Runtime RLS impersonation and the service_role grant were not exercised in that Neon fixture; see the validation report for details.

## Migration-history gap — release blocker

The live Staging schema includes the event-pricing columns, constraints, ticket-order table, functions, triggers, and payment/accounting lifecycle. However, the Supabase Staging migration ledger does not contain the event-pricing installation migrations. The repository's older `20261128150000_secure_event_creation_rpc.sql` is a seven-argument version and is not the current live ten-argument source.

A schema snapshot is forensic evidence, not a reliable replay chain. The forward fix alone cannot make a fresh local reset reproduce the existing Staging event/ticket schema. Before treating this work as a release-ready migration package, recover the missing historical source or formally reconcile the repository's baseline and prove a clean replay on a disposable PostgreSQL database.

Do not mark the missing historical migrations as applied merely to silence the ledger mismatch. Do not run `supabase migration repair`, `supabase db pull --remote`, `supabase db push`, or any direct SQL against Staging as part of this recovery step.

## Remaining sequence

1. Recover the original event/ticket schema migration source from repository history, backups, deployment artifacts, or other preserved SQL exports. Keep forensic snapshots outside `supabase/migrations`.
2. Reconcile the repository migration baseline without inventing historical SQL or timestamps.
3. Generate the new forward migration with the installed Supabase CLI using `supabase migration new align_event_ticket_checkout_price_limit`. Review the generated timestamped filename; do not hand-invent it.
4. Put the tested candidate SQL into that generated file, review transaction/lock behavior and ACL preservation, and run the full migration chain on a disposable database.
5. Re-test event creation, checkout, payment callbacks, registration synchronization, and accounting recognition against the reconstructed schema.
6. Only after review and a clean disposable replay, prepare a separate Staging deployment plan. Production remains out of scope.

## CLI compatibility note

Supabase CLI v3 defaults database commands to the local stack; commands that target a hosted project use `--remote` and ask for confirmation. The migration-file creation command is local. Verify the CLI version and target workspace before doing any database operation.
