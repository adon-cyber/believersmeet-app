BEGIN;

-- Members can read only the giving transactions attached to their own Auth user.
-- The existing church-admin policy remains in place for authorised church finance access.
-- Do not grant browser INSERT, UPDATE or DELETE access to financial transactions.
CREATE POLICY transactions_member_read_own
ON public.transactions
FOR SELECT
TO authenticated
USING (user_id = (SELECT auth.uid()));

COMMIT;
