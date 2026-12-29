-- Disposable PostgreSQL 17 runtime acceptance for P2.1.
-- This script creates a minimal Supabase-compatible fixture in an isolated DB.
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
CREATE OR REPLACE FUNCTION auth.role()
RETURNS text
LANGUAGE sql
STABLE
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.role', true), '');
$function$;

-- Lightweight pg_cron stub for the disposable runtime fixture.
CREATE SCHEMA cron;
CREATE TABLE cron.job (
    jobid bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    jobname text NOT NULL UNIQUE,
    schedule text NOT NULL,
    command text NOT NULL
);
CREATE OR REPLACE FUNCTION cron.schedule(
    p_job_name text,
    p_schedule text,
    p_command text
)
RETURNS bigint
LANGUAGE plpgsql
AS $function$
DECLARE
    v_job_id bigint;
BEGIN
    INSERT INTO cron.job(jobname, schedule, command)
    VALUES (p_job_name, p_schedule, p_command)
    ON CONFLICT (jobname) DO UPDATE
       SET schedule = EXCLUDED.schedule,
           command = EXCLUDED.command
    RETURNING jobid INTO v_job_id;
    RETURN v_job_id;
END;
$function$;

CREATE TABLE public.churches (
    id uuid PRIMARY KEY,
    name text NOT NULL,
    status text NOT NULL
);
CREATE TABLE public.profiles (
    id uuid PRIMARY KEY,
    church_id uuid REFERENCES public.churches(id),
    role text NOT NULL,
    status text NOT NULL,
    is_blocked boolean NOT NULL DEFAULT false,
    full_name text NOT NULL
);
CREATE TABLE public.notifications (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id uuid NOT NULL,
    title text NOT NULL,
    message text NOT NULL,
    is_read boolean NOT NULL,
    type text NOT NULL,
    actor_id uuid,
    church_id uuid,
    link text
);

CREATE OR REPLACE FUNCTION public.can_manage_church_content(p_church_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1
          FROM public.profiles AS p
         WHERE p.id = auth.uid()
           AND p.status = 'active'
           AND COALESCE(p.is_blocked, false) IS FALSE
           AND (
               (p.role = 'church_admin' AND p.church_id = p_church_id)
               OR p.role = 'super_admin'
           )
    );
$function$;

\ir ../supabase/migrations/20261226063628_pastoral_care_intake_foundation.sql
\ir ../supabase/migrations/20261226063641_pastoral_care_retention_scheduler_runner.sql
\ir ../supabase/migrations/20261226073500_pastoral_care_p2_2_appointments_reminders_notes.sql

-- Minimal M2.3 branch, membership and Finance tables for the isolated PG17 contract.
CREATE SCHEMA IF NOT EXISTS private;
ALTER TABLE public.profiles
    ADD COLUMN IF NOT EXISTS is_approved boolean NOT NULL DEFAULT true,
    ADD COLUMN IF NOT EXISTS created_at timestamptz NOT NULL DEFAULT pg_catalog.now();

CREATE TABLE public.church_organization_branches (
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL UNIQUE REFERENCES public.churches(id),
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    PRIMARY KEY (organization_id, church_id)
);
CREATE TABLE public.organization_memberships (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    user_id uuid NOT NULL REFERENCES public.profiles(id),
    membership_status text NOT NULL,
    membership_source text NOT NULL,
    joined_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    profile_status_snapshot text NOT NULL DEFAULT 'pending',
    profile_is_blocked_snapshot boolean NOT NULL DEFAULT false,
    UNIQUE (organization_id, user_id)
);
CREATE TABLE public.branch_memberships (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL REFERENCES public.churches(id),
    user_id uuid NOT NULL REFERENCES public.profiles(id),
    membership_status text NOT NULL,
    membership_source text NOT NULL,
    is_approved boolean NOT NULL DEFAULT true,
    is_billable_member boolean NOT NULL DEFAULT false,
    joined_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    updated_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    profile_status_snapshot text NOT NULL DEFAULT 'pending',
    profile_is_blocked_snapshot boolean NOT NULL DEFAULT false,
    UNIQUE (church_id, user_id),
    UNIQUE (organization_id, church_id, user_id)
);
CREATE TABLE public.organization_role_assignments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    user_id uuid NOT NULL REFERENCES public.profiles(id),
    role_code text NOT NULL,
    assignment_status text NOT NULL DEFAULT 'active',
    revoked_at timestamptz,
    revoked_by uuid,
    revocation_reason text,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.now()
);
CREATE TABLE public.branch_role_assignments (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    organization_id uuid NOT NULL,
    church_id uuid NOT NULL,
    user_id uuid NOT NULL,
    role_code text NOT NULL,
    assignment_status text NOT NULL,
    assignment_source text NOT NULL,
    revoked_at timestamptz,
    revoked_by uuid,
    revocation_reason text,
    grant_reason text NOT NULL DEFAULT 'Runtime fixture branch role seed',
    granted_at timestamptz NOT NULL DEFAULT pg_catalog.now(),
    CONSTRAINT m2_runtime_branch_role_membership_fk
        FOREIGN KEY (organization_id, church_id, user_id)
        REFERENCES public.branch_memberships (organization_id, church_id, user_id)
        ON DELETE CASCADE,
    CHECK ((assignment_status = 'revoked') = (revoked_at IS NOT NULL))
);
CREATE UNIQUE INDEX m2_runtime_active_branch_role_uk
    ON public.branch_role_assignments(church_id, user_id, role_code)
    WHERE assignment_status = 'active' AND revoked_at IS NULL;

CREATE TABLE public.church_financial_roles (
    id uuid PRIMARY KEY,
    role_code text NOT NULL UNIQUE,
    display_name text NOT NULL,
    description text NOT NULL,
    is_active boolean NOT NULL DEFAULT true
);
CREATE TABLE public.church_financial_role_permissions (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    role_id uuid NOT NULL REFERENCES public.church_financial_roles(id),
    permission_key text NOT NULL,
    permission_description text NOT NULL,
    UNIQUE(role_id, permission_key)
);
CREATE TABLE public.church_financial_user_roles (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL REFERENCES public.churches(id),
    user_id uuid REFERENCES public.profiles(id),
    role_id uuid NOT NULL REFERENCES public.church_financial_roles(id),
    granted_by uuid,
    grant_reason text NOT NULL DEFAULT 'Runtime fixture Finance assignment',
    granted_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp(),
    revoked_at timestamptz,
    revoked_by uuid,
    revocation_reason text
);
CREATE TABLE public.church_financial_role_audit (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    church_id uuid NOT NULL,
    assignment_id uuid,
    role_id uuid NOT NULL,
    target_user_id uuid,
    actor_user_id uuid,
    action text NOT NULL,
    reason text NOT NULL,
    metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
    created_at timestamptz NOT NULL DEFAULT pg_catalog.clock_timestamp()
);

CREATE OR REPLACE FUNCTION private.m2_sync_profile_membership_lifecycle()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$ BEGIN RETURN NEW; END; $function$;
CREATE OR REPLACE FUNCTION private.m2_sync_profile_branch_role_mirror()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$ BEGIN RETURN NEW; END; $function$;
\ir ../supabase/migrations/20261229230000_m2_finance_branch_scope.sql
\ir ../supabase/migrations/20261229240000_m2_pastoral_care_branch_scope.sql
\ir ../supabase/migrations/20261229250000_m2_preserve_explicit_branch_access.sql

BEGIN;
INSERT INTO public.churches (id, name, status) VALUES
('00000000-0000-0000-0000-000000000001', 'Church Alpha', 'approved'),
('00000000-0000-0000-0000-000000000002', 'Church Beta', 'approved');

INSERT INTO public.profiles (id, church_id, role, status, is_blocked, full_name) VALUES
('10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', 'church_admin', 'active', false, 'Alpha Admin'),
('10000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000001', 'member', 'active', false, 'Alpha Member One'),
('10000000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-000000000001', 'member', 'active', false, 'Alpha Member Two'),
('10000000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000001', 'pastor', 'active', false, 'Alpha Pastor One'),
('10000000-0000-0000-0000-000000000005', '00000000-0000-0000-0000-000000000001', 'pastor', 'active', false, 'Alpha Pastor Two'),
('10000000-0000-0000-0000-000000000006', '00000000-0000-0000-0000-000000000001', 'deacon', 'active', false, 'Alpha Deacon'),
('10000000-0000-0000-0000-000000000007', '00000000-0000-0000-0000-000000000002', 'pastor', 'active', false, 'Beta Pastor'),
('10000000-0000-0000-0000-000000000008', '00000000-0000-0000-0000-000000000001', 'pastor', 'active', true, 'Blocked Alpha Pastor'),
('10000000-0000-0000-0000-000000000009', '00000000-0000-0000-0000-000000000002', 'member', 'active', false, 'Beta Member'),
('10000000-0000-0000-0000-000000000010', '00000000-0000-0000-0000-000000000001', 'member', 'active', false, 'Alpha Member Three'),
('10000000-0000-0000-0000-000000000011', NULL, 'super_admin', 'active', false, 'Platform Super Admin');

INSERT INTO public.church_organization_branches (organization_id, church_id) VALUES
('30000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000001'),
('30000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002');

INSERT INTO public.organization_memberships (
 organization_id,user_id,membership_status,membership_source,joined_at,
 profile_status_snapshot,profile_is_blocked_snapshot
)
SELECT '30000000-0000-0000-0000-000000000001',p.id,p.status,'legacy_profile_link',
 pg_catalog.now(),p.status,p.is_blocked
FROM public.profiles p WHERE p.church_id IS NOT NULL;

INSERT INTO public.branch_memberships (
 organization_id,church_id,user_id,membership_status,membership_source,
 is_approved,is_billable_member,joined_at,profile_status_snapshot,profile_is_blocked_snapshot
)
SELECT '30000000-0000-0000-0000-000000000001',p.church_id,p.id,p.status,'legacy_profile_link',
 p.is_approved,(p.role='member'),pg_catalog.now(),p.status,p.is_blocked
FROM public.profiles p WHERE p.church_id IS NOT NULL;

INSERT INTO public.branch_role_assignments (
 organization_id,church_id,user_id,role_code,assignment_status,assignment_source,grant_reason
)
SELECT '30000000-0000-0000-0000-000000000001',p.church_id,p.id,
 CASE p.role WHEN 'church_admin' THEN 'branch_admin' ELSE p.role END,
 CASE WHEN p.status='active' AND p.is_blocked IS FALSE THEN 'active' ELSE 'suspended' END,
 'legacy_profile_role','Runtime fixture mirror of the legacy primary-branch role'
FROM public.profiles p
WHERE p.church_id IS NOT NULL AND p.role IN ('church_admin','pastor','deacon');

-- Explicit second-branch memberships: Admin 1, Pastor 4, Finance Member 2.
-- Pastor 7 has an explicit Alpha branch in addition to their legacy Beta one.
INSERT INTO public.branch_memberships (
 organization_id,church_id,user_id,membership_status,membership_source,
 is_approved,is_billable_member,joined_at,profile_status_snapshot,profile_is_blocked_snapshot
)
VALUES
('30000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','active','administrator_assignment',true,false,now(),'active',false),
('30000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000004','active','administrator_assignment',true,false,now(),'active',false),
('30000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000002','active','branch_invitation',true,true,now(),'active',false),
('30000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000007','active','administrator_assignment',true,false,now(),'active',false);

INSERT INTO public.branch_role_assignments (
 organization_id,church_id,user_id,role_code,assignment_status,assignment_source,grant_reason
)
VALUES
('30000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','branch_admin','active','administrator_assignment','Explicit second-branch Admin role'),
('30000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000004','pastor','active','branch_invitation','Explicit second-branch Pastor role'),
('30000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000007','pastor','active','branch_invitation','Explicit Alpha Pastor role');

INSERT INTO public.church_financial_roles (id,role_code,display_name,description,is_active)
VALUES ('40000000-0000-0000-0000-000000000001','finance_viewer','Finance Viewer','Read-only Finance permissions',true);
INSERT INTO public.church_financial_role_permissions (role_id,permission_key,permission_description)
VALUES ('40000000-0000-0000-0000-000000000001','accounting.reports.view','View accounting reports');

INSERT INTO public.church_financial_user_roles (church_id,user_id,role_id,grant_reason)
VALUES
('00000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000002','40000000-0000-0000-0000-000000000001','Finance access in Alpha test branch'),
('00000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000002','40000000-0000-0000-0000-000000000001','Finance access in Beta test branch'),
('00000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000007','40000000-0000-0000-0000-000000000001','Global block Finance Alpha test'),
('00000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000007','40000000-0000-0000-0000-000000000001','Global block Finance Beta test');

CREATE TRIGGER m2_profile_membership_lifecycle_after_write
AFTER UPDATE OF church_id, role, status, is_blocked, is_approved
ON public.profiles FOR EACH ROW
EXECUTE FUNCTION private.m2_sync_profile_membership_lifecycle();

CREATE TRIGGER m2_test_finance_profile_eligibility
AFTER UPDATE OF church_id, status, is_blocked
ON public.profiles FOR EACH ROW
EXECUTE FUNCTION public.accounting_revoke_financial_roles_on_eligibility_change();
CREATE TRIGGER m2_test_finance_church_eligibility
AFTER UPDATE OF status ON public.churches FOR EACH ROW
EXECUTE FUNCTION public.accounting_revoke_financial_roles_on_eligibility_change();

COMMIT;

BEGIN;
DO $m2_branch_scope_tests$
DECLARE
 alpha uuid := '00000000-0000-0000-0000-000000000001';
 beta uuid := '00000000-0000-0000-0000-000000000002';
 admin_id uuid := '10000000-0000-0000-0000-000000000001';
 finance_member uuid := '10000000-0000-0000-0000-000000000002';
 alpha_member uuid := '10000000-0000-0000-0000-000000000003';
 pastor_id uuid := '10000000-0000-0000-0000-000000000004';
 unassigned_pastor uuid := '10000000-0000-0000-0000-000000000005';
 beta_member uuid := '10000000-0000-0000-0000-000000000009';
 global_pastor uuid := '10000000-0000-0000-0000-000000000007';
 request_beta uuid;
 request_alpha uuid;
 request_beta_global uuid;
 appointment_id uuid;
 note_id uuid;
 item_count integer;
BEGIN
 PERFORM pg_catalog.set_config('request.jwt.claim.role','service_role',false);
 PERFORM public.run_pastoral_care_retention_job();
 PERFORM pg_catalog.set_config('request.jwt.claim.role','authenticated',false);

 -- Finance: move primary pointer while preserving active assignments in both
 -- branches. Explicit Alpha membership departure revokes Alpha only.
 PERFORM pg_catalog.set_config('request.jwt.claim.sub',finance_member::text,false);
 IF NOT public.has_church_financial_permission(alpha,'accounting.reports.view')
    OR NOT public.has_church_financial_permission(beta,'accounting.reports.view') THEN
  RAISE EXCEPTION 'Finance access missing in one of the two branches before the pointer move.';
 END IF;
 UPDATE public.profiles SET church_id=beta WHERE id=finance_member;
 IF NOT EXISTS (SELECT 1 FROM public.branch_memberships
                 WHERE user_id=finance_member AND church_id=alpha AND membership_status='active') THEN
  RAISE EXCEPTION 'M2.4-E3 retired the old primary membership despite an active Finance assignment.';
 END IF;
 IF NOT public.has_church_financial_permission(alpha,'accounting.reports.view')
    OR NOT public.has_church_financial_permission(beta,'accounting.reports.view') THEN
  RAISE EXCEPTION 'Primary pointer change revoked Finance in a retained branch.';
 END IF;
 UPDATE public.branch_memberships SET membership_status='left',updated_at=now()
  WHERE user_id=finance_member AND church_id=alpha;
 IF public.has_church_financial_permission(alpha,'accounting.reports.view')
    OR NOT public.has_church_financial_permission(beta,'accounting.reports.view') THEN
  RAISE EXCEPTION 'Explicit Alpha membership removal did not revoke Alpha only.';
 END IF;
 IF NOT EXISTS (SELECT 1 FROM public.church_financial_user_roles
                 WHERE user_id=finance_member AND church_id=alpha AND revoked_at IS NOT NULL)
    OR NOT EXISTS (SELECT 1 FROM public.church_financial_user_roles
                 WHERE user_id=finance_member AND church_id=beta AND revoked_at IS NULL) THEN
  RAISE EXCEPTION 'Finance assignment/audit cleanup did not remain branch-local.';
 END IF;

 -- Branch Beta is managed by Admin 1; Pastor 4 is explicitly assigned there
 -- even though their primary church still points to Alpha.
 PERFORM pg_catalog.set_config('request.jwt.claim.sub',admin_id::text,false);
 PERFORM public.set_pastoral_care_routes(beta,ARRAY[pastor_id]);
 PERFORM public.set_pastoral_care_intake_policy(
  beta,true,'m2-branch-v1',
  'Approved Beta branch Pastoral Care consent wording for this isolated security acceptance.',
  30
 );
 PERFORM pg_catalog.set_config('request.jwt.claim.sub',beta_member::text,false);
 request_beta:=public.submit_pastoral_care_request(beta,'bereavement_support','m2-branch-v1');

 PERFORM pg_catalog.set_config('request.jwt.claim.sub',pastor_id::text,false);
 SELECT count(*) INTO item_count FROM public.get_my_pastoral_care_inbox()
  WHERE request_id=request_beta AND church_id=beta;
 IF item_count<>1 THEN RAISE EXCEPTION 'Pastor assigned in Beta cannot see the exact-branch inbox case.'; END IF;
 appointment_id:=public.schedule_my_pastoral_care_appointment(
  request_beta,now()+interval '2 hours',30,'Africa/Kampala'
 );
 note_id:=public.add_my_pastoral_care_follow_up_note(
  request_beta,'next_step',
  'Follow up with the member through the approved Beta branch appointment.',
  appointment_id
 );
 SELECT count(*) INTO item_count FROM public.get_my_pastoral_care_follow_up_notes(request_beta)
  WHERE note_id=note_id;
 IF item_count<>1 THEN RAISE EXCEPTION 'Assigned Beta Pastor cannot read their private follow-up note.'; END IF;

 -- Another Pastor and the member requester cannot read Pastor-only notes.
 PERFORM pg_catalog.set_config('request.jwt.claim.sub',unassigned_pastor::text,false);
 BEGIN
  PERFORM * FROM public.get_my_pastoral_care_follow_up_notes(request_beta);
  RAISE EXCEPTION 'An unassigned Pastor read another branch private notes.';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 PERFORM pg_catalog.set_config('request.jwt.claim.sub',beta_member::text,false);
 BEGIN
  PERFORM * FROM public.get_my_pastoral_care_follow_up_notes(request_beta);
  RAISE EXCEPTION 'A requester read Pastor-only follow-up notes.';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;

 -- Primary pointer move Alpha -> Beta: Alpha legacy link may retire, while
 -- the explicit Beta membership, Pastor role, case, appointment and note stay.
 PERFORM pg_catalog.set_config('request.jwt.claim.sub',admin_id::text,false);
 UPDATE public.profiles SET church_id=beta WHERE id=pastor_id;
 IF NOT EXISTS (SELECT 1 FROM public.branch_memberships
                 WHERE user_id=pastor_id AND church_id=alpha AND membership_status='left') THEN
  RAISE EXCEPTION 'Old legacy Alpha membership was not retired.';
 END IF;
 IF NOT private.m2_pastoral_care_user_has_branch_role(pastor_id,beta,'pastor')
    OR NOT public.can_view_assigned_pastoral_care_request(request_beta) THEN
  RAISE EXCEPTION 'Primary branch move terminated explicit Beta Pastoral Care access.';
 END IF;
 IF NOT EXISTS (SELECT 1 FROM public.pastoral_care_appointments
                 WHERE id=appointment_id AND status='proposed') THEN
  RAISE EXCEPTION 'Primary branch move cancelled the retained Beta appointment.';
 END IF;
 PERFORM pg_catalog.set_config('request.jwt.claim.sub',pastor_id::text,false);
 SELECT count(*) INTO item_count FROM public.get_my_pastoral_care_follow_up_notes(request_beta)
  WHERE note_id=note_id;
 IF item_count<>1 THEN RAISE EXCEPTION 'Primary branch move removed private-note access in Beta.'; END IF;

 -- Explicit Beta removal revokes that branch Pastor role and closes its
 -- assignments/route, which cancels the appointment; it never alters Alpha.
 UPDATE public.branch_memberships SET membership_status='left',updated_at=now()
  WHERE user_id=pastor_id AND church_id=beta;
 IF EXISTS (SELECT 1 FROM public.branch_role_assignments
             WHERE user_id=pastor_id AND church_id=beta AND role_code='pastor'
               AND assignment_status='active' AND revoked_at IS NULL) THEN
  RAISE EXCEPTION 'Explicit Beta departure did not revoke the Pastor branch role.';
 END IF;
 IF EXISTS (SELECT 1 FROM public.pastoral_care_routes
             WHERE pastor_profile_id=pastor_id AND church_id=beta AND is_active IS TRUE)
    OR EXISTS (SELECT 1 FROM public.pastoral_care_assignments
             WHERE recipient_profile_id=pastor_id AND church_id=beta
               AND assignment_status IN ('assigned','contacted')) THEN
  RAISE EXCEPTION 'Explicit Beta departure left route or assignment active.';
 END IF;
 IF NOT EXISTS (SELECT 1 FROM public.pastoral_care_appointments
                 WHERE id=appointment_id AND status='cancelled') THEN
  RAISE EXCEPTION 'Explicit branch removal did not cancel the appointment.';
 END IF;

 -- Global block applies across branches. Pastor 7 has explicit Pastor access
 -- in Alpha and legacy primary access in Beta, plus Finance assignments in both.
 PERFORM pg_catalog.set_config('request.jwt.claim.sub',admin_id::text,false);
 PERFORM public.set_pastoral_care_routes(alpha,ARRAY[global_pastor]);
 PERFORM public.set_pastoral_care_routes(beta,ARRAY[global_pastor]);
 PERFORM public.set_pastoral_care_intake_policy(
  alpha,true,'m2-global-v1','Alpha branch consent wording for global-block acceptance.',30
 );
 PERFORM public.set_pastoral_care_intake_policy(
  beta,true,'m2-global-v1','Beta branch consent wording for global-block acceptance.',30
 );
 PERFORM pg_catalog.set_config('request.jwt.claim.sub',alpha_member::text,false);
 request_alpha:=public.submit_pastoral_care_request(alpha,'family_support','m2-global-v1');
 PERFORM pg_catalog.set_config('request.jwt.claim.sub',beta_member::text,false);
 request_beta_global:=public.submit_pastoral_care_request(beta,'bereavement_support','m2-global-v1');
 PERFORM pg_catalog.set_config('request.jwt.claim.sub',global_pastor::text,false);
 SELECT count(*) INTO item_count FROM public.get_my_pastoral_care_inbox()
  WHERE request_id IN (request_alpha,request_beta_global);
 IF item_count<>2 THEN RAISE EXCEPTION 'Multi-branch Pastor did not see assigned Alpha and Beta cases.'; END IF;
 appointment_id:=public.schedule_my_pastoral_care_appointment(
  request_alpha,now()+interval '4 hours',30,'Africa/Kampala'
 );

 UPDATE public.profiles SET is_blocked=true WHERE id=global_pastor;
 IF private.m2_pastoral_care_user_has_branch_role(global_pastor,alpha,'pastor')
    OR private.m2_pastoral_care_user_has_branch_role(global_pastor,beta,'pastor')
    OR public.has_church_financial_permission(alpha,'accounting.reports.view')
    OR public.has_church_financial_permission(beta,'accounting.reports.view') THEN
  RAISE EXCEPTION 'Global account block did not deny access in every branch.';
 END IF;
 IF EXISTS (SELECT 1 FROM public.pastoral_care_routes
             WHERE pastor_profile_id=global_pastor AND is_active IS TRUE)
    OR EXISTS (SELECT 1 FROM public.pastoral_care_assignments
             WHERE recipient_profile_id=global_pastor AND assignment_status IN ('assigned','contacted')) THEN
  RAISE EXCEPTION 'Global block left Pastoral Care routes or assignments active.';
 END IF;
 IF EXISTS (SELECT 1 FROM public.church_financial_user_roles
             WHERE user_id=global_pastor AND revoked_at IS NULL) THEN
  RAISE EXCEPTION 'Global block did not revoke Finance assignments across branches.';
 END IF;
 IF NOT EXISTS (SELECT 1 FROM public.pastoral_care_appointments
                 WHERE id=appointment_id AND status='cancelled') THEN
  RAISE EXCEPTION 'Global block did not cancel the Pastor appointment.';
 END IF;
END;
$m2_branch_scope_tests$;
ROLLBACK;
