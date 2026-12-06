# Event Pricing — Neon Validation Results

**Date:** 2026-12-06  
**Recovery Git branch:** `work/event-pricing-recovery-20261206`  
**Live source inspected:** Supabase project `BelieversMeet-Staging` (`namosoubpvwbspuczzqj`)  
**Disposable test database:** Neon project `BelieversMeet-Singles-Disposable-20261204` (`polished-bonus-16783000`)  
**Test branch:** `bm-event-pricing-recovery-test-20261206` (`br-noisy-pine-bda3suva`)  
**Database/schema:** `neondb.event_pricing_recovery_test`

## Safety and test boundary

The Neon SQL-compile project had reached its branch limit. No existing branch was deleted, extended, reset, or modified to make room. The expiring `bm-tranche3a-schemaonly-20261130` branch in that project was left unchanged.

A separate child branch was created in the isolated BelieversMeet disposable Neon project. All recovery test objects live in the dedicated `event_pricing_recovery_test` schema. Only synthetic test users, church, currencies, events, and ticket orders were inserted. No Staging data was copied.

The tests used live Staging definitions of:
- `create_event_secure`
- `get_event_pricing_options`
- `event_ticket_create_order`
- `guard_event_ticket_order`

The `public` schema references were redirected to the isolated test schema. Minimal local helper functions for authorization and active-profile checks were used to test the pricing logic independently. Therefore, these tests do not establish the correctness of the production `can_create_event`, `can_view_event`, or full church-permission implementations.

No SQL was applied to Supabase Staging or Production.

## Tests that passed

### Event creation and pricing constraints

- Valid Free event with price zero and UGX was created.
- Valid Paid event with positive UGX amount was created.
- Missing pricing type was rejected.
- Free event with a nonzero price was rejected.
- Paid event with zero price was rejected.
- UGX fractional amount was rejected because UGX has zero minor-unit decimals.
- KES was rejected when it was not enabled for the test church.
- A direct insert attempting a Free event with a nonzero amount was rejected by the event pricing CHECK constraint.

### Ticket checkout and order protection

- A valid Paid event produced a `PENDING` / `NOT_ISSUED` ticket order.
- The order amount, currency, and `currency_minor_unit_exponent` matched the event snapshot.
- Checkout for a Free event was rejected.
- Checkout for a Paid event above 1,000,000,000 was rejected.
- A repeated checkout reused the existing pending order.
- The order guard rejected a manual order whose amount differed from the event price.
- CHECK constraints rejected a completed payment without a completion timestamp.
- CHECK constraints rejected an issued ticket without completed payment.
- The partial unique index prevented a second live pending/completed order for the same event and buyer.
- The live transaction-attachment function linked a new synthetic payment transaction only after matching buyer, church, merchant reference, amount, currency and `event_ticket` payment type.
- Repeated transaction attachment returned the already linked transaction (idempotent replay).
- The guard rejected an attempt to replace an existing transaction link.
- The guard rejected an attempt to mutate the order amount snapshot after order creation.
- A second synthetic buyer could create an independent order for a different event.

### RLS and grants inspected

The test table metadata showed:
- RLS enabled.
- FORCE ROW LEVEL SECURITY enabled.
- Authenticated SELECT granted.
- Authenticated INSERT denied.
- Authenticated UPDATE denied.
- Anonymous SELECT denied.
- Buyer-or-event-manager SELECT policy present.
- The order guard trigger present and enabled.

Runtime RLS impersonation was not completed: Neon rejected `SET ROLE authenticated` for the connected account with `permission denied to set role "authenticated"`. The effective grants, RLS flags, and policy definition were inspected directly instead. This is a test limitation, not a Staging error. The disposable project also did not contain a `service_role` role, so the live Staging service-role INSERT/UPDATE grant was not exercised in this fixture.

## Confirmed integration defect

The original live Staging function allowed a Paid event priced at **1,000,000,001**, but the live checkout function rejected that event because the checkout ceiling is **1,000,000,000**.

This means an event can currently be published as Paid but cannot be purchased when its ticket price exceeds the checkout ceiling.

A read-only preflight against live Staging returned:
- Paid events: 2
- Paid events violating the proposed 1,000,000,000 limit: 0
- Non-finite Paid prices: 0
- Highest current Paid event price: 10,000

No existing Staging event currently violates the proposed limit.

## Candidate correction tested on Neon

The candidate file is:

`docs/recovery/20261206_event_pricing_checkout_limit_alignment_candidate.sql`

It proposes:
1. A preflight check of current Paid event prices.
2. A CHECK constraint limiting Paid events to finite prices no greater than 1,000,000,000.
3. Matching validation in `create_event_secure`.
4. Align the creation function's currency exponent filters with the catalogue-supported 0–4 range.

On the disposable Neon branch:
- A Paid event priced exactly 1,000,000,000 was accepted by creation and checkout.
- A Paid event priced 1,000,000,001 was rejected by the candidate creation function.
- Direct insertion above 1,000,000,000 was rejected by the table CHECK.
- Direct Paid inserts with `NaN` and `Infinity` were rejected.
- The CHECK constraint was validated successfully after the synthetic over-limit fixture row was adjusted to the exact permitted maximum.

The full live lifecycle source snapshot is retained at `docs/recovery/20261206_event_ticket_payment_lifecycle_live_snapshot.sql`. The candidate has **not** been applied to Supabase Staging or Production. It is a review proposal only.

## Precision-contract clarification

The live creation function filters currencies for exponents 0–6, but the live `accounting_currency_catalog_supported_chk` limits platform-supported currencies to 0–4. The live order amount is `numeric(20,4)`, and the order precision CHECK also limits the exponent to 4. Therefore the effective supported-currency precision ceiling is currently 4; current enabled church currencies in Staging reach only 2. The 6-versus-4 function predicate is redundant under the catalogue constraint, not a presently reachable checkout failure.

## Next decision

Review the proposed 1,000,000,000 Paid-event limit and its candidate SQL. If the existing checkout ceiling is the intended product maximum, the next step is to turn this reviewed candidate into a properly named forward migration, test it against a disposable database again, and only then schedule Staging installation. Production remains out of scope.
