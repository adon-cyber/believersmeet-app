\set ON_ERROR_STOP on

CREATE SCHEMA private;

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
    name text NOT NULL
);

CREATE TABLE public.events (
    id integer PRIMARY KEY,
    name text NOT NULL
);

CREATE TABLE public.prayer_requests (
    id integer PRIMARY KEY,
    body text NOT NULL
);

CREATE TABLE public.business_directory (
    id integer PRIMARY KEY,
    name text NOT NULL,
    -- Match Staging: column exists but is nullable and may contain legacy NULLs.
    updated_at timestamptz DEFAULT pg_catalog.now()
);

INSERT INTO public.churches VALUES (1, 'Church');
INSERT INTO public.events VALUES (1, 'Event');
INSERT INTO public.prayer_requests VALUES (1, 'Prayer');
INSERT INTO public.business_directory VALUES (1, 'Business', NULL);

-- First application creates the missing triggers.
\ir ../supabase/migrations/20270102020000_staging_updated_at_trigger_reconciliation.sql

-- A second application must remain safe and must not duplicate triggers.
\ir ../supabase/migrations/20270102020000_staging_updated_at_trigger_reconciliation.sql

SELECT pg_catalog.pg_sleep(0.02);

UPDATE public.churches SET name = 'Church updated' WHERE id = 1;
UPDATE public.events SET name = 'Event updated' WHERE id = 1;
UPDATE public.prayer_requests SET body = 'Prayer updated' WHERE id = 1;
UPDATE public.business_directory SET name = 'Business updated' WHERE id = 1;


-- Runtime contract for the ordered legacy ministry volunteer-archive behavior.
CREATE TABLE public.volunteer_roster (
    id integer PRIMARY KEY,
    event_date date,
    is_active boolean NOT NULL DEFAULT true,
    is_archived boolean NOT NULL DEFAULT false,
    archived_at timestamptz
);

CREATE OR REPLACE FUNCTION private.archive_past_volunteer_slot_before_write()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
DECLARE
    v_today date := (pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala')::date;
BEGIN
    IF NEW.event_date IS NOT NULL AND NEW.event_date < v_today THEN
        NEW.is_active := false;
        NEW.is_archived := true;
        NEW.archived_at := COALESCE(NEW.archived_at, pg_catalog.clock_timestamp());
    ELSIF NEW.is_archived IS TRUE THEN
        NEW.is_active := false;
        NEW.archived_at := COALESCE(NEW.archived_at, pg_catalog.clock_timestamp());
    ELSE
        NEW.archived_at := NULL;
    END IF;
    RETURN NEW;
END;
$function$;

CREATE TRIGGER trg_archive_past_volunteer_slot_before_write
BEFORE INSERT OR UPDATE OF event_date, is_active, is_archived
ON public.volunteer_roster
FOR EACH ROW
EXECUTE FUNCTION private.archive_past_volunteer_slot_before_write();

CREATE OR REPLACE FUNCTION public.archive_past_church_volunteer_slots()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
    v_archived integer;
BEGIN
    UPDATE public.volunteer_roster
       SET is_active = false,
           is_archived = true,
           archived_at = COALESCE(archived_at, pg_catalog.clock_timestamp())
     WHERE event_date IS NOT NULL
       AND event_date < (
            pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala'
       )::date
       AND (is_archived IS FALSE OR is_active IS TRUE);

    GET DIAGNOSTICS v_archived = ROW_COUNT;
    RETURN v_archived;
END;
$function$;

DO $assert_volunteer_archive$
DECLARE
    v_today date := (pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala')::date;
BEGIN
    INSERT INTO public.volunteer_roster(id,event_date)
    VALUES (1,v_today - 1),(2,v_today + 1),(3,v_today + 1);

    IF NOT EXISTS (SELECT 1 FROM public.volunteer_roster
                    WHERE id=1 AND is_active IS FALSE AND is_archived IS TRUE AND archived_at IS NOT NULL) THEN
        RAISE EXCEPTION 'A past volunteer slot was not archived on insert.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.volunteer_roster
                    WHERE id=2 AND is_active IS TRUE AND is_archived IS FALSE AND archived_at IS NULL) THEN
        RAISE EXCEPTION 'A future volunteer slot was incorrectly archived.';
    END IF;

    UPDATE public.volunteer_roster SET event_date=v_today - 1 WHERE id=2;
    IF NOT EXISTS (SELECT 1 FROM public.volunteer_roster
                    WHERE id=2 AND is_active IS FALSE AND is_archived IS TRUE AND archived_at IS NOT NULL) THEN
        RAISE EXCEPTION 'A slot moved into the past was not archived.';
    END IF;

    UPDATE public.volunteer_roster SET is_archived=true WHERE id=3;
    IF NOT EXISTS (SELECT 1 FROM public.volunteer_roster
                    WHERE id=3 AND is_active IS FALSE AND is_archived IS TRUE AND archived_at IS NOT NULL) THEN
        RAISE EXCEPTION 'A manually archived future slot remained active.';
    END IF;

    UPDATE public.volunteer_roster
       SET is_active=true, is_archived=false, archived_at=NULL
     WHERE id=2;
    IF NOT EXISTS (SELECT 1 FROM public.volunteer_roster
                    WHERE id=2 AND is_active IS FALSE AND is_archived IS TRUE) THEN
        RAISE EXCEPTION 'A past volunteer slot was reopened by an update.';
    END IF;

    IF public.archive_past_church_volunteer_slots() <> 0 THEN
        RAISE EXCEPTION 'Volunteer archive scheduler was not idempotent.';
    END IF;
END;
$assert_volunteer_archive$;

DO $assert_updated_at_columns$
BEGIN
    IF EXISTS (
        SELECT 1
          FROM information_schema.columns
         WHERE table_schema = 'public'
           AND table_name IN ('churches','events','prayer_requests','business_directory')
           AND column_name = 'updated_at'
           AND is_nullable <> 'NO'
    ) THEN
        RAISE EXCEPTION 'All four core tables must expose a non-null updated_at column.';
    END IF;

    IF EXISTS (
        SELECT 1 FROM public.business_directory
         WHERE id = 1 AND updated_at IS NULL
    ) THEN
        RAISE EXCEPTION 'Legacy NULL business_directory.updated_at was not normalized.';
    END IF;
END;
$assert_updated_at_columns$;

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
