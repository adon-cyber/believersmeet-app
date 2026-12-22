-- Disposable PostgreSQL 17 fixture for voice preview and author-only chat text edits.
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
LANGUAGE sql
STABLE
SET search_path TO ''
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::uuid;
$function$;

GRANT USAGE ON SCHEMA auth TO authenticated;
GRANT EXECUTE ON FUNCTION auth.uid() TO authenticated;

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
    is_blocked boolean NOT NULL DEFAULT false
);
GRANT SELECT ON public.profiles, public.churches TO authenticated;

CREATE TABLE public.groups (
    id uuid PRIMARY KEY,
    church_id uuid NOT NULL REFERENCES public.churches(id),
    created_by uuid,
    leader_user_id uuid,
    group_admin_user_id uuid
);

CREATE TABLE public.group_members (
    group_id uuid NOT NULL REFERENCES public.groups(id),
    user_id uuid NOT NULL REFERENCES public.profiles(id),
    status text NOT NULL DEFAULT 'pending',
    PRIMARY KEY (group_id,user_id)
);
GRANT SELECT ON public.groups, public.group_members TO authenticated;

CREATE TABLE public.messages (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    sender_id uuid REFERENCES auth.users(id),
    receiver_id uuid REFERENCES auth.users(id),
    recipient_id uuid REFERENCES auth.users(id),
    group_id uuid REFERENCES public.groups(id),
    department text,
    content text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    is_read boolean NOT NULL DEFAULT false,
    reply_to_message_id uuid REFERENCES public.messages(id)
);
ALTER TABLE public.messages ENABLE ROW LEVEL SECURITY;
GRANT SELECT, INSERT ON public.messages TO authenticated;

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
    SELECT auth.uid() IN (p_sender_id,p_receiver_id)
       AND p_sender_id IS NOT NULL
       AND p_receiver_id IS NOT NULL
       AND p_sender_id <> p_receiver_id
       AND p_department IN ('general','finance')
       AND EXISTS (
           SELECT 1
           FROM public.profiles AS sender
           INNER JOIN public.profiles AS receiver ON receiver.id=p_receiver_id
           INNER JOIN public.churches AS church ON church.id=sender.church_id AND church.status='approved'
           WHERE sender.id=p_sender_id
             AND sender.status='active'
             AND COALESCE(sender.is_blocked,false) IS FALSE
             AND receiver.status='active'
             AND COALESCE(receiver.is_blocked,false) IS FALSE
             AND sender.church_id=receiver.church_id
       );
$function$;

CREATE OR REPLACE FUNCTION public.can_access_group_chat(p_group_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT auth.uid() IS NOT NULL
       AND EXISTS (
            SELECT 1
            FROM public.groups AS group_record
            INNER JOIN public.churches AS church ON church.id=group_record.church_id AND church.status='approved'
            INNER JOIN public.profiles AS profile ON profile.id=auth.uid()
            WHERE group_record.id=p_group_id
              AND profile.church_id=group_record.church_id
              AND profile.status='active'
              AND COALESCE(profile.is_blocked,false) IS FALSE
              AND (
                    profile.id IN (group_record.created_by,group_record.leader_user_id,group_record.group_admin_user_id)
                    OR EXISTS (
                        SELECT 1 FROM public.group_members AS membership
                        WHERE membership.group_id=group_record.id
                          AND membership.user_id=profile.id
                          AND membership.status='approved'
                    )
              )
       );
$function$;

GRANT USAGE ON SCHEMA private TO authenticated;
GRANT EXECUTE ON FUNCTION public.can_access_group_chat(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION private.can_access_chat_voice_direct_message(uuid,uuid,text) TO authenticated;

INSERT INTO public.churches(id,name,status) VALUES
('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','First Church','approved'),
('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','Second Church','approved');

INSERT INTO auth.users(id,email) VALUES
('10000000-0000-4000-8000-000000000001','author@example.org'),
('20000000-0000-4000-8000-000000000001','recipient@example.org'),
('30000000-0000-4000-8000-000000000001','other@example.org'),
('40000000-0000-4000-8000-000000000001','second-church@example.org');

INSERT INTO public.profiles(id,church_id,role,status,is_blocked) VALUES
('10000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','member','active',false),
('20000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','member','active',false),
('30000000-0000-4000-8000-000000000001','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','member','active',false),
('40000000-0000-4000-8000-000000000001','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','member','active',false);

INSERT INTO public.groups(id,church_id,created_by,leader_user_id,group_admin_user_id) VALUES
('cccccccc-cccc-4ccc-8ccc-cccccccccccc','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
 '10000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000001',NULL);

INSERT INTO public.group_members(group_id,user_id,status) VALUES
('cccccccc-cccc-4ccc-8ccc-cccccccccccc','20000000-0000-4000-8000-000000000001','approved');

INSERT INTO public.messages(id,sender_id,receiver_id,department,content,created_at) VALUES
('d1111111-1111-4111-8111-111111111111',
 '10000000-0000-4000-8000-000000000001',
 '20000000-0000-4000-8000-000000000001',
 'general','An old direct message created more than ten minutes ago.',
 pg_catalog.clock_timestamp() - INTERVAL '45 days'),
('d2222222-2222-4222-8222-222222222222',
 '10000000-0000-4000-8000-000000000001',
 '20000000-0000-4000-8000-000000000001',
 'general','BMVOICE1:{"version":1,"path":"direct/10000000-0000-4000-8000-000000000001/20000000-0000-4000-8000-000000000001/general/voice.webm","duration":5,"mime":"audio/webm"}',
 pg_catalog.clock_timestamp() - INTERVAL '2 days'),
('d3333333-3333-4333-8333-333333333333',
 '10000000-0000-4000-8000-000000000001',
 '20000000-0000-4000-8000-000000000001',
 'general','BMATTACH1:{"version":1,"path":"direct/10000000-0000-4000-8000-000000000001/20000000-0000-4000-8000-000000000001/general/file.pdf","filename":"file.pdf","size":100,"mime":"application/pdf"}',
 pg_catalog.clock_timestamp() - INTERVAL '2 days');

INSERT INTO public.messages(id,sender_id,group_id,content,created_at) VALUES
('e1111111-1111-4111-8111-111111111111',
 '10000000-0000-4000-8000-000000000001',
 'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
 'A group message from several weeks ago.',
 pg_catalog.clock_timestamp() - INTERVAL '30 days');
