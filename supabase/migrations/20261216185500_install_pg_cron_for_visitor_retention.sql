-- Enable Supabase Cron before Visitor Management registers its retention job.
-- This is an infrastructure prerequisite only: it does not create, remove or
-- modify any scheduled job, visitor record, consent record or retention data.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
BEGIN
    IF current_user IS DISTINCT FROM 'postgres' THEN
        RAISE EXCEPTION
            'Refusing pg_cron setup: expected postgres owner, current_user=%',
            current_user;
    END IF;
END;
$preflight$;

-- Supabase documents pg_cron in pg_catalog; its job catalog and scheduling
-- functions are exposed through the cron schema.
CREATE EXTENSION IF NOT EXISTS pg_cron WITH SCHEMA pg_catalog;

GRANT USAGE ON SCHEMA cron TO postgres;
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA cron TO postgres;

DO $verification$
DECLARE
    v_extension_schema text;
BEGIN
    SELECT n.nspname
      INTO v_extension_schema
      FROM pg_catalog.pg_extension AS e
      JOIN pg_catalog.pg_namespace AS n
        ON n.oid = e.extnamespace
     WHERE e.extname = 'pg_cron';

    IF v_extension_schema IS DISTINCT FROM 'pg_catalog' THEN
        RAISE EXCEPTION
            'pg_cron must be installed in pg_catalog; found schema=%',
            COALESCE(v_extension_schema, '<missing>');
    END IF;

    IF pg_catalog.to_regclass('cron.job') IS NULL
       OR pg_catalog.to_regprocedure('cron.schedule(text,text,text)') IS NULL
       OR pg_catalog.to_regprocedure('cron.unschedule(text)') IS NULL THEN
        RAISE EXCEPTION
            'pg_cron setup incomplete: expected cron.job, cron.schedule(text,text,text) and cron.unschedule(text).';
    END IF;
END;
$verification$;

COMMIT;
