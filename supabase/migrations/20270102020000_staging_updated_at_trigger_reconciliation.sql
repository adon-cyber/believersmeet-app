-- Restore the shared updated_at trigger contract for core Staging tables.
-- This is an additive forward migration. It adds missing timestamp columns and fills legacy NULLs.
BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';

DO $preflight$
DECLARE
    v_table text;
BEGIN
    IF to_regprocedure('public.update_updated_at_column()') IS NULL THEN
        RAISE EXCEPTION
            'Updated-at reconciliation requires public.update_updated_at_column().';
    END IF;

    FOREACH v_table IN ARRAY ARRAY[
        'churches',
        'events',
        'prayer_requests',
        'business_directory'
    ]
    LOOP
        IF to_regclass(format('public.%I', v_table)) IS NULL THEN
            RAISE EXCEPTION
                'Updated-at reconciliation requires public.% table.', v_table;
        END IF;
    END LOOP;
END;
$preflight$;

-- The live Staging schema has no updated_at column on churches, events or
-- prayer_requests. business_directory has a nullable column with a default.
-- Normalize all four tables before installing the common update trigger.
ALTER TABLE public.churches
    ADD COLUMN IF NOT EXISTS updated_at timestamptz NOT NULL DEFAULT pg_catalog.now();
ALTER TABLE public.events
    ADD COLUMN IF NOT EXISTS updated_at timestamptz NOT NULL DEFAULT pg_catalog.now();
ALTER TABLE public.prayer_requests
    ADD COLUMN IF NOT EXISTS updated_at timestamptz NOT NULL DEFAULT pg_catalog.now();
ALTER TABLE public.business_directory
    ADD COLUMN IF NOT EXISTS updated_at timestamptz NOT NULL DEFAULT pg_catalog.now();

-- Existing business_directory.updated_at is nullable; fill any legacy nulls
-- before enforcing the common non-null/default contract.
UPDATE public.business_directory
   SET updated_at = COALESCE(created_at, pg_catalog.statement_timestamp())
 WHERE updated_at IS NULL;

ALTER TABLE public.business_directory
    ALTER COLUMN updated_at SET DEFAULT pg_catalog.now(),
    ALTER COLUMN updated_at SET NOT NULL;

DO $assert_columns$
BEGIN
    IF EXISTS (
        SELECT 1
          FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name IN ('churches','events','prayer_requests','business_directory')
           AND column_name = 'updated_at'
           AND is_nullable <> 'NO'
    ) THEN
        RAISE EXCEPTION 'Every core Staging table must have a non-null updated_at column.';
    END IF;
END;
$assert_columns$;

DROP TRIGGER IF EXISTS trg_churches_updated_at ON public.churches;
CREATE TRIGGER trg_churches_updated_at
BEFORE UPDATE ON public.churches
FOR EACH ROW
EXECUTE FUNCTION public.update_updated_at_column();

DROP TRIGGER IF EXISTS trg_events_updated_at ON public.events;
CREATE TRIGGER trg_events_updated_at
BEFORE UPDATE ON public.events
FOR EACH ROW
EXECUTE FUNCTION public.update_updated_at_column();

DROP TRIGGER IF EXISTS trg_prayer_requests_updated_at ON public.prayer_requests;
CREATE TRIGGER trg_prayer_requests_updated_at
BEFORE UPDATE ON public.prayer_requests
FOR EACH ROW
EXECUTE FUNCTION public.update_updated_at_column();

DROP TRIGGER IF EXISTS trg_business_directory_updated_at ON public.business_directory;
CREATE TRIGGER trg_business_directory_updated_at
BEFORE UPDATE ON public.business_directory
FOR EACH ROW
EXECUTE FUNCTION public.update_updated_at_column();

COMMENT ON TRIGGER trg_churches_updated_at ON public.churches IS
'Refreshes updated_at on every church row update using the shared timestamp trigger.';

COMMENT ON TRIGGER trg_events_updated_at ON public.events IS
'Refreshes updated_at on every event row update using the shared timestamp trigger.';

COMMENT ON TRIGGER trg_prayer_requests_updated_at ON public.prayer_requests IS
'Refreshes updated_at on every prayer-request row update using the shared timestamp trigger.';

COMMENT ON TRIGGER trg_business_directory_updated_at ON public.business_directory IS
'Refreshes updated_at on every business-directory row update using the shared timestamp trigger.';

COMMIT;
