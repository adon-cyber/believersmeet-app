\set ON_ERROR_STOP on
CREATE ROLE authenticated NOLOGIN;
CREATE ROLE anon NOLOGIN;
CREATE ROLE service_role NOLOGIN;
CREATE SCHEMA auth;
CREATE SCHEMA private;
CREATE SCHEMA storage;
CREATE SCHEMA extensions;
CREATE EXTENSION pgcrypto WITH SCHEMA extensions;

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE
AS $$
 SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub',true),'')::uuid
$$;

CREATE TABLE public.churches(id uuid PRIMARY KEY,status text NOT NULL);
CREATE TABLE public.profiles(
 id uuid PRIMARY KEY,church_id uuid,role text,status text NOT NULL,is_blocked boolean NOT NULL DEFAULT false,
 full_name text,display_name text,avatar_url text
);
CREATE TABLE public.branch_memberships(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),organization_id uuid,church_id uuid NOT NULL,user_id uuid NOT NULL,
 membership_status text NOT NULL,profile_status_snapshot text NOT NULL,profile_is_blocked_snapshot boolean NOT NULL
);
CREATE TABLE public.branch_role_assignments(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),organization_id uuid,church_id uuid NOT NULL,user_id uuid NOT NULL,
 role_code text NOT NULL,assignment_status text NOT NULL,revoked_at timestamptz,assignment_source text
);
CREATE TABLE public.groups(
 id uuid PRIMARY KEY,church_id uuid NOT NULL,name text,allow_instant_join boolean NOT NULL DEFAULT false,
 created_by uuid,leader_user_id uuid,group_admin_user_id uuid,leader_name text
);
CREATE TABLE public.group_members(
 group_id uuid NOT NULL,user_id uuid NOT NULL,status text NOT NULL,created_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(group_id,user_id)
);
CREATE TABLE public.messages(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),group_id uuid,sender_id uuid,content text
);
CREATE TABLE public.group_video_call_sessions(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),church_id uuid NOT NULL,group_id uuid NOT NULL,created_by uuid NOT NULL,
 status text NOT NULL DEFAULT 'active',created_at timestamptz NOT NULL DEFAULT now(),expires_at timestamptz NOT NULL,
 ended_at timestamptz,ended_by uuid
);
CREATE TABLE public.notifications(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),user_id uuid,title text,message text,type text,is_read boolean
);
CREATE TABLE storage.objects(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),bucket_id text NOT NULL,name text NOT NULL);

CREATE TABLE private.chat_identities(user_id uuid PRIMARY KEY,display_name text,avatar_path text);
CREATE TABLE private.church_attendance_sessions(
 id uuid PRIMARY KEY,schedule_id uuid,church_id uuid NOT NULL,group_id uuid,session_type text NOT NULL,
 title text,location text,starts_at timestamptz NOT NULL,ends_at timestamptz,status text NOT NULL,
 visitor_count integer NOT NULL DEFAULT 0,checkin_code_hash text,checkin_code_expires_at timestamptz,
 checkin_opens_at timestamptz,checkin_closes_at timestamptz
);
CREATE TABLE private.church_attendance_records(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),session_id uuid NOT NULL,church_id uuid NOT NULL,
 profile_id uuid NOT NULL,attendance_status text NOT NULL,checkin_method text,marked_by uuid,
 marked_at timestamptz,updated_at timestamptz,UNIQUE(session_id,profile_id)
);
CREATE TABLE private.church_attendance_audit_log(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),church_id uuid NOT NULL,session_id uuid NOT NULL,
 record_id uuid,target_profile_id uuid,actor_user_id uuid,action text,new_value jsonb,reason text
);

CREATE OR REPLACE FUNCTION storage.foldername(p_name text)
RETURNS text[] LANGUAGE sql IMMUTABLE
AS $$ SELECT pg_catalog.string_to_array(p_name,'/') $$;

CREATE OR REPLACE FUNCTION private.church_has_subscription_entitlement(p_church_id uuid,p_at timestamptz)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$ SELECT EXISTS(SELECT 1 FROM public.churches c WHERE c.id=p_church_id AND c.status='approved') $$;

CREATE OR REPLACE FUNCTION public.is_super_admin()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$ SELECT EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.role='super_admin' AND p.status='active' AND NOT p.is_blocked) $$;

CREATE OR REPLACE FUNCTION private.m2_finance_branch_member_is_active(p_user_id uuid,p_church_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 SELECT p_user_id IS NOT NULL AND p_church_id IS NOT NULL AND EXISTS(
  SELECT 1 FROM public.profiles p JOIN public.churches c ON c.id=p_church_id
  JOIN public.branch_memberships bm ON bm.user_id=p.id AND bm.church_id=c.id
  WHERE p.id=p_user_id AND p.status='active' AND NOT COALESCE(p.is_blocked,false)
    AND c.status='approved' AND bm.membership_status='active'
    AND bm.profile_status_snapshot='active' AND bm.profile_is_blocked_snapshot IS FALSE
 )
$$;

CREATE OR REPLACE FUNCTION private.m2_finance_user_has_branch_role(p_user_id uuid,p_church_id uuid,p_role_code text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 SELECT private.m2_finance_branch_member_is_active(p_user_id,p_church_id)
    AND EXISTS(SELECT 1 FROM public.branch_role_assignments bra
      WHERE bra.user_id=p_user_id AND bra.church_id=p_church_id AND bra.role_code=p_role_code
        AND bra.assignment_status='active' AND bra.revoked_at IS NULL)
$$;

CREATE OR REPLACE FUNCTION private.can_access_chat_voice_direct_message(uuid,uuid,text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$ SELECT false $$;

-- Return-type stubs for the existing RPCs replaced by the candidate migration.
CREATE FUNCTION private.can_manage_attendance(uuid,uuid,text) RETURNS boolean LANGUAGE sql AS $$ SELECT false $$;
CREATE FUNCTION private.attendance_profile_in_session(uuid,uuid) RETURNS boolean LANGUAGE sql AS $$ SELECT false $$;
CREATE FUNCTION private.validate_group_assignments() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RETURN NEW; END $$;
CREATE FUNCTION private.can_manage_group_membership(uuid) RETURNS boolean LANGUAGE sql AS $$ SELECT false $$;

CREATE FUNCTION public.attendance_list_sessions(uuid,timestamptz,timestamptz)
RETURNS TABLE(session_id uuid,schedule_id uuid,church_id uuid,group_id uuid,group_name text,session_type text,
 title text,location text,starts_at timestamptz,ends_at timestamptz,status text,visitor_count integer,
 expected_count bigint,present_count bigint,late_count bigint,excused_count bigint,absent_count bigint)
LANGUAGE sql AS $$ SELECT NULL::uuid,NULL::uuid,NULL::uuid,NULL::uuid,NULL::text,NULL::text,NULL::text,NULL::text,
 NULL::timestamptz,NULL::timestamptz,NULL::text,NULL::integer,NULL::bigint,NULL::bigint,NULL::bigint,NULL::bigint,NULL::bigint WHERE false $$;

CREATE FUNCTION public.attendance_get_session_roster(uuid)
RETURNS TABLE(profile_id uuid,display_name text,role text,attendance_status text,checkin_method text,marked_at timestamptz)
LANGUAGE sql AS $$ SELECT NULL::uuid,NULL::text,NULL::text,NULL::text,NULL::text,NULL::timestamptz WHERE false $$;

CREATE FUNCTION public.attendance_self_checkin(uuid,text) RETURNS jsonb LANGUAGE sql AS $$ SELECT '{}'::jsonb $$;
CREATE FUNCTION public.is_approved_group_member(uuid) RETURNS boolean LANGUAGE sql AS $$ SELECT false $$;
CREATE FUNCTION public.join_group(uuid) RETURNS text LANGUAGE sql AS $$ SELECT 'pending'::text $$;

CREATE FUNCTION public.get_church_group_members(uuid)
RETURNS TABLE(user_id uuid,full_name text,display_name text)
LANGUAGE sql AS $$ SELECT NULL::uuid,NULL::text,NULL::text WHERE false $$;
CREATE FUNCTION public.get_group_member_roster(uuid)
RETURNS TABLE(user_id uuid,full_name text,display_name text,avatar_url text)
LANGUAGE sql AS $$ SELECT NULL::uuid,NULL::text,NULL::text,NULL::text WHERE false $$;
CREATE FUNCTION public.get_pending_group_requests(uuid)
RETURNS TABLE(user_id uuid,full_name text,display_name text,avatar_url text,requested_at timestamptz)
LANGUAGE sql AS $$ SELECT NULL::uuid,NULL::text,NULL::text,NULL::text,NULL::timestamptz WHERE false $$;
CREATE FUNCTION public.review_group_membership(uuid,uuid,text) RETURNS boolean LANGUAGE sql AS $$ SELECT false $$;
CREATE FUNCTION public.can_access_group_chat(uuid) RETURNS boolean LANGUAGE sql AS $$ SELECT false $$;
CREATE FUNCTION public.get_group_member_roster_v2(uuid)
RETURNS TABLE(user_id uuid,full_name text,display_name text,avatar_url text,chat_avatar_path text,role text)
LANGUAGE sql AS $$ SELECT NULL::uuid,NULL::text,NULL::text,NULL::text,NULL::text,NULL::text WHERE false $$;
CREATE FUNCTION public.create_group_message_notification() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RETURN NEW; END $$;
CREATE FUNCTION public.can_access_group_video_call(uuid) RETURNS boolean LANGUAGE sql AS $$ SELECT false $$;
CREATE FUNCTION public.can_end_group_video_call(uuid) RETURNS boolean LANGUAGE sql AS $$ SELECT false $$;
CREATE FUNCTION public.create_group_video_call(uuid) RETURNS uuid LANGUAGE sql AS $$ SELECT NULL::uuid $$;
CREATE FUNCTION public.end_group_video_call(uuid) RETURNS void LANGUAGE plpgsql AS $$ BEGIN RETURN; END $$;

CREATE TRIGGER trg_validate_group_assignments
BEFORE INSERT OR UPDATE OF church_id,leader_user_id,group_admin_user_id,leader_name
ON public.groups FOR EACH ROW EXECUTE FUNCTION private.validate_group_assignments();

ALTER TABLE public.groups ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.group_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.group_video_call_sessions ENABLE ROW LEVEL SECURITY;
ALTER TABLE storage.objects ENABLE ROW LEVEL SECURITY;

GRANT USAGE ON SCHEMA auth,private,storage,extensions TO authenticated;
GRANT EXECUTE ON FUNCTION auth.uid() TO authenticated;
GRANT EXECUTE ON FUNCTION storage.foldername(text) TO authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON public.groups,public.group_members,public.messages,
 public.group_video_call_sessions,storage.objects TO authenticated;
GRANT SELECT ON public.profiles,public.churches,public.branch_memberships,public.branch_role_assignments,
 public.notifications TO authenticated;
GRANT EXECUTE ON FUNCTION public.attendance_list_sessions(uuid,timestamptz,timestamptz),
 public.attendance_get_session_roster(uuid),public.attendance_self_checkin(uuid,text) TO authenticated;

-- Seed two branches and users whose profile pointer deliberately differs from branch membership.
INSERT INTO public.churches(id,status) VALUES
 ('00000000-0000-0000-0000-000000000001','approved'),
 ('00000000-0000-0000-0000-000000000002','approved');

INSERT INTO public.profiles(id,church_id,role,status,is_blocked,full_name,display_name) VALUES
 ('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000001','member','active',false,'Beta Branch Admin','Beta Admin'),
 ('10000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000001','member','active',false,'Cross Branch Member','Cross Member'),
 ('10000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-000000000001','member','active',false,'Beta Group Admin','Beta Group Admin'),
 ('10000000-0000-0000-0000-000000000004','00000000-0000-0000-0000-000000000001','member','active',false,'Beta Pastor','Beta Pastor'),
 ('10000000-0000-0000-0000-000000000005','00000000-0000-0000-0000-000000000001','member','active',false,'Alpha Only Member','Alpha Only'),
 ('10000000-0000-0000-0000-000000000006','00000000-0000-0000-0000-000000000002','member','active',false,'Beta Pointer Without Membership','Pointer Only'),
 ('10000000-0000-0000-0000-000000000007','00000000-0000-0000-0000-000000000001','member','active',false,'Beta Pending Member','Pending Member');

INSERT INTO public.branch_memberships(church_id,user_id,membership_status,profile_status_snapshot,profile_is_blocked_snapshot) VALUES
 ('00000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','active','active',false),
 ('00000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000002','active','active',false),
 ('00000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000003','active','active',false),
 ('00000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000004','active','active',false),
 ('00000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000007','active','active',false),
 ('00000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000005','active','active',false);

INSERT INTO public.branch_role_assignments(church_id,user_id,role_code,assignment_status,assignment_source) VALUES
 ('00000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','branch_admin','active','administrator_assignment'),
 ('00000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000004','pastor','active','administrator_assignment');

INSERT INTO public.groups(id,church_id,name,allow_instant_join,created_by,leader_user_id,group_admin_user_id,leader_name) VALUES
 ('20000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002','Beta Prayer Group',true,
  '10000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000004',
  '10000000-0000-0000-0000-000000000003','Beta Pastor'),
 ('20000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000001','Alpha Fellowship',true,
  '10000000-0000-0000-0000-000000000005',NULL,NULL,NULL);

INSERT INTO public.group_members(group_id,user_id,status) VALUES
 ('20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000002','approved'),
 ('20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000007','pending'),
 ('20000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000005','approved');

INSERT INTO private.chat_identities(user_id,display_name,avatar_path) VALUES
 ('10000000-0000-0000-0000-000000000001','Beta Admin',NULL),
 ('10000000-0000-0000-0000-000000000002','Cross Member',NULL),
 ('10000000-0000-0000-0000-000000000003','Beta Group Admin',NULL),
 ('10000000-0000-0000-0000-000000000004','Beta Pastor',NULL);

 \ir ../supabase/migrations/20261229260000_m2_branch_scoped_groups_attendance.sql

INSERT INTO private.church_attendance_sessions(
 id,church_id,group_id,session_type,title,location,starts_at,ends_at,status,
 checkin_code_hash,checkin_code_expires_at,checkin_opens_at,checkin_closes_at
) VALUES
 ('30000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002',NULL,
  'church_service','Beta Sunday Service','Beta Hall',now(),now()+interval '2 hours','open',
  encode(extensions.digest('abcdef0123456789abcdef01','sha256'),'hex'),
  now()+interval '2 hours',now()-interval '1 hour',now()+interval '1 hour'),
 ('30000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000002',
  '20000000-0000-0000-0000-000000000001','small_group','Beta Prayer Meeting','Beta Room',
  now(),now()+interval '2 hours','open',
  encode(extensions.digest('abcdef0123456789abcdef01','sha256'),'hex'),
  now()+interval '2 hours',now()-interval '1 hour',now()+interval '1 hour');

-- Ensure the replaced group assignment trigger validates members of the target branch.
UPDATE public.groups SET leader_user_id=leader_user_id WHERE id='20000000-0000-0000-0000-000000000001';

DO $f1_tests$
DECLARE
 v_count bigint; v_call uuid; v_pending text; v_json jsonb;
 v_beta uuid:='00000000-0000-0000-0000-000000000002';
 v_alpha uuid:='00000000-0000-0000-0000-000000000001';
 v_admin uuid:='10000000-0000-0000-0000-000000000001';
 v_cross uuid:='10000000-0000-0000-0000-000000000002';
 v_group_admin uuid:='10000000-0000-0000-0000-000000000003';
 v_pastor uuid:='10000000-0000-0000-0000-000000000004';
 v_outsider uuid:='10000000-0000-0000-0000-000000000005';
 v_no_branch uuid:='10000000-0000-0000-0000-000000000006';
 v_pending uuid:='10000000-0000-0000-0000-000000000007';
 v_group_beta uuid:='20000000-0000-0000-0000-000000000001';
 v_group_alpha uuid:='20000000-0000-0000-0000-000000000002';
 v_service uuid:='30000000-0000-0000-0000-000000000001';
 v_group_session uuid:='30000000-0000-0000-0000-000000000002';
BEGIN
 IF NOT private.m2_finance_branch_member_is_active(v_cross,v_beta)
    OR private.m2_finance_branch_member_is_active(v_no_branch,v_beta) THEN
  RAISE EXCEPTION 'Exact branch membership helper did not distinguish active membership from profile pointer.';
 END IF;

 PERFORM set_config('request.jwt.claim.sub',v_cross::text,false);
 IF NOT public.is_active_branch_member(v_beta)
    OR NOT public.is_approved_group_member(v_group_beta)
    OR NOT public.can_access_group_chat(v_group_beta) THEN
  RAISE EXCEPTION 'A Beta member whose primary profile church is Alpha lost Beta group access.';
 END IF;
 IF public.is_approved_group_member(v_group_alpha)
    OR public.can_access_group_chat(v_group_alpha) THEN
  RAISE EXCEPTION 'Beta-only member gained access to Alpha group content.';
 END IF;
 IF public.can_access_group_chat(v_group_beta) IS DISTINCT FROM true THEN
  RAISE EXCEPTION 'Active Beta group member cannot access group chat.';
 END IF;

 PERFORM set_config('request.jwt.claim.sub',v_no_branch::text,false);
 IF public.is_active_branch_member(v_beta)
    OR public.is_approved_group_member(v_group_beta)
    OR public.can_access_group_chat(v_group_beta) THEN
  RAISE EXCEPTION 'Primary pointer alone granted access without active branch membership.';
 END IF;
 BEGIN
  PERFORM public.join_group(v_group_beta);
  RAISE EXCEPTION 'User without active Beta membership was allowed to join a Beta group.';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;

 PERFORM set_config('request.jwt.claim.sub',v_admin::text,false);
 IF NOT public.can_manage_branch_groups(v_beta)
    OR public.can_manage_branch_groups(v_alpha) THEN
  RAISE EXCEPTION 'Branch Admin access was not constrained to the exact assigned branch.';
 END IF;
 SELECT pg_catalog.count(*) INTO v_count FROM public.get_church_group_members(v_beta);
 IF v_count<>5 THEN
  RAISE EXCEPTION 'Branch Admin member chooser did not include all five active Beta members; got %.',v_count;
 END IF;

 PERFORM set_config('request.jwt.claim.sub',v_group_admin::text,false);
 IF NOT private.can_manage_group_membership(v_group_beta) THEN
  RAISE EXCEPTION 'Designated Group Admin lost membership review rights after primary church differs.';
 END IF;
 SELECT pg_catalog.count(*) INTO v_count FROM public.get_pending_group_requests(v_group_beta);
 IF v_count<>1 THEN RAISE EXCEPTION 'Group Admin could not see the active branch pending request.'; END IF;
 IF NOT public.review_group_membership(v_group_beta,v_pending,'approved') THEN
  RAISE EXCEPTION 'Group Admin could not approve an active branch member request.';
 END IF;
 IF private.can_manage_group_membership(v_group_alpha) THEN
  RAISE EXCEPTION 'Group Admin was granted management of a group outside their designated group.';
 END IF;

 PERFORM set_config('request.jwt.claim.sub',v_cross::text,false);
 SELECT pg_catalog.count(*) INTO v_count FROM public.get_group_member_roster_v2(v_group_beta);
 IF v_count<>5 THEN RAISE EXCEPTION 'Group chat roster did not include active branch members and designated leaders; got %.',v_count; END IF;
 v_call:=public.create_group_video_call(v_group_beta);
 IF v_call IS NULL OR NOT public.can_end_group_video_call(v_call) THEN
  RAISE EXCEPTION 'Cross-primary-branch member could not start or end an authorized Beta group call.';
 END IF;
 PERFORM public.end_group_video_call(v_call);
 IF NOT EXISTS(SELECT 1 FROM public.group_video_call_sessions WHERE id=v_call AND status='ended') THEN
  RAISE EXCEPTION 'Authorized group call did not end.';
 END IF;

 PERFORM set_config('request.jwt.claim.sub',v_outsider::text,false);
 IF public.can_access_group_video_call(v_group_beta) OR public.can_access_group_chat(v_group_beta) THEN
  RAISE EXCEPTION 'Alpha-only member gained Beta group chat or video-call access.';
 END IF;

 -- Pastor role is independent of profiles.church_id, but is branch-scoped.
 PERFORM set_config('request.jwt.claim.sub',v_pastor::text,false);
 IF NOT private.can_manage_attendance(v_beta,NULL,'church_service')
    OR private.can_manage_attendance(v_alpha,NULL,'church_service') THEN
  RAISE EXCEPTION 'Pastor Attendance authority did not follow the active branch role.';
 END IF;
 IF NOT private.can_manage_attendance(v_beta,v_group_beta,'small_group') THEN
  RAISE EXCEPTION 'Designated Beta group leader cannot manage Beta group attendance.';
 END IF;
 IF NOT private.attendance_profile_in_session(v_group_session,v_cross)
    OR private.attendance_profile_in_session(v_group_session,v_no_branch) THEN
  RAISE EXCEPTION 'Attendance participant eligibility did not use active branch membership.';
 END IF;

 SELECT pg_catalog.count(*) INTO v_count
   FROM public.attendance_list_sessions(v_beta,now()-interval '1 day',now()+interval '1 day');
 IF v_count<>2 THEN RAISE EXCEPTION 'Pastor did not see the two authorized Beta attendance sessions.'; END IF;

 SELECT pg_catalog.count(*) INTO v_count FROM public.attendance_get_session_roster(v_group_session);
 IF v_count<>5 THEN RAISE EXCEPTION 'Group attendance roster omitted branch members or designated leaders; got %.',v_count; END IF;

 -- Check-in is accepted for an approved Beta group participant whose profile points at Alpha.
 PERFORM set_config('request.jwt.claim.sub',v_cross::text,false);
 v_json:=public.attendance_self_checkin(v_group_session,'abcdef0123456789abcdef01');
 IF v_json->>'status'<>'checked_in' THEN RAISE EXCEPTION 'Valid Beta QR check-in was rejected: %',v_json; END IF;
 IF (public.attendance_self_checkin(v_group_session,'abcdef0123456789abcdef01')->>'status')<>'already_checked_in' THEN
  RAISE EXCEPTION 'Attendance QR check-in was not idempotent.';
 END IF;

 PERFORM set_config('request.jwt.claim.sub',v_no_branch::text,false);
 BEGIN
  PERFORM public.attendance_self_checkin(v_group_session,'abcdef0123456789abcdef01');
  RAISE EXCEPTION 'Profile pointer alone allowed attendance check-in without branch membership.';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;

 -- Exercise the active membership and designated-group trigger after replacement.
 BEGIN
  INSERT INTO public.groups(id,church_id,name,created_by,leader_user_id,leader_name)
  VALUES('20000000-0000-0000-0000-000000000099',v_beta,'Invalid cross-branch assignment',
    v_admin,v_outsider,'Alpha Only');
  RAISE EXCEPTION 'Group assignment accepted a leader without active Beta branch membership.';
 EXCEPTION WHEN check_violation THEN NULL;
 END;
END;
$f1_tests$;

-- Recheck row-level enforcement as the authenticated application role.
GRANT EXECUTE ON FUNCTION public.can_access_group_chat(uuid),public.can_access_group_video_call(uuid),
 public.get_group_member_roster_v2(uuid),public.create_group_video_call(uuid),public.end_group_video_call(uuid),
 public.join_group(uuid),public.is_approved_group_member(uuid),public.get_church_group_members(uuid),
 public.get_group_member_roster(uuid),public.get_pending_group_requests(uuid),public.review_group_membership(uuid,uuid,text),
 public.is_active_branch_member(uuid),public.can_manage_branch_groups(uuid)
 TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_group_message_notification() TO postgres;
GRANT INSERT,SELECT ON public.notifications TO postgres;

CREATE TRIGGER notify_group_message_members
AFTER INSERT ON public.messages FOR EACH ROW EXECUTE FUNCTION public.create_group_message_notification();

BEGIN;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000002',true);
DO $rls_cross_member$
DECLARE n bigint;
BEGIN
 SELECT pg_catalog.count(*) INTO n FROM public.groups;
 IF n<>1 THEN RAISE EXCEPTION 'Beta member with Alpha primary profile did not see only the Beta group; saw %.',n; END IF;
 SELECT pg_catalog.count(*) INTO n FROM public.group_members;
 IF n<>1 THEN RAISE EXCEPTION 'Group member RLS did not limit the user to their own active Beta membership row.'; END IF;
 INSERT INTO public.messages(group_id,sender_id,content)
 VALUES('20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000002','Beta branch chat test');
 INSERT INTO storage.objects(bucket_id,name)
 VALUES('chat-voice-messages','groups/20000000-0000-0000-0000-000000000001/10000000-0000-0000-0000-000000000002/voice.webm');
END;
$rls_cross_member$;
RESET ROLE;
COMMIT;

BEGIN;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000005',true);
DO $rls_outsider$
DECLARE n bigint;
BEGIN
 SELECT pg_catalog.count(*) INTO n FROM public.groups;
 IF n<>1 THEN RAISE EXCEPTION 'Alpha member should see only the Alpha group, saw %.',n; END IF;
 BEGIN
  INSERT INTO public.messages(group_id,sender_id,content)
  VALUES('20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000005','unauthorized');
  RAISE EXCEPTION 'RLS accepted cross-branch group message insert.';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
 BEGIN
  INSERT INTO storage.objects(bucket_id,name)
  VALUES('chat-voice-messages','groups/20000000-0000-0000-0000-000000000001/10000000-0000-0000-0000-000000000005/voice.webm');
  RAISE EXCEPTION 'RLS accepted cross-branch group voice upload.';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
END;
$rls_outsider$;
RESET ROLE;
ROLLBACK;

ROLLBACK;
