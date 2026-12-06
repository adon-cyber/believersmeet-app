# Event Pricing & Ticketing — rollback-only Neon replay

**Date:** 2026-12-06  
**Result:** PASS — SQL/schema compile and postflight only  
**Scope:** Recovered event-pricing and ticketing SQL plus the forward price-limit candidate  
**Not a deployment approval.**

## Disposable target

- Neon project: `BelieversMeet-Event-Ticket-Replay-20261206`
- Project ID: `young-art-25936516`
- PostgreSQL branch: `bm-event-ticket-replay-root-20261206`
- Branch ID: `br-sweet-union-bev77hg8`
- Database: `neondb`
- PostgreSQL: `17.12`
- Supabase Staging ref: `namosoubpvwbspuczzqj` (read-only inspection only)

This test used a single Neon transaction ending in an explicit `ROLLBACK`. No DDL, DML, grants, migration repair, or deployment was run against Supabase Staging or Production.

## Replay contents

The 878 statements were grouped as follows:

| Group | Statements |
|---|---:|
| BelieversMeet multicurrency/accounting Draft 2.3 Tranches 01–06 V2 grants compile fixture | 606 |
| Synthetic application/schema baseline, function stubs, and the pre-ticketing accounting source-event shape | 75 |
| Recovered event pricing and ticketing SQL plus the price-limit forward candidate | 192 |
| Postflight queries | 4 |
| Final rollback | 1 |
| **Total** | **878** |

The synthetic baseline supplied only the application objects required by these migrations. It included Staging-aligned event, attendee, registration, profile, church, and transaction columns; the relevant event helper function signatures and ACLs; and the pre-ticketing accounting source-event structure. Application authorization functions were stubs. This was not a replay of the complete BelieversMeet application migration history.

The recovered SQL was applied in this dependency order. Individual source-file `BEGIN`/`COMMIT` wrappers were removed so the entire test remained under the one outer transaction:

| Order | Source | SQL statements | Git blob SHA |
|---:|---|---:|---|
| 1 | `20261129100000_event_pricing_controls_CORRECTED.sql` | 39 | `765e194dfec361e61169a190ec909bb4b2d15198` |
| 2 | `20261129170000_event_ticket_order_foundation.sql` | 19 | `634b217c64b46d938b57e41c22f2fe431be119a3` |
| 3 | `20261129180000_event_ticket_checkout_fulfillment.sql` | 18 | `e6930b5cb7c66d2ab81acb1cf856a850877f7eee` |
| 4 | `20261129190000_event_ticket_deferred_revenue_accounting.sql` | 53 | `ed2bf1791ed3682346b223307598f494a5a7e762` |
| 5 | `20261129200000_event_ticket_attendee_registration_integration.sql` | 17 | `94d1867410f1757a521986d4115f034350647fe0` |
| 6 | `20261130100000_event_ticket_multicurrency_foundation.sql` | 38 | `90cf27b57916d4069ad0e377443c6353dc1fd442` |
| 7 | `20261130231700_event_ticket_checkout_rpc_returns_title.sql` | 1 | `c956e084af8aed20a85e9cf863c5d7cecfb9763a` |
| 8 | `20261206_event_pricing_checkout_limit_alignment_candidate.sql` | 7 | `b4cc3ea467ee296d4fa3c7a5ac6ec6a394f77381` |

The repository's older seven-argument `20261128150000_secure_event_creation_rpc.sql` was deliberately excluded. The read-only Staging migration ledger does not record it, the live function is the ten-argument version, and the corrected pricing source preflight requires both seven- and ten-argument forms to be absent. It is therefore not a valid predecessor for this replay.

## Postflight results

All four postflight queries returned successfully:

1. The replay ran on PostgreSQL 17.12 as effective role `postgres`, with login role `neondb_owner`.
2. Event pricing columns and both pricing-state constraints existed. The ten-argument secure creation function had owner `postgres`, `SECURITY DEFINER`, an empty `search_path`, EXECUTE for `authenticated`, and no EXECUTE for `anon`.
3. Ticket-order RLS was enabled and forced. The paid-ticket price-limit constraint was validated. `transactions.amount` was `NUMERIC(14,4)`, and ticket-order currency precision snapshot columns existed.
4. The checkout RPC returned its event title; the approved-rate selector and event-ticket accounting processor existed. The synthetic event and ticket-order tables contained zero rows.

The accounting fixture's own Tranches 01–06 V2 postflight also passed, including its function owner/security checks, restricted direct API writes, reconciliation RLS state, and disabled native-currency journal feature gate.

## Rollback verification

The final transaction statement was `ROLLBACK`. A separate read-only check immediately afterward returned:

- Persistent public relations: `0`
- Persistent role named `postgres`: `0`
- Auth schema persisted: `false`

No replay objects or synthetic data remain on this Neon branch.

## Interpretation and limitations

This is a successful PostgreSQL 17 **schema/function compilation replay** of the recovered event/ticketing SQL on top of the Draft 2.3 accounting compile fixture and a synthetic application baseline. It is stronger than the earlier nine-table focused fixture, but it is not a full clean BelieversMeet database migration replay.

Specifically:

- The synthetic application authorization and visibility functions do not implement the real Staging business logic.
- No authenticated/anonymous/service-role runtime impersonation, real RLS behavior, Pesapal HTTP lifecycle, ticket purchase, fulfillment, or accounting journal workflow was exercised.
- The Neon `postgres` role was a regular NOLOGIN role granted to `neondb_owner` and selected with `SET LOCAL ROLE`; it is not a Neon superuser or an actual Supabase-managed `postgres` session.
- Neon PostgreSQL 17.12 and Supabase Staging PostgreSQL 17.11 share the same major version but are not the exact same patch version.
- The successful rollback does not resolve the Staging migration-ledger gap.

Separate focused Neon behavior tests previously verified the price-limit boundary: exactly 1,000,000,000 is accepted; 1,000,000,001 is rejected by the creator and the table constraint. The static event-pricing UI suite previously passed 5/5 tests. Those results are separate from this compile-only replay.

## Next gate

1. Fast-forward the local forward-migration worktree onto the recovered-source branch while preserving its untracked forward migration.
2. Re-run the event-pricing static tests and review the combined diff.
3. Decide the formal migration packaging and migration-ledger reconciliation approach from the recovered live schema evidence.
4. Do not run `supabase db push`, `migration repair`, direct SQL, or deploy the recovered SQL to Staging or Production as part of this validation report.

**Final status:** Recovered event-pricing/ticketing SQL compiles as a sequence in the PostgreSQL 17 rollback-only Neon fixture. Runtime validation, full application baseline replay, and Staging migration-history reconciliation remain open.
