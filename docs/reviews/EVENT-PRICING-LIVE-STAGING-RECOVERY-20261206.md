# Event Pricing — Live Staging Recovery Review

**Date:** 2026-12-06  
**Target inspected:** Supabase project `BelieversMeet-Staging` (`namosoubpvwbspuczzqj`)  
**PostgreSQL:** 17.11  
**Git recovery branch:** `work/event-pricing-recovery-20261206`  
**Base branch:** `work/admin-panel-ui-overlap-audit-20261206` at `a7e6503f001fdd693efcd688634ed47d709c51dd`

## Purpose and safety boundary

This is a read-only forensic recovery record of the event-pricing and ticket-order implementation found in the live Staging database. It is **not a migration** and is not approved for direct execution against Staging or Production.

No SQL DDL, migration, table write, or permission change was applied during this investigation. Production was not accessed.

The accompanying SQL file contains live function-definition snapshots and current execute privileges for the pricing functions. It is stored under `docs/recovery/`, not `supabase/migrations/`, intentionally.

## 1. Live Staging facts

### 1.1 Event pricing columns

| Column | Type | Nullable | Default |
|---|---|---:|---|
| `pricing_type` | text | No | None |
| `ticket_price` | numeric | Yes | None |
| `currency_code` | text | Yes | None |

The absence of a default for `pricing_type`, combined with `NOT NULL` and the server RPC, prevents new rows from silently inheriting a Free classification.

The current pricing columns and constraints are preserved in `docs/recovery/20261206_events_pricing_live_schema_snapshot.sql`. This is a forensic schema snapshot, not a replayable migration; the exact historical installation sequence remains unproven.

### 1.2 Event pricing constraints

Live Staging has:

- `events_pricing_type_chk`: permits only `legacy_unpriced`, `free`, or `paid`.
- `events_pricing_state_chk`: enforces the state combinations:
  - `legacy_unpriced`: price and currency are NULL.
  - `free`: price is exactly zero and currency is a non-NULL three-letter uppercase code.
  - `paid`: price is greater than zero and currency is a non-NULL three-letter uppercase code.

Current event rows:
- 2 Paid
- 1 Free
- 1 Legacy unpriced
- 0 rows violating the above pricing-state expression

The legacy event is retained as legacy/unpriced. No historical row was rewritten.

### 1.3 Live RPCs

All three RPCs are present:

| Function | Live signature | Security | Execute |
|---|---|---|---|
| `create_event_secure` | 10 arguments: title, category, date, location, description, coupon color, image URL, pricing type, numeric ticket price, currency code | SECURITY DEFINER; empty search_path | authenticated only |
| `get_event_pricing_options` | no arguments | SECURITY DEFINER; empty search_path | authenticated only |
| `event_ticket_create_order` | `(uuid)` | SECURITY DEFINER; empty search_path | authenticated only |

Live owner for these functions is `postgres`. ACL snapshots show no EXECUTE for `PUBLIC` or `anon`.

The creation function validates an active, unblocked actor profile, event-creation authorization, explicit Free/Paid classification, finite/non-NULL price, three-letter currency syntax, currently enabled/supported currency, currency precision, and the zero/positive price rule before inserting all three pricing fields atomically.

The currency options function returns the actor's enabled current/platform-supported church currencies and marks the functional currency. The platform-admin/no-church path returns current platform-supported currencies for an active super administrator.

### 1.4 Direct table access and RLS

For `public.events`:
- RLS is enabled (not forced).
- The live ACL contains only the owner `postgres` table privileges.
- `anon` and `authenticated` do not have direct SELECT, INSERT, or UPDATE privileges according to `has_table_privilege`.
- An `events_insert_authorized` policy exists for `authenticated`, but the role does not have table INSERT privilege. The policy alone therefore does not create a direct insert path for authenticated clients.
- The supported creation path is the ten-argument security-definer RPC.

For `public.event_ticket_orders`:
- RLS is enabled and forced.
- Authenticated has SELECT but no INSERT or UPDATE privilege.
- The only observed authenticated SELECT policy restricts rows to the buyer or an event manager.
- `service_role` has the recorded `arw` table privileges.
- A `BEFORE INSERT OR UPDATE` trigger named `event_ticket_orders_guard_trg` invokes `guard_event_ticket_order()`.

The guard validates that inserted orders belong to positively priced Paid events, have the receiving church and enabled currency, and match the event's price/currency/precision snapshot. On update, order identity and price snapshot fields are immutable; a transaction link cannot be replaced; a newly attached transaction must match the order.

### 1.5 Ticket-order schema inventory

Live `public.event_ticket_orders` has these columns:

`id`, `church_id`, `event_id`, `buyer_user_id`, `merchant_reference`, `transaction_id`, `amount`, `currency_code`, `payment_status`, `ticket_status`, `expires_at`, `payment_completed_at`, `ticket_issued_at`, `ticket_revoked_at`, `payment_failure_reason`, `fulfillment_error`, `created_at`, `updated_at`, `pesapal_redirect_url`, `pesapal_submission_started_at`, `pesapal_submitted_at`, `currency_minor_unit_exponent`.

Important live indexes include:
- buyer + created time
- church + event + created time
- pending-order expiry
- unique merchant reference
- one live pending/completed order per event and buyer
- unique transaction link

Important live checks include positive finite amount, currency format/catalogue FK, order-time currency precision, payment/ticket state domains, completed-payment timestamp, issued-ticket payment/timestamp, revoked timestamp, and HTTPS redirect URL.

The exact live table shape, constraints, indexes, RLS, policy, grants, and guard trigger are preserved in `docs/recovery/20261206_event_ticket_orders_live_schema_snapshot.sql`. This remains a forensic snapshot, not a migration.


### 1.6 Live function-definition fingerprints

The following MD5 fingerprints were queried directly from `md5(pg_get_functiondef(oid))` in Staging on 2026-12-06. They provide a compact identity check for later comparisons:

| Function | Definition MD5 |
|---|---|
| `create_event_secure(10 arguments)` | `b7aed82d4760afd5d0e508bbb1235256` |
| `get_event_pricing_options()` | `9d36bdb6109a2c8f20b25d0a23063df5` |
| `event_ticket_create_order(uuid)` | `a08338e6861a9c7544cc0742bc30e1c8` |
| `guard_event_ticket_order()` | `33846d50029132002ba3ebbaf2dd3195` |

The pricing function snapshot preserves the live `create_event_secure`, `get_event_pricing_options`, and `guard_event_ticket_order` definitions. The live `event_ticket_create_order(uuid)` body was compared with tracked `20261130231700_event_ticket_checkout_rpc_returns_title.sql` and matches after whitespace normalization.

The broader payment lifecycle functions and trigger wiring are preserved in `docs/recovery/20261206_event_ticket_payment_lifecycle_live_snapshot.sql`. This captures the live transaction-attachment, verified-payment processing, fulfillment-failure, registration-sync, registration-delete guard, and event-ticket accounting recognition functions, along with related trigger definitions and their observed ACLs. It is forensic material only, not an executable migration.

## 2. Git and migration-ledger discrepancy

The Staging Git branch contains:
- `supabase/migrations/20261128150000_secure_event_creation_rpc.sql` — seven-argument version only.
- `supabase/migrations/20261128160000_event_individual_invitation_access_v2.sql`.
- `supabase/migrations/20261130231700_event_ticket_checkout_rpc_returns_title.sql` — ticket checkout RPC definition.

However, the live Supabase migration ledger returned by the connected Supabase project does **not** include those three versions. Its latest listed migration is `20261204195346_singles_discovery_matching_foundation`.

The live database has the ten-argument `create_event_secure`, `get_event_pricing_options()`, the ticket-order table, the guard trigger/function, and `event_ticket_create_order(uuid)`. Thus the current database state cannot be explained solely by the migration ledger and tracked SQL files reviewed so far.

This is evidence of migration-history/schema drift or SQL applied outside the tracked migration workflow. It does not, by itself, identify who applied the missing SQL, when it was applied, or the original migration file contents.

## 3. Creation-versus-checkout consistency findings

### 3.1 Currency precision contract

The live creation RPC's catalogue lookup contains a defensive exponent filter of 0 through 6. However, the live `accounting_currency_catalog_supported_chk` constraint limits platform-supported currencies to a minor-unit exponent of 0 through 4. The ticket-order amount is `numeric(20,4)`, and `event_ticket_orders_currency_precision_chk` also caps the stored exponent at 4.

The effective supported-currency ceiling is therefore 4, consistent with the checkout table. The currently enabled currencies observed in Staging have a maximum exponent of 2. The 6-versus-4 difference in the function predicate is redundant under the current catalogue constraint; it is not a presently reachable supported-currency failure.

### 3.2 Paid-ticket price ceiling

The live checkout RPC rejects ticket prices above 1,000,000,000. The live creation RPC does not enforce the same upper bound, and the event pricing-state CHECK also has no upper ceiling.

This is a demonstrated integration gap. On the isolated Neon validation fixture, the live creation function accepted a Paid event priced at 1,000,000,001, while the live checkout function rejected that event with its supported checkout limit. Current Staging data does not yet contain an affected event: the highest Paid event price observed was 10,000, and no ticket order exceeded the checkout cap.

A forward-only candidate has been prepared in `docs/recovery/20261206_event_pricing_checkout_limit_alignment_candidate.sql`. It adds a finite/upper-bound CHECK to Paid event prices, enforces the same 1,000,000,000 limit in `create_event_secure`, and aligns both creation-function currency exponent filters to the supported catalogue ceiling of four. The candidate was tested on the isolated Neon test branch; it has not been applied to Staging or Production.


### 3.3 Event form validation

The Staging `events.html` validator already requires explicit Free/Paid selection, a currency returned by `get_event_pricing_options()`, a finite positive Paid amount, and currency decimal precision no greater than four.

It did not impose the ticket checkout maximum. The recovery branch now updates `events.html` to:
- add `max="1000000000"` to the ticket-price input;
- set `priceInput.max` in the control-state function;
- reject values greater than 1,000,000,000 in `validateEventPricing()`;
- mention the maximum in the Paid price helper text.

The `events.html` blob was identical to Staging immediately before this review-branch edit. The edit exists only on `work/event-pricing-recovery-20261206`; Staging remains unchanged.

A Node built-in static regression test was added at `tests/event-pricing.static.test.cjs`. Ten equivalent source-contract assertions were checked during this session and all passed. The actual `node --test` command has not yet been run in a local checkout.

## 4. Disposable Neon validation

The older Neon branch `bm-tranche3a-schemaonly-20261130` (project `BelieversMeet-SQL-Compile-20261126`) contains the earlier Tranche 3A schema baseline. Its ticket-order table has 21 columns, hard-coded UGX/USD currency checks, and no `currency_minor_unit_exponent` column or currency-catalogue foreign key. It is an earlier point in the evolution, not a substitute for the current live Staging table. That expiring branch was not changed.

Because the SQL-compile Neon project had reached its branch limit, an isolated child branch was created in the separate `BelieversMeet-Singles-Disposable-20261204` Neon project:
- Branch: `bm-event-pricing-recovery-test-20261206`
- Branch ID: `br-noisy-pine-bda3suva`
- Database: `neondb`
- Test schema: `event_pricing_recovery_test`

The test schema was populated with minimal synthetic dependency tables and the live Staging function bodies (with schema references redirected into the test schema). Authorization helper functions were test stubs; therefore this validated event-pricing and checkout behavior, not the full production authorization implementation. No Staging data was copied into the Neon branch.

Results:
- Valid Free and Paid event creation succeeded.
- Missing pricing type, Free with a nonzero amount, Paid with zero, excessive UGX fractional precision, and a church-disabled currency were rejected.
- A direct invalid Free-event insert was blocked by the pricing CHECK.
- Paid ticket checkout created a PENDING / NOT_ISSUED order whose amount, currency, and minor-unit snapshot matched the event.
- Free-event checkout and checkout above 1,000,000,000 were rejected.
- Repeated checkout reused the existing pending order.
- The order guard rejected an amount that differed from the event price.
- Completion-timestamp, issued-ticket, and one-live-order-per-buyer/event constraints rejected invalid or duplicate states.
- The proposed 1,000,000,000 creation ceiling and table CHECK passed: exactly 1,000,000,000 remained eligible, while 1,000,000,001, NaN, and Infinity were blocked.
- RLS was enabled and forced; metadata confirmed authenticated SELECT only, no authenticated INSERT/UPDATE, no anonymous SELECT, and the buyer/event-manager SELECT policy.

RLS runtime identity switching was not completed: Neon denied `SET ROLE authenticated` on this account. Effective grants and the policy definition were inspected instead. The test fixture did not include a `service_role` role, so it did not exercise the live Staging service-role grant.

## 5. Security-advisor findings kept separate from event-pricing recovery

The connected Supabase security assessment reported two critical SECURITY DEFINER views:
- `public.church_directory`
- `public.church_giving_directory`

It also reported anonymous-executable SECURITY DEFINER functions including `can_view_event(uuid)`, `get_event_registration_stats(uuid[])`, `get_public_church_events(uuid, integer)`, and `get_visible_events()`.

The three pricing/ticket RPCs examined here are not anonymous-executable. The broader view/function findings need their own scoped security review; no permission changes were made as part of this event-pricing recovery.

## 6. Recovery decision

1. Treat the live Staging definitions and catalog as the current operational source of truth.
2. Treat the November 28 seven-argument migration as an obsolete/incomplete repository source relative to the live ten-argument function.
3. Keep this forensic snapshot outside the migration directory.
4. Recover the original table-creation and pricing migration provenance if possible from local Git unreachable objects, backups, SQL editor exports, or deployment artifacts.
5. Before constructing any replayable migration, compare the full target schema on a disposable PostgreSQL database and validate all dependent event invitations, registrations, ticket payments, Pesapal callbacks, and accounting routines.
6. Any future Staging change must be a reviewed forward migration with an explicit test plan. Production remains out of scope.

## 7. Verification performed

Direct, read-only Supabase checks were run against project `namosoubpvwbspuczzqj`:
- project identity and health
- migration ledger
- table inventory and pricing columns
- pricing constraints and current pricing-state counts
- function signatures, definitions, owner, search_path, and ACL
- event and ticket-order policies, RLS flags, table privileges
- ticket-order columns, constraints, indexes, and trigger
- enabled currency precision and current ticket-price distribution
- Supabase security issues

**Outcome:** the live event-pricing path is present and the observed Staging data satisfies the current pricing-state constraints. Migration provenance remains unresolved.
