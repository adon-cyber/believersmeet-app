\set ON_ERROR_STOP on

-- Disposable PostgreSQL 17 runtime contract for the Staging timestamp
-- reconciliation migration. No shared Supabase project is contacted.

CREATE OR REPLACE FUNCTION public.update_updated_at_column()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
BEGIN
    NEW.updated_at := pg_catalog.clock_timestamp();
    RETURN NEW;
END;
$function$;

CREATE TABLE public.churches (
    id integer PRIMARY KEY,
    name text NOT NULL,
    updated_at timestamptz NOT NULL
);

CREATE TABLE public.events (
    id integer PRIMARY KEY,
    name text NOT NULL,
    updated_at timestamptz NOT NULL
);

CREATE TABLE public.prayer_requests (
    id integer PRIMARY KEY,
    body text NOT NULL,
    updated_at timestamptz NOT NULL
);

CREATE TABLE public.business_directory (
    id integer PRIMARY KEY,
    name text NOT NULL,
    updated_at timestamptz NOT NULL
);

INSERT INTO public.churches VALUES (1, 'Church', '2000-01-01T00:00:00Z');
INSERT INTO public.events VALUES (1, 'Event', '2000-01-01T00:00:00Z');
INSERT INTO public.prayer_requests VALUES (1, 'Prayer', '2000-01-01T00:00:00Z');
INSERT INTO public.business_directory VALUES (1, 'Business', '2000-01-01T00:00:00Z');

-- First application creates the missing triggers.
\ir ../supabase/migrations/20270102020000_staging_updated_at_trigger_reconciliation.sql

-- A second application must remain safe and must not duplicate triggers.
\ir ../supabase/migrations/20270102020000_staging_updated_at_trigger_reconciliation.sql

SELECT pg_catalog.pg_sleep(0.02);

UPDATE public.churches SET name = 'Church updated' WHERE id = 1;
UPDATE public.events SET name = 'Event updated' WHERE id = 1;
UPDATE public.prayer_requests SET body = 'Prayer updated' WHERE id = 1;
UPDATE public.business_directory SET name = 'Business updated' WHERE id = 1;

DO $assert_updated_at$
DECLARE
    v_trigger_count integer;
BEGIN
    IF (SELECT updated_at <= '2000-01-01T00:00:00Z' FROM public.churches WHERE id = 1)
       OR (SELECT updated_at <= '2000-01-01T00:00:00Z' FROM public.events WHERE id = 1)
       OR (SELECT updated_at <= '2000-01-01T00:00:00Z' FROM public.prayer_requests WHERE id = 1)
       OR (SELECT updated_at <= '2000-01-01T00:00:00Z' FROM public.business_directory WHERE id = 1) THEN
        RAISE EXCEPTION 'One or more updated_at triggers failed to refresh their row timestamp.';
    END IF;

    SELECT count(*)::integer
      INTO v_trigger_count
      FROM pg_catalog.pg_trigger AS trigger_row
      JOIN pg_catalog.pg_class AS relation
        ON relation.oid = trigger_row.tgrelid
      JOIN pg_catalog.pg_namespace AS schema_row
        ON schema_row.oid = relation.relnamespace
     WHERE schema_row.nspname = 'public'
       AND NOT trigger_row.tgisinternal
       AND trigger_row.tgname IN (
           'trg_churches_updated_at',
           'trg_events_updated_at',
           'trg_prayer_requests_updated_at',
           'trg_business_directory_updated_at'
       );

    IF v_trigger_count <> 4 THEN
        RAISE EXCEPTION 'Expected exactly four canonical updated_at triggers, found %.', v_trigger_count;
    END IF;
END;
$assert_updated_at$;

SELECT 'Staging updated_at trigger reconciliation PostgreSQL 17 acceptance passed.' AS result;
