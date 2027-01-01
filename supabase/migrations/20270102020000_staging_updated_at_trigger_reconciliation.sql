-- Restore the shared updated_at trigger contract for core Staging tables.
-- This is an additive forward migration: it does not rewrite existing data.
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

        IF NOT EXISTS (
            SELECT 1
              FROM information_schema.columns
             WHERE table_schema = 'public'
               AND table_name = v_table
               AND column_name = 'updated_at'
        ) THEN
            RAISE EXCEPTION
                'Updated-at reconciliation requires public.%.updated_at.', v_table;
        END IF;
    END LOOP;
END;
$preflight$;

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
