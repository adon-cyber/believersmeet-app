BEGIN;

-- Allow an authenticated donor to read only their own transaction rows.
-- This is intentionally additive: the existing transactions_church_admin_read
-- policy remains in place for authorised Church Admin access. PostgreSQL's
-- permissive SELECT policies combine with OR, so this does not widen access
-- to another donor's rows or grant platform-wide transaction visibility.
CREATE POLICY "transactions_read_own"
ON public.transactions
AS PERMISSIVE
FOR SELECT
TO authenticated
USING (user_id = (SELECT auth.uid()));

COMMIT;
