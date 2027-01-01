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
    is_approved boolean NOT NULL DEFAULT false,
    status text DEFAULT 'pending',
    created_at timestamptz DEFAULT pg_catalog.now(),
    -- Match Staging: column exists but is nullable and may contain legacy NULLs.
    updated_at timestamptz DEFAULT pg_catalog.now()
);

INSERT INTO public.churches VALUES (1, 'Church');
INSERT INTO public.events VALUES (1, 'Event');
INSERT INTO public.prayer_requests VALUES (1, 'Prayer');
INSERT INTO public.business_directory(id,name,is_approved,status,created_at,updated_at)
VALUES
    (1,'Approved business',true,NULL,'2000-01-01T00:00:00Z',NULL),
    (2,'Pending business',true,'pending','2000-01-01T00:00:00Z','2000-01-01T00:00:00Z');

-- First application creates the missing triggers.
\ir ../supabase/migrations/20270102020000_staging_updated_at_trigger_reconciliation.sql

-- A second application must remain safe and must not duplicate triggers.
\ir ../supabase/migrations/20270102020000_staging_updated_at_trigger_reconciliation.sql


-- Restore business_directory.status NOT NULL without replaying its old
-- broad direct-update policy. Apply twice to exercise idempotency.
\ir ../supabase/migrations/20270102040000_staging_business_directory_status_reconciliation.sql
\ir ../supabase/migrations/20270102040000_staging_business_directory_status_reconciliation.sql

SELECT pg_catalog.pg_sleep(0.02);

UPDATE public.churches SET name = 'Church updated' WHERE id = 1;
UPDATE public.events SET name = 'Event updated' WHERE id = 1;
UPDATE public.prayer_requests SET body = 'Prayer updated' WHERE id = 1;
UPDATE public.business_directory SET name = 'Business updated' WHERE id = 1;


-- Execute the real forward-only volunteer archive migration against a
-- pre-archive Staging-shaped schema (no archive columns, trigger or cron job).
DO $roles$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='anon') THEN CREATE ROLE anon; END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated; END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role; END IF;
END;
$roles$;

CREATE SCHEMA auth;
CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql
STABLE
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::uuid;
$function$;

CREATE OR REPLACE FUNCTION auth.jwt()
RETURNS jsonb
LANGUAGE sql
STABLE
AS $function$
    SELECT COALESCE(
        NULLIF(pg_catalog.current_setting('request.jwt.claims', true), '')::jsonb,
        '{}'::jsonb
    );
$function$;

GRANT USAGE ON SCHEMA auth TO anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION auth.uid(), auth.jwt()
    TO anon, authenticated, service_role;

CREATE TABLE public.profiles (
    id uuid PRIMARY KEY,
    status text NOT NULL,
    is_blocked boolean NOT NULL
);

CREATE OR REPLACE FUNCTION public.is_approved_public_church(p_church_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
AS $function$
    SELECT p_church_id IS NOT NULL;
$function$;

CREATE OR REPLACE FUNCTION public.can_manage_church_content(p_church_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
AS $function$
    SELECT false;
$function$;

CREATE TABLE public.volunteer_roster (
    id uuid PRIMARY KEY,
    title text NOT NULL,
    event_date date,
    description text,
    assigned_user_id uuid,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    event_id uuid,
    church_id uuid,
    max_capacity integer,
    is_active boolean NOT NULL DEFAULT true
);

CREATE TABLE public.volunteer_signups (
    id uuid PRIMARY KEY,
    slot_id uuid NOT NULL,
    user_id uuid NOT NULL,
    user_email text
);

ALTER TABLE public.volunteer_roster ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.volunteer_signups ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON public.volunteer_roster TO anon, authenticated;
GRANT INSERT ON public.volunteer_signups TO authenticated;
GRANT SELECT ON public.profiles TO authenticated;

CREATE VIEW public.church_volunteer_roster AS
SELECT id,title,description,event_date,church_id,max_capacity,is_active
FROM public.volunteer_roster;

CREATE OR REPLACE FUNCTION public.get_volunteer_slot_summaries(uuid[])
RETURNS TABLE(slot_id uuid,signup_count bigint,is_signed_up_by_me boolean)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT NULL::uuid,0::bigint,false WHERE false;
$function$;

INSERT INTO public.profiles(id,status,is_blocked)
VALUES ('00000000-0000-0000-0000-000000000099','active',false);

INSERT INTO public.volunteer_roster(id,title,event_date,church_id)
VALUES
(
    '00000000-0000-0000-0000-000000000001',
    'Already-past slot',
    (pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala')::date - 1,
    '00000000-0000-0000-0000-00000000c001'
),
(
    '00000000-0000-0000-0000-000000000002',
    'Future slot moved into the past',
    (pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala')::date + 1,
    '00000000-0000-0000-0000-00000000c001'
),
(
    '00000000-0000-0000-0000-000000000003',
    'Future slot archived by manager',
    (pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala')::date + 2,
    '00000000-0000-0000-0000-00000000c001'
),
(
    '00000000-0000-0000-0000-000000000004',
    'Future slot available for signup',
    (pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala')::date + 3,
    '00000000-0000-0000-0000-00000000c001'
);

CREATE SCHEMA cron;
CREATE TABLE cron.job (
    jobid bigserial PRIMARY KEY,
    jobname text NOT NULL,
    schedule text NOT NULL,
    command text NOT NULL,
    active boolean NOT NULL DEFAULT true
);

CREATE OR REPLACE FUNCTION cron.schedule(text,text,text)
RETURNS bigint
LANGUAGE plpgsql
AS $function$
DECLARE v_id bigint;
BEGIN
    INSERT INTO cron.job(jobname,schedule,command)
    VALUES ($1,$2,$3)
    RETURNING jobid INTO v_id;
    RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION cron.unschedule(bigint)
RETURNS boolean
LANGUAGE plpgsql
AS $function$
BEGIN
    DELETE FROM cron.job WHERE jobid=$1;
    RETURN FOUND;
END;
$function$;

-- The first run adds the columns, archives expired rows, installs enforcement,
-- and schedules the daily Kampala-midnight archive job.
\ir ../supabase/migrations/20270102030000_staging_volunteer_archive_reconciliation.sql

-- The second run must preserve the same policy/trigger set and one cron job.
\ir ../supabase/migrations/20270102030000_staging_volunteer_archive_reconciliation.sql

DO $assert_volunteer_archive$
DECLARE
    v_today date := (pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala')::date;
    v_policy_count integer;
    v_trigger_count integer;
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM public.volunteer_roster
         WHERE id='00000000-0000-0000-0000-000000000001'
           AND is_active IS FALSE AND is_archived IS TRUE AND archived_at IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'The historical past volunteer slot was not backfilled as archived.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.volunteer_roster
         WHERE id='00000000-0000-0000-0000-000000000004'
           AND is_active IS TRUE AND is_archived IS FALSE AND archived_at IS NULL
    ) THEN
        RAISE EXCEPTION 'The future volunteer slot was incorrectly archived.';
    END IF;

    UPDATE public.volunteer_roster
       SET event_date=v_today - 1
     WHERE id='00000000-0000-0000-0000-000000000002';
    IF NOT EXISTS (
        SELECT 1 FROM public.volunteer_roster
         WHERE id='00000000-0000-0000-0000-000000000002'
           AND is_active IS FALSE AND is_archived IS TRUE AND archived_at IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'A slot moved into the past was not archived by the row trigger.';
    END IF;

    UPDATE public.volunteer_roster
       SET is_archived=true
     WHERE id='00000000-0000-0000-0000-000000000003';
    IF NOT EXISTS (
        SELECT 1 FROM public.volunteer_roster
         WHERE id='00000000-0000-0000-0000-000000000003'
           AND is_active IS FALSE AND is_archived IS TRUE AND archived_at IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'A manually archived future slot remained active.';
    END IF;

    UPDATE public.volunteer_roster
       SET is_active=true,is_archived=false,archived_at=NULL
     WHERE id='00000000-0000-0000-0000-000000000002';
    IF NOT EXISTS (
        SELECT 1 FROM public.volunteer_roster
         WHERE id='00000000-0000-0000-0000-000000000002'
           AND is_active IS FALSE AND is_archived IS TRUE
    ) THEN
        RAISE EXCEPTION 'A past volunteer slot was reopened by an update.';
    END IF;

    IF public.archive_past_church_volunteer_slots() <> 0 THEN
        RAISE EXCEPTION 'Volunteer archive scheduler was not idempotent.';
    END IF;

    SELECT count(*)::integer INTO v_policy_count
      FROM pg_catalog.pg_policies
     WHERE schemaname='public'
       AND ((tablename='volunteer_roster' AND policyname IN (
                'volunteer_roster_anon_active_select',
                'volunteer_roster_authenticated_select'))
         OR (tablename='volunteer_signups' AND policyname='volunteer_signups_own_insert'));
    IF v_policy_count <> 3 THEN
        RAISE EXCEPTION 'Expected three archive-aware volunteer policies, found %.',v_policy_count;
    END IF;

    SELECT count(*)::integer INTO v_trigger_count
      FROM pg_catalog.pg_trigger
     WHERE tgrelid='public.volunteer_roster'::regclass
       AND tgname='trg_archive_past_volunteer_slot_before_write'
       AND NOT tgisinternal;
    IF v_trigger_count <> 1 THEN
        RAISE EXCEPTION 'Expected exactly one volunteer archive trigger, found %.',v_trigger_count;
    END IF;

    IF (SELECT count(*) FROM cron.job WHERE jobname='bm-archive-past-volunteer-slots') <> 1
       OR NOT EXISTS (
           SELECT 1 FROM cron.job
            WHERE jobname='bm-archive-past-volunteer-slots'
              AND schedule='0 21 * * *' AND active IS TRUE
              AND command='SELECT public.archive_past_church_volunteer_slots();'
       ) THEN
        RAISE EXCEPTION 'Volunteer archive cron job was not scheduled exactly once at Kampala midnight.';
    END IF;
END;
$assert_volunteer_archive$;

-- Anonymous users can see only the still-active future slot.
SET ROLE anon;
DO $assert_anon_roster$
DECLARE v_visible integer;
BEGIN
    SELECT count(*)::integer INTO v_visible FROM public.volunteer_roster;
    IF v_visible <> 1 THEN
        RAISE EXCEPTION 'Anonymous volunteer board must hide archived/past slots; visible=%',v_visible;
    END IF;
END;
$assert_anon_roster$;
RESET ROLE;

-- Authenticated members cannot sign up for an archived slot but can still
-- sign up for an active future slot in an approved church.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000099',false);
SELECT pg_catalog.set_config('request.jwt.claims','{"email":"member@example.test"}',false);
DO $assert_signup_policy$
BEGIN
    BEGIN
        INSERT INTO public.volunteer_signups(id,slot_id,user_id,user_email)
        VALUES (
            '00000000-0000-0000-0000-000000000101',
            '00000000-0000-0000-0000-000000000001',
            '00000000-0000-0000-0000-000000000099',
            'member@example.test'
        );
        RAISE EXCEPTION 'An authenticated member was able to sign up for an archived slot.';
    EXCEPTION WHEN insufficient_privilege THEN
        NULL;
    END;

    INSERT INTO public.volunteer_signups(id,slot_id,user_id,user_email)
    VALUES (
        '00000000-0000-0000-0000-000000000104',
        '00000000-0000-0000-0000-000000000004',
        '00000000-0000-0000-0000-000000000099',
        'member@example.test'
    );
END;
$assert_signup_policy$;
RESET ROLE;

DO $assert_volunteer_summary$
DECLARE v_count integer;
BEGIN
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000000099',true);
    SELECT count(*)::integer
      INTO v_count
      FROM public.get_volunteer_slot_summaries(ARRAY[
          '00000000-0000-0000-0000-000000000001'::uuid,
          '00000000-0000-0000-0000-000000000004'::uuid
      ]);
    IF v_count <> 1 THEN
        RAISE EXCEPTION 'Volunteer slot summaries must exclude archived slots.';
    END IF;
END;
$assert_volunteer_summary$;

DO $assert_business_directory_status$
BEGIN
    IF (SELECT is_nullable FROM information_schema.columns
         WHERE table_schema='public'
           AND table_name='business_directory'
           AND column_name='status') <> 'NO' THEN
        RAISE EXCEPTION 'business_directory.status must be NOT NULL after reconciliation.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.business_directory
         WHERE id=1 AND status='approved'
    ) THEN
        RAISE EXCEPTION 'A NULL status on an already-approved listing was not backfilled as approved.';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM public.business_directory
         WHERE id=2 AND status='pending'
    ) THEN
        RAISE EXCEPTION 'An existing non-null pending status was not preserved.';
    END IF;
END;
$assert_business_directory_status$;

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
