-- M2.4-F1: Branch-scoped Attendance, Groups, group chat and group calls.
-- Exact active branch membership replaces profiles.church_id as the access boundary.
BEGIN;

DO $preflight$
BEGIN
 IF to_regprocedure('private.m2_finance_branch_member_is_active(uuid,uuid)') IS NULL
    OR to_regprocedure('private.m2_finance_user_has_branch_role(uuid,uuid,text)') IS NULL
    OR to_regprocedure('private.church_has_subscription_entitlement(uuid,timestamp with time zone)') IS NULL
    OR to_regprocedure('public.is_super_admin()') IS NULL THEN
   RAISE EXCEPTION 'M2.4-F1 requires M2.4-E membership, role and entitlement helpers.';
 END IF;
 IF to_regclass('public.profiles') IS NULL OR to_regclass('public.churches') IS NULL
    OR to_regclass('public.branch_memberships') IS NULL OR to_regclass('public.groups') IS NULL
    OR to_regclass('public.group_members') IS NULL OR to_regclass('public.messages') IS NULL
    OR to_regclass('public.group_video_call_sessions') IS NULL OR to_regclass('public.notifications') IS NULL
    OR to_regclass('private.church_attendance_sessions') IS NULL
    OR to_regclass('private.church_attendance_records') IS NULL
    OR to_regclass('private.church_attendance_audit_log') IS NULL
    OR to_regclass('private.chat_identities') IS NULL OR to_regclass('storage.objects') IS NULL THEN
   RAISE EXCEPTION 'M2.4-F1 is missing required Groups, Attendance, Storage or notification objects.';
 END IF;
END;
$preflight$;

-- Caller-scoped wrappers are safe for RLS; private role/member helpers remain private.
CREATE OR REPLACE FUNCTION public.is_active_branch_member(p_church_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
 SELECT auth.uid() IS NOT NULL
    AND private.m2_finance_branch_member_is_active(auth.uid(),p_church_id);
$function$;

CREATE OR REPLACE FUNCTION public.can_manage_branch_groups(p_church_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
 SELECT p_church_id IS NOT NULL
    AND EXISTS (SELECT 1 FROM public.churches c WHERE c.id=p_church_id AND c.status='approved')
    AND (
      public.is_super_admin()
      OR (
        private.m2_finance_user_has_branch_role(auth.uid(),p_church_id,'branch_admin')
        AND private.church_has_subscription_entitlement(p_church_id,pg_catalog.statement_timestamp())
      )
    );
$function$;

ALTER FUNCTION public.is_active_branch_member(uuid) OWNER TO postgres;
ALTER FUNCTION public.can_manage_branch_groups(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.is_active_branch_member(uuid) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.can_manage_branch_groups(uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.is_active_branch_member(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.can_manage_branch_groups(uuid) TO authenticated;

-- Attendance: Church Service access belongs to a Branch Admin or the active Pastor
-- of that branch. Small Group attendance also supports its active designated leaders.
CREATE OR REPLACE FUNCTION private.can_manage_attendance(p_church_id uuid,p_group_id uuid,p_session_type text)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_actor_id uuid:=auth.uid();
BEGIN
 IF v_actor_id IS NULL OR p_church_id IS NULL OR p_session_type IS NULL
    OR p_session_type NOT IN ('church_service','small_group') THEN RETURN false; END IF;
 IF (p_session_type='church_service' AND p_group_id IS NOT NULL)
    OR (p_session_type='small_group' AND p_group_id IS NULL) THEN RETURN false; END IF;
 IF p_group_id IS NOT NULL AND NOT EXISTS(
   SELECT 1 FROM public.groups g WHERE g.id=p_group_id AND g.church_id=p_church_id
 ) THEN RETURN false; END IF;
 IF public.is_super_admin() THEN
   RETURN EXISTS(SELECT 1 FROM public.churches c WHERE c.id=p_church_id AND c.status='approved');
 END IF;
 IF NOT private.m2_finance_branch_member_is_active(v_actor_id,p_church_id)
    OR NOT private.church_has_subscription_entitlement(p_church_id,pg_catalog.statement_timestamp()) THEN
   RETURN false;
 END IF;
 IF private.m2_finance_user_has_branch_role(v_actor_id,p_church_id,'branch_admin') THEN RETURN true; END IF;
 IF p_session_type='church_service' THEN
   RETURN private.m2_finance_user_has_branch_role(v_actor_id,p_church_id,'pastor');
 END IF;
 RETURN EXISTS(
   SELECT 1 FROM public.groups g
    WHERE g.id=p_group_id AND g.church_id=p_church_id
      AND v_actor_id IN (g.created_by,g.leader_user_id,g.group_admin_user_id)
 );
END;
$function$;

CREATE OR REPLACE FUNCTION private.attendance_profile_in_session(p_session_id uuid,p_profile_id uuid)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_session private.church_attendance_sessions%ROWTYPE;
BEGIN
 IF p_session_id IS NULL OR p_profile_id IS NULL THEN RETURN false; END IF;
 SELECT s.* INTO v_session FROM private.church_attendance_sessions s WHERE s.id=p_session_id;
 IF NOT FOUND OR NOT private.m2_finance_branch_member_is_active(p_profile_id,v_session.church_id) THEN
   RETURN false;
 END IF;
 IF v_session.group_id IS NULL THEN RETURN v_session.session_type='church_service'; END IF;
 IF v_session.session_type IS DISTINCT FROM 'small_group' OR NOT EXISTS(
   SELECT 1 FROM public.groups g WHERE g.id=v_session.group_id AND g.church_id=v_session.church_id
 ) THEN RETURN false; END IF;
 RETURN EXISTS(
   SELECT 1 FROM public.group_members gm
    WHERE gm.group_id=v_session.group_id AND gm.user_id=p_profile_id AND gm.status='approved'
 ) OR EXISTS(
   SELECT 1 FROM public.groups g
    WHERE g.id=v_session.group_id AND g.church_id=v_session.church_id
      AND p_profile_id IN (g.created_by,g.leader_user_id,g.group_admin_user_id)
 );
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_list_sessions(
 p_church_id uuid,
 p_from timestamptz DEFAULT (pg_catalog.now()-interval '30 days'),
 p_to timestamptz DEFAULT (pg_catalog.now()+interval '90 days')
)
RETURNS TABLE(
 session_id uuid,schedule_id uuid,church_id uuid,group_id uuid,group_name text,
 session_type text,title text,location text,starts_at timestamptz,ends_at timestamptz,
 status text,visitor_count integer,expected_count bigint,present_count bigint,
 late_count bigint,excused_count bigint,absent_count bigint
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
 IF auth.uid() IS NULL OR p_church_id IS NULL OR p_from IS NULL OR p_to IS NULL
    OR p_to<=p_from OR p_to-p_from>interval '180 days' THEN
  RAISE EXCEPTION 'Valid attendance reporting dates are required.' USING ERRCODE='22023';
 END IF;
 RETURN QUERY
 SELECT s.id,s.schedule_id,s.church_id,s.group_id,g.name,s.session_type,s.title,s.location,
        s.starts_at,s.ends_at,s.status,s.visitor_count,
        (SELECT pg_catalog.count(*) FROM public.profiles p
          WHERE private.attendance_profile_in_session(s.id,p.id))::bigint,
        (SELECT pg_catalog.count(*) FROM private.church_attendance_records r
          WHERE r.session_id=s.id AND r.attendance_status='present')::bigint,
        (SELECT pg_catalog.count(*) FROM private.church_attendance_records r
          WHERE r.session_id=s.id AND r.attendance_status='late')::bigint,
        (SELECT pg_catalog.count(*) FROM private.church_attendance_records r
          WHERE r.session_id=s.id AND r.attendance_status='excused')::bigint,
        (SELECT pg_catalog.count(*) FROM private.church_attendance_records r
          WHERE r.session_id=s.id AND r.attendance_status='absent')::bigint
   FROM private.church_attendance_sessions s
   LEFT JOIN public.groups g ON g.id=s.group_id
  WHERE s.church_id=p_church_id AND s.starts_at>=p_from AND s.starts_at<=p_to
    AND private.can_manage_attendance(s.church_id,s.group_id,s.session_type)
  ORDER BY s.starts_at DESC LIMIT 250;
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_get_session_roster(p_session_id uuid)
RETURNS TABLE(profile_id uuid,display_name text,role text,attendance_status text,checkin_method text,marked_at timestamptz)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_session private.church_attendance_sessions%ROWTYPE;
BEGIN
 SELECT s.* INTO v_session FROM private.church_attendance_sessions s WHERE s.id=p_session_id;
 IF NOT FOUND OR NOT private.can_manage_attendance(v_session.church_id,v_session.group_id,v_session.session_type) THEN
  RAISE EXCEPTION 'Session not found or you are not authorized to view its roster.' USING ERRCODE='42501';
 END IF;
 RETURN QUERY
 WITH roster_ids AS (
   SELECT p.id FROM public.profiles p
    WHERE v_session.group_id IS NULL
      AND private.m2_finance_branch_member_is_active(p.id,v_session.church_id)
   UNION
   SELECT p.id FROM public.group_members gm JOIN public.profiles p ON p.id=gm.user_id
    WHERE v_session.group_id IS NOT NULL AND gm.group_id=v_session.group_id AND gm.status='approved'
      AND private.m2_finance_branch_member_is_active(p.id,v_session.church_id)
   UNION
   SELECT p.id FROM public.groups g JOIN public.profiles p
      ON p.id IN (g.created_by,g.leader_user_id,g.group_admin_user_id)
    WHERE v_session.group_id IS NOT NULL AND g.id=v_session.group_id AND g.church_id=v_session.church_id
      AND private.m2_finance_branch_member_is_active(p.id,v_session.church_id)
 )
 SELECT p.id,
        COALESCE(NULLIF(ci.display_name,''),NULLIF(p.display_name,''),NULLIF(p.full_name,''),'Member'),
        p.role,COALESCE(r.attendance_status,'not_marked'),r.checkin_method,r.marked_at
   FROM roster_ids ids JOIN public.profiles p ON p.id=ids.id
   LEFT JOIN private.chat_identities ci ON ci.user_id=p.id
   LEFT JOIN private.church_attendance_records r ON r.session_id=v_session.id AND r.profile_id=p.id
  ORDER BY COALESCE(NULLIF(ci.display_name,''),NULLIF(p.display_name,''),NULLIF(p.full_name,''),'Member');
END;
$function$;

CREATE OR REPLACE FUNCTION public.attendance_self_checkin(p_session_id uuid,p_checkin_code text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
 v_actor uuid:=auth.uid(); v_session private.church_attendance_sessions%ROWTYPE;
 v_record_id uuid; v_marked_at timestamptz; v_rows integer;
BEGIN
 IF v_actor IS NULL OR p_session_id IS NULL OR p_checkin_code IS NULL
    OR p_checkin_code !~ '^[a-f0-9]{24}$' THEN
  RAISE EXCEPTION 'A valid sign-in, session and check-in code are required.' USING ERRCODE='42501';
 END IF;
 SELECT s.* INTO v_session FROM private.church_attendance_sessions s
  WHERE s.id=p_session_id FOR UPDATE;
 IF NOT FOUND OR v_session.status<>'open' OR v_session.checkin_code_hash IS NULL
    OR v_session.checkin_code_expires_at IS NULL
    OR v_session.checkin_code_expires_at<=pg_catalog.clock_timestamp()
    OR v_session.checkin_opens_at>pg_catalog.clock_timestamp()
    OR v_session.checkin_closes_at<pg_catalog.clock_timestamp()
    OR v_session.checkin_code_hash IS DISTINCT FROM
       pg_catalog.encode(extensions.digest(p_checkin_code,'sha256'),'hex') THEN
  RAISE EXCEPTION 'This check-in code is invalid, expired or outside the session check-in window.' USING ERRCODE='22023';
 END IF;
 IF NOT private.attendance_profile_in_session(p_session_id,v_actor) THEN
  RAISE EXCEPTION 'Your active account is not on this branch or group attendance roster.' USING ERRCODE='42501';
 END IF;
 INSERT INTO private.church_attendance_records(
  session_id,church_id,profile_id,attendance_status,checkin_method,marked_by,marked_at,updated_at
 ) VALUES(
  p_session_id,v_session.church_id,v_actor,'present','qr',v_actor,
  pg_catalog.clock_timestamp(),pg_catalog.clock_timestamp()
 ) ON CONFLICT(session_id,profile_id) DO NOTHING
 RETURNING id,marked_at INTO v_record_id,v_marked_at;
 GET DIAGNOSTICS v_rows=ROW_COUNT;
 IF v_rows=0 THEN
  RETURN pg_catalog.jsonb_build_object('status','already_checked_in','session_id',p_session_id,
    'title',v_session.title,'starts_at',v_session.starts_at);
 END IF;
 INSERT INTO private.church_attendance_audit_log(
  church_id,session_id,record_id,target_profile_id,actor_user_id,action,new_value,reason
 ) VALUES(
  v_session.church_id,p_session_id,v_record_id,v_actor,v_actor,'attendance_marked',
  pg_catalog.jsonb_build_object('attendance_status','present','checkin_method','qr'),
  'Member self check-in using the session code'
 );
 RETURN pg_catalog.jsonb_build_object('status','checked_in','session_id',p_session_id,
   'title',v_session.title,'starts_at',v_session.starts_at,'checked_in_at',v_marked_at);
END;
$function$;

ALTER FUNCTION private.can_manage_attendance(uuid,uuid,text) OWNER TO postgres;
ALTER FUNCTION private.attendance_profile_in_session(uuid,uuid) OWNER TO postgres;
ALTER FUNCTION public.attendance_list_sessions(uuid,timestamptz,timestamptz) OWNER TO postgres;
ALTER FUNCTION public.attendance_get_session_roster(uuid) OWNER TO postgres;
ALTER FUNCTION public.attendance_self_checkin(uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.can_manage_attendance(uuid,uuid,text) FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION private.attendance_profile_in_session(uuid,uuid) FROM PUBLIC,anon,authenticated,service_role;

-- Group membership and group-management authorization.
CREATE OR REPLACE FUNCTION public.is_approved_group_member(p_group_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
 SELECT auth.uid() IS NOT NULL AND p_group_id IS NOT NULL AND EXISTS(
  SELECT 1 FROM public.group_members gm JOIN public.groups g ON g.id=gm.group_id
   WHERE gm.group_id=p_group_id AND gm.user_id=auth.uid() AND gm.status='approved'
     AND private.m2_finance_branch_member_is_active(auth.uid(),g.church_id)
 );
$function$;

CREATE OR REPLACE FUNCTION public.join_group(p_group_id uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_user_id uuid:=auth.uid(); v_church_id uuid; v_instant boolean; v_result text;
BEGIN
 IF v_user_id IS NULL THEN RAISE EXCEPTION 'Authentication required.' USING ERRCODE='42501'; END IF;
 SELECT g.church_id,g.allow_instant_join INTO v_church_id,v_instant
   FROM public.groups g JOIN public.churches c ON c.id=g.church_id
  WHERE g.id=p_group_id AND c.status='approved';
 IF NOT FOUND THEN RAISE EXCEPTION 'Group not found or its church is not approved.' USING ERRCODE='P0002'; END IF;
 IF NOT private.m2_finance_branch_member_is_active(v_user_id,v_church_id) THEN
  RAISE EXCEPTION 'You must be an active member of this branch to join its groups.' USING ERRCODE='42501';
 END IF;
 INSERT INTO public.group_members AS existing(group_id,user_id,status)
 VALUES(p_group_id,v_user_id,CASE WHEN v_instant THEN 'approved' ELSE 'pending' END)
 ON CONFLICT(group_id,user_id) DO UPDATE SET status=
  CASE WHEN existing.status='approved' THEN 'approved' ELSE EXCLUDED.status END;
 SELECT gm.status INTO v_result FROM public.group_members gm
  WHERE gm.group_id=p_group_id AND gm.user_id=v_user_id;
 RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION private.validate_group_assignments()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_leader_name text;
BEGIN
 IF NEW.leader_user_id IS NULL THEN
  IF NULLIF(pg_catalog.btrim(COALESCE(NEW.leader_name,'')),'') IS NOT NULL THEN
   RAISE EXCEPTION 'Choose the group leader from the active members of this branch.' USING ERRCODE='23514';
  END IF;
  NEW.leader_name:=NULL;
 ELSE
  SELECT COALESCE(NULLIF(pg_catalog.btrim(p.display_name),''),NULLIF(pg_catalog.btrim(p.full_name),''))
   INTO v_leader_name FROM public.profiles p
   WHERE p.id=NEW.leader_user_id AND p.role IS DISTINCT FROM 'super_admin'
     AND private.m2_finance_branch_member_is_active(p.id,NEW.church_id);
  IF NOT FOUND OR v_leader_name IS NULL THEN
   RAISE EXCEPTION 'The group leader must be an active member of the same branch.' USING ERRCODE='23514';
  END IF;
  NEW.leader_name:=v_leader_name;
 END IF;
 IF NEW.group_admin_user_id IS NOT NULL AND NOT EXISTS(
  SELECT 1 FROM public.profiles p WHERE p.id=NEW.group_admin_user_id
    AND p.role IS DISTINCT FROM 'super_admin'
    AND private.m2_finance_branch_member_is_active(p.id,NEW.church_id)
 ) THEN
  RAISE EXCEPTION 'The Group Admin must be an active member of the same branch.' USING ERRCODE='23514';
 END IF;
 RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.can_manage_group_membership(p_group_id uuid)
RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_church_id uuid; v_admin uuid;
BEGIN
 IF v_actor IS NULL OR p_group_id IS NULL THEN RETURN false; END IF;
 SELECT g.church_id,g.group_admin_user_id INTO v_church_id,v_admin
  FROM public.groups g WHERE g.id=p_group_id;
 IF NOT FOUND THEN RETURN false; END IF;
 IF public.can_manage_branch_groups(v_church_id) THEN RETURN true; END IF;
 RETURN v_admin=v_actor
    AND private.m2_finance_branch_member_is_active(v_actor,v_church_id)
    AND private.church_has_subscription_entitlement(v_church_id,pg_catalog.statement_timestamp());
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_church_group_members(p_church_id uuid)
RETURNS TABLE(user_id uuid,full_name text,display_name text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
 IF auth.uid() IS NULL OR NOT public.can_manage_branch_groups(p_church_id) THEN
  RAISE EXCEPTION 'Only an authorized Branch Admin may select group leaders and Group Admins.' USING ERRCODE='42501';
 END IF;
 RETURN QUERY
 SELECT p.id,p.full_name,p.display_name FROM public.branch_memberships bm
  JOIN public.profiles p ON p.id=bm.user_id
  WHERE bm.church_id=p_church_id AND p.role IS DISTINCT FROM 'super_admin'
    AND private.m2_finance_branch_member_is_active(p.id,p_church_id)
  ORDER BY COALESCE(NULLIF(p.display_name,''),p.full_name),p.id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_group_member_roster(p_group_id uuid)
RETURNS TABLE(user_id uuid,full_name text,display_name text,avatar_url text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_church_id uuid;
BEGIN
 SELECT g.church_id INTO v_church_id FROM public.groups g WHERE g.id=p_group_id;
 IF NOT FOUND THEN RAISE EXCEPTION 'Group not found.' USING ERRCODE='P0002'; END IF;
 IF NOT public.is_approved_group_member(p_group_id)
    AND NOT private.can_manage_group_membership(p_group_id) THEN
  RAISE EXCEPTION 'You are not authorized to view this group roster.' USING ERRCODE='42501';
 END IF;
 RETURN QUERY
 SELECT p.id,p.full_name,p.display_name,p.avatar_url
  FROM public.group_members gm JOIN public.profiles p ON p.id=gm.user_id
  WHERE gm.group_id=p_group_id AND gm.status='approved'
    AND private.m2_finance_branch_member_is_active(p.id,v_church_id)
  ORDER BY COALESCE(p.display_name,p.full_name);
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_pending_group_requests(p_group_id uuid)
RETURNS TABLE(user_id uuid,full_name text,display_name text,avatar_url text,requested_at timestamptz)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_church_id uuid;
BEGIN
 SELECT g.church_id INTO v_church_id FROM public.groups g WHERE g.id=p_group_id;
 IF NOT FOUND OR NOT private.can_manage_group_membership(p_group_id) THEN
  RAISE EXCEPTION 'You are not authorized to view pending requests for this group.' USING ERRCODE='42501';
 END IF;
 RETURN QUERY
 SELECT p.id,p.full_name,p.display_name,p.avatar_url,gm.created_at
  FROM public.group_members gm JOIN public.profiles p ON p.id=gm.user_id
  WHERE gm.group_id=p_group_id AND gm.status='pending'
    AND private.m2_finance_branch_member_is_active(p.id,v_church_id)
  ORDER BY gm.created_at ASC;
END;
$function$;

CREATE OR REPLACE FUNCTION public.review_group_membership(p_group_id uuid,p_user_id uuid,p_decision text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_church_id uuid;
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Authentication required.' USING ERRCODE='42501'; END IF;
 IF p_decision IS NULL OR p_decision NOT IN ('approved','rejected') THEN
  RAISE EXCEPTION 'Decision must be approved or rejected.' USING ERRCODE='22023';
 END IF;
 IF p_group_id IS NULL OR p_user_id IS NULL THEN
  RAISE EXCEPTION 'A group and member are required.' USING ERRCODE='22023';
 END IF;
 SELECT g.church_id INTO v_church_id FROM public.groups g WHERE g.id=p_group_id;
 IF NOT FOUND OR NOT private.can_manage_group_membership(p_group_id) THEN
  RAISE EXCEPTION 'You are not authorized to manage membership requests for this group.' USING ERRCODE='42501';
 END IF;
 UPDATE public.group_members gm SET status=p_decision
  WHERE gm.group_id=p_group_id AND gm.user_id=p_user_id AND gm.status='pending'
    AND private.m2_finance_branch_member_is_active(gm.user_id,v_church_id);
 RETURN FOUND;
END;
$function$;

ALTER FUNCTION private.validate_group_assignments() OWNER TO postgres;
ALTER FUNCTION private.can_manage_group_membership(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.validate_group_assignments() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION private.can_manage_group_membership(uuid) FROM PUBLIC,anon,authenticated,service_role;

-- Chat and call authorization. Designated group leaders/admins remain group-scoped.
CREATE OR REPLACE FUNCTION public.can_access_group_chat(p_group_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
 SELECT auth.uid() IS NOT NULL AND p_group_id IS NOT NULL AND EXISTS(
  SELECT 1 FROM public.groups g JOIN public.churches c
    ON c.id=g.church_id AND c.status='approved'
  WHERE g.id=p_group_id
    AND private.church_has_subscription_entitlement(g.church_id,pg_catalog.statement_timestamp())
    AND (
      public.is_super_admin()
      OR (
        private.m2_finance_branch_member_is_active(auth.uid(),g.church_id)
        AND (
          EXISTS(SELECT 1 FROM public.group_members gm
            WHERE gm.group_id=g.id AND gm.user_id=auth.uid() AND gm.status='approved')
          OR auth.uid() IN (g.created_by,g.leader_user_id,g.group_admin_user_id)
          OR private.m2_finance_user_has_branch_role(auth.uid(),g.church_id,'branch_admin')
        )
      )
    )
 );
$function$;

CREATE OR REPLACE FUNCTION public.get_group_member_roster_v2(p_group_id uuid)
RETURNS TABLE(user_id uuid,full_name text,display_name text,avatar_url text,chat_avatar_path text,role text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_church_id uuid;
BEGIN
 SELECT g.church_id INTO v_church_id FROM public.groups g
  JOIN public.churches c ON c.id=g.church_id AND c.status='approved'
  WHERE g.id=p_group_id;
 IF auth.uid() IS NULL OR v_church_id IS NULL OR NOT public.can_access_group_chat(p_group_id) THEN
  RAISE EXCEPTION 'You are not authorized to view this group roster.' USING ERRCODE='42501';
 END IF;
 RETURN QUERY
 WITH group_people AS (
  SELECT gm.user_id FROM public.group_members gm
   WHERE gm.group_id=p_group_id AND gm.status='approved'
  UNION
  SELECT designated.user_id FROM public.groups g
   CROSS JOIN LATERAL (VALUES(g.created_by),(g.leader_user_id),(g.group_admin_user_id)) designated(user_id)
   WHERE g.id=p_group_id AND designated.user_id IS NOT NULL
 )
 SELECT p.id,
  CASE WHEN p.role='church_admin' THEN COALESCE(ci.display_name,'Church Admin')
       ELSE COALESCE(ci.display_name,NULLIF(p.display_name,''),NULLIF(p.full_name,''),'Group Member') END,
  CASE WHEN p.role='church_admin' THEN COALESCE(ci.display_name,'Church Admin')
       ELSE COALESCE(ci.display_name,NULLIF(p.display_name,''),NULLIF(p.full_name,''),'Group Member') END,
  CASE WHEN p.role='church_admin' OR ci.avatar_path IS NOT NULL THEN NULL ELSE p.avatar_url END,
  ci.avatar_path,p.role
 FROM group_people gp JOIN public.profiles p ON p.id=gp.user_id
 JOIN public.branch_memberships bm ON bm.user_id=p.id AND bm.church_id=v_church_id
 LEFT JOIN private.chat_identities ci ON ci.user_id=p.id
 WHERE private.m2_finance_branch_member_is_active(p.id,v_church_id)
 ORDER BY CASE WHEN p.role='church_admin' THEN 0 ELSE 1 END,
          COALESCE(ci.display_name,p.display_name,p.full_name);
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_group_message_notification()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_church_id uuid;
BEGIN
 IF NEW.group_id IS NULL THEN RETURN NEW; END IF;
 SELECT g.church_id INTO v_church_id FROM public.groups g
  JOIN public.churches c ON c.id=g.church_id AND c.status='approved'
  WHERE g.id=NEW.group_id;
 IF v_church_id IS NULL OR NOT private.church_has_subscription_entitlement(
    v_church_id,pg_catalog.statement_timestamp()) THEN RETURN NEW; END IF;
 INSERT INTO public.notifications(user_id,title,message,type,is_read)
 SELECT DISTINCT recipient.id,'New group message',
  'There is a new message in your group.','group_message',false
 FROM (
  SELECT gm.user_id FROM public.group_members gm
   WHERE gm.group_id=NEW.group_id AND gm.status='approved'
  UNION
  SELECT designated.user_id FROM public.groups g
   CROSS JOIN LATERAL (VALUES(g.created_by),(g.leader_user_id),(g.group_admin_user_id)) designated(user_id)
   WHERE g.id=NEW.group_id AND designated.user_id IS NOT NULL
 ) group_recipient
 JOIN public.profiles recipient ON recipient.id=group_recipient.user_id
 WHERE recipient.id<>NEW.sender_id
   AND private.m2_finance_branch_member_is_active(recipient.id,v_church_id);
 RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.can_access_group_video_call(p_group_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
 SELECT auth.uid() IS NOT NULL AND p_group_id IS NOT NULL AND EXISTS(
  SELECT 1 FROM public.groups g JOIN public.churches c
    ON c.id=g.church_id AND c.status='approved'
  WHERE g.id=p_group_id
    AND private.church_has_subscription_entitlement(g.church_id,pg_catalog.statement_timestamp())
    AND (public.is_approved_group_member(p_group_id) OR public.can_manage_branch_groups(g.church_id))
 );
$function$;

CREATE OR REPLACE FUNCTION public.can_end_group_video_call(p_session_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
 SELECT auth.uid() IS NOT NULL AND p_session_id IS NOT NULL AND EXISTS(
  SELECT 1 FROM public.group_video_call_sessions s
   WHERE s.id=p_session_id AND s.status='active'
    AND (
      (s.created_by=auth.uid()
       AND private.m2_finance_branch_member_is_active(auth.uid(),s.church_id)
       AND private.church_has_subscription_entitlement(s.church_id,pg_catalog.statement_timestamp()))
      OR public.can_manage_branch_groups(s.church_id)
    )
 );
$function$;

CREATE OR REPLACE FUNCTION public.create_group_video_call(p_group_id uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_church_id uuid; v_church_status text; v_session_id uuid;
BEGIN
 IF v_actor IS NULL OR p_group_id IS NULL THEN
  RAISE EXCEPTION 'Authentication and a group are required.' USING ERRCODE='42501';
 END IF;
 PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('believersmeet-group-call:'||p_group_id::text,0));
 SELECT g.church_id,c.status INTO v_church_id,v_church_status
  FROM public.groups g JOIN public.churches c ON c.id=g.church_id
  WHERE g.id=p_group_id FOR UPDATE OF g;
 IF NOT FOUND OR v_church_status IS DISTINCT FROM 'approved' THEN
  RAISE EXCEPTION 'The group or its church is not available.' USING ERRCODE='P0002';
 END IF;
 IF NOT public.can_access_group_video_call(p_group_id) THEN
  RAISE EXCEPTION 'Only active members of this branch group or its Branch Admin may start a group call.' USING ERRCODE='42501';
 END IF;
 UPDATE public.group_video_call_sessions SET status='expired'
  WHERE group_id=p_group_id AND status='active' AND expires_at<=pg_catalog.clock_timestamp();
 IF EXISTS(SELECT 1 FROM public.group_video_call_sessions s
   WHERE s.group_id=p_group_id AND s.status='active' AND s.expires_at>pg_catalog.clock_timestamp()) THEN
  RAISE EXCEPTION 'A group video call is already active. Join the existing call instead.' USING ERRCODE='23505';
 END IF;
 INSERT INTO public.group_video_call_sessions(church_id,group_id,created_by,status,expires_at)
 VALUES(v_church_id,p_group_id,v_actor,'active',pg_catalog.clock_timestamp()+interval '2 hours')
 RETURNING id INTO v_session_id;
 RETURN v_session_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.end_group_video_call(p_session_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_actor uuid:=auth.uid(); v_status text;
BEGIN
 IF v_actor IS NULL OR p_session_id IS NULL THEN
  RAISE EXCEPTION 'Authentication and a call session are required.' USING ERRCODE='42501';
 END IF;
 SELECT s.status INTO v_status FROM public.group_video_call_sessions s WHERE s.id=p_session_id FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Group video call session was not found.' USING ERRCODE='P0002'; END IF;
 IF v_status<>'active' THEN RETURN; END IF;
 IF NOT public.can_end_group_video_call(p_session_id) THEN
  RAISE EXCEPTION 'Only the active call host or an authorized Branch Admin can end this group call.' USING ERRCODE='42501';
 END IF;
 UPDATE public.group_video_call_sessions SET status='ended',ended_at=pg_catalog.clock_timestamp(),ended_by=v_actor
  WHERE id=p_session_id AND status='active';
END;
$function$;

ALTER FUNCTION private.validate_group_assignments() OWNER TO postgres;
ALTER FUNCTION private.can_manage_group_membership(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.validate_group_assignments() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION private.can_manage_group_membership(uuid) FROM PUBLIC,anon,authenticated,service_role;

-- Preserve the existing RPC entry points and authenticated-only execution grants.
ALTER FUNCTION public.is_approved_group_member(uuid) OWNER TO postgres;
ALTER FUNCTION public.join_group(uuid) OWNER TO postgres;
ALTER FUNCTION public.get_church_group_members(uuid) OWNER TO postgres;
ALTER FUNCTION public.get_group_member_roster(uuid) OWNER TO postgres;
ALTER FUNCTION public.get_pending_group_requests(uuid) OWNER TO postgres;
ALTER FUNCTION public.review_group_membership(uuid,uuid,text) OWNER TO postgres;
ALTER FUNCTION public.can_access_group_chat(uuid) OWNER TO postgres;
ALTER FUNCTION public.get_group_member_roster_v2(uuid) OWNER TO postgres;
ALTER FUNCTION public.create_group_message_notification() OWNER TO postgres;
ALTER FUNCTION public.can_access_group_video_call(uuid) OWNER TO postgres;
ALTER FUNCTION public.can_end_group_video_call(uuid) OWNER TO postgres;
ALTER FUNCTION public.create_group_video_call(uuid) OWNER TO postgres;
ALTER FUNCTION public.end_group_video_call(uuid) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.is_approved_group_member(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.is_approved_group_member(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.join_group(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.join_group(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.get_church_group_members(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_church_group_members(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.get_group_member_roster(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_group_member_roster(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.get_pending_group_requests(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_pending_group_requests(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.review_group_membership(uuid,uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.review_group_membership(uuid,uuid,text) TO authenticated;
REVOKE ALL ON FUNCTION public.can_access_group_chat(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.can_access_group_chat(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.get_group_member_roster_v2(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_group_member_roster_v2(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.can_access_group_video_call(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.can_access_group_video_call(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.can_end_group_video_call(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.can_end_group_video_call(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.create_group_video_call(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.create_group_video_call(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.end_group_video_call(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.end_group_video_call(uuid) TO authenticated;

-- RLS now uses branch membership/roles, never the legacy primary profile church.
DROP POLICY IF EXISTS groups_select_approved_church ON public.groups;
CREATE POLICY groups_select_approved_church ON public.groups FOR SELECT TO authenticated
USING (
 EXISTS(SELECT 1 FROM public.churches c WHERE c.id=groups.church_id AND c.status='approved')
 AND (public.is_active_branch_member(groups.church_id) OR public.can_manage_branch_groups(groups.church_id))
);

DROP POLICY IF EXISTS groups_insert_church_manager ON public.groups;
CREATE POLICY groups_insert_church_manager ON public.groups FOR INSERT TO authenticated
WITH CHECK (public.can_manage_branch_groups(church_id) AND created_by=(SELECT auth.uid()));

DROP POLICY IF EXISTS groups_update_church_manager ON public.groups;
CREATE POLICY groups_update_church_manager ON public.groups FOR UPDATE TO authenticated
USING(public.can_manage_branch_groups(church_id))
WITH CHECK(public.can_manage_branch_groups(church_id));

DROP POLICY IF EXISTS groups_delete_church_manager ON public.groups;
CREATE POLICY groups_delete_church_manager ON public.groups FOR DELETE TO authenticated
USING(public.can_manage_branch_groups(church_id));

DROP POLICY IF EXISTS group_members_select_own ON public.group_members;
CREATE POLICY group_members_select_own ON public.group_members FOR SELECT TO authenticated
USING (
 user_id=(SELECT auth.uid())
 AND EXISTS(SELECT 1 FROM public.groups g
  WHERE g.id=group_members.group_id AND public.is_active_branch_member(g.church_id))
);

DROP POLICY IF EXISTS group_members_delete_own_or_manager ON public.group_members;
CREATE POLICY group_members_delete_own_or_manager ON public.group_members FOR DELETE TO authenticated
USING (
 (user_id=(SELECT auth.uid()) AND EXISTS(SELECT 1 FROM public.groups g
   WHERE g.id=group_members.group_id AND public.is_active_branch_member(g.church_id)))
 OR EXISTS(SELECT 1 FROM public.groups g
   WHERE g.id=group_members.group_id AND public.can_manage_branch_groups(g.church_id))
);

DROP POLICY IF EXISTS group_messages_select_members ON public.messages;
CREATE POLICY group_messages_select_members ON public.messages FOR SELECT TO authenticated
USING(group_id IS NOT NULL AND public.can_access_group_chat(group_id));

DROP POLICY IF EXISTS group_messages_insert_members ON public.messages;
CREATE POLICY group_messages_insert_members ON public.messages FOR INSERT TO authenticated
WITH CHECK(group_id IS NOT NULL AND sender_id=(SELECT auth.uid()) AND public.can_access_group_chat(group_id));

DROP POLICY IF EXISTS group_video_call_members_read ON public.group_video_call_sessions;
CREATE POLICY group_video_call_members_read ON public.group_video_call_sessions FOR SELECT TO authenticated
USING(public.can_access_group_video_call(group_id) OR public.can_manage_branch_groups(church_id));

-- Retain direct voice-message rules and route group voice files through the same
-- current branch-scoped group-chat authorization used by the app.
DROP POLICY IF EXISTS chat_voice_messages_upload_authorized ON storage.objects;
CREATE POLICY chat_voice_messages_upload_authorized ON storage.objects FOR INSERT TO authenticated
WITH CHECK (
 bucket_id='chat-voice-messages'
 AND CASE
  WHEN (storage.foldername(storage.objects.name))[1]='direct'
   AND (storage.foldername(storage.objects.name))[2]=(SELECT auth.uid())::text
   AND (storage.foldername(storage.objects.name))[3] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
   AND (storage.foldername(storage.objects.name))[4] IN ('general','finance')
  THEN private.can_access_chat_voice_direct_message(
   (storage.foldername(storage.objects.name))[2]::uuid,
   (storage.foldername(storage.objects.name))[3]::uuid,
   (storage.foldername(storage.objects.name))[4])
  WHEN (storage.foldername(storage.objects.name))[1]='groups'
   AND (storage.foldername(storage.objects.name))[2] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
   AND (storage.foldername(storage.objects.name))[3]=(SELECT auth.uid())::text
  THEN public.can_access_group_chat((storage.foldername(storage.objects.name))[2]::uuid)
  ELSE false
 END
);

DROP POLICY IF EXISTS chat_voice_messages_read_authorized ON storage.objects;
CREATE POLICY chat_voice_messages_read_authorized ON storage.objects FOR SELECT TO authenticated
USING (
 bucket_id='chat-voice-messages'
 AND CASE
  WHEN (storage.foldername(storage.objects.name))[1]='direct'
   AND (storage.foldername(storage.objects.name))[2] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
   AND (storage.foldername(storage.objects.name))[3] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
   AND (storage.foldername(storage.objects.name))[4] IN ('general','finance')
  THEN private.can_access_chat_voice_direct_message(
   (storage.foldername(storage.objects.name))[2]::uuid,
   (storage.foldername(storage.objects.name))[3]::uuid,
   (storage.foldername(storage.objects.name))[4])
  WHEN (storage.foldername(storage.objects.name))[1]='groups'
   AND (storage.foldername(storage.objects.name))[2] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  THEN public.can_access_group_chat((storage.foldername(storage.objects.name))[2]::uuid)
  ELSE false
 END
);

COMMIT;
