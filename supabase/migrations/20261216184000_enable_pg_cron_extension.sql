-- Enable Supabase Cron before migrations register recurring database jobs.
-- Supabase documents pg_cron installation with the extension in pg_catalog,
-- which creates the dedicated cron schema used by cron.schedule/cron.job.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
BEGIN
    IF current_user IS DISTINCT FROM 'postgres' THEN
        RAISE EXCEPTION
            'Refusing pg_cron enablement: expected postgres owner, current_user=%',
            current_user;
    END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM pg_catalog.pg_available_extensions
         WHERE name = 'pg_cron'
    ) THEN
        RAISE EXCEPTION
            'pg_cron is not available in this PostgreSQL installation; enable the Supabase Cron module before applying scheduled-job migrations.';
    END IF;
END;
$preflight$;

CREATE EXTENSION IF NOT EXISTS pg_cron WITH SCHEMA pg_catalog;

DO $postflight$
BEGIN
    IF to_regnamespace('cron') IS NULL
       OR to_regclass('cron.job') IS NULL
       OR to_regclass('cron.job_run_details') IS NULL
       OR to_regprocedure('cron.schedule(text,text,text)') IS NULL
       OR to_regprocedure('cron.unschedule(text)') IS NULL THEN
        RAISE EXCEPTION
            'pg_cron installation did not create the expected cron schema, job tables and scheduling functions.';
    END IF;
END;
$postflight$;

GRANT USAGE ON SCHEMA cron TO postgres;
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA cron TO postgres;

COMMENT ON EXTENSION pg_cron IS
    'Supabase Cron scheduler used by BelieversMeet database-owned retention and maintenance jobs.';

COMMIT;
