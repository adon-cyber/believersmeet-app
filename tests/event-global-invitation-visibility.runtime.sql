\set ON_ERROR_STOP on
CREATE EXTENSION IF NOT EXISTS pgcrypto;


DO $roles$
BEGIN
    CREATE ROLE anon NOLOGIN;
EXCEPTION WHEN duplicate_object THEN NULL;
END
$roles$;
DO $roles$
BEGIN
    CREATE ROLE authenticated NOLOGIN;
EXCEPTION WHEN duplicate_object THEN NULL;
END
$roles$;
DO $roles$
BEGIN
    CREATE ROLE service_role NOLOGIN;
EXCEPTION WHEN duplicate_object THEN NULL;
END
$roles$;

CREATE SCHEMA IF NOT EXISTS auth;
CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql
STABLE
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::uuid;
$function$;

CREATE TABLE public.churches (
    id uuid PRIMARY KEY,
    name text NOT NULL,
    status text NOT NULL
);
-- Match Staging: only approved churches appear in the public directory view.
CREATE VIEW public.church_directory AS
SELECT id
FROM public.churches
WHERE status = 'approved';
CREATE TABLE public.profiles (
    id uuid PRIMARY KEY,
    church_id uuid,
    role text NOT NULL,
    status text NOT NULL,
    is_blocked boolean NOT NULL DEFAULT false,
    is_approved boolean NOT NULL DEFAULT false
);
CREATE TABLE public.events (
    id uuid PRIMARY KEY,
    title text NOT NULL,
    church_id uuid,
    host_church_id uuid,
    invited_church_ids uuid[] NOT NULL DEFAULT ARRAY[]::uuid[],
    description text,
    event_date timestamp with time zone NOT NULL DEFAULT (pg_catalog.statement_timestamp() + INTERVAL '1 day'),
    location text,
    bible_link text,
    category text,
    image_url text,
    coupon_color text
);
ALTER TABLE public.events ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON public.events TO anon;
-- Recreate the broad legacy policy so the migration test proves it is replaced.
CREATE POLICY events_anon_read_general
    ON public.events
    FOR SELECT
    TO anon
    USING (church_id IS NULL AND host_church_id IS NULL);

CREATE TABLE public.event_invitations (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    event_id uuid,
    member_id uuid,
    status text DEFAULT 'invited'
);

CREATE OR REPLACE FUNCTION public.is_super_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT auth.uid() = '30000000-0000-4000-8000-000000000001'::uuid;
$function$;


INSERT INTO public.churches (id,name,status) VALUES
('40000000-0000-4000-8000-000000000001','Church Alpha','approved'),
('40000000-0000-4000-8000-000000000002','Church Beta','approved'),
('40000000-0000-4000-8000-000000000003','Church Pending','pending');
INSERT INTO public.profiles (id,church_id,role,status,is_blocked,is_approved) VALUES
('10000000-0000-4000-8000-000000000001','40000000-0000-4000-8000-000000000001','member','active',false,true),
('10000000-0000-4000-8000-000000000002','40000000-0000-4000-8000-000000000002','member','active',false,true),
('10000000-0000-4000-8000-000000000003','40000000-0000-4000-8000-000000000001','member','active',false,false),
('10000000-0000-4000-8000-000000000004','40000000-0000-4000-8000-000000000001','member','inactive',false,false),
('30000000-0000-4000-8000-000000000001',NULL,'super_admin','active',false,true);
INSERT INTO public.events (id,title,church_id,host_church_id,invited_church_ids) VALUES
('20000000-0000-4000-8000-000000000001','Public global event',NULL,NULL,ARRAY[]::uuid[]),
('20000000-0000-4000-8000-000000000002','Church-invited global event',NULL,NULL,ARRAY['40000000-0000-4000-8000-000000000002']::uuid[]),
('20000000-0000-4000-8000-000000000003','Individually invited global event',NULL,NULL,ARRAY[]::uuid[]),
('20000000-0000-4000-8000-000000000004','Church-owned event', '40000000-0000-4000-8000-000000000001',NULL,ARRAY[]::uuid[]),
('20000000-0000-4000-8000-000000000005','Declined-invitation global event',NULL,NULL,ARRAY[]::uuid[]),
('20000000-0000-4000-8000-000000000006','Declined-invitation church event','40000000-0000-4000-8000-000000000001',NULL,ARRAY[]::uuid[]),
('20000000-0000-4000-8000-000000000007','Accepted-invitation church event','40000000-0000-4000-8000-000000000001',NULL,ARRAY[]::uuid[]),
('20000000-0000-4000-8000-000000000008','Invited church event','40000000-0000-4000-8000-000000000001',NULL,ARRAY[]::uuid[]),
('20000000-0000-4000-8000-000000000009','Pending church event','40000000-0000-4000-8000-000000000003',NULL,ARRAY[]::uuid[]);
INSERT INTO public.event_invitations (event_id,member_id,status) VALUES
('20000000-0000-4000-8000-000000000003','10000000-0000-4000-8000-000000000003','invited'),
('20000000-0000-4000-8000-000000000003','10000000-0000-4000-8000-000000000004','invited'),
('20000000-0000-4000-8000-000000000005','10000000-0000-4000-8000-000000000004','declined'),
('20000000-0000-4000-8000-000000000006','10000000-0000-4000-8000-000000000004','declined'),
('20000000-0000-4000-8000-000000000007','10000000-0000-4000-8000-000000000003','accepted'),
('20000000-0000-4000-8000-000000000008','10000000-0000-4000-8000-000000000003','invited');

\ir ../supabase/migrations/20261228120000_restrict_public_visibility_of_invited_global_events.sql

-- Mirror the public RPC that exposes events through the same visibility helper.
CREATE OR REPLACE FUNCTION public.get_visible_events()
RETURNS TABLE(event_id uuid, title text)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT e.id, e.title
      FROM public.events AS e
     WHERE public.can_view_event(e.id)
     ORDER BY e.id;
$function$;
GRANT EXECUTE ON FUNCTION public.get_visible_events() TO anon, authenticated;
 
-- Exercise the direct table RLS policy as the actual anon database role.
BEGIN;
SET LOCAL ROLE anon;
DO $anon_policy_test$
DECLARE
    v_count integer;
BEGIN
    SELECT count(*)::integer INTO v_count FROM public.events;
    IF v_count <> 1 THEN
        RAISE EXCEPTION 'Direct anonymous events SELECT must return only the genuinely public untargeted event; found %.',v_count;
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.events
        WHERE id <> '20000000-0000-4000-8000-000000000001'::uuid
    ) THEN
        RAISE EXCEPTION 'Direct anonymous events SELECT exposed a targeted or church-owned event.';
    END IF;
END;
$anon_policy_test$;
COMMIT;



DO $test$
DECLARE
    v_count integer;
BEGIN
    -- A genuinely public, untargeted global event remains visible anonymously.
    PERFORM pg_catalog.set_config('request.jwt.claim.role','anon',false);
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','',false);

    IF public.can_view_event('20000000-0000-4000-8000-000000000001') IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Untargeted global event should remain public.';
    END IF;
    IF public.can_view_event('20000000-0000-4000-8000-000000000002') IS DISTINCT FROM FALSE THEN
        RAISE EXCEPTION 'Church-targeted global event must not be visible anonymously.';
    END IF;
    IF public.can_view_event('20000000-0000-4000-8000-000000000003') IS DISTINCT FROM FALSE THEN
        RAISE EXCEPTION 'Individually invited global event must not be visible anonymously.';
    END IF;
    IF public.can_view_event('20000000-0000-4000-8000-000000000004') IS DISTINCT FROM FALSE THEN
        RAISE EXCEPTION 'Church-owned event must not become anonymously public.';
    END IF;
    IF public.can_view_event('20000000-0000-4000-8000-000000000005') IS DISTINCT FROM FALSE THEN
        RAISE EXCEPTION 'A global event with a changed/declined individual invitation must remain private.';
    END IF;

    SELECT count(*)::integer INTO v_count FROM public.get_visible_events();
    IF v_count <> 1 THEN
        RAISE EXCEPTION 'Anonymous public event list should contain only the untargeted event; found %.',v_count;
    END IF;

    -- The public church card RPC must not call invitation history "Open to All"
    -- again after the invitation is accepted or declined.
    SELECT count(*)::integer INTO v_count
      FROM public.get_public_church_events(
          '40000000-0000-4000-8000-000000000001'::uuid, 12
      );
    IF v_count <> 1 THEN
        RAISE EXCEPTION 'Public church cards must exclude invited/accepted/declined event history; found %.',v_count;
    END IF;
    IF NOT EXISTS (
        SELECT 1
          FROM public.get_public_church_events(
              '40000000-0000-4000-8000-000000000001'::uuid, 12
          ) public_event
         WHERE public_event.id = '20000000-0000-4000-8000-000000000004'::uuid
    ) THEN
        RAISE EXCEPTION 'Untargeted approved-church event should remain visible.';
    END IF;

    SELECT count(*)::integer INTO v_count
      FROM public.get_public_church_events(
          '40000000-0000-4000-8000-000000000003'::uuid, 12
      );
    IF v_count <> 0 THEN
        RAISE EXCEPTION 'A pending church must not receive a public church event feed; found %.',v_count;
    END IF;

    -- The exact invited member can still view the individual invitation.
    PERFORM pg_catalog.set_config('request.jwt.claim.role','authenticated',false);
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000003',false);
    IF public.can_view_event('20000000-0000-4000-8000-000000000003') IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Active individually invited member lost access to their event.';
    END IF;
    IF public.can_view_event('20000000-0000-4000-8000-000000000002') IS DISTINCT FROM FALSE THEN
        RAISE EXCEPTION 'Member from another church must not see a church-targeted global event.';
    END IF;

    -- A member from the invited church retains the church-wide invitation path.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000002',false);
    IF public.can_view_event('20000000-0000-4000-8000-000000000002') IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Active member of the invited church lost access.';
    END IF;
    IF public.can_view_event('20000000-0000-4000-8000-000000000003') IS DISTINCT FROM FALSE THEN
        RAISE EXCEPTION 'Uninvited member must not see an individually invited global event.';
    END IF;

    -- Ordinary members of the owning church retain the existing church-owned path.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000001',false);
    IF public.can_view_event('20000000-0000-4000-8000-000000000004') IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Active member of the event-owning church lost access.';
    END IF;

    -- An invitation does not grant access to an inactive or blocked account.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-4000-8000-000000000004',false);
    IF public.can_view_event('20000000-0000-4000-8000-000000000003') IS DISTINCT FROM FALSE THEN
        RAISE EXCEPTION 'Inactive individually invited account must not see the event.';
    END IF;

    -- Platform administrators retain their allowlisted global visibility.
    PERFORM pg_catalog.set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',false);
    IF public.can_view_event('20000000-0000-4000-8000-000000000002') IS DISTINCT FROM TRUE
       OR public.can_view_event('20000000-0000-4000-8000-000000000003') IS DISTINCT FROM TRUE THEN
        RAISE EXCEPTION 'Super Admin global visibility must remain unchanged.';
    END IF;

    IF NOT has_function_privilege('anon','public.can_view_event(uuid)','EXECUTE')
       OR NOT has_function_privilege('authenticated','public.can_view_event(uuid)','EXECUTE')
       OR has_function_privilege('service_role','public.can_view_event(uuid)','EXECUTE') THEN
        RAISE EXCEPTION 'can_view_event execution grants changed unexpectedly.';
    END IF;
END;
$test$;

SELECT 'GLOBAL EVENT INVITATION VISIBILITY POSTGRESQL CONTRACT PASSED' AS result;
