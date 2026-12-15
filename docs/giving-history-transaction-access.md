# Giving History Transaction Access

**Review date:** 15 December 2026  
**Target:** BelieversMeet Staging  
**Status:** Draft forward-only correction; not applied

## Observed mismatch

The signed-in Giving History page reads `public.transactions`, filters the query by the authenticated account's `user_id`, and displays only that account's giving records.

The live Staging database has row-level security enabled on `public.transactions`, but its only SELECT policy is `transactions_church_admin_read`. That policy calls `public.can_church_admin_view_transactions(church_id)`, which accepts an active, unblocked Church Admin belonging to the approved church associated with the row. It does not permit an ordinary donor to read their own transaction.

The browser role already has SELECT privileges on the transaction fields used by the Giving History page. The missing authorization is therefore the row-level policy, not a missing table grant.

## Proposed correction

The accompanying migration adds one permissive SELECT policy:

- Applies only to the `authenticated` database role.
- Allows a row only when `transactions.user_id = auth.uid()`.
- Does not add INSERT, UPDATE, or DELETE permission.
- Does not change table grants or disable RLS.
- Does not drop or replace `transactions_church_admin_read`; authorized Church Admin visibility remains in place.
- Does not grant platform-wide visibility to Super Admin or any other account. A Super Admin can read a transaction through this policy only if that transaction is assigned to their own authenticated user ID.
- Does not expose guest transactions whose `user_id` is null through My Giving History.

The active checkout and payment-verification endpoints continue to use the server-side transaction flow. This correction does not change Pesapal checkout, IPN verification, payment status, accounting capture, ticket fulfilment, or receipts.

## Acceptance checks

1. A signed-in donor can read their own transaction rows.
2. The same donor cannot read another user's transaction rows.
3. A guest transaction with no `user_id` is not returned by My Giving History.
4. The existing Church Admin SELECT policy remains present and unchanged.
5. Anonymous users receive no new access.
6. No browser write privilege or payment mutation is introduced.
7. The Giving History page continues filtering its query to the signed-in user's ID.

The static regression test checks the policy scope, additive nature of the migration, absence of write/grant statements, and the page's owner-filtered query.

## Rollout boundary

This pull request is a source proposal only. Review and CI are required before anyone applies the migration to Staging. No migration replay, Staging database change, Preview/Production deployment, merge, or Production action is included.
