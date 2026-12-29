\set ON_ERROR_STOP on
CREATE ROLE authenticated NOLOGIN;
CREATE ROLE anon NOLOGIN;
CREATE ROLE service_role NOLOGIN;
CREATE SCHEMA auth;
CREATE SCHEMA private;
CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE
AS $$ SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub',true),'')::uuid $$;

CREATE TABLE public.churches(id uuid PRIMARY KEY,status text NOT NULL,name text NOT NULL);
CREATE TABLE public.church_directory(id uuid PRIMARY KEY,name text NOT NULL);
CREATE TABLE public.profiles(
 id uuid PRIMARY KEY,church_id uuid,role text,status text NOT NULL,is_blocked boolean NOT NULL DEFAULT false,
 is_approved boolean NOT NULL DEFAULT false,full_name text,display_name text,email text,username text,
 church text,phone text
);
CREATE TABLE public.branch_memberships(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),organization_id uuid,church_id uuid NOT NULL,user_id uuid NOT NULL,
 membership_status text NOT NULL,profile_status_snapshot text NOT NULL,profile_is_blocked_snapshot boolean NOT NULL,
 is_approved boolean NOT NULL DEFAULT false
);
CREATE TABLE public.branch_role_assignments(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),organization_id uuid,church_id uuid NOT NULL,user_id uuid NOT NULL,
 role_code text NOT NULL,assignment_status text NOT NULL,revoked_at timestamptz,assignment_source text
);
CREATE TABLE public.events(
 id uuid PRIMARY KEY,church_id uuid,host_church_id uuid,invited_church_ids uuid[] NOT NULL DEFAULT '{}',
 created_by uuid,user_id uuid,title text,event_date timestamptz
);
CREATE TABLE public.event_invitations(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),event_id uuid NOT NULL,member_id uuid NOT NULL,status text NOT NULL
);
CREATE TABLE public.volunteer_roster(
 id uuid PRIMARY KEY,church_id uuid NOT NULL,title text,event_date date,description text,
 assigned_user_id uuid,created_at timestamptz NOT NULL DEFAULT now(),event_id uuid,
 max_capacity integer,is_active boolean NOT NULL DEFAULT true,is_archived boolean NOT NULL DEFAULT false
);
CREATE TABLE public.volunteer_signups(
 id uuid PRIMARY KEY,slot_id uuid NOT NULL,user_id uuid NOT NULL,full_name text,user_email text,email text,
 phone text,created_at timestamptz NOT NULL DEFAULT now(),slot_title text,slot_name text
);

CREATE OR REPLACE FUNCTION private.church_has_subscription_entitlement(p_church_id uuid,p_at timestamptz)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$ SELECT EXISTS(SELECT 1 FROM public.churches c WHERE c.id=p_church_id AND c.status='approved') $$;

CREATE OR REPLACE FUNCTION public.is_super_admin()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$ SELECT EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.role IN ('super_admin','super-admin') AND p.status='active' AND NOT p.is_blocked) $$;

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

CREATE OR REPLACE FUNCTION public.can_manage_church_content(p_church_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 SELECT p_church_id IS NOT NULL AND EXISTS(
  SELECT 1 FROM public.profiles p JOIN public.churches c ON c.id=p.church_id
   WHERE p.id=auth.uid() AND p.church_id=p_church_id AND p.role='church_admin'
     AND p.status='active' AND NOT p.is_blocked AND c.status='approved'
 )
$$;

CREATE OR REPLACE FUNCTION public.is_approved_public_church(p_church_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$ SELECT EXISTS(SELECT 1 FROM public.churches c WHERE c.id=p_church_id AND c.status='approved') $$;

CREATE FUNCTION public.can_manage_event(uuid) RETURNS boolean LANGUAGE sql AS $$ SELECT false $$;
CREATE FUNCTION public.can_create_event(uuid,uuid,uuid,uuid) RETURNS boolean LANGUAGE sql AS $$ SELECT false $$;
CREATE FUNCTION public.can_view_event(uuid) RETURNS boolean LANGUAGE sql AS $$ SELECT false $$;
CREATE FUNCTION public.search_event_ticket_members(uuid,text)
RETURNS TABLE(member_id uuid,full_name text,email text,username text,church_name text)
LANGUAGE sql AS $$ SELECT NULL::uuid,NULL::text,NULL::text,NULL::text,NULL::text WHERE false $$;
CREATE FUNCTION public.get_admin_volunteer_roster(uuid)
RETURNS TABLE(id uuid,title text,event_date date,description text,assigned_user_id uuid,created_at timestamptz,event_id uuid,church_id uuid,max_capacity integer,is_active boolean)
LANGUAGE sql AS $$ SELECT NULL::uuid,NULL::text,NULL::date,NULL::text,NULL::uuid,NULL::timestamptz,NULL::uuid,NULL::uuid,NULL::integer,NULL::boolean WHERE false $$;
CREATE FUNCTION public.get_admin_church_volunteer_signups(uuid)
RETURNS TABLE(id uuid,slot_id uuid,user_id uuid,full_name text,user_email text,phone text,created_at timestamptz,slot_title text,slot_name text)
LANGUAGE sql AS $$ SELECT NULL::uuid,NULL::uuid,NULL::uuid,NULL::text,NULL::text,NULL::text,NULL::timestamptz,NULL::text,NULL::text WHERE false $$;
CREATE FUNCTION public.get_admin_slot_volunteer_signups(uuid)
RETURNS TABLE(id uuid,slot_id uuid,user_id uuid,full_name text,user_email text,phone text,created_at timestamptz,slot_title text,slot_name text)
LANGUAGE sql AS $$ SELECT NULL::uuid,NULL::uuid,NULL::uuid,NULL::text,NULL::text,NULL::text,NULL::timestamptz,NULL::text,NULL::text WHERE false $$;

ALTER TABLE public.volunteer_roster ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.volunteer_signups ENABLE ROW LEVEL SECURITY;
CREATE POLICY volunteer_roster_anon_active_select ON public.volunteer_roster FOR SELECT TO anon
USING(church_id IS NOT NULL AND is_active IS TRUE AND public.is_approved_public_church(church_id));
CREATE POLICY volunteer_roster_authenticated_select ON public.volunteer_roster FOR SELECT TO authenticated
USING(church_id IS NOT NULL AND ((is_active IS TRUE AND is_archived IS FALSE AND
 (event_date IS NULL OR event_date >= (statement_timestamp() AT TIME ZONE 'Africa/Kampala')::date)
 AND public.is_approved_public_church(church_id)) OR false));
CREATE POLICY volunteer_roster_manager_insert ON public.volunteer_roster FOR INSERT TO authenticated
WITH CHECK(church_id IS NOT NULL AND false);
CREATE POLICY volunteer_roster_manager_delete ON public.volunteer_roster FOR DELETE TO authenticated
USING(church_id IS NOT NULL AND false);
CREATE POLICY volunteer_signups_own_select ON public.volunteer_signups FOR SELECT TO authenticated
USING(user_id=(SELECT auth.uid()));
CREATE POLICY volunteer_signups_manager_select ON public.volunteer_signups FOR SELECT TO authenticated
USING(false);
CREATE POLICY volunteer_signups_own_insert ON public.volunteer_signups FOR INSERT TO authenticated
WITH CHECK(user_id=(SELECT auth.uid()));
CREATE POLICY volunteer_signups_own_delete ON public.volunteer_signups FOR DELETE TO authenticated
USING(user_id=(SELECT auth.uid()));

GRANT USAGE ON SCHEMA auth,private TO authenticated;
GRANT EXECUTE ON FUNCTION auth.uid() TO authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON public.volunteer_roster,public.volunteer_signups TO authenticated;
GRANT SELECT ON public.profiles,public.churches,public.church_directory,public.branch_memberships,public.branch_role_assignments,
 public.events,public.event_invitations TO authenticated;

INSERT INTO public.churches(id,status,name) VALUES
 ('00000000-0000-0000-0000-000000000001','approved','Alpha Church'),
 ('00000000-0000-0000-0000-000000000002','approved','Beta Church');
INSERT INTO public.church_directory(id,name) VALUES
 ('00000000-0000-0000-0000-000000000001','Alpha Church'),
 ('00000000-0000-0000-0000-000000000002','Beta Church');

INSERT INTO public.profiles(id,church_id,role,status,is_blocked,is_approved,full_name,display_name,email,username,church,phone) VALUES
 ('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000001','member','active',false,true,'Beta Event Manager','Beta Event Manager','manager@beta.test','betamanager','Alpha Church','+256700000001'),
 ('10000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000002','member','active',false,true,'Beta Pointer Only','Beta Pointer Only','pointer@beta.test','pointeronly','Beta Church','+256700000002'),
 ('10000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-000000000001','church_admin','active',false,true,'Alpha Church Admin','Alpha Admin','alphaadmin@alpha.test','alphaadmin','Alpha Church','+256700000003'),
 ('10000000-0000-0000-0000-000000000004',NULL,'super_admin','active',false,true,'Platform Admin','Platform Admin','super@platform.test','platformadmin',NULL,'+256700000004'),
 ('10000000-0000-0000-0000-000000000005','00000000-0000-0000-0000-000000000001','member','active',false,true,'Invited Member','Invited Member','invited@alpha.test','invitedmember','Alpha Church','+256700000005'),
 ('10000000-0000-0000-0000-000000000006','00000000-0000-0000-0000-000000000001','member','active',false,true,'Beta Member','Beta Member','betamember@beta.test','betamember','Alpha Church','+256700000006');

INSERT INTO public.branch_memberships(church_id,user_id,membership_status,profile_status_snapshot,profile_is_blocked_snapshot,is_approved) VALUES
 ('00000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','active','active',false,true),
 ('00000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000006','active','active',false,true),
 ('00000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000003','active','active',false,true);
INSERT INTO public.branch_role_assignments(church_id,user_id,role_code,assignment_status,assignment_source) VALUES
 ('00000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','event_manager','active','administrator_assignment'),
 ('00000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000006','branch_admin','active','administrator_assignment');

INSERT INTO public.events(id,church_id,host_church_id,invited_church_ids,created_by,user_id,title,event_date) VALUES
 ('20000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002',NULL,'{}',
  '10000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','Beta Worship Night',now()+interval '3 days'),
 ('20000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000001',NULL,'{}',
  '10000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000003','Alpha Bible Study',now()+interval '4 days'),
 ('20000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002','{}',
  '10000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000003','Alpha hosted by Beta',now()+interval '5 days'),
 ('20000000-0000-0000-0000-000000000004',NULL,NULL,'{}',
  '10000000-0000-0000-0000-000000000004','10000000-0000-0000-0000-000000000004','Global Event',now()+interval '6 days'),
 ('20000000-0000-0000-0000-000000000005','00000000-0000-0000-0000-000000000002',NULL,'{}',
  '10000000-0000-0000-0000-000000000006','10000000-0000-0000-0000-000000000006','Invited Beta Event',now()+interval '7 days');

INSERT INTO public.event_invitations(event_id,member_id,status) VALUES
 ('20000000-0000-0000-0000-000000000005','10000000-0000-0000-0000-000000000005','invited');

INSERT INTO public.volunteer_roster(id,church_id,title,event_date,description,event_id,max_capacity,is_active,is_archived) VALUES
 ('30000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002','Beta Event Ushers',CURRENT_DATE+3,'Support Beta event attendees.','20000000-0000-0000-0000-000000000001',10,true,false),
 ('30000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000001','Alpha Event Greeters',CURRENT_DATE+4,'Welcome Alpha attendees.','20000000-0000-0000-0000-000000000002',8,true,false);

INSERT INTO public.volunteer_signups(id,slot_id,user_id,full_name,user_email,created_at,slot_title,slot_name) VALUES
 ('40000000-0000-0000-0000-000000000001','30000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000006','Beta Member','betamember@beta.test',now(),'Ushers','Beta Ushers'),
 ('40000000-0000-0000-0000-000000000002','30000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000003','Alpha Admin','alphaadmin@alpha.test',now(),'Greeters','Alpha Greeters');

\ir ../supabase/migrations/20261229270000_m2_branch_scoped_event_authorization.sql

DO $f2a_tests$
DECLARE
 v_alpha uuid:='00000000-0000-0000-0000-000000000001';
 v_beta uuid:='00000000-0000-0000-0000-000000000002';
 v_event_beta uuid:='20000000-0000-0000-0000-000000000001';
 v_event_alpha uuid:='20000000-0000-0000-0000-000000000002';
 v_host_beta uuid:='20000000-0000-0000-0000-000000000003';
 v_invited_event uuid:='20000000-0000-0000-0000-000000000005';
 v_manager uuid:='10000000-0000-0000-0000-000000000001';
 v_pointer_only uuid:='10000000-0000-0000-0000-000000000002';
 v_legacy_admin uuid:='10000000-0000-0000-0000-000000000003';
 v_super uuid:='10000000-0000-0000-0000-000000000004';
 v_invited uuid:='10000000-0000-0000-0000-000000000005';
 v_beta_member uuid:='10000000-0000-0000-0000-000000000006';
 n bigint;
BEGIN
 PERFORM set_config('request.jwt.claim.sub',v_manager::text,false);
 IF NOT public.can_manage_branch_events(v_beta)
    OR public.can_manage_branch_events(v_alpha)
    OR NOT public.can_manage_event(v_event_beta)
    OR NOT public.can_manage_event(v_host_beta)
    OR public.can_manage_event(v_event_alpha) THEN
  RAISE EXCEPTION 'Beta Event Manager authority was not scoped to Beta-owned/hosted events.';
 END IF;
 IF NOT public.can_create_event(v_beta,NULL,v_manager,v_manager)
    OR public.can_create_event(v_alpha,NULL,v_manager,v_manager)
    OR public.can_create_event(v_beta,v_alpha,v_manager,v_manager)
    OR public.can_create_event(v_beta,NULL,v_pointer_only,v_manager) THEN
  RAISE EXCEPTION 'Branch event creation failed exact branch or authenticated ownership checks.';
 END IF;
 SELECT pg_catalog.count(*) INTO n FROM public.list_my_event_management_branches();
 IF n<>1 OR NOT EXISTS(
   SELECT 1 FROM public.list_my_event_management_branches()
    WHERE church_id=v_beta AND NOT is_primary AND role_codes @> ARRAY['event_manager']
 ) THEN
  RAISE EXCEPTION 'Event Manager branch selector listed the wrong branches.';
 END IF;
 IF public.can_view_event(v_event_alpha) OR NOT public.can_view_event(v_event_beta)
    OR NOT public.can_view_event(v_invited_event) THEN
  RAISE EXCEPTION 'Branch event visibility did not use exact memberships and preserve individual invitation access.';
 END IF;
 SELECT pg_catalog.count(*) INTO n FROM public.search_event_ticket_members(v_event_beta,'Beta');
 IF n<>2 THEN RAISE EXCEPTION 'Venue-ticket member lookup failed to include cross-primary Beta members; got %.',n; END IF;

 PERFORM set_config('request.jwt.claim.sub',v_pointer_only::text,false);
 IF public.can_manage_branch_events(v_beta) OR public.can_manage_event(v_event_beta)
    OR public.can_create_event(v_beta,NULL,v_pointer_only,v_pointer_only)
    OR public.can_view_event(v_event_beta) THEN
  RAISE EXCEPTION 'A profile pointer alone granted Beta event authority without membership.';
 END IF;
 IF public.can_view_event(v_invited_event) THEN
  RAISE EXCEPTION 'A non-invited user unexpectedly saw an individually invited-only event.';
 END IF;

 PERFORM set_config('request.jwt.claim.sub',v_legacy_admin::text,false);
 IF NOT public.can_manage_event(v_event_alpha)
    OR public.can_manage_event(v_event_beta)
    OR NOT public.can_create_event(v_alpha,NULL,v_legacy_admin,v_legacy_admin) THEN
  RAISE EXCEPTION 'Legacy primary-branch Church Admin compatibility was not retained.';
 END IF;
 SELECT pg_catalog.count(*) INTO n FROM public.get_admin_volunteer_roster(v_alpha);
 IF n<>1 THEN RAISE EXCEPTION 'Legacy Alpha Church Admin cannot read its Alpha volunteer roster.'; END IF;
 IF (SELECT pg_catalog.count(*) FROM public.get_admin_volunteer_roster(v_beta))<>0 THEN
  RAISE EXCEPTION 'Legacy Alpha Church Admin was given Beta volunteer roster access.';
 END IF;

 PERFORM set_config('request.jwt.claim.sub',v_super::text,false);
 IF NOT public.can_manage_event(v_event_beta) OR NOT public.can_manage_event(v_event_alpha)
    OR NOT public.can_create_event(v_beta,NULL,v_super,v_super) THEN
  RAISE EXCEPTION 'Super Admin platform event authority was not preserved.';
 END IF;
 IF (SELECT pg_catalog.count(*) FROM public.get_admin_volunteer_roster(NULL))<>2 THEN
  RAISE EXCEPTION 'Super Admin cannot view the complete volunteer roster.';
 END IF;

 PERFORM set_config('request.jwt.claim.sub',v_invited::text,false);
 IF NOT public.can_view_event(v_invited_event) THEN
  RAISE EXCEPTION 'An explicitly invited active member cannot view their invitation-only event.';
 END IF;

 PERFORM set_config('request.jwt.claim.sub',v_manager::text,false);
 IF (SELECT pg_catalog.count(*) FROM public.get_admin_volunteer_roster(v_beta))<>1
    OR (SELECT pg_catalog.count(*) FROM public.get_admin_church_volunteer_signups(v_beta))<>1
    OR (SELECT pg_catalog.count(*) FROM public.get_admin_slot_volunteer_signups('30000000-0000-0000-0000-000000000001'))<>1 THEN
  RAISE EXCEPTION 'Branch Event Manager volunteer roster/signup RPCs did not return the exact Beta scope.';
 END IF;
END;
$f2a_tests$;

GRANT EXECUTE ON FUNCTION public.can_manage_branch_events(uuid),public.can_manage_event(uuid),
 public.can_create_event(uuid,uuid,uuid,uuid),public.can_view_event(uuid),
 public.search_event_ticket_members(uuid,text),public.list_my_event_management_branches(),
 public.get_admin_volunteer_roster(uuid),public.get_admin_church_volunteer_signups(uuid),
 public.get_admin_slot_volunteer_signups(uuid) TO authenticated;
GRANT SELECT,INSERT,DELETE ON public.volunteer_roster TO authenticated;
GRANT SELECT ON public.volunteer_signups TO authenticated;

BEGIN;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',true);
DO $volunteer_manager_rls$
BEGIN
 INSERT INTO public.volunteer_roster(id,church_id,title,event_date,is_active,is_archived)
 VALUES('30000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-000000000002',
        'Beta Event Manager Added Slot',CURRENT_DATE+5,true,false);
 IF NOT EXISTS(SELECT 1 FROM public.volunteer_roster WHERE id='30000000-0000-0000-0000-000000000003') THEN
  RAISE EXCEPTION 'Beta Event Manager cannot create a volunteer slot in Beta.';
 END IF;
 DELETE FROM public.volunteer_roster WHERE id='30000000-0000-0000-0000-000000000003';
END;
$volunteer_manager_rls$;
RESET ROLE;
ROLLBACK;

BEGIN;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000002',true);
DO $volunteer_pointer_only$
BEGIN
 BEGIN
  INSERT INTO public.volunteer_roster(id,church_id,title,event_date,is_active,is_archived)
  VALUES('30000000-0000-0000-0000-000000000004','00000000-0000-0000-0000-000000000002',
         'Unauthorized Pointer Slot',CURRENT_DATE+5,true,false);
  RAISE EXCEPTION 'Profile church pointer without branch membership allowed volunteer roster creation.';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
END;
$volunteer_pointer_only$;
RESET ROLE;
ROLLBACK;
