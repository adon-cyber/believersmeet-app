\set ON_ERROR_STOP on
CREATE ROLE authenticated NOLOGIN;
CREATE ROLE anon NOLOGIN;
CREATE ROLE service_role NOLOGIN;
CREATE SCHEMA auth;
CREATE SCHEMA private;
CREATE SCHEMA storage;
CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid LANGUAGE sql STABLE
AS $$ SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub',true),'')::uuid $$;
CREATE TABLE storage.buckets(
 id text PRIMARY KEY,name text NOT NULL,public boolean NOT NULL DEFAULT false,
 file_size_limit bigint,allowed_mime_types text[]
);
CREATE TABLE storage.objects(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),bucket_id text NOT NULL,name text NOT NULL
);
ALTER TABLE storage.objects ENABLE ROW LEVEL SECURITY;
CREATE TABLE auth.users(id uuid PRIMARY KEY);

CREATE TABLE public.churches(id uuid PRIMARY KEY,name text NOT NULL,status text NOT NULL);
CREATE TABLE public.profiles(
 id uuid PRIMARY KEY,church_id uuid,role text NOT NULL,status text NOT NULL,is_blocked boolean NOT NULL DEFAULT false,
 is_approved boolean NOT NULL DEFAULT false,full_name text,display_name text,email text,username text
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
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),title text NOT NULL,description text,event_date timestamptz NOT NULL,
 location text,created_at timestamptz NOT NULL DEFAULT now(),church_id uuid,category text,image_url text,
 host_church_id uuid,invited_church_ids uuid[] NOT NULL DEFAULT '{}',coupon_color text,user_id uuid,
 created_by uuid,pricing_type text,ticket_price numeric,currency_code text,capacity integer
);
CREATE TABLE public.accounting_church_currencies(
 church_id uuid NOT NULL,currency_code text NOT NULL,is_enabled boolean NOT NULL DEFAULT true
);
CREATE TABLE public.accounting_currency_catalog(
 currency_code text PRIMARY KEY,currency_name text NOT NULL,minor_unit_exponent smallint,
 iso_item_type text NOT NULL DEFAULT 'currency',is_fund boolean NOT NULL DEFAULT false,
 is_current boolean NOT NULL DEFAULT true,is_platform_supported boolean NOT NULL DEFAULT true,
 valid_from date,valid_to date
);
CREATE TABLE public.accounting_settings(church_id uuid PRIMARY KEY,functional_currency text NOT NULL);
CREATE TABLE private.event_drafts(
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),church_id uuid,created_by uuid NOT NULL REFERENCES auth.users(id),
 payload jsonb NOT NULL DEFAULT '{}'::jsonb,created_at timestamptz NOT NULL DEFAULT now(),
 updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE OR REPLACE FUNCTION private.church_has_subscription_entitlement(p_church_id uuid,p_at timestamptz)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$ SELECT EXISTS(SELECT 1 FROM public.churches c WHERE c.id=p_church_id AND c.status='approved') $$;
CREATE OR REPLACE FUNCTION public.is_super_admin()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$ SELECT EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.role='super_admin' AND p.status='active' AND NOT p.is_blocked) $$;
CREATE OR REPLACE FUNCTION private.m2_finance_branch_member_is_active(p_user_id uuid,p_church_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 SELECT EXISTS(
  SELECT 1 FROM public.profiles p
  JOIN public.churches c ON c.id=p_church_id
  JOIN public.branch_memberships bm ON bm.user_id=p.id AND bm.church_id=c.id
  WHERE p.id=p_user_id AND p.status='active' AND NOT p.is_blocked AND c.status='approved'
    AND bm.membership_status='active' AND bm.profile_status_snapshot='active'
    AND bm.profile_is_blocked_snapshot IS FALSE AND bm.is_approved IS TRUE
 )
$$;
CREATE OR REPLACE FUNCTION private.m2_finance_user_has_branch_role(p_user_id uuid,p_church_id uuid,p_role_code text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 SELECT private.m2_finance_branch_member_is_active(p_user_id,p_church_id)
  AND EXISTS(SELECT 1 FROM public.branch_role_assignments r WHERE r.user_id=p_user_id
   AND r.church_id=p_church_id AND r.role_code=p_role_code AND r.assignment_status='active' AND r.revoked_at IS NULL)
$$;
CREATE OR REPLACE FUNCTION public.can_manage_church_content(p_church_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 SELECT EXISTS(SELECT 1 FROM public.profiles p JOIN public.churches c ON c.id=p.church_id
  WHERE p.id=auth.uid() AND p.church_id=p_church_id AND p.role='church_admin'
    AND p.status='active' AND NOT p.is_blocked AND c.status='approved')
$$;
CREATE OR REPLACE FUNCTION public.can_manage_branch_events(p_church_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 SELECT p_church_id IS NOT NULL
  AND EXISTS(SELECT 1 FROM public.churches c WHERE c.id=p_church_id AND c.status='approved')
  AND (
   public.is_super_admin()
   OR (
    private.m2_finance_branch_member_is_active(auth.uid(),p_church_id)
    AND EXISTS(SELECT 1 FROM public.branch_memberships bm WHERE bm.user_id=auth.uid()
      AND bm.church_id=p_church_id AND bm.is_approved IS TRUE AND bm.membership_status='active')
    AND (private.m2_finance_user_has_branch_role(auth.uid(),p_church_id,'branch_admin')
      OR private.m2_finance_user_has_branch_role(auth.uid(),p_church_id,'event_manager'))
    AND private.church_has_subscription_entitlement(p_church_id,statement_timestamp())
   )
   OR EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.church_id=p_church_id
     AND p.role='admin' AND p.status='active' AND NOT p.is_blocked AND p.is_approved)
   OR public.can_manage_church_content(p_church_id)
  )
$$;
CREATE OR REPLACE FUNCTION public.can_create_event(p_church_id uuid,p_host_church_id uuid,p_created_by uuid,p_user_id uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $$
 SELECT public.is_super_admin()
 OR (
  auth.uid() IS NOT NULL AND p_church_id IS NOT NULL
  AND (p_host_church_id IS NULL OR p_host_church_id=p_church_id)
  AND (p_created_by IS NULL OR p_created_by=auth.uid())
  AND (p_user_id IS NULL OR p_user_id=auth.uid())
  AND (
   public.can_manage_branch_events(p_church_id)
   OR EXISTS(SELECT 1 FROM public.profiles p WHERE p.id=auth.uid() AND p.church_id=p_church_id
     AND p.role='admin' AND p.status='active' AND NOT p.is_blocked AND p.is_approved)
   OR public.can_manage_church_content(p_church_id)
  )
 )
$$;
CREATE FUNCTION public.list_my_event_management_branches()
RETURNS TABLE(church_id uuid,church_name text,is_primary boolean,role_codes text[])
LANGUAGE sql AS $$ SELECT NULL::uuid,NULL::text,false,ARRAY[]::text[] WHERE false $$;

-- Existence-only compatibility signatures required by the migration preflight.
CREATE FUNCTION public.create_event_secure(text,text,timestamptz,text,text,text,text,text,numeric,text)
RETURNS uuid LANGUAGE sql AS $$ SELECT NULL::uuid $$;
CREATE FUNCTION public.save_event_draft_secure(uuid,jsonb)
RETURNS uuid LANGUAGE sql AS $$ SELECT NULL::uuid $$;
CREATE FUNCTION public.publish_event_draft_secure(uuid)
RETURNS uuid LANGUAGE sql AS $$ SELECT NULL::uuid $$;

CREATE OR REPLACE FUNCTION private.parse_event_capacity(p_value text)
RETURNS integer LANGUAGE plpgsql IMMUTABLE SET search_path TO ''
AS $$
DECLARE v text:=NULLIF(pg_catalog.btrim(p_value),'');
BEGIN
 IF v IS NULL THEN RETURN NULL; END IF;
 IF v !~ '^[0-9]{1,7}$' OR v::integer NOT BETWEEN 1 AND 1000000 THEN
  RAISE EXCEPTION 'Event capacity must be between 1 and 1,000,000, or unlimited.' USING ERRCODE='22023';
 END IF;
 RETURN v::integer;
END
$$;

INSERT INTO public.churches(id,name,status) VALUES
 ('00000000-0000-0000-0000-000000000001','Alpha Church','approved'),
 ('00000000-0000-0000-0000-000000000002','Beta Church','approved');
INSERT INTO auth.users(id) VALUES
 ('10000000-0000-0000-0000-000000000001'),
 ('10000000-0000-0000-0000-000000000002'),
 ('10000000-0000-0000-0000-000000000003'),
 ('10000000-0000-0000-0000-000000000004');
INSERT INTO public.profiles(id,church_id,role,status,is_blocked,is_approved,full_name,display_name,email,username) VALUES
 ('10000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000001','member','active',false,true,'Beta Event Manager','Beta Event Manager','manager@beta.test','betamanager'),
 ('10000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000002','member','active',false,true,'Pointer Only','Pointer Only','pointer@beta.test','pointeronly'),
 ('10000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-000000000001','church_admin','active',false,true,'Legacy Alpha Admin','Legacy Alpha Admin','alpha@church.test','alphaadmin'),
 ('10000000-0000-0000-0000-000000000004',NULL,'super_admin','active',false,true,'Platform Admin','Platform Admin','platform@test','platformadmin');

INSERT INTO public.branch_memberships(church_id,user_id,membership_status,profile_status_snapshot,profile_is_blocked_snapshot,is_approved) VALUES
 ('00000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','active','active',false,true),
 ('00000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000003','active','active',false,true);
INSERT INTO public.branch_role_assignments(church_id,user_id,role_code,assignment_status,assignment_source) VALUES
 ('00000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','event_manager','active','administrator_assignment');

INSERT INTO public.accounting_currency_catalog(currency_code,currency_name,minor_unit_exponent,iso_item_type,is_fund,is_current,is_platform_supported) VALUES
 ('UGX','Ugandan Shilling',0,'currency',false,true,true),
 ('USD','US Dollar',2,'currency',false,true,true);
INSERT INTO public.accounting_church_currencies(church_id,currency_code,is_enabled) VALUES
 ('00000000-0000-0000-0000-000000000002','UGX',true),
 ('00000000-0000-0000-0000-000000000001','USD',true);
INSERT INTO public.accounting_settings(church_id,functional_currency) VALUES
 ('00000000-0000-0000-0000-000000000002','UGX'),
 ('00000000-0000-0000-0000-000000000001','USD');

\ir ../supabase/migrations/20261229280000_m2_branch_selected_event_creation_and_drafts.sql
\ir ../supabase/migrations/20261229290000_m2_branch_scoped_event_banner_storage.sql
\ir ../supabase/migrations/20261229300000_m2_branch_event_eat_schedule.sql

GRANT USAGE ON SCHEMA storage TO authenticated;
GRANT EXECUTE ON FUNCTION auth.uid() TO authenticated;
GRANT INSERT,DELETE,SELECT ON storage.objects TO authenticated;

BEGIN;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000001',true);
INSERT INTO storage.objects(bucket_id,name)
VALUES('events','00000000-0000-0000-0000-000000000002_10000000-0000-0000-0000-000000000001_1735500000004_rls-banner.jpg');

DO $manager_wrong_branch$
BEGIN
 BEGIN
  INSERT INTO storage.objects(bucket_id,name)
  VALUES('events','00000000-0000-0000-0000-000000000001_10000000-0000-0000-0000-000000000001_1735500000006_wrong-branch.jpg');
  RAISE EXCEPTION 'Storage RLS allowed a Beta Event Manager to upload an Alpha banner.';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
END;
$manager_wrong_branch$;
RESET ROLE;
COMMIT;

BEGIN;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000002',true);
DO $banner_rls_denial$
BEGIN
 BEGIN
  INSERT INTO storage.objects(bucket_id,name)
  VALUES('events','00000000-0000-0000-0000-000000000002_10000000-0000-0000-0000-000000000002_1735500000005_unauthorized.jpg');
  RAISE EXCEPTION 'Storage RLS allowed a primary-pointer-only user to upload a branch banner.';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
END;
$banner_rls_denial$;
RESET ROLE;
ROLLBACK;

BEGIN;
SET LOCAL ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub','10000000-0000-0000-0000-000000000004',true);
INSERT INTO storage.objects(bucket_id,name)
VALUES('events','platform_10000000-0000-0000-0000-000000000004_1735500000007_platform-banner.jpg');
RESET ROLE;
ROLLBACK;


DO $banner_storage_tests$
DECLARE
 v_beta uuid:='00000000-0000-0000-0000-000000000002';
 v_alpha uuid:='00000000-0000-0000-0000-000000000001';
 v_manager uuid:='10000000-0000-0000-0000-000000000001';
 v_pointer uuid:='10000000-0000-0000-0000-000000000002';
 v_super uuid:='10000000-0000-0000-0000-000000000004';
BEGIN
 IF NOT EXISTS(SELECT 1 FROM storage.buckets WHERE id='events' AND public IS TRUE
   AND file_size_limit=5242880 AND allowed_mime_types @> ARRAY['image/jpeg','image/png','image/webp']) THEN
  RAISE EXCEPTION 'Public event banner bucket did not receive the expected image-only configuration.';
 END IF;
 PERFORM set_config('request.jwt.claim.sub',v_super::text,false);
 INSERT INTO storage.objects(bucket_id,name)
 VALUES('events','platform_'||v_super::text||'_1735500000003_platform-banner.jpg');
END;
$banner_storage_tests$;

DO $f2b_tests$
DECLARE
 v_alpha uuid:='00000000-0000-0000-0000-000000000001';
 v_beta uuid:='00000000-0000-0000-0000-000000000002';
 v_manager uuid:='10000000-0000-0000-0000-000000000001';
 v_pointer uuid:='10000000-0000-0000-0000-000000000002';
 v_legacy uuid:='10000000-0000-0000-0000-000000000003';
 v_super uuid:='10000000-0000-0000-0000-000000000004';
 v_event uuid; v_legacy_event uuid; v_global_event uuid;
  v_event_start timestamptz;
 v_draft uuid; v_global_draft uuid; v_image text; v_rows bigint; v_price_count bigint;
 v_payload jsonb;
BEGIN
 PERFORM set_config('request.jwt.claim.sub',v_manager::text,false);
 SELECT pg_catalog.count(*) INTO v_price_count FROM public.get_event_pricing_options_for_branch(v_beta);
 IF v_price_count<>1 OR NOT EXISTS(
  SELECT 1 FROM public.get_event_pricing_options_for_branch(v_beta)
  WHERE currency_code='UGX' AND is_functional_currency
 ) THEN RAISE EXCEPTION 'Beta event manager did not receive Beta-only event currency options.'; END IF;

 SELECT pg_catalog.count(*) INTO v_rows
   FROM public.get_event_pricing_options_for_branch(v_alpha);
 IF v_rows<>0 THEN
  RAISE EXCEPTION 'Beta Event Manager received Alpha currency options; got % rows.',v_rows;
 END IF;

 v_event_start := (((pg_catalog.now() AT TIME ZONE 'Africa/Kampala')::date + 7 + time '10:00') AT TIME ZONE 'Africa/Kampala');
 v_event:=public.create_event_with_capacity_for_branch_secure(
  v_beta,'Beta Published Event','Conference',v_event_start,'Beta Hall',
  'An event managed in Beta, even though profile church is Alpha.','#2563eb',NULL,
  'paid',2000,'UGX',125,time '18:30'
 );
 IF NOT EXISTS(SELECT 1 FROM public.events e WHERE e.id=v_event AND e.church_id=v_beta
  AND e.created_by=v_manager AND e.capacity=125 AND e.currency_code='UGX'
   AND e.event_end_time=time '18:30') THEN
  RAISE EXCEPTION 'Published event did not retain the explicitly selected Beta branch and capacity.';
 END IF;

 BEGIN
  PERFORM public.create_event_for_branch_secure(
   v_alpha,'Unauthorized Alpha Event','Conference',now()+interval '7 days','Alpha Hall',
   'No Alpha role.','#2563eb',NULL,'free',0,'USD'
  );
  RAISE EXCEPTION 'Beta Event Manager was allowed to create an Alpha event.';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;

 v_payload:=pg_catalog.jsonb_build_object(
  'title','Beta Draft Event','category','Conference','event_date',v_event_start::text,'event_end_time','18:45',
  'location','Beta Hall','description','A private event draft for Beta.',
  'coupon_color','#2563eb','image_url','','image_path','',
  'pricing_type','paid','ticket_price','1500','currency_code','UGX','capacity','75'
 );
 v_draft:=public.save_event_draft_with_capacity_for_branch_secure(v_beta,NULL,v_payload);
 IF NOT EXISTS(SELECT 1 FROM private.event_drafts d WHERE d.id=v_draft AND d.church_id=v_beta
  AND d.created_by=v_manager AND d.payload->>'capacity'='75'
   AND d.payload->>'event_end_time'='18:45:00') THEN
  RAISE EXCEPTION 'Draft was not stored against the selected Beta branch with validated capacity.';
 END IF;
 SELECT pg_catalog.count(*) INTO v_rows FROM public.list_event_drafts_for_branch_secure(v_beta)
  WHERE id=v_draft AND church_id=v_beta;
 IF v_rows<>1 THEN RAISE EXCEPTION 'Branch event manager cannot list their Beta draft.'; END IF;

 BEGIN
  PERFORM * FROM public.list_event_drafts_for_branch_secure(v_alpha);
  RAISE EXCEPTION 'Beta Event Manager could list another branch draft bucket.';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
 BEGIN
  PERFORM public.save_event_draft_for_branch_secure(v_alpha,v_draft,v_payload);
  RAISE EXCEPTION 'A Beta draft was editable under a different branch id.';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
 BEGIN
  PERFORM public.delete_event_draft_for_branch_secure(v_alpha,v_draft);
  RAISE EXCEPTION 'A Beta draft was deletable under a different branch id.';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;

 v_event:=public.publish_event_draft_with_capacity_for_branch_secure(v_beta,v_draft);
 IF NOT EXISTS(SELECT 1 FROM public.events e WHERE e.id=v_event AND e.church_id=v_beta
  AND e.created_by=v_manager AND e.capacity=75 AND e.currency_code='UGX'
   AND e.event_end_time=time '18:45') THEN
  RAISE EXCEPTION 'Published draft did not remain in Beta with its capacity and currency.';
 END IF;
 IF EXISTS(SELECT 1 FROM private.event_drafts WHERE id=v_draft) THEN
  RAISE EXCEPTION 'Successfully published draft was not removed from private drafts.';
 END IF;

 PERFORM set_config('request.jwt.claim.sub',v_pointer::text,false);
 BEGIN
  PERFORM public.create_event_for_branch_secure(
   v_beta,'Pointer Only Event','Conference',now()+interval '7 days','Beta Hall',
   'No branch membership.','#2563eb',NULL,'free',0,'UGX'
  );
  RAISE EXCEPTION 'Primary profile pointer alone granted Beta event creation.';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
 BEGIN
  PERFORM * FROM public.list_event_drafts_for_branch_secure(v_beta);
  RAISE EXCEPTION 'Primary profile pointer alone granted access to Beta drafts.';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;

 PERFORM set_config('request.jwt.claim.sub',v_legacy::text,false);
 v_legacy_event:=public.create_event_with_capacity_for_branch_secure(
  v_alpha,'Legacy Alpha Event','Fellowship',now()+interval '5 days','Alpha Hall',
  'Legacy single-branch compatibility.','#2563eb',NULL,'free',0,'USD',NULL
 );
 IF NOT EXISTS(SELECT 1 FROM public.events WHERE id=v_legacy_event AND church_id=v_alpha) THEN
  RAISE EXCEPTION 'Legacy Alpha Church Admin lost primary-branch event creation.';
 END IF;

 PERFORM set_config('request.jwt.claim.sub',v_super::text,false);
 SELECT pg_catalog.count(*) INTO v_price_count FROM public.get_event_pricing_options_for_branch(NULL);
 IF v_price_count<>2 THEN RAISE EXCEPTION 'Super Admin global event currency options were not preserved.'; END IF;
 v_global_event:=public.create_event_for_branch_secure(
  NULL,'Platform Global Event','Outreach',now()+interval '8 days','Online',
  'A platform-wide event.','#2563eb',NULL,'free',0,'USD'
 );
 IF NOT EXISTS(SELECT 1 FROM public.events WHERE id=v_global_event AND church_id IS NULL) THEN
  RAISE EXCEPTION 'Super Admin could not create a platform-wide event without a church.';
 END IF;
 v_global_draft:=public.save_event_draft_for_branch_secure(
  NULL,NULL,pg_catalog.jsonb_build_object(
   'title','Platform Draft','category','Outreach','event_date',(now()+interval '10 days')::text,
   'location','Online','description','Global admin-only draft.','coupon_color','#2563eb',
   'pricing_type','free','ticket_price','0','currency_code','USD'
  )
 );
 IF NOT EXISTS(SELECT 1 FROM public.list_event_drafts_for_branch_secure(NULL) WHERE id=v_global_draft AND church_id IS NULL) THEN
  RAISE EXCEPTION 'Super Admin global draft path was not preserved.';
 END IF;
 v_global_event:=public.publish_event_draft_for_branch_secure(NULL,v_global_draft);
 IF NOT EXISTS(SELECT 1 FROM public.events WHERE id=v_global_event AND church_id IS NULL) THEN
  RAISE EXCEPTION 'Super Admin could not publish a platform-wide draft.';
 END IF;
END;
$f2b_tests$;

ROLLBACK;
