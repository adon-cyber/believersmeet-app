\set ON_ERROR_STOP on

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
    SELECT NULLIF(current_setting('request.jwt.claim.sub', true), '')::uuid;
$function$;
GRANT USAGE ON SCHEMA auth TO authenticated;
GRANT EXECUTE ON FUNCTION auth.uid() TO authenticated;

CREATE TABLE public.profiles (
    id uuid PRIMARY KEY,
    status text NOT NULL,
    is_blocked boolean NOT NULL DEFAULT false
);

CREATE TABLE public.event_manager_fixture (
    profile_id uuid NOT NULL,
    event_id uuid NOT NULL,
    PRIMARY KEY(profile_id,event_id)
);

CREATE OR REPLACE FUNCTION public.is_current_user_active()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
          FROM public.profiles AS p
         WHERE p.id = (SELECT auth.uid())
           AND p.status = 'active'
           AND COALESCE(p.is_blocked,false) IS FALSE
    );
$function$;

CREATE OR REPLACE FUNCTION public.can_manage_event(p_event_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
          FROM public.event_manager_fixture AS manager
         WHERE manager.profile_id = (SELECT auth.uid())
           AND manager.event_id = p_event_id
    );
$function$;

CREATE TABLE public.event_registrations (
    id uuid PRIMARY KEY,
    event_id uuid NOT NULL,
    profile_id uuid NOT NULL,
    event_ticket_order_id uuid,
    attendee_name text NOT NULL,
    attendee_email text NOT NULL,
    photo_url text
);
ALTER TABLE public.event_registrations ENABLE ROW LEVEL SECURITY;

CREATE POLICY event_registrations_read_own_or_managed
ON public.event_registrations
FOR SELECT
TO authenticated
USING (
    (profile_id = (SELECT auth.uid()) AND public.is_current_user_active())
    OR public.can_manage_event(event_id)
);

INSERT INTO public.profiles(id,status,is_blocked) VALUES
('10000000-0000-0000-0000-000000000001','active',false),
('10000000-0000-0000-0000-000000000002','active',false),
('10000000-0000-0000-0000-000000000003','suspended',false);

INSERT INTO public.event_manager_fixture(profile_id,event_id)
VALUES ('10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000002');

INSERT INTO public.event_registrations(
    id,event_id,profile_id,event_ticket_order_id,attendee_name,attendee_email,photo_url
) VALUES
('30000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000001','Member A','a@example.test',NULL),
('30000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000002','40000000-0000-0000-0000-000000000002','Member B','b@example.test',NULL),
('30000000-0000-0000-0000-000000000003','20000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000002','40000000-0000-0000-0000-000000000003','Member B','b@example.test',NULL),
('30000000-0000-0000-0000-000000000004','20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000003','40000000-0000-0000-0000-000000000004','Inactive Member','inactive@example.test',NULL);

\ir ../supabase/migrations/20261226090830_event_ticket_registration_select_access.sql

DO $privileges$
BEGIN
    IF NOT has_table_privilege('authenticated','public.event_registrations','SELECT') THEN
        RAISE EXCEPTION 'authenticated is missing the registration SELECT grant';
    END IF;
    IF has_table_privilege('anon','public.event_registrations','SELECT') THEN
        RAISE EXCEPTION 'anon unexpectedly has registration SELECT';
    END IF;
    IF has_table_privilege('authenticated','public.event_registrations','INSERT')
       OR has_table_privilege('authenticated','public.event_registrations','UPDATE')
       OR has_table_privilege('authenticated','public.event_registrations','DELETE') THEN
        RAISE EXCEPTION 'registration SELECT migration granted a write privilege';
    END IF;
END
$privileges$;

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',false);
DO $member_a$
DECLARE v_count integer;
BEGIN
    SELECT count(*) INTO v_count FROM public.event_registrations;
    IF v_count <> 2 THEN
        RAISE EXCEPTION 'Member A should see own registration and the event they manage; found %',v_count;
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.event_registrations
        WHERE event_ticket_order_id='40000000-0000-0000-0000-000000000001'
    ) THEN
        RAISE EXCEPTION 'Member A cannot read the issued registration linked to their own paid ticket';
    END IF;
END
$member_a$;
RESET ROLE;

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000002',false);
DO $member_b$
DECLARE v_count integer;
BEGIN
    SELECT count(*) INTO v_count FROM public.event_registrations;
    IF v_count <> 2 THEN
        RAISE EXCEPTION 'Member B should see their two own registrations and no other member registrations; found %',v_count;
    END IF;
    IF EXISTS (
        SELECT 1 FROM public.event_registrations
        WHERE event_ticket_order_id='40000000-0000-0000-0000-000000000001'
    ) THEN
        RAISE EXCEPTION 'Member B read another member''s paid ticket registration';
    END IF;
END
$member_b$;
RESET ROLE;

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000003',false);
DO $inactive_member$
DECLARE v_count integer;
BEGIN
    SELECT count(*) INTO v_count FROM public.event_registrations;
    IF v_count <> 0 THEN
        RAISE EXCEPTION 'Inactive member should not see a registration; found %',v_count;
    END IF;
END
$inactive_member$;
RESET ROLE;

SELECT 'EVENT TICKET MEMBER REGISTRATION VISIBILITY POSTGRESQL 17 CONTRACT PASSED' AS result;
