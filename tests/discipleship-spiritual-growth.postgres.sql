\set ON_ERROR_STOP on

CREATE EXTENSION IF NOT EXISTS pgcrypto;

DO $roles$
BEGIN
    CREATE ROLE anon NOLOGIN;
EXCEPTION WHEN duplicate_object THEN NULL;
END;
$roles$;
DO $roles$
BEGIN
    CREATE ROLE authenticated NOLOGIN;
EXCEPTION WHEN duplicate_object THEN NULL;
END;
$roles$;
DO $roles$
BEGIN
    CREATE ROLE service_role NOLOGIN BYPASSRLS;
EXCEPTION WHEN duplicate_object THEN NULL;
END;
$roles$;

CREATE SCHEMA auth;
CREATE SCHEMA private;

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql STABLE
AS $function$
    SELECT NULLIF(pg_catalog.current_setting('request.jwt.claim.sub', true), '')::uuid;
$function$;

CREATE TABLE public.churches (
    id uuid PRIMARY KEY,
    status text NOT NULL
);
CREATE TABLE public.profiles (
    id uuid PRIMARY KEY,
    church_id uuid,
    role text NOT NULL,
    status text NOT NULL,
    is_blocked boolean NOT NULL DEFAULT false
);
CREATE TABLE public.branch_memberships (
    church_id uuid NOT NULL,
    user_id uuid NOT NULL,
    membership_status text NOT NULL,
    profile_status_snapshot text NOT NULL,
    profile_is_blocked_snapshot boolean NOT NULL
);
CREATE TABLE public.branch_role_assignments (
    church_id uuid NOT NULL,
    user_id uuid NOT NULL,
    role_code text NOT NULL,
    assignment_status text NOT NULL,
    revoked_at timestamptz
);
CREATE TABLE public.test_entitlements (
    church_id uuid PRIMARY KEY,
    is_entitled boolean NOT NULL
);

CREATE OR REPLACE FUNCTION private.m2_finance_branch_member_is_active(p_user_id uuid, p_church_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT p_user_id IS NOT NULL AND p_church_id IS NOT NULL AND EXISTS (
        SELECT 1
          FROM public.profiles AS profile
          JOIN public.churches AS church ON church.id = p_church_id
          JOIN public.branch_memberships AS membership
            ON membership.user_id = profile.id AND membership.church_id = church.id
         WHERE profile.id = p_user_id
           AND profile.status = 'active'
           AND COALESCE(profile.is_blocked, false) IS FALSE
           AND church.status = 'approved'
           AND membership.membership_status = 'active'
           AND membership.profile_status_snapshot = 'active'
           AND membership.profile_is_blocked_snapshot IS FALSE
    );
$function$;

CREATE OR REPLACE FUNCTION private.m2_finance_user_has_branch_role(p_user_id uuid, p_church_id uuid, p_role_code text)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT private.m2_finance_branch_member_is_active(p_user_id, p_church_id)
       AND EXISTS (
            SELECT 1 FROM public.branch_role_assignments AS assignment
             WHERE assignment.user_id = p_user_id
               AND assignment.church_id = p_church_id
               AND assignment.role_code = p_role_code
               AND assignment.assignment_status = 'active'
               AND assignment.revoked_at IS NULL
       );
$function$;

CREATE OR REPLACE FUNCTION private.church_has_subscription_entitlement(p_church_id uuid, p_at timestamptz)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
    SELECT EXISTS (
        SELECT 1 FROM public.test_entitlements AS entitlement
         WHERE entitlement.church_id = p_church_id
           AND entitlement.is_entitled IS TRUE
    );
$function$;

INSERT INTO public.churches(id, status) VALUES
('00000000-0000-0000-0000-000000000001', 'approved'),
('00000000-0000-0000-0000-000000000002', 'approved');

INSERT INTO public.profiles(id, church_id, role, status, is_blocked) VALUES
('10000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000001', 'church_admin', 'active', false),
('10000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000001', 'member', 'active', false),
('10000000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-000000000002', 'member', 'active', false),
('10000000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-000000000001', 'member', 'active', false);

INSERT INTO public.branch_memberships(
    church_id, user_id, membership_status, profile_status_snapshot, profile_is_blocked_snapshot
) VALUES
('00000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', 'active', 'active', false),
('00000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000002', 'active', 'active', false),
('00000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000003', 'active', 'active', false),
('00000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000004', 'active', 'active', false);

INSERT INTO public.branch_role_assignments(church_id, user_id, role_code, assignment_status, revoked_at) VALUES
('00000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001', 'branch_admin', 'active', NULL),
('00000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000004', 'group_leader', 'active', NULL);

INSERT INTO public.test_entitlements(church_id, is_entitled) VALUES
('00000000-0000-0000-0000-000000000001', true),
('00000000-0000-0000-0000-000000000002', true);

\i supabase/migrations/20270101100000_discipleship_spiritual_growth_foundation.sql

-- Only the exact branch Admin can create and publish a pathway.
SET ROLE authenticated;
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', false);

DO $admin_setup$
DECLARE
    v_pathway uuid;
    v_step_one uuid;
    v_step_two uuid;
BEGIN
    v_pathway := public.discipleship_create_pathway(
        '00000000-0000-0000-0000-000000000001',
        'Foundations of Faith',
        'A church-authored introduction to Christian faith and practice.'
    );
    v_step_one := public.discipleship_add_pathway_step(
        v_pathway, 1, 'scripture', 'Read the Gospel of John',
        'Read the opening passage and consider its central message.', 'John 1:1–18'
    );
    v_step_two := public.discipleship_add_pathway_step(
        v_pathway, 2, 'reflection', 'Consider what you have learned',
        'Take time for personal reflection outside this app.', NULL
    );
    IF public.discipleship_publish_pathway(v_pathway) IS NOT TRUE THEN
        RAISE EXCEPTION 'Expected pathway to publish.';
    END IF;
    PERFORM pg_catalog.set_config('test.pathway_id', v_pathway::text, false);
    PERFORM pg_catalog.set_config('test.step_one', v_step_one::text, false);
    PERFORM pg_catalog.set_config('test.step_two', v_step_two::text, false);
END;
$admin_setup$;

-- A member can browse, join and update only their own progress.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000002', false);

DO $member_progress$
DECLARE
    v_pathway uuid := pg_catalog.current_setting('test.pathway_id')::uuid;
    v_enrollment uuid;
    v_step_one uuid := pg_catalog.current_setting('test.step_one')::uuid;
    v_step_two uuid := pg_catalog.current_setting('test.step_two')::uuid;
    v_rows integer;
    v_status text;
BEGIN
    SELECT pg_catalog.count(*)::integer INTO v_rows
      FROM public.discipleship_list_pathways('00000000-0000-0000-0000-000000000001') AS pathways
     WHERE pathways.pathway_id = v_pathway;
    IF v_rows <> 1 THEN RAISE EXCEPTION 'Expected one published pathway for the active branch member.'; END IF;

    v_enrollment := public.discipleship_join_pathway(v_pathway);
    PERFORM pg_catalog.set_config('test.enrollment_id', v_enrollment::text, false);

    SELECT pg_catalog.count(*)::integer INTO v_rows
      FROM public.discipleship_get_my_pathway_progress(v_enrollment);
    IF v_rows <> 2 THEN RAISE EXCEPTION 'Expected two pathway steps, got %.', v_rows; END IF;

    v_status := public.discipleship_set_my_step_progress(v_enrollment, v_step_one, true);
    IF v_status <> 'active' THEN RAISE EXCEPTION 'Expected pathway to remain active after one of two steps.'; END IF;

    v_status := public.discipleship_set_my_step_progress(v_enrollment, v_step_two, true);
    IF v_status <> 'completed' THEN RAISE EXCEPTION 'Expected server-side completion after all steps.'; END IF;

    IF NOT EXISTS (
        SELECT 1
          FROM public.discipleship_get_my_pathway_progress(v_enrollment) AS progress
         WHERE progress.enrollment_status = 'completed'
           AND progress.is_completed IS TRUE
    ) THEN RAISE EXCEPTION 'Expected own progress to show completed steps and pathway status.'; END IF;
END;
$member_progress$;

-- A user from a different branch cannot read, join or view progress from this branch.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000003', false);

DO $cross_branch_denials$
DECLARE
    v_enrollment uuid := pg_catalog.current_setting('test.enrollment_id')::uuid;
    v_pathway uuid := pg_catalog.current_setting('test.pathway_id')::uuid;
    v_denied boolean := false;
    v_rows integer;
BEGIN
    BEGIN
        PERFORM * FROM public.discipleship_list_pathways('00000000-0000-0000-0000-000000000001');
    EXCEPTION WHEN SQLSTATE '42501' THEN v_denied := true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Cross-branch pathway listing was not denied.'; END IF;

    v_denied := false;
    BEGIN
        PERFORM public.discipleship_join_pathway(v_pathway);
    EXCEPTION WHEN SQLSTATE '42501' THEN v_denied := true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Cross-branch enrollment was not denied.'; END IF;

    v_denied := false;
    BEGIN
        PERFORM * FROM public.discipleship_get_my_pathway_progress(v_enrollment);
    EXCEPTION WHEN SQLSTATE '42501' THEN v_denied := true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Cross-member progress read was not denied.'; END IF;

    SELECT pg_catalog.count(*)::integer INTO v_rows
      FROM public.discipleship_list_pathways('00000000-0000-0000-0000-000000000002');
    IF v_rows <> 0 THEN RAISE EXCEPTION 'Unexpected pathways were visible in the second branch.'; END IF;
END;
$cross_branch_denials$;

-- A Group Leader is not a Branch Admin or Pastor and cannot publish curriculum.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000004', false);

DO $group_leader_denial$
DECLARE
    v_denied boolean := false;
BEGIN
    BEGIN
        PERFORM public.discipleship_create_pathway(
            '00000000-0000-0000-0000-000000000001',
            'Unauthorized draft',
            'This should not be created.'
        );
    EXCEPTION WHEN SQLSTATE '42501' THEN v_denied := true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Group Leader unexpectedly created a pathway.'; END IF;
END;
$group_leader_denial$;

-- A Branch Admin can manage curriculum but cannot see another member's progress.
SELECT pg_catalog.set_config('request.jwt.claim.sub', '10000000-0000-0000-0000-000000000001', false);

DO $leader_privacy$
DECLARE
    v_enrollment uuid := pg_catalog.current_setting('test.enrollment_id')::uuid;
    v_denied boolean := false;
BEGIN
    BEGIN
        PERFORM * FROM public.discipleship_get_my_pathway_progress(v_enrollment);
    EXCEPTION WHEN SQLSTATE '42501' THEN v_denied := true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Branch Admin unexpectedly read member progress.'; END IF;

    v_denied := false;
    BEGIN
        PERFORM * FROM private.discipleship_enrollments;
    EXCEPTION WHEN insufficient_privilege THEN v_denied := true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Direct private enrollment table access was not denied.'; END IF;
END;
$leader_privacy$;

-- Anonymous access must not execute any discipleship RPC.
RESET ROLE;
SET ROLE anon;

DO $anon_denial$
DECLARE
    v_denied boolean := false;
BEGIN
    BEGIN
        PERFORM * FROM public.discipleship_list_pathways('00000000-0000-0000-0000-000000000001');
    EXCEPTION WHEN insufficient_privilege THEN v_denied := true;
    END;
    IF NOT v_denied THEN RAISE EXCEPTION 'Anonymous RPC access was not denied.'; END IF;
END;
$anon_denial$;

RESET ROLE;

DO $grants$
BEGIN
    IF has_function_privilege('anon', 'public.discipleship_list_pathways(uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'anon unexpectedly has Discipleship RPC execution.';
    END IF;
    IF NOT has_function_privilege('authenticated', 'public.discipleship_list_pathways(uuid)', 'EXECUTE') THEN
        RAISE EXCEPTION 'authenticated is missing the guarded Discipleship RPC grant.';
    END IF;
    IF has_table_privilege('authenticated', 'private.discipleship_enrollments', 'SELECT') THEN
        RAISE EXCEPTION 'authenticated unexpectedly has direct enrollment table SELECT.';
    END IF;
    IF has_table_privilege('service_role', 'private.discipleship_enrollments', 'SELECT') THEN
        RAISE EXCEPTION 'service_role unexpectedly has direct enrollment table SELECT.';
    END IF;
END;
$grants$;

SELECT 'Discipleship PostgreSQL 17 runtime contract passed.' AS result;
