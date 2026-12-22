-- Disposable PostgreSQL 17 fixture for role/access and ministry operations tests.
CREATE EXTENSION IF NOT EXISTS pgcrypto;

DO $roles$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN BYPASSRLS; END IF;
END;
$roles$;

CREATE SCHEMA auth;
CREATE SCHEMA private;
CREATE SCHEMA storage;

CREATE TABLE auth.users (
    id uuid PRIMARY KEY,
    email text,
    email_confirmed_at timestamptz
);

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql
STABLE
SET search_path TO ''
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::uuid;
$function$;

GRANT USAGE ON SCHEMA auth TO authenticated;
GRANT EXECUTE ON FUNCTION auth.uid() TO authenticated;

CREATE OR REPLACE FUNCTION auth.jwt()
RETURNS jsonb
LANGUAGE sql
STABLE
SET search_path TO ''
AS $function$
    SELECT pg_catalog.jsonb_build_object('email', 'test@example.org');
$function$;

CREATE TABLE public.churches (
    id uuid PRIMARY KEY,
    name text NOT NULL,
    status text NOT NULL
);

CREATE TABLE public.profiles (
    id uuid PRIMARY KEY REFERENCES auth.users(id),
    church_id uuid REFERENCES public.churches(id),
    role text NOT NULL,
    status text NOT NULL DEFAULT 'active',
    is_blocked boolean NOT NULL DEFAULT false,
    is_verified boolean NOT NULL DEFAULT false,
    full_name text,
    display_name text,
    avatar_url text
);

CREATE TABLE public.groups (
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL REFERENCES public.churches(id),
    name text NOT NULL,
    created_by uuid,
    leader_user_id uuid,
    group_admin_user_id uuid
);

CREATE TABLE public.group_members (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    group_id uuid NOT NULL REFERENCES public.groups(id),
    user_id uuid NOT NULL REFERENCES public.profiles(id),
    status text NOT NULL DEFAULT 'pending'
);

CREATE TABLE public.messages (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    sender_id uuid,
    receiver_id uuid,
    recipient_id uuid,
    group_id uuid REFERENCES public.groups(id),
    content text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    is_read boolean NOT NULL DEFAULT false,
    department text,
    reply_to_message_id uuid
);
ALTER TABLE public.messages ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT ON public.messages TO authenticated;

CREATE TABLE public.notifications (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL,
    title text NOT NULL,
    message text NOT NULL,
    type text NOT NULL,
    is_read boolean NOT NULL DEFAULT false,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

CREATE TABLE private.chat_identities (
    user_id uuid PRIMARY KEY,
    display_name text,
    avatar_path text
);

CREATE TABLE storage.objects (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    bucket_id text NOT NULL,
    name text NOT NULL,
    owner_id uuid
);
ALTER TABLE storage.objects ENABLE ROW LEVEL SECURITY;
GRANT USAGE ON SCHEMA storage TO authenticated;
GRANT SELECT, INSERT ON storage.objects TO authenticated;

CREATE OR REPLACE FUNCTION storage.foldername(p_name text)
RETURNS text[]
LANGUAGE sql
IMMUTABLE
SET search_path TO ''
AS $function$
    SELECT CASE
        WHEN pg_catalog.array_length(pg_catalog.string_to_array(p_name, '/'), 1) > 1
        THEN (pg_catalog.string_to_array(p_name, '/'))[
            1:pg_catalog.array_length(pg_catalog.string_to_array(p_name, '/'), 1) - 1
        ]
        ELSE ARRAY[]::text[]
    END;
$function$;

CREATE OR REPLACE FUNCTION private.church_has_subscription_entitlement(
    p_church_id uuid,
    p_at timestamptz
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1 FROM public.churches AS church
        WHERE church.id = p_church_id AND church.status = 'approved'
    );
$function$;

CREATE OR REPLACE FUNCTION public.can_manage_church_content(p_church_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT auth.uid() IS NOT NULL
       AND EXISTS (
            SELECT 1 FROM public.profiles AS profile
            WHERE profile.id = auth.uid()
              AND profile.church_id = p_church_id
              AND profile.role IN ('church_admin', 'admin')
              AND profile.status = 'active'
              AND COALESCE(profile.is_blocked, false) IS FALSE
       );
$function$;

CREATE OR REPLACE FUNCTION public.is_platform_admin(p_profile_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT false;
$function$;

CREATE OR REPLACE FUNCTION public.is_approved_public_church(p_church_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1 FROM public.churches AS church
        WHERE church.id = p_church_id AND church.status = 'approved'
    );
$function$;

CREATE OR REPLACE FUNCTION private.can_access_chat_voice_direct_message(
    p_sender_id uuid,
    p_receiver_id uuid,
    p_department text
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT false;
$function$;

CREATE OR REPLACE FUNCTION private.can_manage_church_visitors(p_church_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT public.can_manage_church_content(p_church_id);
$function$;

CREATE TABLE private.church_visitors (
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL REFERENCES public.churches(id),
    display_name text NOT NULL,
    consent_withdrawn_at timestamptz,
    retention_anonymized_at timestamptz
);

CREATE TABLE private.church_visitor_assignments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id),
    visitor_id uuid NOT NULL REFERENCES private.church_visitors(id),
    assigned_profile_id uuid NOT NULL REFERENCES public.profiles(id),
    assigned_by uuid NOT NULL REFERENCES public.profiles(id),
    due_at timestamptz,
    status text NOT NULL DEFAULT 'active',
    assigned_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    revoked_at timestamptz,
    revoked_by uuid,
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

CREATE TABLE private.church_visitor_followup_log (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL,
    visitor_id uuid NOT NULL,
    assignment_id uuid,
    actor_profile_id uuid NOT NULL,
    action_type text NOT NULL,
    operational_note text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

CREATE TABLE private.church_visitor_audit_log (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL,
    visitor_id uuid NOT NULL,
    actor_user_id uuid NOT NULL,
    action text NOT NULL,
    metadata jsonb NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

CREATE TABLE public.volunteer_roster (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    title text NOT NULL,
    description text,
    event_date date,
    church_id uuid NOT NULL REFERENCES public.churches(id),
    max_capacity integer DEFAULT 5,
    is_active boolean NOT NULL DEFAULT true,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

CREATE TABLE public.volunteer_signups (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    slot_id uuid NOT NULL REFERENCES public.volunteer_roster(id),
    user_id uuid NOT NULL REFERENCES public.profiles(id),
    full_name text,
    email text,
    phone text,
    user_email text,
    slot_title text,
    slot_name text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);
ALTER TABLE public.volunteer_roster ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.volunteer_signups ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON public.profiles TO authenticated;
GRANT SELECT ON public.churches, public.groups, public.group_members TO authenticated;
GRANT SELECT ON public.volunteer_roster TO anon, authenticated;
GRANT INSERT, SELECT ON public.volunteer_signups TO authenticated;

CREATE VIEW public.church_volunteer_roster AS
SELECT id,title,description,event_date,church_id,max_capacity,is_active
FROM public.volunteer_roster;

INSERT INTO public.churches (id,name,status) VALUES
('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','First Church','approved'),
('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','Second Church','approved');

INSERT INTO auth.users (id,email,email_confirmed_at) VALUES
('10000000-0000-4000-8000-000000000001','admin@example.org',pg_catalog.now()),
('20000000-0000-4000-8000-000000000001','pastor@example.org',pg_catalog.now()),
('30000000-0000-4000-8000-000000000001','deacon@example.org',pg_catalog.now()),
('40000000-0000-4000-8000-000000000001','usher@example.org',pg_catalog.now()),
('50000000-0000-4000-8000-000000000001','member@example.org',pg_catalog.now()),
('60000000-0000-4000-8000-000000000001','unverified@example.org',pg_catalog.now()),
('70000000-0000-4000-8000-000000000001','other-deacon@example.org',pg_catalog.now());

INSERT INTO public.profiles (id,church_id,role,status,is_blocked,is_verified,full_name,display_name) VALUES
('10000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','church_admin','active',false,true,'Church Admin','Church Admin'),
('20000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','pastor','active',false,false,'Pastor Person','Pastor'),
('30000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','deacon','active',false,false,'Deacon Person','Deacon'),
('40000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','usher','active',false,false,'Usher Person','Usher'),
('50000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','member','active',false,true,'Verified Member','Verified Member'),
('60000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','member','active',false,false,'Unverified Member','Unverified Member'),
('70000000-0000-4000-8000-000000000001','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','deacon','active',false,false,'Other Church Deacon','Other Church Deacon');

INSERT INTO public.groups (
    id,church_id,name,created_by,leader_user_id,group_admin_user_id
) VALUES (
    'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'First Church Group',
    '10000000-0000-4000-8000-000000000001',
    '20000000-0000-4000-8000-000000000001',
    NULL
), (
    'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
    'Second Church Group',
    '70000000-0000-4000-8000-000000000001',
    '70000000-0000-4000-8000-000000000001',
    NULL
);

INSERT INTO public.group_members (group_id,user_id,status)
VALUES (
    'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
    '50000000-0000-4000-8000-000000000001',
    'approved'
);

INSERT INTO private.church_visitors (
    id,church_id,display_name
) VALUES (
    'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    'Consented Visitor'
);

INSERT INTO public.volunteer_roster (
    id,title,event_date,church_id,max_capacity,is_active
) VALUES
(
    'f1111111-1111-4111-8111-111111111111',
    'Future Volunteer Slot',
    ((pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala')::date + 7),
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    5,
    true
),
(
    'f2222222-2222-4222-8222-222222222222',
    'Past Volunteer Slot',
    ((pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala')::date - 1),
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    5,
    true
);
