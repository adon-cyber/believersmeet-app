-- Disposable PostgreSQL 17 fixture for the BelieversMeet platform UX workflow migration.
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

CREATE TABLE auth.users (
    id uuid PRIMARY KEY,
    email text
);

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql STABLE
SET search_path TO ''
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::uuid;
$function$;

CREATE OR REPLACE FUNCTION auth.jwt()
RETURNS jsonb
LANGUAGE sql STABLE
SET search_path TO ''
AS $function$
    SELECT COALESCE(
        NULLIF(pg_catalog.current_setting('request.jwt.claims', true), '')::jsonb,
        '{}'::jsonb
    );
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
    is_verified boolean,
    full_name text,
    display_name text,
    avatar_url text
);

CREATE TABLE private.chat_identities (
    user_id uuid PRIMARY KEY REFERENCES public.profiles(id),
    display_name text,
    avatar_path text
);

CREATE TABLE public.groups (
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL REFERENCES public.churches(id),
    name text NOT NULL,
    created_by uuid REFERENCES public.profiles(id),
    leader_user_id uuid REFERENCES public.profiles(id),
    group_admin_user_id uuid REFERENCES public.profiles(id)
);

CREATE TABLE public.group_members (
    group_id uuid NOT NULL REFERENCES public.groups(id),
    user_id uuid NOT NULL REFERENCES public.profiles(id),
    status text NOT NULL,
    PRIMARY KEY(group_id,user_id)
);

CREATE TABLE public.connections (
    requester_id uuid NOT NULL,
    recipient_id uuid NOT NULL,
    status text NOT NULL
);

CREATE TABLE public.blocks (
    blocker_id uuid NOT NULL,
    blocked_id uuid NOT NULL
);

CREATE TABLE public.messages (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    group_id uuid REFERENCES public.groups(id),
    sender_id uuid NOT NULL REFERENCES public.profiles(id),
    receiver_id uuid REFERENCES public.profiles(id),
    recipient_id uuid REFERENCES public.profiles(id),
    reply_to_message_id uuid REFERENCES public.messages(id),
    content text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    department text DEFAULT 'general',
    is_read boolean NOT NULL DEFAULT false
);
ALTER TABLE public.messages ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT, UPDATE ON public.messages TO authenticated;

CREATE TABLE public.volunteer_roster (
    id uuid PRIMARY KEY,
    title text NOT NULL,
    event_date date,
    description text,
    assigned_user_id uuid,
    created_at timestamptz DEFAULT pg_catalog.now(),
    event_id uuid,
    church_id uuid,
    max_capacity integer,
    is_active boolean
);

CREATE TABLE public.volunteer_signups (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    slot_id uuid REFERENCES public.volunteer_roster(id),
    user_id uuid REFERENCES public.profiles(id),
    full_name text,
    email text,
    phone text,
    created_at timestamptz DEFAULT pg_catalog.now(),
    slot_title text,
    slot_name text,
    user_email text
);
ALTER TABLE public.volunteer_signups ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT, DELETE ON public.volunteer_signups TO authenticated;

CREATE TABLE private.church_visitors (
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL REFERENCES public.churches(id),
    consent_withdrawn_at timestamptz,
    retention_anonymized_at timestamptz
);

CREATE TABLE private.church_visitor_assignments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id),
    visitor_id uuid NOT NULL REFERENCES private.church_visitors(id),
    assigned_profile_id uuid NOT NULL REFERENCES public.profiles(id),
    assigned_by uuid NOT NULL REFERENCES auth.users(id),
    status text NOT NULL DEFAULT 'active',
    due_at timestamptz,
    assigned_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    completed_at timestamptz,
    revoked_at timestamptz,
    revoked_by uuid REFERENCES auth.users(id),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    CONSTRAINT church_visitor_assignments_due_chk CHECK (due_at IS NULL OR due_at > assigned_at),
    CONSTRAINT church_visitor_assignments_lifecycle_chk CHECK (
        ((status='active') AND completed_at IS NULL AND revoked_at IS NULL)
        OR ((status IN ('completed','declined')) AND completed_at IS NOT NULL AND revoked_at IS NULL)
        OR (status='revoked' AND revoked_at IS NOT NULL)
    ),
    CONSTRAINT church_visitor_assignments_status_chk CHECK (status IN ('active','completed','declined','revoked')),
    CONSTRAINT church_visitor_assignments_visitor_fk UNIQUE(church_id,visitor_id,id)
);

CREATE TABLE private.church_visitor_followup_log (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id),
    visitor_id uuid REFERENCES private.church_visitors(id),
    assignment_id uuid REFERENCES private.church_visitor_assignments(id),
    actor_profile_id uuid REFERENCES public.profiles(id),
    action_type text NOT NULL CHECK (action_type IN (
      'assigned','reassigned','follow_up_scheduled','contact_attempted','contacted',
      'meeting_scheduled','completed','declined','assignment_revoked','consent_withdrawn','retention_anonymized'
    )),
    contact_method text,
    outcome text,
    next_follow_up_at timestamptz,
    operational_note text CHECK (operational_note IS NULL OR pg_catalog.length(operational_note)<=500),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

CREATE TABLE private.church_visitor_audit_log (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    church_id uuid NOT NULL REFERENCES public.churches(id),
    visitor_id uuid REFERENCES private.church_visitors(id),
    actor_user_id uuid REFERENCES auth.users(id),
    action text NOT NULL CHECK (action IN (
      'intake_submitted','staff_record_created','assignment_created','assignment_reassigned',
      'followup_recorded','visit_recorded','member_linked','consent_withdrawn','retention_anonymized'
    )),
    reason text CHECK (reason IS NULL OR pg_catalog.length(reason)<=250),
    metadata jsonb NOT NULL CHECK (
      pg_catalog.jsonb_typeof(metadata)='object'
      AND NOT (metadata ?| ARRAY['display_name','email','phone','contact_detail','address'])
    ),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

-- Required helper functions available in the live schema.
CREATE OR REPLACE FUNCTION public.is_platform_admin(p_user_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT false;
$function$;

CREATE OR REPLACE FUNCTION private.church_has_subscription_entitlement(
    p_church_id uuid,
    p_at timestamptz
)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1 FROM public.churches AS church
        WHERE church.id=p_church_id AND church.status='approved'
    );
$function$;

CREATE OR REPLACE FUNCTION public.is_approved_public_church(p_church_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1 FROM public.churches AS church
        WHERE church.id=p_church_id AND church.status='approved'
    );
$function$;

CREATE OR REPLACE FUNCTION public.is_approved_group_member(p_group_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
        FROM public.group_members AS member
        JOIN public.profiles AS profile ON profile.id=member.user_id
        JOIN public.groups AS group_row ON group_row.id=member.group_id
        JOIN public.churches AS church ON church.id=group_row.church_id
        WHERE member.group_id=p_group_id
          AND member.user_id=auth.uid()
          AND member.status='approved'
          AND profile.status='active'
          AND COALESCE(profile.is_blocked,false)=false
          AND profile.church_id=group_row.church_id
          AND church.status='approved'
          AND private.church_has_subscription_entitlement(group_row.church_id,pg_catalog.statement_timestamp())
    );
$function$;

CREATE OR REPLACE FUNCTION private.can_manage_church_visitors(p_church_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1 FROM public.profiles AS profile
        JOIN public.churches AS church ON church.id=profile.church_id
        WHERE profile.id=auth.uid()
          AND profile.church_id=p_church_id
          AND profile.role='church_admin'
          AND profile.status='active'
          AND COALESCE(profile.is_blocked,false)=false
          AND church.status='approved'
          AND private.church_has_subscription_entitlement(p_church_id,pg_catalog.statement_timestamp())
    );
$function$;

CREATE OR REPLACE FUNCTION public.can_manage_church_content(p_church_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1 FROM public.profiles AS profile
        JOIN public.churches AS church ON church.id=profile.church_id
        WHERE profile.id=auth.uid()
          AND profile.church_id=p_church_id
          AND profile.role='church_admin'
          AND profile.status='active'
          AND COALESCE(profile.is_blocked,false)=false
          AND church.status='approved'
    );
$function$;

CREATE OR REPLACE FUNCTION private.can_manage_group_membership(p_group_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1 FROM public.groups AS group_row
        WHERE group_row.id=p_group_id
          AND (
            group_row.group_admin_user_id=auth.uid()
            OR public.can_manage_church_content(group_row.church_id)
          )
    );
$function$;

CREATE OR REPLACE FUNCTION public.can_access_direct_message(p_sender_id uuid,p_receiver_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT auth.uid() IN (p_sender_id,p_receiver_id)
       AND p_sender_id IS NOT NULL
       AND p_receiver_id IS NOT NULL
       AND p_sender_id<>p_receiver_id
       AND EXISTS (
          SELECT 1 FROM public.profiles AS sender
          JOIN public.churches AS church ON church.id=sender.church_id
          JOIN public.profiles AS receiver ON receiver.id=p_receiver_id
          WHERE sender.id=p_sender_id
            AND sender.status='active' AND COALESCE(sender.is_blocked,false)=false
            AND receiver.status='active' AND COALESCE(receiver.is_blocked,false)=false
            AND sender.church_id=receiver.church_id
            AND church.status='approved'
       );
$function$;

CREATE OR REPLACE FUNCTION public.get_group_member_roster_v2(p_group_id uuid)
RETURNS TABLE(
    user_id uuid,
    full_name text,
    display_name text,
    avatar_url text,
    chat_avatar_path text,
    role text
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT NULL::uuid,NULL::text,NULL::text,NULL::text,NULL::text,NULL::text
    WHERE false;
$function$;

-- Original broad-ish group policies, replaced by the candidate migration.
CREATE POLICY group_messages_select_members
ON public.messages FOR SELECT TO authenticated
USING (group_id IS NOT NULL AND public.is_approved_group_member(group_id));

CREATE POLICY group_messages_insert_members
ON public.messages FOR INSERT TO authenticated
WITH CHECK (
    group_id IS NOT NULL
    AND sender_id=(SELECT auth.uid())
    AND receiver_id IS NULL
    AND recipient_id IS NULL
    AND public.is_approved_group_member(group_id)
);

CREATE POLICY group_messages_insert_church_admins
ON public.messages FOR INSERT TO authenticated
WITH CHECK (
    group_id IS NOT NULL
    AND sender_id=(SELECT auth.uid())
    AND receiver_id IS NULL
    AND recipient_id IS NULL
    AND EXISTS (
        SELECT 1 FROM public.groups AS group_row
        WHERE group_row.id=messages.group_id
          AND public.can_manage_church_content(group_row.church_id)
    )
);

-- Original volunteer signup policy, replaced by migration.
CREATE POLICY volunteer_signups_own_insert
ON public.volunteer_signups FOR INSERT TO authenticated
WITH CHECK (
    user_id=(SELECT auth.uid())
    AND slot_id IS NOT NULL
    AND EXISTS (
      SELECT 1 FROM public.volunteer_roster AS roster
      WHERE roster.id=volunteer_signups.slot_id
        AND roster.is_active IS TRUE
        AND public.is_approved_public_church(roster.church_id)
    )
);

INSERT INTO auth.users(id,email) VALUES
('10000000-0000-4000-8000-000000000001','admin@example.test'),
('20000000-0000-4000-8000-000000000001','leader@example.test'),
('30000000-0000-4000-8000-000000000001','member@example.test'),
('40000000-0000-4000-8000-000000000001','outsider@example.test'),
('50000000-0000-4000-8000-000000000001','pastor@example.test'),
('60000000-0000-4000-8000-000000000001','deacon@example.test'),
('70000000-0000-4000-8000-000000000001','usher@example.test'),
('80000000-0000-4000-8000-000000000001','unverified@example.test'),
('90000000-0000-4000-8000-000000000001','another-admin@example.test');

INSERT INTO public.churches(id,name,status) VALUES
('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','First Church','approved'),
('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','Second Church','approved');

INSERT INTO public.profiles(id,church_id,role,status,is_blocked,is_verified,full_name,display_name) VALUES
('10000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','church_admin','active',false,true,'Church Admin','Church Admin'),
('20000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','member','active',false,true,'Group Leader','Group Leader'),
('30000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','member','active',false,true,'Group Member','Group Member'),
('40000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','member','active',false,true,'Church Nonmember','Church Nonmember'),
('50000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','pastor','active',false,false,'Pastor Worker','Pastor Worker'),
('60000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','deacon','active',false,false,'Deacon Worker','Deacon Worker'),
('70000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','usher','active',false,false,'Usher Worker','Usher Worker'),
('80000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','member','active',false,false,'Unverified Member','Unverified Member'),
('90000000-0000-4000-8000-000000000001','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','church_admin','active',false,true,'Second Church Admin','Second Admin');

INSERT INTO public.groups(id,church_id,name,created_by,leader_user_id,group_admin_user_id) VALUES
('aaaaaaaa-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','Young Adults','10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001',NULL),
('bbbbbbbb-0000-4000-8000-000000000001','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','Other Group','90000000-0000-4000-8000-000000000001',NULL,NULL);

INSERT INTO public.group_members(group_id,user_id,status) VALUES
('aaaaaaaa-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001','approved');

INSERT INTO private.chat_identities(user_id,display_name,avatar_path) VALUES
('20000000-0000-4000-8000-000000000001','Group Leader',NULL),
('30000000-0000-4000-8000-000000000001','Group Member',NULL);

INSERT INTO private.church_visitors(id,church_id) VALUES
('aaaaaaaa-9999-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
('bbbbbbbb-9999-4000-8000-000000000001','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb');

INSERT INTO public.volunteer_roster(id,title,event_date,church_id,max_capacity,is_active) VALUES
('aaaaaaaa-1111-4000-8000-000000000001','Upcoming Serving Slot',(pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala')::date,'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',4,true),
('aaaaaaaa-1111-4000-8000-000000000002','Expired Serving Slot',((pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala')::date - 1),'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',4,true),
('aaaaaaaa-1111-4000-8000-000000000003','Inactive Serving Slot',((pg_catalog.statement_timestamp() AT TIME ZONE 'Africa/Kampala')::date + 1),'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',4,false);

INSERT INTO public.messages(
    id,group_id,sender_id,receiver_id,content,created_at,department
) VALUES
('aaaaaaaa-2222-4000-8000-000000000001','aaaaaaaa-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001',NULL,'Parent message in same group',pg_catalog.clock_timestamp()-INTERVAL '20 minutes','general'),
('aaaaaaaa-2222-4000-8000-000000000002','bbbbbbbb-0000-4000-8000-000000000001','90000000-0000-4000-8000-000000000001',NULL,'Parent message in other group',pg_catalog.clock_timestamp()-INTERVAL '20 minutes','general'),
('aaaaaaaa-2222-4000-8000-000000000003','aaaaaaaa-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001',NULL,'Original old message',pg_catalog.clock_timestamp()-INTERVAL '35 minutes','general'),
('aaaaaaaa-2222-4000-8000-000000000004',NULL,'20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001','Original direct message',pg_catalog.clock_timestamp()-INTERVAL '35 minutes','general'),
('aaaaaaaa-2222-4000-8000-000000000005','aaaaaaaa-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001',NULL,'BMVOICE1:audio-payload',pg_catalog.clock_timestamp()-INTERVAL '35 minutes','general'),
('aaaaaaaa-2222-4000-8000-000000000006','aaaaaaaa-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001',NULL,'Finance message',pg_catalog.clock_timestamp()-INTERVAL '35 minutes','finance');

-- API-role schema access required for policy helpers; private table access is not granted.
GRANT USAGE ON SCHEMA auth, private TO authenticated;
GRANT EXECUTE ON FUNCTION auth.uid() TO authenticated;
GRANT EXECUTE ON FUNCTION auth.jwt() TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_approved_public_church(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_approved_group_member(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_group_member_roster_v2(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.can_access_direct_message(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION private.can_manage_group_membership(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION private.can_manage_church_visitors(uuid) TO authenticated;
GRANT SELECT ON public.profiles, public.churches, public.groups, public.group_members, public.volunteer_roster TO authenticated;
