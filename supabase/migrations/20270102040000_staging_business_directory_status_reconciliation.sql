-- Restore the non-null status invariant from the original business directory
-- foundation without restoring its obsolete direct-update RLS policy.
BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';

DO $preflight$
BEGIN
    IF current_user <> 'postgres' THEN
        RAISE EXCEPTION 'Business directory status reconciliation must run as postgres.';
    END IF;

    IF to_regclass('public.business_directory') IS NULL
       OR NOT EXISTS (
            SELECT 1
              FROM information_schema.columns
             WHERE table_schema = 'public'
               AND table_name = 'business_directory'
               AND column_name = 'status'
       )
       OR NOT EXISTS (
            SELECT 1
              FROM information_schema.columns
             WHERE table_schema = 'public'
               AND table_name = 'business_directory'
               AND column_name = 'is_approved'
       ) THEN
        RAISE EXCEPTION 'Business directory status reconciliation prerequisites are missing.';
    END IF;
END;
$preflight$;

-- Repair only NULL status rows. Preserve every existing non-null status.
UPDATE public.business_directory
   SET status = CASE
       WHEN is_approved IS TRUE THEN 'approved'
       ELSE 'pending'
   END
 WHERE status IS NULL;

ALTER TABLE public.business_directory
    ALTER COLUMN status SET DEFAULT 'pending',
    ALTER COLUMN status SET NOT NULL;

DO $assert$
BEGIN
    IF EXISTS (
        SELECT 1
          FROM public.business_directory
         WHERE status IS NULL
    ) THEN
        RAISE EXCEPTION 'Business directory status remains NULL after reconciliation.';
    END IF;
END;
$assert$;

-- Current access remains RPC-mediated: no direct authenticated UPDATE grant
-- or broad admin-update policy is introduced here.
COMMENT ON COLUMN public.business_directory.status IS
'Submission/moderation status; NULL is not a valid persisted state. Status transitions use the authorized business moderation workflow.';

COMMIT;
